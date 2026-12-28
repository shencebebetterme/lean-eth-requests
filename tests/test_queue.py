"""The unbounded EIP loop is independent of Lean's proved iteration budget."""
import json
import subprocess
import sys
from pathlib import Path
from test_cli import BIN, run
from test_electra import fixtures

EMPTY = dict(logs=[],withdrawals=[],consolidations=[])
DEMO = json.loads(Path("examples/queues.json").read_text())


def fee(excess):
    term, total, i = 17, 0, 1
    while term:
        total += term
        term = term*excess//(17*i)
        i += 1
    return total//17


def grid():
    docs = [dict(mode="queues", withdrawalExcess=str(e), consolidationExcess=str(2048-e),
                 blocks=[EMPTY]) for e in range(2049)]
    for e, got in enumerate(run(docs)):
        block, = got["blocks"]
        for name, excess, target in [("withdrawals", e, 2), ("consolidations", 2048-e, 1)]:
            assert block[name] == dict(admitted=0, emitted=0, waiting=0, results=[],
                                       fee=str(fee(excess)), nextExcess=str(max(0, excess-target)))


def boundaries():
    result, = run([DEMO])
    first, second, last = result["blocks"]
    assert first["withdrawals"]["results"] == ["fee","revert","added"]
    assert first["consolidations"]["results"] == ["revert","revert"]
    assert second["consolidations"]["admitted"] == 3
    assert second["consolidations"]["waiting"] == 1
    assert last["consolidations"]["emitted"] == 1
    assert last["consolidations"]["nextExcess"] == "1"
    assert not any(result["remaining"].values())
    _, prod, _ = fixtures()
    data = prod["withdrawals"][0]
    good = dict(data,value="1")
    bad = dict(good,data="0x")
    calls = [bad, dict(good,data="0x00"),dict(good,value="0"),*[good]*17]
    block = dict(EMPTY, withdrawals=calls)
    d = dict(DEMO, withdrawalExcess="0", blocks=[block])
    out, = run([d])
    w = out["blocks"][0]["withdrawals"]
    assert w["results"] == ["revert"]*3 + ["added"]*17
    assert (w["admitted"], w["emitted"], w["waiting"], w["nextExcess"]) == (17,16,1,"15")
    assert out["remaining"]["withdrawals"] == fixtures()[0]["requests"]["withdrawals"]
    malformed = dict(prod["logs"][0],data="0x00")
    bad_log = dict(EMPTY, logs=[malformed])
    assert run([dict(d,blocks=[EMPTY,bad_log])])[0] == dict(valid=False,index=1,reason="InvalidDepositEvent")
    for doc in [dict(d,withdrawalExcess="2049"),dict(d,withdrawalExcess="-1"),
                dict(d,withdrawalExcess="2048",blocks=[dict(EMPTY,withdrawals=[
                    dict(good,value=str(fee(2048)))]*3)])] + [
        dict(d,blocks=[dict(EMPTY,withdrawals=[dict(good,**change)])]) for change in
        [dict(value=1),dict(value="01"),dict(value=str(2**256)),
         dict(source_address="0x"+"ff"*19+"fe")]]:
        p = subprocess.run([BIN],input=json.dumps(doc),text=True,capture_output=True)
        assert p.returncode == 2 and "error" in json.loads(p.stdout)


def commitments():
    values = [subprocess.check_output([sys.executable,"scripts/commitment.py",f"examples/{x}.json"],
                                     text=True).strip() for x in ("produce","encode","electra","queues")]
    assert values[0] == values[1] == values[2]
    assert len(json.loads(values[3])) == 3
    p = subprocess.run([sys.executable,"scripts/commitment.py","examples/tag-only.json"],
                       text=True,capture_output=True)
    assert p.returncode != 0 and "EmptyExecutionRequest" in p.stderr
    assert not p.stdout


if __name__ == "__main__":
    grid()
    boundaries()
    commitments()
    print("All 2049 fee inputs, activation, fee/value/width rejection, queue tails and commitments passed")
