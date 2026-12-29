"""Offline CLI, projection and kernel regressions for both certificate profiles."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from test_cli import BIN

if not __debug__:
    raise RuntimeError("tests require Python assertions")

VERIFY = [sys.executable, "scripts/verify.py"]
VALID = Path("examples/valid.json")
EVM = Path("examples/evm-electra.json")
BAD = Path("examples/tag-only.json")


def execute(code, *args, data=None):
    result = subprocess.run(args, input=data, capture_output=True)
    assert result.returncode == code, (args, result.stdout[:800], result.stderr[:800])
    return result


def mismatch(trace, cert):
    result = execute(1, *VERIFY, trace, cert)
    assert result.stderr.strip() == b"certificate_mismatch", result


assert json.loads(execute(0, BIN, "--strict", VALID).stdout)["valid"]
assert json.loads(execute(1, BIN, "--strict", BAD).stdout)["reason"] == "EmptyExecutionRequest"
assert not json.loads(execute(0, BIN, BAD).stdout)["valid"]
execute(1, BIN, "--strict", data=b'null\n[]\n')
execute(2, BIN, "--strict", data=b'[]\n["0xff"]\n["bad"]\n')
execute(2, BIN, "--strict", "-", data=b'[]\n[]')
execute(2, BIN, "--strict", "-", data=b'[]\xff')
assert execute(0, BIN, "-", data=EVM.read_bytes()).stdout == execute(0, BIN, EVM).stdout

with tempfile.TemporaryDirectory(prefix="requests-test-") as d:
    root = Path(d)
    file = root / "Input.json"
    dest = root / "Rejected.lean"
    duplicate = [
        b'{"mode":"check","executionRequests":["0x01"],"executionRequests":[]}',
        b'{"mode":"check","executionRequests":["0x01"],"executi\\u006fnRequests":[]}',
        b'{"mode":"bogus","mode":"electra","executionRequests":[]}',
        b'{"mode":"encode","requests":{"deposits":[5],"deposits":[],"withdrawals":[],"consolidations":[]}}',
    ]
    for raw in duplicate:
        file.write_bytes(raw)
        assert b"duplicate key" in execute(2, BIN, file).stdout
        execute(2, BIN, "--certificate", dest, file)
        assert b"duplicate key" in execute(1, sys.executable, "scripts/commitment.py", file).stderr
        assert not dest.exists()
    for obj in (None, ["0x"], ["0xff11", "0xee22"], ["0x0001", "0x0002"],
                {"mode": "check", "executionRequests": ["0x0301"]}):
        file.write_text(json.dumps(obj))
        execute(1, BIN, "--certificate", dest, file)
        assert not dest.exists()
    for mode in ("produce", "encode", "queues"):
        execute(2, BIN, "--certificate", dest, f"examples/{mode}.json")
        assert not dest.exists()
    file.write_text('{"mode":"check","executionRequests":[],"unexpected":true}')
    execute(2, BIN, "--certificate", dest, file)
    assert not dest.exists()

    check = root / "Check.json"
    check.write_text(json.dumps(dict(json.loads(EVM.read_bytes()), mode="check")))
    empty = root / "Empty.json"
    empty.write_text("[]")
    for document in (VALID, EVM, Path("examples/electra.json"), check, empty):
        cert = root / (document.stem + ".lean")
        execute(0, BIN, "--certificate", cert, document)
        result = execute(0, *VERIFY, document, cert)
        source = cert.read_bytes()
        assert document.read_bytes().hex().encode() in source
        assert b"by decide +kernel" in source and b"sorryAx" not in result.stdout
        assert (b"Electra.payload_sound" in source) == (document not in (VALID, empty))
        print(document.name, result.stdout.splitlines()[0].decode())
        execute(2, BIN, "--certificate", cert, document)
        assert cert.read_bytes() == source
        file.write_bytes(document.read_bytes() + b"\n")
        mismatch(file, cert)

    generic, typed = root / "valid.lean", root / "evm-electra.lean"
    mismatch(EVM, generic)
    mismatch(BAD, generic)
    # A different body byte preserves lengths and tags. Replacing just
    # the original proof's raw-byte comment cannot bind it to this file.
    raw = EVM.read_bytes()
    changed = raw.replace(b"0x001b", b"0x001c", 1)
    assert changed != raw
    file.write_bytes(changed)
    execute(0, BIN, "--strict", file)
    mismatch(file, typed)
    graft = root / "Graft.lean"
    graft.write_bytes(typed.read_bytes().replace(raw.hex().encode(), changed.hex().encode()))
    mismatch(file, graft)

    # Untrusted code must never run, even when appended to a valid proof.
    sentinel = root / "unexpected-write"
    untrusted = root / "Candidate.lean"
    untrusted.write_bytes(generic.read_bytes() +
                          f'#eval IO.FS.writeFile "{sentinel}" "executed"\n'.encode())
    mismatch(VALID, untrusted)
    assert not sentinel.exists()
    execute(2, *VERIFY, VALID, root / "Absent.lean")

    # Independently require the kernel to reject controlled changes in our
    # own templates. The typed mutation still has strictly increasing tags.
    for cert, old, new in ((generic, b"[1, 2]", b"[0, 2]"), (typed, b"], [2, ", b"], [3, ")):
        bad = root / "Wrong.lean"
        source = cert.read_bytes()
        assert source.count(old) == 1
        bad.write_bytes(source.replace(old, new))
        error = execute(1, "lake", "env", "lean", bad)
        assert b"decide" in error.stdout and b"false" in error.stdout, error
    print("Rejected duplicate keys, byte drift, substituted inputs, extra code and false proofs")
