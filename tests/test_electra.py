"""Offline integer and byte-level tests. No SSZ or EVM library needed."""
import json
import subprocess
from copy import deepcopy
from pathlib import Path
from test_cli import run, BIN

MAX = 2**64 - 1
ADDRESS = "0x00000000219ab540356cbb839cbe05303d7705fa"
TOPIC = "0x649bbc62d0e31342afea4e5cd82d4049e7e1ee912fc0889aa790803be39038c5"
NAMES = ("deposits", "withdrawals", "consolidations")


def hx(data):
    return "0x" + data.hex()


def raw(data):
    return bytes.fromhex(data[2:])


def event(d):
    fields = [raw(d["pubkey"]), raw(d["withdrawal_credentials"]),
              int(d["amount"]).to_bytes(8, "little"), raw(d["signature"]),
              int(d["index"]).to_bytes(8, "little")]
    # Compute dynamic ABI offsets from sizes so the oracle uses no codec constants.
    header = body = b""
    for f in fields:
        header += (32 * len(fields) + len(body)).to_bytes(32, "big")
        body += len(f).to_bytes(32, "big") + f + bytes(-len(f) % 32)
    return {"address": ADDRESS, "topics": [TOPIC], "data": hx(header + body)}


def fixtures():
    key = hx(bytes(range(48)))
    addr = hx(bytes(range(20)))
    target = hx(bytes(range(97, 145)))
    d = dict(pubkey=key, withdrawal_credentials=hx(b"\x32"*32), amount=str(MAX),
             signature=hx(bytes(range(96))), index=str(2**53 + 1))
    w = dict(source_address=addr, validator_pubkey=key, amount=str(0x0102030405060708))
    c = dict(source_address=addr, source_pubkey=key, target_pubkey=target)
    payload = dict(deposits=[d], withdrawals=[w], consolidations=[c])
    w_input = hx(raw(key) + int(w["amount"]).to_bytes(8, "big"))
    calls = dict(mode="produce", logs=[event(d)],
                 withdrawals=[dict(source_address=addr, data=w_input)],
                 consolidations=[dict(source_address=addr, data=hx(raw(key)+raw(target)))])
    expected = [hx(b"\x00" + raw(key) + b"\x32"*32 + b"\xff"*8 + bytes(range(96)) +
                   (2**53 + 1).to_bytes(8, "little")),
                hx(b"\x01" + raw(addr) + raw(key) + bytes(range(8, 0, -1))),
                hx(b"\x02" + raw(addr) + raw(key) + raw(target))]
    return dict(mode="encode", requests=payload), calls, dict(mode="electra", executionRequests=expected)


def roundtrip():
    inputs = fixtures()
    for case in inputs:
        assert json.loads(Path("examples", case["mode"]+".json").read_text()) == case
    enc, prod, dec = run(inputs)
    expected = dict(valid=True, executionRequests=inputs[2]["executionRequests"])
    assert enc == expected
    assert prod == dict(expected, remaining=dict(withdrawals=[], consolidations=[]))
    assert dec == dict(valid=True, requests=inputs[0]["requests"])
    for mask in range(8):
        payload = {k: v if mask & 1 << i else [] for i, (k, v) in
                   enumerate(inputs[0]["requests"].items())}
        groups = [v for i, v in enumerate(expected["executionRequests"]) if mask & 1 << i]
        enc, dec = run([dict(mode="encode", requests=payload),
                        dict(mode="electra", executionRequests=groups)])
        assert enc == dict(valid=True, executionRequests=groups)
        assert dec == dict(valid=True, requests=payload)


