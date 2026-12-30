# Lean Ethereum Execution Requests

Validate Prague execution requests at the Engine API boundary and trace queued requests back to their source blocks.

[简体中文](README.zh-CN.md) · [Queue replay](#recover-a-queue-after-a-fork) · [Engine API](#a-type-byte-without-a-payload) · [LeanFactory](https://github.com/shencebebetterme/LeanFactory)

> **Queue slot 3 returned identical bytes on both branches. A stale cache attributed block 30’s request to discarded block 20.**

In this EthereumJS replay, 20 and 30 label competing blocks at the same height. If your indexer caches queue entries by height and slot, check each returned request against the admission log on the selected branch before publishing its source.

With [Lean 4.35.0](lean-toolchain) installed via Elan and Python 3.10+ (standard library only), run from the repository root. Both commands after the build check a proof offline.

```sh
lake build
python3 -S scripts/fork.py examples/fork.json

# Counterexample, expected exit 1
python3 -S scripts/fork.py examples/fork-stale.json
```

| Consolidation queue | Source of the second output in block 30 | Exit | Result |
| --- | --- | ---: | --- |
| [Correct index](examples/fork.json) | `[30,0,3]` | 0 | 10 admissions, 9 emitted, 1 waiting |
| [Stale cache](examples/fork-stale.json) | `[20,0,3]` | 1 | `error=returnSource`, `index=0`, `row=1` |

The triple records the admitting block, the zero-based admission number within that block and the queue slot. **Only the block label differs between files.** Include block identity in the [cache key](tests/fork_capture.mjs#L53) to distinguish these requests.

The [checker](Prague/Fork.lean#L134) compares the return bytes first, then their sources. The [failure proof](Prague/Fork.lean#L428) shows that the index still contains a request attributed to the discarded branch.

## A type byte without a payload

Check the request list at the Prague Engine API boundary and reconstruct the entries used for the block commitment. A type byte on its own disappears from the hash input but makes the RPC argument invalid. The Lean models also check [Electra encoding, production and queue accounting](#certify-a-production-history) against recorded EVM outputs.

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

**L5 for the six documented profiles.** The `--certificate` option implies
strict status and requires a fresh path. For inspection it accepts a raw
array or an object containing exactly `mode` (`check` or `electra`) and
`executionRequests`. The kernel reduces the actual diagnostic scanner
with `decide +kernel`. [Evidence.lean](Prague/Evidence.lean) derives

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

## Certify a production history

The following checks work offline after `lake build`. They use the supplied
EVM and SSZ recordings. To certify a single CLI result, omit `--observed`
on both commands. The source then contains the local report alone.

```sh
d=$(mktemp -d)
for mode in encode produce queues; do
  f="examples/evm-$mode"
  .lake/build/bin/requests --certificate "$d/$mode.lean" "$f.json" --observed "$f.observed.json"
  python3 scripts/verify.py "$f.json" "$d/$mode.lean" --observed "$f.observed.json"
done
```

| Input and independently recorded output | Kernel conclusion in [Production.lean](Prague/Production.lean) |
| --- | --- |
| [Typed records](examples/evm-encode.json) and [Lodestar bytes](examples/evm-encode.observed.json) | `encode_sound` proves the observed groups decode to the supplied payload and uniquely determine it. |
| [Logs and admitted calls](examples/evm-produce.json) and [system returns](examples/evm-produce.observed.json) | `produce_sound` checks relevant logs in order, both capped prefixes, and the exact unconsumed calldata. |
| [Three paid blocks](examples/evm-queues.json) and [EVM results](examples/evm-queues.observed.json) | `queues_sound` checks every decision, integer fee, excess transition, emitted group and queue count. Decoded outputs followed by the observed final tails recover the full admitted sequences, including duplicates. |

The middle block supplies the other two recordings. The final block admits
17 withdrawals and leaves one record in each queue. The independent
[EVM driver](tests/evm_driver.mjs) reads live storage for the waiting entries.
The verifier replays the event layout, fees, FIFO and little-endian packing
in Python before checking the independently reconstructed Lean proof.
The two inputs must match the [capture format](docs/electra.md#production-certificates).
An observation mismatch returns 1 with `observation_mismatch` on stderr.
The JSON result identifies the first conflicting field, such as
`observed.blocks[0].withdrawals.admitted`. A byte-only edit to either
file invalidates the old proof with `certificate_mismatch`.

These are proofs of normalized execution under trusted caller and receipt
metadata. The initial queues are empty. The capture's origin, EVM execution,
gas, balances, storage authenticity and completeness of the log remain
external assumptions. Use `npm test` to reproduce the deterministic local
recordings with the pinned upstream implementations. Run
`node tests/evm_diff.mjs --certify` to kernel-check the full EVM test corpus.

## Recover a queue after a fork

The two runs above have identical system returns, admission logs and live storage bytes. To keep the proofs, use the following commands after `lake build`. This **bounded L5** path covers both the EIP-7251 consolidation queue and the [EIP-7002 withdrawal queue](examples/fork-withdrawal.json).

```sh
d=$(mktemp -d)
for name in fork fork-withdrawal; do
  python3 -S scripts/fork.py "examples/$name.json" --write "$d/$name.lean"
  python3 -S scripts/fork.py "examples/$name.json" --verify "$d/$name.lean"
done
for mode in --write --verify; do
  status=0
  python3 -S scripts/fork.py examples/fork-stale.json "$mode" "$d/Stale.lean" || status=$?
  test "$status" -eq 1
done
```

For every prefix of either history, the [library theorem](Prague/Fork.lean#L357) shows that emitted requests followed by the live queue recover every admission exactly once in FIFO order, preserving the source block and ordinal. It also fixes the queue slots served by each block. The restored state equals a fresh rebuild of the common prefix, and the selected history excludes sources from discarded blocks.

In `Stale.lean`, `ForkReplay.discrepancy` pinpoints the second output of the first replacement block. `ForkReplay.notRecovered` rules out recovery for this particular record.

All `fork.py` modes run Lean with `--trust=0`. Use a fresh path for `--write`.
Exit 0 means acceptance, 1 a verified domain fault and 2 an input, proof
or tool error. A changed proof or an
additional newline on the original JSON gives `certificate mismatch`.
The verifier compiles only its own regenerated source.

The proof assumes complete ordered logs and storage snapshots, a trusted
branch choice and one system call per block from an initially empty queue.
The [local harness](tests/fork_capture.mjs) uses EthereumJS checkpoint and
revert, a second EVM for a clean replay, and a test indexer. Block numbers
here are local identifiers. In 15 fork runs the existing `produce` checker
matched the request bytes and tails for all 91 blocks, including the stale
index run. See the [format and limits](docs/fork.md).

```sh
# Optional reproduction with Node 24.15.0 and the lockfile
npm ci --ignore-scripts
node tests/fork_capture.mjs "$(mktemp -d)/records"
node tests/fork_capture.mjs --diff
```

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

[Replay a proof in LeanFactory](https://github.com/shencebebetterme/LeanFactory/blob/main/PROJECTS.md#lean-eth-requests)

`scripts/check.sh` runs [the dependency audit](tests/Audit.lean) and replays
the library and CLI modules with `leanchecker`. The audit checks every
imported project theorem, including private and generated lemmas. It
rejects additional axiom declarations and dependencies outside `propext`,
`Classical.choice` and `Quot.sound`.

The JSON parser adapts Apache-2.0 code from [lean-reorg](https://github.com/shencebebetterme/lean-reorg/blob/2f5661f8282d3b4d9f6d41a8546f05c4d616c14e/Reorg/Json.lean).
