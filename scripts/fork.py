#!/usr/bin/env python3
"""Certify a local Prague request-queue fork. All three modes run the Lean kernel."""

import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
# One nominal queue per input. (record bytes, system-call service cap)
LAYOUT = {"withdrawal": (76, 16), "consolidation": (116, 2)}
MAX_BYTES = 256 * 1024
MAX_FRAMES = 32
MAX_ROWS = 256
MAX_BATCH = 64


@dataclass(frozen=True)
class Row:
    block: int
    ordinal: int
    slot: int
    body: bytes

    def source(self):
        return [self.block, self.ordinal, self.slot]


@dataclass(frozen=True)
class Snapshot:
    tip: int
    head: int
    tail: int
    live: tuple[Row, ...]


@dataclass(frozen=True)
class Frame:
    parent: int
    events: tuple[bytes, ...]
    sent: tuple[Row, ...]
    after: Snapshot


@dataclass(frozen=True)
class Trace:
    kind: str
    common: tuple[Frame, ...]
    abandoned: tuple[Frame, ...]
    restored: Snapshot
    replacement: tuple[Frame, ...]


@dataclass(frozen=True)
class Fault:
    stage: str
    index: int
    reason: str
    detail: dict


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate JSON key")
    return obj


def fields(obj, *keys):
    if not isinstance(obj, dict) or set(obj) != set(keys):
        raise ValueError("expected exactly " + ", ".join(keys))


def array(items, limit=MAX_BATCH):
    if not isinstance(items, list) or len(items) > limit:
        raise ValueError(f"expected array of at most {limit} elements")
    return items


def uint(n):
    if type(n) is not int or not 0 <= n < 2**53:
        raise ValueError("expected unsigned integer below 2^53")
    return n


def no_float(_):
    raise ValueError("expected integer JSON numbers")


def parse(raw: bytes) -> Trace:
    if len(raw) > MAX_BYTES:
        raise ValueError("document too large")
    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=unique,
                     parse_float=no_float, parse_constant=no_float)
    fields(doc, "kind", "common", "abandoned", "restored", "replacement")
    kind = doc["kind"]
    if not isinstance(kind, str) or kind not in LAYOUT:
        raise ValueError("expected withdrawal or consolidation")
    width, _ = LAYOUT[kind]

    def blob(value, count=1):
        if (not isinstance(value, str) or len(value) != 2 + 2 * width * count
                or not re.fullmatch("0x[0-9a-fA-F]*", value)):
            raise ValueError(f"expected 0x followed by {width * count} bytes")
        return bytes.fromhex(value[2:])

    def row(source, body):
        if len(array(source, 3)) != 3:
            raise ValueError("expected [block, ordinal, slot]")
        return Row(*map(uint, source), body)

    def snapshot(s):
        fields(s, "tip", "head", "tail", "live")
        live = []
        for entry in array(s["live"]):
            fields(entry, "entry", "source")
            live.append(row(entry["source"], blob(entry["entry"])))
        return Snapshot(uint(s["tip"]), uint(s["head"]), uint(s["tail"]), tuple(live))

    def frame(f):
        fields(f, "parent", "events", "returns", "sources", "after")
        events = tuple(blob(body) for body in array(f["events"]))
        src = array(f["sources"])
        data = blob(f["returns"], len(src))
        sent = tuple(row(s, data[i * width:(i + 1) * width]) for i, s in enumerate(src))
        return Frame(uint(f["parent"]), events, sent, snapshot(f["after"]))

    def branch(name):
        return tuple(frame(f) for f in array(doc[name], MAX_FRAMES))

    trace = Trace(kind, branch("common"), branch("abandoned"),
                  snapshot(doc["restored"]), branch("replacement"))
    frames = trace.common + trace.abandoned + trace.replacement
    rows = sum(len(f.events) + len(f.sent) + len(f.after.live) for f in frames)
    if len(frames) > MAX_FRAMES or rows + len(trace.restored.live) > MAX_ROWS:
        raise ValueError("fork exceeds frame or row limit")
    return trace


def source_difference(actual, expected):
    for i, (a, b) in enumerate(zip(actual, expected, strict=True)):
        if a.source() != b.source():
            return {"row": i, "observed": a.source(), "expected": b.source()}
    return None


def scan(t: Trace) -> Fault | None:
    """Predict a diagnosis independently. Lean checks this prediction on the raw words."""
    if not t.abandoned or not t.replacement:
        return Fault("fork", 0, "emptyBranch", {})
    ids = [0] + [f.after.tip for f in t.common + t.abandoned + t.replacement]
    if len(set(ids)) != len(ids):
        return Fault("fork", 0, "duplicateBlock", {})
    _, cap = LAYOUT[t.kind]

    def wire(body):
        return body if t.kind == "consolidation" else body[:-8] + body[-8:][::-1]

    def segment(name, frames, q):
        for i, f in enumerate(frames):
            if q.tip != f.parent:
                return Fault(name, i, "parent", {})
            queue = q.live + tuple(Row(f.after.tip, j, q.tail + j, b) for j, b in enumerate(f.events))
            sent, live = queue[:cap], queue[cap:]
            if [r.body for r in f.sent] != [wire(r.body) for r in sent]:
                return Fault(name, i, "returnBytes", {})
            detail = source_difference(f.sent, sent)
            if detail:
                return Fault(name, i, "returnSource", detail)
            head = q.head + len(sent) if live else 0
            tail = head + len(live)
            if (f.after.head, f.after.tail) != (head, tail):
                return Fault(name, i, "pointers", {})
            if [r.body for r in f.after.live] != [r.body for r in live]:
                return Fault(name, i, "liveBytes", {})
            detail = source_difference(f.after.live, live)
            if detail:
                return Fault(name, i, "liveSource", detail)
            q = f.after
        return None

    start = Snapshot(0, 0, 0, ())
    base = t.common[-1].after if t.common else start
    failure = segment("common", t.common, start) or segment("abandoned", t.abandoned, base)
    if failure:
        return failure
    if t.restored != base:
        return Fault("rollback", 0, "checkpoint", {})
    return segment("replacement", t.replacement, t.restored)


