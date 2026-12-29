"""Replay production evidence and attempt substitutions at each trust boundary."""
from copy import deepcopy
import json
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory

from test_cli import BIN

if not __debug__:
    raise RuntimeError("tests require Python assertions")

VERIFY = [sys.executable, "-I", "scripts/verify.py"]
MODES = ("encode", "produce", "queues")
PY = runpy.run_path("scripts/verify.py")


def execute(code, *args, message=None):
    p = subprocess.run(args, capture_output=True, timeout=45)
    assert p.returncode == code, (args, p.returncode, p.stderr[:300], p.stdout[:300])
    if message:
        assert p.stderr.strip() == message, (args, p.stderr[:300], p.stdout[:300])
    return p.stdout


def mutations(obj):
    if isinstance(obj, list):
        if not obj:
            yield ["injected"]
        for index, value in enumerate(obj):
            for new in mutations(value):
                yield obj[:index] + [new] + obj[index+1:]
    elif isinstance(obj, dict):
        for key, value in obj.items():
            for new in mutations(value):
                yield {**obj, key: new}
    elif isinstance(obj, str):
        if obj.startswith("0x") and len(obj) > 2:
            yield obj[:-1] + ("0" if obj[-1] != "0" else "1")
        else:
            yield "1" if obj != "1" else "2"
    elif type(obj) is int:
        yield obj + 1
    elif type(obj) is bool:
        yield not obj
    else:
        yield "0"


def replace_once(source, marker, old, new):
    first, sep, rest = source.partition(marker)
    assert sep and old in rest
    return first + sep + rest.replace(old, new, 1)


def kernel_reject(root, template, lhs, rhs, marker="def observed"):
    # Only run a locally constructed numeric template with a known literal changed.
    bad = root / "FalseClaim.lean"
    bad.write_text(replace_once(template, marker, lhs, rhs))
    result = execute(1, "lake", "env", "lean", bad)
    assert b"decide" in result and b"false" in result, result[:500]


def dump(path, obj):
    path.write_text(json.dumps(obj, separators=(",", ":")))


