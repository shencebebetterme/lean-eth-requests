"""Run the pinned EELS receipt and commitment functions with in-memory receipt objects."""
import ast
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
from random import Random
from types import SimpleNamespace
from test_cli import run
from test_electra import ADDRESS, TOPIC, event, hx, raw
from upstream import REV, fetch


class Uint(int):
    @classmethod
    def from_be_bytes(cls, b):
        return cls(int.from_bytes(b, "big"))


class InvalidBlock(Exception):
    pass


def eels():
    src = ast.parse(fetch("requests.py"))
    names = {"extract_deposit_data", "parse_deposit_requests", "compute_requests_hash"}
    defs = [n for n in src.body if isinstance(n, ast.Assign) or
            (isinstance(n, ast.FunctionDef) and n.name in names)]
    # Only the selected function bodies and constants from the pinned file.
    env = dict(Bytes=bytes, List=list, sha256=sha256, Uint=Uint, ulen=len, InvalidBlock=InvalidBlock,
               hex_to_address=raw, hex_to_bytes32=raw, BlockOutput=SimpleNamespace,
               trie_get=dict.get, decode_receipt=lambda r: r)
    exec(compile(ast.Module(defs, []), "prague/requests.py", "exec"), env)
    assert env["DEPOSIT_CONTRACT_ADDRESS"] == raw(ADDRESS)
    assert env["DEPOSIT_EVENT_SIGNATURE_HASH"] == raw(TOPIC)
    return env["parse_deposit_requests"], env["compute_requests_hash"]


def receipts(batch):
    # Use nonsequential keys to exercise the explicit receipt order.
    keys = [f"key{800-i}" for i in range(len(batch))]
    trie = {k: SimpleNamespace(logs=[SimpleNamespace(
        address=raw(log["address"]), topics=list(map(raw, log["topics"])),
        data=raw(log["data"])) for log in logs]) for k, logs in zip(keys, batch, strict=True)}
    return SimpleNamespace(receipts_trie=trie, receipt_keys=keys)


def corpus():
    rng = Random(6110)

    def sample():
        return event(dict(pubkey=hx(rng.randbytes(48)), withdrawal_credentials=hx(rng.randbytes(32)),
                          amount=str(rng.getrandbits(64)), signature=hx(rng.randbytes(96)),
                          index=str(rng.getrandbits(64))))

    a, b, c = sample(), sample(), sample()
    yield []
    yield [[], [a, b], [], [c, b, a]]
    yield [[dict(a, topics=[TOPIC, TOPIC])]]
    wrong = dict(b, data="0x")
    yield [[dict(wrong, address=hx(bytes(20))), dict(wrong, topics=[])],
           [dict(wrong, topics=[hx(bytes(32)), TOPIC]), c]]
    for n in [0, 1, 32, 575, 577, 1024]:
        yield [[a], [dict(b, data=hx(rng.randbytes(n))), c]]
    # A single-byte change at each position exercises offsets, lengths, padding and values.
    for i in range(576):
        data = bytearray(raw(b["data"]))
        data[i] ^= 1
        yield [[a], [dict(b, data=hx(data)), c]]
    for _ in range(128):
        yield [[sample() for _ in range(rng.randrange(5))] for _ in range(rng.randrange(1, 6))]


def check_hash(compute):
    count = 0
    for name in ["valid", "encode", "electra", "evm-electra", "produce", "queues"]:
        path = Path("examples") / (name + ".json")
        doc = json.loads(path.read_text())
        actual = subprocess.check_output([sys.executable, "scripts/commitment.py", path],
                                         text=True).strip()
        checked, = run([doc])
        assert checked["valid"]
        if name == "queues":
            groups = [b["executionRequests"] for b in checked["blocks"]]
            outputs = json.loads(actual)
        else:
            groups = [doc if isinstance(doc, list) else
                      doc["executionRequests"] if name in ("electra", "evm-electra") else checked["executionRequests"]]
            outputs = [actual]
        for group, value in zip(groups, outputs, strict=True):
            assert value == hx(compute(list(map(raw, group))))
            count += 1
    return count


if __name__ == "__main__":
    parse, compute = eels()
    cases, expected = [], []
    for batch in corpus():
        cases.append(dict(mode="produce", logs=sum(batch, []), withdrawals=[], consolidations=[]))
        try:
            entries = parse(receipts(batch))
            expected.append(dict(valid=True, executionRequests=[hx(b"\0"+entries)] if entries else [],
                                 remaining=dict(withdrawals=[], consolidations=[])))
        except InvalidBlock:
            expected.append(dict(valid=False, reason="InvalidDepositEvent"))
    for i, (actual, want) in enumerate(zip(run(cases), expected, strict=True)):
        assert actual == want, (i, actual, want)
    rejected = sum(not x["valid"] for x in expected)
    assert rejected == 326
    print(f"EELS {REV[:10]} agrees on {len(cases)} receipt batches including {rejected} rejections")
    print(f"EELS agrees on {check_hash(compute)} commitments across all six example files")
