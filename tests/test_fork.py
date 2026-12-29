"""Offline Prague fork records, typed controls and per-field fault certificates."""

from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory


if not __debug__:
    raise RuntimeError("tests require Python assertions")

FORK = runpy.run_path("scripts/fork.py")
CASES = [
    ("fork", 0, dict(valid=True, kind="consolidation", common=1, abandoned=2, replacement=4,
                     admissions=10, emitted=9, waiting=1, rollback=[2, 3])),
    ("fork-withdrawal", 0, dict(valid=True, kind="withdrawal", common=2, abandoned=1, replacement=2,
                                admissions=18, emitted=18, waiting=0, rollback=[16, 17])),
    ("fork-stale", 1, dict(valid=False, kind="consolidation", common=1, abandoned=2, replacement=4,
                           admissions=10, emitted=9, waiting=1, rollback=[2, 3],
                           stage="replacement", index=0, error="returnSource", row=1,
                           observed=[20, 0, 3], expected=[30, 0, 3])),
]


def run(status, *args, mismatch=False):
    cmd = [sys.executable, "-S", "scripts/fork.py", *args]
    p = subprocess.run(cmd, capture_output=True, timeout=150)
    assert p.returncode == status, (cmd, status, p.returncode, p.stderr[:2000])
    if status == 2:
        assert not p.stdout
        error = json.loads(p.stderr)["error"]
        assert not mismatch or "certificate mismatch" in error
        return error
    assert not p.stderr
    return json.loads(p.stdout)


def replay(directory):
    marker = directory / "never"
    altered = directory / "Altered.lean"
    proofs, records = [], []
    for name, status, expected in CASES:
        path = Path("examples", name + ".json")
        raw = path.read_bytes()
        proof = directory / (name + ".lean")
        assert run(status, path) == expected
        assert run(status, path, "--write", proof) == expected
        source = proof.read_bytes()
        assert sha256(raw).hexdigest().encode() in source
        assert b"by decide +kernel" in source and b"native_decide" not in source
        if status:
            assert b"theorem discrepancy" in source and b"theorem notRecovered" in source
        else:
            assert b"Prague.Electra.Fork.sound checked" in source
        moved = directory / "Moved.json"
        moved.write_bytes(raw)
        assert run(status, moved, "--verify", proof) == expected
        run(2, path, "--write", proof)
        assert proof.read_bytes() == source

        for variant in (source[:-1], source + f'\n#eval IO.FS.writeFile "{marker}" "executed"\n'.encode()):
            altered.write_bytes(variant)
            run(2, path, "--verify", altered, mismatch=True)
            assert not marker.exists() and altered.read_bytes() == variant

        moved.write_bytes(raw + b"\n")
        fresh = directory / (name + "-newline.lean")
        assert run(status, moved, "--write", fresh) == expected
        assert run(status, moved, "--verify", fresh) == expected
        assert fresh.read_bytes() != source
        run(2, moved, "--verify", proof, mismatch=True)
        run(2, path, "--verify", fresh, mismatch=True)
        proofs.append((path, proof))
        records.append(json.loads(raw))

    for path, own in proofs:
        for _, other in proofs:
            if other != own:
                run(2, path, "--verify", other, mismatch=True)
    # The running stale-cache indexer differs at exactly one source label.
    repaired = deepcopy(records[2])
    repaired["replacement"][0]["sources"][1][0] = 30
    assert repaired == records[0]
    return records[:2]


def flip(data, byte=-1):
    payload = bytearray.fromhex(data[2:])
    payload[byte] ^= 1
    return "0x" + payload.hex()


