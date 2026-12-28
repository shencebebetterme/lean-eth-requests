"""Hash the validated Engine API array, preserving its original order."""
import hashlib
import json
import pathlib
import subprocess
import sys

binary = pathlib.Path(__file__).resolve().parents[1] / ".lake/build/bin/requests"
result = subprocess.run([binary, sys.argv[1]], capture_output=True, text=True)
if result.returncode:
    sys.exit(result.stdout or result.stderr)
data = json.loads(result.stdout)
if not data["valid"]:
    sys.exit(result.stdout)
outer = hashlib.sha256()
for item in data["commitmentEntries"]:
    outer.update(hashlib.sha256(bytes.fromhex(item[2:])).digest())
print("0x" + outer.hexdigest())
