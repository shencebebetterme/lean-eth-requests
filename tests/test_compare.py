"""Exercise the public comparison command, including errors and queue activation."""
from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from test_electra import fixtures


def check(doc, valid=True, status=0):
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory, "block.json")
        path.write_text(json.dumps(doc))
        p = subprocess.run(["node", "scripts/compare.mjs", path], capture_output=True, text=True)
        assert p.returncode == status, (p.stderr[:500], p.stdout[:500])
        if status == 2:
            assert json.loads(p.stderr)["error"]
            return
        report = json.loads(p.stdout)
        assert report["match"] and report["observed"]["valid"] == valid
        if valid:
            hashes = subprocess.check_output([sys.executable, "scripts/commitment.py", path],
                                             text=True).strip()
            assert report["commitments"] == (json.loads(hashes) if report["mode"] == "queues"
                                               else [hashes])
        else:
            assert report["commitments"] is None
        return report


if __name__ == "__main__":
    for mode in ("queues", "produce", "encode"):
        path = Path("examples", f"evm-{mode}.json")
        saved = path.with_suffix(".observed.json").read_bytes()
        produced = subprocess.check_output(["node", "scripts/compare.mjs", "--observe", path])
        assert produced == saved
        assert check(json.loads(path.read_bytes()))["observed"] == json.loads(saved)["observed"]
    capture = json.loads(Path("examples/evm-electra.json").read_bytes())
    assert check(capture)["codecs"] == ["lodestar"]
    unsupported = subprocess.run(["node", "scripts/compare.mjs", "--observe",
                                  "examples/evm-electra.json"], capture_output=True)
    assert unsupported.returncode == 2 and b"--observe requires" in unsupported.stderr
    assert check(capture["executionRequests"])["mode"] == "array"
    shorter = deepcopy(capture)
    shorter["executionRequests"][1] = shorter["executionRequests"][1][:-2]
    assert check(shorter, False)["observed"] == {
        "valid": False, "reason": "InvalidElectraGroup", "index": 1}
    with tempfile.TemporaryDirectory() as d:
        repeated = Path(d) / "Repeated.json"
        repeated.write_text('{"mode":"check","executionRequests":["0x01"],"executionRequests":[]}')
        rejected = subprocess.run(["node", "scripts/compare.mjs", repeated], capture_output=True)
        assert rejected.returncode == 2 and b"duplicate key" in rejected.stderr
    enc, prod, dec = fixtures()
    reports = [check(x) for x in (enc, prod, dec)]
    assert all(x["codecs"] == ["chainsafe-deposit-bigint"] for x in reports)
    assert len({r["commitments"][0] for r in reports}) == 1
    assert check(dict(dec, mode="check"))["observed"] == dict(valid=True)
    assert check(["0x01FF", "0xFE00"])["mode"] == "array"
    assert check(["0x0102", "0x01FF"], False)["observed"]["index"] == 1
    assert check(["0x0000", "0x01"], False)["observed"]["reason"] == "EmptyExecutionRequest"
    assert check(None, False)["observed"]["code"] == -32602
    assert check(dict(dec, executionRequests=["0x0301"]), False)["observed"]["reason"] == "InvalidElectraGroup"
    mixed = dict(dec, executionRequests=["0x00ff", "0x00ff"])
    failure = check(mixed, False)["observed"]
    assert failure["index"] == 1 and failure["reason"] == "DuplicatedExecutionRequestType"
    check(dict(prod, logs=[dict(prod["logs"][0], data="0xff")]), False)
    check(dict(prod, withdrawals=[dict(prod["withdrawals"][0], data="0x")]), False)
    check(dict(enc, requests=dict(enc["requests"], consolidations=enc["requests"]["consolidations"]*3)), False)
    check(dict(dec, executionRequests=["0xzz"]), status=2)
    small = deepcopy(enc)
    small["requests"]["deposits"][0]["amount"] = "1"
    assert check(small)["codecs"] == ["lodestar"]

    # The inhibitor slot starts nonzero, becomes zero and is written again
    # immediately. A stale original-storage cache can corrupt the next call.
    demo = json.loads(Path("examples/queues.json").read_text())
    result = check(demo)
    assert result["codecs"] == ["lodestar", "chainsafe-deposit-bigint", "lodestar"]
    assert result["observed"]["blocks"][1]["consolidations"]["nextExcess"] == "2"
    check(dict(demo, blocks=[]))
    broken = deepcopy(demo)
    broken["blocks"][1]["logs"][0]["data"] = "0x"
    assert check(broken, False)["observed"]["index"] == 1
    check(dict(demo, withdrawalExcess="2049"), status=2)
    print("All six request interfaces, independent commitments, invalid records and activation passed")