def changes(doc):
    """Modify every output source component, payload, live slot and parent."""
    width, cap = FORK["LAYOUT"][doc["kind"]]
    for stage in ("common", "abandoned", "replacement"):
        base = 0 if stage == "common" else len(doc["restored"]["live"])
        for i, original in enumerate(doc[stage]):
            def changed():
                d = deepcopy(doc)
                return d, d[stage][i]

            d, f = changed()
            f["parent"] += 1
            yield d, (stage, i, "parent")
            d, f = changed()
            f["after"]["tip"] = 0
            yield d, ("fork", 0, "duplicateBlock")
            for j, event in enumerate(original["events"]):
                d, f = changed()
                f["events"][j] = flip(event)
                yield d, (stage, i, "returnBytes" if base + j < cap else "liveBytes")
            for j in range(len(original["sources"])):
                d, f = changed()
                f["returns"] = flip(f["returns"], (j + 1) * width - 1)
                yield d, (stage, i, "returnBytes")
                for column in range(3):
                    d, f = changed()
                    f["sources"][j][column] += 1
                    yield d, (stage, i, "returnSource")
            if original["sources"]:
                d, f = changed()
                f["sources"].pop()
                f["returns"] = f["returns"][:-2 * width]
                yield d, (stage, i, "returnBytes")
            for field in ("head", "tail"):
                d, f = changed()
                f["after"][field] += 1
                yield d, (stage, i, "pointers")
            for j, item in enumerate(original["after"]["live"]):
                d, f = changed()
                f["after"]["live"][j]["entry"] = flip(item["entry"])
                yield d, (stage, i, "liveBytes")
                for column in range(3):
                    d, f = changed()
                    f["after"]["live"][j]["source"][column] += 1
                    yield d, (stage, i, "liveSource")
            base = len(original["after"]["live"])
    for field in ("tip", "head", "tail"):
        d = deepcopy(doc)
        d["restored"][field] += 1
        yield d, ("rollback", 0, "checkpoint")
    d = deepcopy(doc)
    d["restored"]["live"][0]["source"][1] += 1
    yield d, ("rollback", 0, "checkpoint")
    for branch in ("abandoned", "replacement"):
        yield {**doc, branch: []}, ("fork", 0, "emptyBranch")
    d = deepcopy(doc)
    d["replacement"][0]["after"]["tip"] = d["abandoned"][0]["after"]["tip"]
    yield d, ("fork", 0, "duplicateBlock")
    # Fault precedence spans the abandoned history, the restore and the new branch.
    d = deepcopy(doc)
    d["abandoned"][-1]["parent"] = d["restored"]["tip"] + 9999
    d["restored"]["head"] = 9999
    d["replacement"][0]["parent"] = 9999
    yield d, ("abandoned", len(d["abandoned"]) - 1, "parent")


def boundaries(event):
    def empty(tip):
        return dict(tip=tip, head=0, tail=0, live=[])

    def block(label, count):
        remaining = [{"entry": event, "source": [label, i, i]} for i in range(2, count)]
        return dict(parent=0, events=[event] * count, returns="0x" + event[2:] * min(count, 2),
                    sources=[[label, i, i] for i in range(min(count, 2))],
                    after=dict(tip=label, head=2, tail=count, live=remaining) if remaining else empty(label))

    def root():
        return dict(kind="consolidation", common=[], restored=empty(0),
                    abandoned=[block(2**53 - 2, 64)], replacement=[block(2**53 - 1, 64)])

    # 256 total records, a 62-entry live tail on each fork, repeated bytes.
    yield root()
    d = root()
    d["abandoned"] = [block(1, 0)]
    d["replacement"] = [block(i, 0) for i in range(2, 33)]
    for i, f in enumerate(d["replacement"]):
        if i:
            f["parent"] = i + 1
    yield d


