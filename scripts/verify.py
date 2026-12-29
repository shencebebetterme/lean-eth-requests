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


class ProjectionMismatch(ValueError):
    """The independently reconstructed execution differs from the supplied report."""


def fields(obj, *keys):
    if not isinstance(obj, dict) or set(obj) != set(keys):
        raise ValueError(f"expected exactly {keys}")
    return obj


def raw_bytes(value, width=None):
    if not isinstance(value, str) or not re.fullmatch(r"0x(?:[a-fA-F0-9]{2})*", value):
        raise ValueError("expected hex byte pairs")
    data = bytes.fromhex(value[2:])
    if width is not None and len(data) != width:
        raise ValueError(f"expected {width} bytes")
    return data


def literal(*xs):
    return "⟨" + ", ".join(xs) + "⟩"


def vector(xs, encode):
    if not isinstance(xs, list):
        raise ValueError("expected array")
    return "[" + ", ".join(encode(x) for x in xs) + "]"


def fixed(data):
    return f"(DepositEvent.be {len(data)} 0x{data.hex() or '0'})"


def blob(s):
    return fixed(raw_bytes(s)) + ".val"


def uint(s, bits=256):
    if (not isinstance(s, str) or len(s) > 78 or
            not re.fullmatch("0|[1-9][0-9]*", s) or int(s) >= 1 << bits):
        raise ValueError(f"expected canonical uint{bits} string")
    return int(s)


def option(n):
    return "none" if n is None else f"(some {uint(n)})"


def record_parts(tag, row):
    _, _, _, keys = RECORDS[tag]
    fields(row, *keys)
    return [uint(row[k], 64) if k in ("amount", "index") else
            raw_bytes(row[k], {"source_address": 20, "signature": 96,
                               "withdrawal_credentials": 32}.get(k, 48))
            for k in keys]


def record_literal(tag, row):
    return literal(*(fixed(v) if isinstance(v, bytes) else literal(str(v), "by decide +kernel")
                     for v in record_parts(tag, row)))


def log_literal(log):
    fields(log, "address", "topics", "data")
    return literal(fixed(raw_bytes(log["address"], 20)),
                   vector(log["topics"], lambda t: fixed(raw_bytes(t, 32))), blob(log["data"]))


def call_literal(call, paid=False):
    fields(call, "source_address", "data", *(["value"] if paid else []))
    sender = raw_bytes(call["source_address"], 20)
    if paid and sender == b"\xff"*19 + b"\xfe":
        raise ValueError("reserved system caller")
    value = [str(uint(call["value"]))] if paid else []
    return literal(fixed(sender), blob(call["data"]), *value)


def block_literal(block, paid=True):
    fields(block, "logs", "withdrawals", "consolidations", *([] if paid else ["mode"]))
    return literal(vector(block["logs"], log_literal),
                   *(vector(block[k], lambda r: call_literal(r, paid)) for k in QUEUE_NAMES))


def summary_literal(s):
    codes = {"revert": ".revert", "added": ".added", "fee": ".fee"}
    counts = [s[k] for k in ("admitted", "emitted", "waiting")]
    if any(type(n) is not int or n < 0 for n in counts):
        raise ValueError("expected nonnegative queue counts")
    return literal(option(s["fee"]), vector(s["results"], codes.__getitem__),
                   *map(str, counts), str(uint(s["nextExcess"])))


def frame_literal(frame):
    return literal(vector(frame["executionRequests"], blob),
                   *(summary_literal(frame[k]) for k in QUEUE_NAMES))


QUEUE_NAMES = ("withdrawals", "consolidations")
DEPOSIT = bytes.fromhex("00000000219ab540356cbb839cbe05303d7705fa")
TOPIC = bytes.fromhex("649bbc62d0e31342afea4e5cd82d4049e7e1ee912fc0889aa790803be39038c5")


def as_hex(b):
    return "0x" + b.hex()


