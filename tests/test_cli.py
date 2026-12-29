import itertools
import json
import subprocess
import sys

BIN = ".lake/build/bin/requests"


def corpus():
    # Includes all shapes of the upstream execution_requests_validation test.
    valid = ["0x0102", "0x0203", "0x0304", "0x0405"]
    yield from [[], valid, valid[:2] + ["0x", valid[2]], valid[::-1],
                valid[:2] + valid[2:][::-1], ["0x0102", "0x0303", "0x0405", "0x0404"],
                [f"0x{i:02X}00" for i in range(256)], ["0xFF" + "11" * 4096]]
    for n in range(5):
        for xs in itertools.product(["0x", "0x00", "0x01", "0x0000", "0x007f",
                                     "0x01FF", "0xff00"], repeat=n):
            yield list(xs)


def run(cases, strict=False):
    args = [BIN, "--strict"] if strict else [BIN]
    p = subprocess.run(args, input="".join(json.dumps(xs) + "\n" for xs in cases),
                       capture_output=True, text=True)
    results = list(map(json.loads, p.stdout.splitlines()))
    assert len(results) == len(cases)
    assert p.returncode == int(strict and any(not x["valid"] for x in results)), p
    return results


if __name__ == "__main__":
    cases = list(corpus())
    for xs, result in zip(cases, run(cases)):
        tags = [int(s[2:4] or "0", 16) for s in xs]
        valid = all(len(s) >= 6 for s in xs) and tags == sorted(set(tags))
        assert valid == result["valid"], (xs, result)
        assert result["commitmentEntries"] == [s for s in xs if len(s) >= 6]
        if not valid:
            assert result["code"] == -32602
    assert run([None])[0]["code"] == -32602
    for bad in ['["0x0"]', '["0Xff"]', '["0xgg"]', '[42]', '{}']:
        assert subprocess.run([BIN], input=bad, text=True, capture_output=True).returncode == 2
    digest = subprocess.check_output([sys.executable, "scripts/commitment.py",
                                      "examples/valid.json"], text=True).strip()
    assert digest == "0xc4cd4de92430466e0d024aaff655cd9355ad1efc6e9352898eab7a82c460ea21"
    print(f"{len(cases)} arrays, null, malformed inputs and commitment passed")
