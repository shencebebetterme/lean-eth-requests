#!/usr/bin/env python3
"""Verify byte-bound request evidence without executing the supplied certificate."""
import argparse
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXE = ROOT / ".lake/build/bin/requests"

# Mainnet SSZ list elements, independently decoded with Python's little-endian structs.
RECORDS = {
    0: ("deposits", 8192, struct.Struct("<48s32sQ96sQ"),
        ("pubkey", "withdrawal_credentials", "amount", "signature", "index")),
    1: ("withdrawals", 16, struct.Struct("<20s48sQ"),
        ("source_address", "validator_pubkey", "amount")),
    2: ("consolidations", 2, struct.Struct("<20s48s48s"),
        ("source_address", "source_pubkey", "target_pubkey")),
}


def decode_payload(entries):
    result = {name: [] for name, *_ in RECORDS.values()}
    for entry in entries:
        name, cap, layout, keys = RECORDS[entry[0]]
        body = entry[1:]
        if len(body) % layout.size or not 1 <= len(body) // layout.size <= cap:
            raise ValueError("invalid Electra record count")
        for row in layout.iter_unpack(body):
            result[name].append({key: "0x" + x.hex() if isinstance(x, bytes) else str(x)
                                 for key, x in zip(keys, row, strict=True)})
    return result


def unique_object(pairs):
    obj = dict(pairs)
    if len(pairs) != len(obj):
        raise ValueError("duplicate key")
    return obj


def project(raw):
    """Produce only fixed Lean syntax, numeric byte literals and a hex comment."""
    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
    if isinstance(doc, list):
        mode, items = "array", doc
    elif (isinstance(doc, dict) and set(doc) == {"mode", "executionRequests"}
          and doc["mode"] in ("check", "electra")):
        mode, items = doc["mode"], doc["executionRequests"]
    else:
        raise ValueError("unsupported certificate profile")
    if not isinstance(items, list):
        raise ValueError("expected array")
    entries = []
    for item in items:
        if (not isinstance(item, str) or len(item) % 2 or
                not re.fullmatch(r"0x[0-9A-Fa-f]*", item)):
            raise ValueError("invalid hex")
        data = bytes.fromhex(item[2:])
        if len(data) < 2 or (entries and entries[-1][0] >= data[0]):
            raise ValueError("invalid Prague envelope")
        entries.append(data)
    report = {"valid": True}
    if mode == "array":
        test, facts, proof = "scan none 0", "EnvelopeEvidence", "envelope_sound"
        report["commitmentEntries"] = items
    else:
        test, facts, proof = "Electra.diagnose", "Electra.PayloadEvidence", "Electra.payload_sound"
        records = decode_payload(entries)
        if mode == "electra":
            report["requests"] = records
    numeric = "[" + ", ".join("[" + ", ".join(map(str, e)) + "]" for e in entries) + "]"
    source = (
        "import Prague.Evidence\nopen Prague\n"
        "set_option maxRecDepth 10000\nset_option maxHeartbeats 4000000\n"
        f"-- json-utf8-hex {raw.hex()}\n"
        f"def groups : List Entry := {numeric}\n"
        f"theorem accepted : {test} groups = none := by decide +kernel\n"
        f"theorem certified : {facts} groups := {proof} accepted\n"
        "#print axioms certified\n"
    ).encode()
    return source, report, mode


def verify(args):
    raw = args.document.read_bytes()
    candidate = args.certificate.read_bytes()
    with tempfile.TemporaryDirectory(prefix="requests-") as temp:
        snapshot = Path(temp) / "Input.json"
        generated = Path(temp) / "Generated.lean"
        snapshot.write_bytes(raw)
        result = subprocess.run([EXE, "--certificate", generated, snapshot],
                                cwd=ROOT, capture_output=True)
        if result.returncode == 2:
            print("invalid_document", result.stdout.decode(errors="replace").strip(), file=sys.stderr)
            return 2
        if result.returncode or candidate != generated.read_bytes():
            print("certificate_mismatch", file=sys.stderr)
            return 1
        source, report, mode = project(raw)
        if candidate != source or json.loads(result.stdout) != report:
            print("projection_mismatch", file=sys.stderr)
            return 1
        # The only file sent to Lean comes from our independent numeric template.
        private = Path(temp) / "Verified.lean"
        private.write_bytes(source)
        proof = subprocess.run(["lake", "env", "lean", "-DwarningAsError=true", private],
                               cwd=ROOT, text=True, capture_output=True)
        axioms = re.search(r"'certified' depends on axioms: \[([^\]]*)\]", proof.stdout)
        if (proof.returncode or not axioms or
                set(axioms[1].split(", ")) - {"propext", "Classical.choice", "Quot.sound"}):
            print("kernel_rejected", proof.stdout, proof.stderr, file=sys.stderr)
            return 1
        print(f"verified mode={mode} bytes={len(raw)}")
        print(proof.stdout.strip())
        return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("document", type=Path)
    parser.add_argument("certificate", type=Path)
    try:
        return verify(parser.parse_args())
    except (OSError, ValueError, TypeError, KeyError, RecursionError) as exc:
        print(f"verification_error {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
