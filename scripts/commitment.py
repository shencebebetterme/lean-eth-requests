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
    # Keep the exact input stable between checking and hashing.
    proc = subprocess.run([BINARY], input=json.dumps(document) + "\n",
                          capture_output=True, text=True)
    if proc.returncode:
        raise ValueError(proc.stdout or proc.stderr)
    data = json.loads(proc.stdout)
    if not data["valid"]:
        raise ValueError(proc.stdout)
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
        result = commitment(json.loads(Path(sys.argv[1]).read_text()))
    except (OSError, ValueError) as e:
        sys.exit(str(e).strip())
    print(result if isinstance(result, str) else json.dumps(result))
