"""Run the pinned Rust validator verbatim with stand-ins for its two data types."""
import hashlib
import json
import sys
import pathlib
import subprocess
import tempfile
import urllib.request
from test_cli import corpus, run

REV = "53752e59747ca1fa7ccbb014d1fab8bc0917c7a2"
URL = f"https://raw.githubusercontent.com/paradigmxyz/reth/{REV}/crates/payload/primitives/src/lib.rs"
cache = pathlib.Path(".fixtures", REV, "lib.rs")
if cache.exists():
    src = cache.read_bytes()
else:
    with urllib.request.urlopen(URL, timeout=30) as response:
        src = response.read()
if hashlib.sha256(src).hexdigest() != "6cad22d4a23904e7899b648f5ffff95c2836cfb6c5582a23351b50fc35e632d8":
    raise RuntimeError("unexpected upstream source")
if not cache.exists():
    cache.parent.mkdir(parents=True, exist_ok=True)
    cache.write_bytes(src)
src = src.decode()
start = src.index("pub fn validate_execution_requests(")
body = src[start:src.index("\n}", start) + 2]
harness = """
type Bytes = Vec<u8>;
pub enum EngineObjectValidationError { InvalidParams(String) }
fn main() {
    for line in std::io::stdin().lines() {
        let line = line.unwrap();
        let xs: Vec<Bytes> = line.split_whitespace().map(|s|
            (2..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i+2],16).unwrap())
                .collect()).collect();
        match validate_execution_requests(&xs) {
            Ok(()) => println!("ok"),
            Err(EngineObjectValidationError::InvalidParams(s)) => {
                // First prefix that fails the *same* upstream validator.
                let i = (1..=xs.len()).find(|&n|
                    validate_execution_requests(&xs[..n]).is_err()).unwrap() - 1;
                println!("{} {}", i, s);
            }
        }
    }
}
"""
custom = sys.argv[1:] == ["--stdin"]
cases = json.load(sys.stdin) if custom else list(corpus())
with tempfile.TemporaryDirectory() as path:
    root = pathlib.Path(path)
    (root / "oracle.rs").write_text(body + harness)
    subprocess.run(["rustc", "--edition=2021", "oracle.rs"], cwd=root, check=True)
    expected = subprocess.check_output([root / "oracle"], text=True,
                                      input="".join(" ".join(xs) + "\n" for xs in cases))
def verdict(line):
    if line == "ok":
        return {"valid": True}
    i, reason = line.split(" ", 1)
    return dict(valid=False, index=int(i), reason=reason, code=-32602)


verdicts = list(map(verdict, expected.splitlines()))
if custom:
    print(json.dumps(verdicts))
else:
    actual = run(cases, strict=True)
    assert actual == run(cases)
    for xs, result, want in zip(cases, actual, verdicts, strict=True):
        del result["commitmentEntries"]
        assert result == want, (xs, result, want)
    print(f"Reth {REV[:10]} agrees on all {len(cases)} arrays including error labels and indices")
