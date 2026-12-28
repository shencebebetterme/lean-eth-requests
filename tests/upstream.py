"""Fetch pinned execution-specs fixtures. Check the SHA-256 even on cache hits."""
import hashlib
import time
import urllib.request
from pathlib import Path

REV = "a7c0f8f66608c9c4d0f0a77a03abfdb3754adb58"
BASE = f"https://raw.githubusercontent.com/ethereum/execution-specs/{REV}/"
CONTRACTS = "packages/testing/src/execution_testing/forks/forks/eips/prague/contracts/"
DIGESTS = {
    "requests.py": "0316505f432447aba4f35e72417cff61b92b44f1d4f6eab318b460fdbc1291da",
    "deposit_contract.bin": "5aaa8327c5765ec883224895ca02cade2871e12dad0197bdc791efc91c7ef18d",
    "withdrawal_request.bin": "22ac79b68752353c9bfbc6213fee1ec168df0f5abd2336c9ec239fc324e370b7",
    "consolidation_request.bin": "99e3d84dc4a4440c78a64619a2b451c08654cc83b44441585cb6db159478d661",
}


def fetch(name):
    digest = DIGESTS[name]
    cache = Path(".fixtures", REV, name)
    if cache.exists():
        data = cache.read_bytes()
    else:
        path = "src/ethereum/forks/prague/" if name == "requests.py" else CONTRACTS
        for attempt in range(3):
            try:
                with urllib.request.urlopen(BASE + path + name, timeout=30) as resp:
                    data = resp.read()
                break
            except OSError:
                if attempt == 2:
                    raise
                time.sleep(attempt+1)
    if hashlib.sha256(data).hexdigest() != digest:
        raise RuntimeError(f"Unexpected execution-specs digest for {name}")
    if not cache.exists():
        cache.parent.mkdir(parents=True, exist_ok=True)
        cache.write_bytes(data)
    return data


if __name__ == "__main__":
    # Provide the verified bytes directly to the JS EVM runner.
    import json
    print(json.dumps({k: fetch(k).hex() for k in DIGESTS if k.endswith(".bin")}))