def has_orphan(t):
    canonical = t.common + t.replacement
    old = {f.after.tip for f in t.abandoned}
    sent = (r for f in canonical for r in f.sent)
    pending = canonical[-1].after.live if canonical else ()
    return any(r.block in old for r in sent) or any(r.block in old for r in pending)


def report(t, failure):
    canonical = t.common + t.replacement
    result = dict(valid=failure is None, kind=t.kind, common=len(t.common),
                  abandoned=len(t.abandoned), replacement=len(t.replacement),
                  admissions=sum(len(f.events) for f in canonical),
                  emitted=sum(len(f.sent) for f in canonical),
                  waiting=len(canonical[-1].after.live) if canonical else 0,
                  rollback=[t.restored.head, t.restored.tail])
    if failure:
        result.update(stage=failure.stage, index=failure.index, error=failure.reason, **failure.detail)
    return result


def render(raw: bytes, t: Trace, failure: Fault | None) -> bytes:
    """Generate fresh source from fixed syntax, known constructors and bounded numerals."""
    def node(*args):
        return "⟨" + ", ".join(map(str, args)) + "⟩"

    def vector(fn, items):
        return "[" + ", ".join(fn(item) for item in items) + "]"

    def word(body):
        return "0x" + body.hex()

    def row(r):
        return node(node(r.block, r.ordinal, word(r.body)), r.slot)

    def snapshot(s):
        return node(s.tip, s.head, s.tail, vector(row, s.live))

    def frame(f):
        return node(f.parent, vector(word, f.events), vector(row, f.sent), snapshot(f.after))

    sample = node("." + t.kind, vector(frame, t.common), vector(frame, t.abandoned),
                  snapshot(t.restored), vector(frame, t.replacement))
    src = f"""import Prague.Fork

namespace ForkReplay
open Prague.Electra.Fork
set_option maxRecDepth 16384
set_option maxHeartbeats 16000000

-- json-sha256 {hashlib.sha256(raw).hexdigest()}
def sample : Trace := {sample}

"""
    if failure:
        fault = node("." + failure.stage, failure.index, "." + failure.reason)
        src += f"theorem rejected : scan sample = some {fault} := by decide +kernel\n"
        if failure.detail:
            i = failure.detail["row"]
            observed = node(*failure.detail["observed"])
            expected = node(*failure.detail["expected"])
            src += (f"theorem discrepancy : sourcePair sample {fault} {i} =\n"
                    f"    some {node(observed, expected)} := by decide +kernel\n")
        if has_orphan(t):
            src += "theorem stale : sample.hasOrphan := by decide +kernel\n"
            src += "theorem notRecovered : ¬Recovered sample := orphan_refutes stale\n"
        else:
            src += "theorem notRecovered : ¬Recovered sample := reject_refutes rejected\n"
    else:
        src += "theorem checked : scan sample = none := by decide +kernel\n"
        src += "theorem result : Recovered sample := Prague.Electra.Fork.sound checked\n"
    names = re.findall(r"^theorem (\w+) ", src, re.M)
    audit = "".join(f"#print axioms {name}\n" for name in names)
    return (src + "\n" + audit + "end ForkReplay\n").encode()


def kernel(source):
    with TemporaryDirectory(prefix="prague-fork-") as directory:
        proof = Path(directory, "Verified.lean")
        proof.write_bytes(source)
        res = subprocess.run(["lake", "env", "lean", "--trust=0", "-s64000",
                              "-DwarningAsError=true", str(proof)], cwd=ROOT,
                             capture_output=True, text=True, timeout=120)
        expected = re.findall(r"^theorem (\w+) ", source.decode(), re.M)
        checks = re.findall(r"'ForkReplay\.(\w+)' (?:does not depend on any axioms|"
                            r"depends on axioms: \[([^\]]*)\])", res.stdout)
        used = {name for _, deps in checks if deps for name in deps.split(", ")}
        if (res.returncode or not expected or [name for name, _ in checks] != expected
                or used - {"propext", "Classical.choice", "Quot.sound"}):
            raise ValueError("kernel check failed: " + (res.stdout + res.stderr)[-1000:])


def main():
    p = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    p.add_argument("document", type=Path)
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--write", type=Path, help="issue a proof at a fresh path")
    mode.add_argument("--verify", type=Path, help="compare bytes and replay the regenerated proof")
    args = p.parse_args()
    try:
        with args.document.open("rb") as f:
            raw = f.read(MAX_BYTES + 1)
        trace = parse(raw)
        failure = scan(trace)
        source = render(raw, trace, failure)
        if args.verify:
            with args.verify.open("rb") as f:
                if f.read(len(source) + 1) != source:
                    raise ValueError("certificate mismatch")
        kernel(source)
        if args.write:
            with args.write.open("xb") as f:
                f.write(source)
        print(json.dumps(report(trace, failure), separators=(",", ":")))
        return 1 if failure else 0
    except (ValueError, OSError, RecursionError, subprocess.TimeoutExpired) as err:
        print(json.dumps({"error": str(err)}), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
