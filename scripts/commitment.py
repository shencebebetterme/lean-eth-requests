"""Compute the commitment of validated groups or one per simulated queue block."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys

BINARY = Path(__file__).resolve().parents[1] / ".lake/build/bin/requests"


def digest(entries):
    outer = sha256()
    for item in entries:
        outer.update(sha256(bytes.fromhex(item[2:])).digest())
    return "0x" + outer.hexdigest()


def commitment(document):
    return from_bytes(json.dumps(document).encode("utf-8"))


def from_bytes(raw):
    # Check the exact original file before Python could collapse duplicate keys.
    proc = subprocess.run([BINARY, "--strict", "-"], input=raw, capture_output=True)
    if proc.returncode:
        raise ValueError((proc.stdout or proc.stderr).decode(errors="replace"))
    data = json.loads(proc.stdout)
    document = json.loads(raw.decode("utf-8"))
    if isinstance(document, list):
        return digest(data["commitmentEntries"])
    if document["mode"] in ("check", "electra"):
        return digest(document["executionRequests"])
    if document["mode"] == "queues":
        return [digest(block["executionRequests"]) for block in data["blocks"]]
    return digest(data["executionRequests"])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/commitment.py FILE.json")
    try:
        result = from_bytes(Path(sys.argv[1]).read_bytes())
    except (OSError, ValueError) as e:
        sys.exit(str(e).strip())
    print(result if isinstance(result, str) else json.dumps(result))