def collect_deposits(logs):
    deposits = []
    offsets = (160, 256, 320, 384, 512)
    for log in logs:
        if (raw_bytes(log["address"]) != DEPOSIT or not log["topics"]
                or raw_bytes(log["topics"][0]) != TOPIC):
            continue
        data = raw_bytes(log["data"])
        if len(data) != 576 or data[:160] != b"".join(o.to_bytes(32, "big") for o in offsets):
            raise ValueError("deposit header")
        for start, width in zip(offsets, (48, 32, 8, 96, 8), strict=True):
            if int.from_bytes(data[start:start+32], "big") != width:
                raise ValueError("deposit slot")
        deposits.append({"pubkey": as_hex(data[192:240]),
                         "withdrawal_credentials": as_hex(data[288:320]),
                         "amount": str(int.from_bytes(data[352:360], "little")),
                         "signature": as_hex(data[416:512]),
                         "index": str(int.from_bytes(data[544:552], "little"))})
    return deposits


def emitted_call(name, c):
    src = c["source_address"].lower()
    data = raw_bytes(c["data"], 56 if name == "withdrawals" else 96)
    if name == "withdrawals":
        return {"source_address": src, "validator_pubkey": as_hex(data[:48]),
                "amount": str(int.from_bytes(data[48:], "big"))}
    return {"source_address": src, "source_pubkey": as_hex(data[:48]),
            "target_pubkey": as_hex(data[48:])}


def pack(payload):
    entries = []
    for tag, (name, limit, layout, _) in RECORDS.items():
        rows = payload[name]
        if len(rows) > limit:
            raise ValueError(f"too many {name}")
        if rows:
            body = b"".join(layout.pack(*record_parts(tag, row)) for row in rows)
            entries.append(as_hex(bytes([tag]) + body))
    return entries


def quote(excess):
    if excess is None:
        return None
    if not 0 <= excess <= 2048:
        raise ValueError("excess out of range")
    n, total, term = 1, 0, 17
    while term:
        total += term
        term = term * excess // (17 * n)
        n += 1
    return total // 17


def simulate_queues(doc):
    excess = dict(zip(QUEUE_NAMES, (None if doc[k] is None else uint(doc[k])
                      for k in ("withdrawalExcess", "consolidationExcess")), strict=True))
    waiting = {name: [] for name in QUEUE_NAMES}
    frames = []
    for row in doc["blocks"]:
        payload = {"deposits": collect_deposits(row["logs"])}
        frame = {}
        for name, target, width, cap in (("withdrawals", 2, 56, 16), ("consolidations", 1, 96, 2)):
            fee, q, results = quote(excess[name]), waiting[name], []
            for c in row[name]:
                data, value = raw_bytes(c["data"]), uint(c["value"])
                if fee is not None and not data and not value:
                    results.append("fee")
                elif fee is not None and len(data) == width and value >= fee:
                    results.append("added")
                    q.append(emitted_call(name, c))
                else:
                    results.append("revert")
            payload[name] = q[:cap]
            del q[:cap]
            count = results.count("added")
            excess[name] = max(0, (excess[name] or 0) + count - target)
            frame[name] = {"fee": None if fee is None else str(fee), "results": results,
                           "admitted": count, "emitted": len(payload[name]), "waiting": len(q),
                           "nextExcess": str(excess[name])}
        frame["executionRequests"] = pack(payload)
        frames.append(frame)
    for x in excess.values():
        quote(x)
    return {"valid": True, "blocks": frames, "remaining": waiting}


def production_input(doc):
    mode = doc["mode"]
    expected = {"valid": True}
    if mode == "encode":
        fields(doc, "mode", "requests")
        p = fields(doc["requests"], "deposits", *QUEUE_NAMES)
        subject = literal(*(vector(p[name], lambda r: record_literal(tag, r))
                            for tag, (name, *_) in RECORDS.items()))
        expected["executionRequests"] = pack(p)
    elif mode == "produce":
        subject = block_literal(doc, paid=False)
        payload = {"deposits": collect_deposits(doc["logs"])}
        expected["remaining"] = {}
        for name, cap in zip(QUEUE_NAMES, (16, 2), strict=True):
            payload[name] = [emitted_call(name, c) for c in doc[name]][:cap]
            expected["remaining"][name] = doc[name][cap:]
        expected["executionRequests"] = pack(payload)
    else:
        fields(doc, "mode", "withdrawalExcess", "consolidationExcess", "blocks")
        subject = literal(option(doc["withdrawalExcess"]), option(doc["consolidationExcess"]),
                          vector(doc["blocks"], block_literal))
        expected = simulate_queues(doc)
    return subject, expected


