# Lean Ethereum Execution Requests

[中文说明](README.zh-CN.md) · [Lean Portfolio](https://github.com/shencebebetterme/lean-portfolio)

Can the same execution request list be used for Prague and for the block
commitment? A type byte on its own disappears from the hash input but makes
the RPC argument invalid. This checker keeps both outcomes visible.

```sh
lake build
lake exe requests examples/tag-only.json
# {"code":-32602,"commitmentEntries":["0x0001","0xff00"],"index":1,"reason":"EmptyExecutionRequest","valid":false}
python3 scripts/commitment.py examples/valid.json
# 0xc4cd4de92430466e0d024aaff655cd9355ad1efc6e9352898eab7a82c460ea21
scripts/check.sh
python3 tests/reth_diff.py
```

With Elan, Lean 4.35.0 and Python 3.10+ the base suite runs offline once
the toolchain is installed. The differential test also needs rustc and HTTPS.
With no file, `.lake/build/bin/requests` reads one JSON value per line.
Supply the fourth argument of `engine_newPayloadV4` directly. Use `[]`
for no requests, or an array of even-length, 0x-prefixed byte strings.
Indices start at zero. By default null or invalid lists produce a normal
verdict (exit 0). Use `--strict` for a failing process status on rejection.
Malformed input produces an error and exit 2. The filtered entries are
diagnostic only. Never repair an invalid RPC by silently filtering it.
The Python wrapper refuses invalid arrays and uses hashlib for SHA-256.

## Offline certificates and CI

```sh
lake build
d=$(mktemp -d)
.lake/build/bin/requests --strict examples/valid.json
.lake/build/bin/requests --certificate "$d/Requests.lean" examples/valid.json
python3 scripts/verify.py examples/valid.json "$d/Requests.lean"
.lake/build/bin/requests --certificate "$d/Evm.lean" examples/evm-electra.json
python3 scripts/verify.py examples/evm-electra.json "$d/Evm.lean"
.lake/build/bin/requests --strict examples/tag-only.json  # expected exit 1
```

`--strict` works across all six interfaces. The checker returns 0 on acceptance,
1 on a negative verdict, and 2 on malformed input, usage or I/O errors. With
no file it returns the greatest JSON-lines status. A single `-` reads one
complete document from standard input. The [bounded JSON parser](Prague/Input.lean)
rejects duplicate keys even after unescaping, including nested records.
Both comparison and commitment tools validate the original document before
their host JSON decoders can discard a repeated key.

**L5 for the request-array and Electra inspection profiles.** The
`--certificate` option implies strict status and requires a fresh path. It
accepts a raw array or an object containing exactly `mode` (`check` or
`electra`) and `executionRequests`. The kernel reduces the actual diagnostic
scanner with `decide +kernel`. [Evidence.lean](Prague/Evidence.lean) derives

* `envelope_sound` for a Prague array. Every entry has data, types are strictly
  increasing and unique, and filtering preserves the input to any commitment
  function of the modeled form.
* `Electra.payload_sound` for inspected mainnet groups. There is one in-bounds
  payload, the decoder returns it, and encoding reproduces the original bytes.

[verify.py](scripts/verify.py) takes one byte snapshot, regenerates the
certificate via the CLI and independently reconstructs a numeric Lean
template in Python. It checks the CLI report too, including typed records
decoded with little-endian structs. The supplied file is only compared as
bytes. Lean sees only the verifier's own reconstruction in a private directory.
The verifier checks the axiom list. A changed certificate or a single extra
newline in otherwise valid JSON returns 1 with `certificate_mismatch`.
Kernel failure also returns 1. Input format and I/O errors return 2.

The raw hex comment binds bytes at the verifier boundary. JSON, hex and
report projection stay outside the kernel. Large valid inputs may exceed
kernel resource limits. Full-size groups are exercised in native tests.
The producer, encoder and fee-queue interfaces have L4 differential evidence.
Their generated arrays can be checked separately, which does not certify
the production history.

## Mainnet typed requests

[Record layouts, examples and proof map](docs/electra.md) cover EIP-6110,
EIP-7002 and EIP-7251. Run `lake exe requests examples/produce.json` to build
a block from deposit logs and admitted queue inputs. Use `examples/electra.json`
to decode its bytes or `examples/encode.json` to encode typed records.
For raw calls with fees, run `lake exe requests examples/queues.json`.
The example tracks admissions, reverts, backlog and per-block fees.
`python3 scripts/commitment.py examples/queues.json` returns the three
block commitments. The offline suite checks all 2,049 excess values in
the [bounded fee model](docs/electra.md#simulate-fees-and-successive-system-calls),
full-size groups and over-limit cases.

## Evidence

| Source | Checked artifact |
| --- | --- |
| [Prague, newPayloadV4 §3](https://github.com/ethereum/execution-apis/blob/074c220c6a19b89f5c75642c23a44e036c35a60c/src/engine/prague.md) | [check_iff](Prague/Validation.lean) proves that adjacent checks imply and are implied by global pairwise order and lengths. |
| [EIP-7685 commitment](https://eips.ethereum.org/EIPS/eip-7685) | [ordered_producer, commitment_eq](Prague/Envelope.lean) prove that filtering ordered typed requests yields a valid API list, and that filtering valid lists preserves the commitment for any hash function. The byte codec round-trips. |
| [Reth validator](https://github.com/paradigmxyz/reth/blob/53752e59747ca1fa7ccbb014d1fab8bc0917c7a2/crates/payload/primitives/src/lib.rs#L748-L771) | [scan_iff and agrees](Prague/Envelope.lean) connect a diagnostic scan to the Boolean checker. [Differential test](tests/reth_diff.py) checks acceptance, error names and indices on 2,809 arrays, including upstream test shapes. |

The Rust harness verifies the source digest, extracts only the function,
and substitutes Vec and an error enum for its types.
[Diagnostics.lean](Prague/Diagnostics.lean) proves precedence and first-error
location for the Lean scanner. The Rust comparison uses the shortest failing
prefix to check that location. Proofs start at decoded bytes. JSON, hex, cryptographic
implementations, fork selection, header comparison and consensus state changes
are outside the theorem boundary. The generic array interface allows unknown tags. A passing verdict cannot establish block validity.

For the [independent Electra checks](docs/electra.md#reproduce-independent-checks),
run `npm ci --ignore-scripts && npm test` with Node 24 after building. This uses
Lodestar, the pinned execution-specs deposit parser and three local EVM runtimes.
[One recorded block](examples/evm-electra.json) uses the pinned
execution-specs parser on EVM deposit logs and both queue contracts'
system-call outputs. `npm test` reproduces its bytes. To check independently,
run `node tests/evm_diff.mjs --capture | cmp - examples/evm-electra.json`
and `node scripts/compare.mjs examples/evm-electra.json`. Calldata is
deterministic, execution is local and no historical mainnet block is claimed.

Run `node scripts/compare.mjs examples/queues.json` to
[replay your own blocks](docs/electra.md#compare-one-custom-block-or-history)
and compare the resulting requests, commitments and queue state.

## Proof checks

`scripts/check.sh` runs [the dependency audit](tests/Audit.lean) and replays
the library and CLI modules with `leanchecker`. The audit checks every
imported project theorem, including private and generated lemmas. It
rejects additional axiom declarations and dependencies outside `propext`,
`Classical.choice` and `Quot.sound`.

The JSON parser adapts Apache-2.0 code from [lean-reorg](https://github.com/shencebebetterme/lean-reorg/blob/2f5661f8282d3b4d9f6d41a8546f05c4d616c14e/Reorg/Json.lean).