def main(root):
    wrong = root / "Wrong.json"
    altered = root / "Altered.json"
    candidate = root / "Supplied.lean"
    dest = root / "Rejected.lean"
    reject = [BIN, "--certificate", dest]
    bad_observation = b"observation_mismatch"
    bad_proof = b"certificate_mismatch"
    changed = 0
    records = {}
    templates = {}
    for mode in MODES:
        plain = Path("examples", mode+".json")
        local = root / (mode+".lean")
        execute(0, BIN, "--certificate", local, plain)
        execute(0, *VERIFY, plain, local)
        doc = Path("examples", f"evm-{mode}.json")
        trace = Path("examples", f"evm-{mode}.observed.json")
        saved = json.loads(trace.read_bytes())
        records[mode] = saved
        assert saved["input"] == json.loads(doc.read_bytes())
        cert = root / ("Recorded"+mode+".lean")
        report = execute(0, BIN, "--certificate", cert, doc, "--observed", trace)
        assert json.loads(report) == saved["observed"]
        proof = execute(0, *VERIFY, doc, cert, "--observed", trace)
        assert b"depends on axioms" in proof and b"sorryAx" not in proof
        source = cert.read_bytes()
        assert doc.read_bytes().hex().encode() in source and trace.read_bytes().hex().encode() in source
        assert b"decide +kernel" in source
        templates[mode] = source.decode()
        execute(2, BIN, "--certificate", cert, doc, "--observed", trace)
        assert cert.read_bytes() == source
        wrong.write_bytes(doc.read_bytes()+b"\n")
        altered.write_bytes(trace.read_bytes()+b"\n")
        for inp, tape in ((wrong, trace), (doc, altered)):
            execute(1, *VERIFY, inp, cert, "--observed", tape, message=bad_proof)
        execute(1, *VERIFY, doc, cert, message=bad_proof)
        execute(1, *VERIFY, doc, local, "--observed", trace, message=bad_proof)
        # Local execution and independent capture are different evidence.
        standalone = root / ("Standalone"+mode+".lean")
        execute(0, BIN, "--certificate", standalone, doc)
        execute(1, *VERIFY, doc, standalone, "--observed", trace, message=bad_proof)

        for altered_record in mutations(saved):
            dump(altered, altered_record)
            execute(1, *reject, doc, "--observed", altered, message=bad_observation)
            assert not dest.exists()
            if altered_record["observed"] != saved["observed"]:
                try:
                    PY["production_source"](doc.read_bytes(), saved["input"], altered_record["observed"])
                except ValueError as error:
                    assert "unexpected production report" in str(error)
                else:
                    raise AssertionError("altered production result passed independent projection")
            changed += 1

        altered.write_text(trace.read_text().replace('"observed":', '"obser\\u0076ed":{},"observed":'))
        assert b"duplicate key" in execute(2, *reject, doc, "--observed", altered)
        bad = deepcopy(saved["input"])
        bad["extra"] = True
        dump(wrong, bad)
        execute(2, *reject, wrong)
        assert not dest.exists()

    e, p, q = (records[k] for k in MODES)
    assert (e["observed"]["executionRequests"] == p["observed"]["executionRequests"]
            == q["observed"]["blocks"][1]["executionRequests"])
    assert len(p["observed"]["remaining"]["consolidations"]) == 1
    assert [len(x) for x in q["observed"]["remaining"].values()] == [1, 1]
    assert q["observed"]["blocks"][2]["withdrawals"]["results"].count("added") == 17

    doc = Path("examples/evm-queues.json")
    trace = Path("examples/evm-queues.observed.json")
    cert = root / "Recordedqueues.lean"
    execute(1, *VERIFY, doc, cert, "--observed", "examples/evm-encode.observed.json",
            message=bad_observation)
    for op in ("missing", "reorder", "bool"):
        tamper = deepcopy(q)
        frames = tamper["observed"]["blocks"]
        if op == "missing":
            frames.pop()
        elif op == "reorder":
            frames.reverse()
        else:
            frames[0]["withdrawals"]["admitted"] = False
        dump(altered, tamper)
        failure = execute(1, *VERIFY, doc, cert, "--observed", altered, message=bad_observation)
        where = json.loads(failure)["at"]
        assert where.startswith("observed.blocks")
        if op == "bool":
            assert where == "observed.blocks[0].withdrawals.admitted"

    # Higher overpayment still produces the exact same report. Both provenance
    # and the concrete call literal have to change, even if all statuses match.
    overpaid = deepcopy(q)
    overpaid["input"]["blocks"][2]["withdrawals"][-1]["value"] = "9"
    dump(wrong, overpaid["input"])
    dump(altered, overpaid)
    assert json.loads(execute(0, BIN, wrong)) == q["observed"]
    execute(1, *reject, wrong, "--observed", trace, message=bad_observation)
    execute(1, *VERIFY, wrong, cert, "--observed", altered, message=bad_proof)
    graft = cert.read_text().replace(doc.read_bytes().hex(), wrong.read_bytes().hex())
    candidate.write_text(graft.replace(trace.read_bytes().hex(), altered.read_bytes().hex()))
    execute(1, *VERIFY, wrong, candidate, "--observed", altered, message=bad_proof)
    marker = root / "unexpected"
    candidate.write_text(cert.read_text() + f'#eval IO.FS.writeFile "{marker}" "ran"\n')
    execute(1, *VERIFY, doc, candidate, "--observed", trace, message=bad_proof)
    assert not marker.exists()

    history = templates["queues"]
    for old, new in (
        ("(some 2), [.fee", "(some 3), [.fee"),
        ("[.fee, .revert]", "[.fee, .added]"),
        ("17, 16, 1, 29", "17, 16, 1, 30"),
        ("17, 16, 1, 29", "17, 16, 0, 29"),
        ("1217 0x0155", "1217 0x0156"),
        ("20 0x1648", "20 0x1649"),
    ):
        kernel_reject(root, history, old, new)
    kernel_reject(root, history, "0x"+"12"*20, "0x"+"ff"*19+"fe", "def subject")
    kernel_reject(root, history, ".val, 8⟩", f".val, {1 << 256}⟩", "def subject")
    kernel_reject(root, templates["produce"], "20 0x291a", "20 0x291b")
    kernel_reject(root, templates["produce"], "20 0x00000000219", "20 0x00000000218", "def subject")
    kernel_reject(root, templates["encode"], "193 0x001b", "193 0x001c")

    # Empty histories and the largest provable initial fee are both executable.
    for i, row in enumerate((
        dict(mode="encode", requests=dict(deposits=[], withdrawals=[], consolidations=[])),
        dict(mode="produce", logs=[], withdrawals=[], consolidations=[]),
        dict(mode="queues", withdrawalExcess=None, consolidationExcess="0", blocks=[]),
        dict(mode="queues", withdrawalExcess="2048", consolidationExcess="2048",
             blocks=[dict(logs=[], withdrawals=[], consolidations=[])]),
    )):
        dump(wrong, row)
        proof = root / f"Small{i}.lean"
        execute(0, BIN, "--certificate", proof, wrong)
        execute(0, *VERIFY, wrong, proof)
    for item, code in (
        (dict(q["input"], withdrawalExcess="2049"), 2),
        (dict(p["input"], logs=[dict(p["input"]["logs"][0], data="0x")]), 1),
        (dict(e["input"], requests=dict(e["input"]["requests"],
              consolidations=e["input"]["requests"]["consolidations"]*2)), 1),
    ):
        dump(wrong, item)
        execute(code, *reject, wrong)
        assert not dest.exists()
    print(f"Replayed 3 production captures, rejected {changed} field mutations and 11 false kernel claims")


if __name__ == "__main__":
    with TemporaryDirectory(prefix="production-") as tmp:
        main(Path(tmp))