def production_source(raw, doc, report, recorded=None):
    mode = doc["mode"]
    subject, expected = production_input(doc)
    if json.dumps(expected, sort_keys=True) != json.dumps(report, sort_keys=True):
        raise ProjectionMismatch("unexpected production report")
    kind, result, claim, lemma = {
        "encode": ("Payload", "List Entry", "Encoded", "encode_sound"),
        "produce": ("Batch", "Output", "Produced", "produce_sound"),
        "queues": ("History", "Report", "Certified", "queues_sound"),
    }[mode]
    if mode == "encode":
        observed = vector(report["executionRequests"], blob)
    elif mode == "produce":
        observed = literal(vector(report["executionRequests"], blob),
                           *(vector(report["remaining"][k], call_literal) for k in QUEUE_NAMES))
    else:
        observed = literal(vector(report["blocks"], frame_literal),
                           *(vector(report["remaining"][name], lambda row: record_literal(tag, row))
                             for tag, name in enumerate(QUEUE_NAMES, 1)))
    comment = "" if recorded is None else f"-- observed-utf8-hex {recorded.hex()}\n"
    return (
        "import Prague.Production\nopen Prague Prague.Electra Prague.Electra.Production\n"
        "set_option maxRecDepth 10000\nset_option maxHeartbeats 4000000\n"
        f"-- json-utf8-hex {raw.hex()}\n{comment}"
        f"def subject : {kind} := {subject}\n"
        f"def observed : {result} := {observed}\n"
        f"theorem accepted : {mode} subject = some observed := by decide +kernel\n"
        f"theorem certified : {claim} subject observed := {lemma} accepted\n"
        "#print axioms certified\n"
    ).encode()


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
    recorded = args.observed.read_bytes() if args.observed is not None else None
    with tempfile.TemporaryDirectory(prefix="requests-") as temp:
        snapshot = Path(temp) / "Input.json"
        generated = Path(temp) / "Generated.lean"
        snapshot.write_bytes(raw)
        cmd = [EXE, "--certificate", generated, snapshot]
        if recorded is not None:
            capture = Path(temp) / "Observed.json"
            capture.write_bytes(recorded)
            cmd += ["--observed", capture]
        result = subprocess.run(cmd, cwd=ROOT, capture_output=True)
        if result.returncode == 1 and result.stderr.strip() == b"observation_mismatch":
            sys.stdout.buffer.write(result.stdout)
            print("observation_mismatch", file=sys.stderr)
            return 1
        if result.returncode == 2:
            print("invalid_document", result.stdout.decode(errors="replace").strip(), file=sys.stderr)
            return 2
        if result.returncode:
            print("certificate_mismatch", file=sys.stderr)
            return 1
        generated_bytes = generated.read_bytes()
        with args.certificate.open("rb") as supplied:
            candidate = supplied.read(len(generated_bytes) + 1)
        if candidate != generated_bytes:
            print("certificate_mismatch", file=sys.stderr)
            return 1
        doc = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
        actual = json.loads(result.stdout, object_pairs_hook=unique_object)
        if isinstance(doc, dict) and doc.get("mode") in ("produce", "encode", "queues"):
            mode, report = doc["mode"], actual
            if recorded is not None:
                capture = fields(json.loads(recorded.decode("utf-8"), object_pairs_hook=unique_object),
                                 "input", "observed")
                if json.dumps(capture, sort_keys=True) != json.dumps(
                        {"input": doc, "observed": actual}, sort_keys=True):
                    print("observation_mismatch", file=sys.stderr)
                    return 1
                report = capture["observed"]
            source = production_source(raw, doc, report, recorded)
        else:
            source, report, mode = project(raw)
        if candidate != source or actual != report:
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
    parser.add_argument("--observed", type=Path, help="independent production recording")
    try:
        return verify(parser.parse_args())
    except ProjectionMismatch:
        print("projection_mismatch", file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, RecursionError) as exc:
        print(f"verification_error {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
