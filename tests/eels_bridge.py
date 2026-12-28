"""Expose the pinned Python functions to the custom-input comparison."""
import json
from pathlib import Path
import sys
from deposit_diff import eels, InvalidBlock, receipts
from test_electra import hx, raw

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from commitment import digest


def lookup(row):
    parse, compute = eels()
    if "receipts" in row:
        out = []
        for logs in row["receipts"]:
            try:
                ds = parse(receipts([logs]))
                out.append([hx(b"\x00"+ds)] if ds else [])
            except InvalidBlock:
                out.append(None)
        return out

    hashes = []
    for group in row["groups"]:
        expected = hx(compute(list(map(raw, group))))
        if expected != digest(group):
            raise ValueError("commitment disagrees with execution-specs")
        hashes.append(expected)
    return hashes


if __name__ == "__main__":
    print(json.dumps(lookup(json.load(sys.stdin))))