def boundaries():
    for i, (size, cap) in enumerate(zip((192, 76, 116), (8192, 16, 2))):
        tag = f"0x{i:02x}"
        counts = [0, 1, size-1, size, size+1, size*cap-1, size*cap, size*cap+1, size*(cap+1)]
        cases = [dict(mode="check", executionRequests=[tag + "fe" * n]) for n in counts]
        for n, got in zip(counts, run(cases), strict=True):
            assert got["valid"] == (n in (size, size*cap)), (i, n, got)
            if not got["valid"]:
                assert got["index"] == 0
                assert ("code" in got) == (n == 0)
        p = fixtures()[0]
        p["requests"][NAMES[i]] *= cap
        encoded = run([p])[0]
        assert encoded["valid"]
        decoded = run([dict(mode="electra", executionRequests=encoded["executionRequests"])])[0]
        assert decoded["requests"] == p["requests"]
        p["requests"][NAMES[i]].append(p["requests"][NAMES[i]][0])
        assert run([p])[0] == dict(valid=False, reason="TooManyRequests")

    a, b, c = fixtures()[2]["executionRequests"]
    for bad in [None, ["0x"], [b, a], [a, a], [a, b, c, c], [c, "0x02"]]:
        raw_verdict, strict = run([bad, dict(mode="electra", executionRequests=bad)])
        assert not strict["valid"] and strict["code"] == -32602
        assert strict["reason"] == raw_verdict["reason"]
    for bad in [["0xff00"], [a, "0x0100"], [a, b, c, "0x03ff"]]:
        generic, strict = run([bad, dict(mode="electra", executionRequests=bad)])
        assert generic["valid"] and strict == dict(valid=False, reason="InvalidElectraGroup",
                                                    index=len(bad)-1)
    bad = []
    for k, v in [("amount", "01"), ("amount", "1.0"), ("index", str(MAX+1)), ("amount", -1),
                 ("amount", "0xff"), ("index", "-2"), ("pubkey", hx(bytes(49))),
                 ("withdrawal_credentials", "0x"), ("signature", hx(bytes(95)))]:
        p = fixtures()[0]
        p["requests"]["deposits"][0][k] = v
        bad.append(p)
    result = subprocess.run([BIN], input="".join(json.dumps(x)+"\n" for x in bad),
                            text=True, capture_output=True)
    assert result.returncode == 2 and len(result.stdout.splitlines()) == len(bad)
    assert all("error" in json.loads(line) for line in result.stdout.splitlines())


def producers():
    _, case, decoded = fixtures()
    for k, name in [("withdrawals", "Withdrawal"), ("consolidations", "Consolidation")]:
        orig = case[k][0]["data"]
        for data in ["0x", orig[:-2], orig+"00"]:
            wrong = deepcopy(case)
            wrong[k][0]["data"] = data
            assert run([wrong])[0] == dict(valid=False, reason="Invalid"+name+"Calldata")
    event_log = case["logs"][0]
    wrong = dict(event_log, data="0x")
    assert run([dict(case, logs=[event_log, wrong])])[0]["reason"] == "InvalidDepositEvent"
    ignored = [dict(wrong, topics=[]), dict(wrong, topics=[hx(bytes(32)), TOPIC]),
               dict(wrong, address=hx(bytes(20)))]
    padded = bytearray(raw(event_log["data"]))
    padded[240] = padded[361] = padded[575] = 255
    logs = ignored + [dict(event_log, data=hx(padded), topics=[TOPIC, TOPIC])]
    assert run([dict(case, logs=logs)])[0]["executionRequests"] == decoded["executionRequests"]
    for k, cap in [("withdrawals", 16), ("consolidations", 2)]:
        case[k] = [dict(case[k][0], source_address=hx(i.to_bytes(20, "big"))) for i in range(2*cap+1)]
    case["logs"] = []
    for _ in range(3):
        result = run([case])[0]
        groups = result["executionRequests"]
        assert [g[:4] for g in groups] == ["0x01", "0x02"]
        payload = run([dict(mode="electra", executionRequests=groups)])[0]["requests"]
        for k, cap in [("withdrawals", 16), ("consolidations", 2)]:
            assert [x["source_address"] for x in payload[k]] == [
                x["source_address"] for x in case[k][:cap]]
            assert result["remaining"][k] == case[k][cap:]
        case.update(result["remaining"])
    assert run([case])[0]["executionRequests"] == []


if __name__ == "__main__":
    roundtrip()
    boundaries()
    producers()
    print("Electra passed all combinations, full-size round trips, malformed ABI/fields and FIFO tails")