def malformed(directory, doc):
    raw = json.dumps(doc)
    invalid = [
        b"", b"\xff", b"[]", b"null", b"{", b"[" * 2000,
        raw.encode() + b" " * FORK["MAX_BYTES"],
        raw.replace('"tip":', '"t\\u0069p": 0, "tip":', 1).encode(),
        raw.replace('"head": 2', '"head": NaN', 1).encode(),
        raw.replace('"head": 2', '"head": 2e0', 1).encode(),
    ]
    for field, value in [("kind", "other"), ("kind", []), ("kind", 'a"\n#eval 1'),
                         ("extra", 0), ("abandoned", {}), ("common", [doc["common"][0]] * 33)]:
        invalid.append(json.dumps({**doc, field: value}).encode())
    for field, value in [("parent", -1), ("parent", 2**53), ("parent", False),
                         ("returns", "0x"), ("returns", "0xZZ"), ("sources", [[0, 1]]),
                         ("sources", [[0, False, 2]]), ("events", ["0x00"]),
                         ("events", [doc["common"][0]["events"][0]] * 65),
                         ("after", {"head": 2, "tail": 3})]:
        d = deepcopy(doc)
        d["common"][0][field] = value
        invalid.append(json.dumps(d).encode())
    d = next(boundaries(doc["common"][0]["events"][0]))
    d["restored"]["live"] = d["abandoned"][0]["after"]["live"][:1]
    invalid.append(json.dumps(d).encode())
    target = directory / "Malformed.json"
    proof = directory / "Never.lean"
    for data in invalid:
        target.write_bytes(data)
        run(2, target, "--write", proof)
        assert not proof.exists()
    return len(invalid)


def kernel_batch(directory, docs):
    """Compile only locally rendered numeric templates, never a supplied proof."""
    cases = []
    for doc in docs:
        cases.extend(changes(doc))
    n = len(cases)
    cases.extend((doc, None) for doc in boundaries(docs[0]["common"][0]["events"][0]))
    file = directory / "Batch.lean"
    for start in range(0, len(cases), 32):
        lines = ["import Prague.Fork"]
        for i, (doc, expected) in enumerate(cases[start:start + 32]):
            raw = json.dumps(doc).encode()
            trace = FORK["parse"](raw)
            fault = FORK["scan"](trace)
            actual = (fault.stage, fault.index, fault.reason) if fault else None
            assert actual == expected, (start + i, actual, expected)
            source = FORK["render"](raw, trace, fault).decode()
            lines.extend([f"namespace Case{i}", source.removeprefix("import Prague.Fork"), f"end Case{i}"])
        file.write_text("\n".join(lines))
        result = subprocess.run(["lake", "env", "lean", "--trust=0", "-s64000", "-DwarningAsError=true",
                                 file], capture_output=True, text=True, timeout=120)
        assert result.returncode == 0, (start, result.stdout, result.stderr)
    return n


def typed_control(directory, doc):
    raw = json.dumps(doc).encode()
    trace = FORK["parse"](raw)
    source = FORK["render"](raw, trace, None).decode()
    check = directory / "Ordinal.lean"
    check.write_text(source + """
open Prague.Electra.Fork ForkReplay
def changed : Trace :=
  { sample with common := sample.common.modify 0 fun f =>
    { f with sent := f.sent.map fun (r : Row) =>
      { r with request := { r.request with ordinal := 1 - r.request.ordinal } } } }

def evm (t : Trace) :=
  t.canonical.map fun f => (f.parent, f.events, f.sent.map (fun r => (r.body, r.slot)), f.after)

theorem unchanged : evm changed = evm sample := by decide +kernel
theorem uniqueKeys : ((visible changed.kind changed.canonical).map Request.key).Nodup :=
  by decide +kernel
theorem rejected : scan changed ≠ none := by decide +kernel
theorem refuted : ¬Recovered changed :=
  fun h => absurd (h.canonical.fifo 1) (by decide +kernel)
""")
    subprocess.run(["lake", "env", "lean", "--trust=0", "-s64000", "-DwarningAsError=true",
                    check], check=True, timeout=120)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="fork-tests-") as tmp:
        work = Path(tmp)
        valid = replay(work)
        typed_control(work, valid[0])
        errors = malformed(work, valid[0])
        edits = kernel_batch(work, valid)
        print(f"Fork certificates: 3 recordings, 6 cross-pair refusals, 2 bounds, "
              f"{edits} kernel-checked edits, {errors} malformed documents")
