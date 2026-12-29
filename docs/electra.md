# Prague and Electra request records

The default JSON **array** interface answers the [Prague Engine API question](https://github.com/ethereum/execution-apis/blob/074c220c6a19b89f5c75642c23a44e036c35a60c/src/engine/prague.md).
An object selects the [Electra mainnet preset](https://github.com/ethereum/consensus-specs/blob/b7568632697193ad344fb4146e6596f7c37fc225/presets/mainnet/electra.yaml).
For example, the envelope `["0x03aa"]` has a well-formed unknown type.
The same list in Electra mode fails because the selected fork defines just three groups.

| Tag | Record fields in wire order, widths in bytes | Total | Records in one present group |
| --- | --- | ---: | ---: |
| [00 · EIP-6110](https://eips.ethereum.org/EIPS/eip-6110) | pubkey 48, withdrawal_credentials 32, amount 8, signature 96, index 8 | 192 | 1–8192 |
| [01 · EIP-7002](https://eips.ethereum.org/EIPS/eip-7002) | source_address 20, validator_pubkey 48, amount 8 | 76 | 1–16 |
| [02 · EIP-7251](https://eips.ethereum.org/EIPS/eip-7251) | source_address 20, source_pubkey 48, target_pubkey 48 | 116 | 1–2 |

Amounts (Gwei) and indices are little-endian unsigned 64-bit values. Empty lists
are omitted. Each remaining list contributes one tag followed by the SSZ
serialization of that list, in ascending order. The outer SSZ container would
include offsets and would give different bytes.

## Try the three stages

```sh
lake build
lake exe requests examples/produce.json
lake exe requests examples/electra.json
lake exe requests examples/encode.json
printf '%s\n' '{"mode":"check","executionRequests":["0x03aa"]}' | .lake/build/bin/requests
```

The three examples represent the same synthetic block. All byte arrays use
`0x`-prefixed hex. Output hex is lowercase. Numeric record fields are canonical
decimal strings through `"18446744073709551615"` to preserve precision.

* `produce` takes `logs` in receipt and log order. For the mainnet deposit
  address and first topic it checks the 576-byte ABI layout, including all five
  offsets and lengths. Padding is ignored. Any malformed matching event rejects
  the whole result, including preceding valid events. Other logs are skipped.
  `withdrawals` and `consolidations` are the ordered calls already admitted to
  their queues, each with its immediate caller as `source_address` and its
  calldata as `data`. Withdrawal input contains a 48-byte key and **big-endian**
  8-byte amount, including zero for a full exit. Consolidation input contains
  the two 48-byte keys. Empty calldata is a fee query outside this input domain.
  The output includes `executionRequests` and the unconsumed FIFO `remaining`
  queues. Supply these tails before new calls for the next block, with fresh logs.
* `electra` returns all three lists under `requests`. `check` performs the
  same checks without constructing record objects. Both expect `executionRequests`.
  RPC structural errors carry -32602. A fork-specific type, size or limit
  rejection is labeled `InvalidElectraGroup` with the zero-based group index.
* `encode` takes `requests` with all three lists. Over-capacity objects yield
  `TooManyRequests`. Invalid JSON, missing fields, malformed hex, wrong typed
  field widths and noncanonical integers are input errors (exit 2).

## Simulate fees and successive system calls

```sh
lake exe requests examples/queues.json
python3 scripts/commitment.py examples/queues.json
```

`queues` accepts the same ordered logs as `produce` in each row of `blocks`.
Its queues begin empty. Provide `withdrawalExcess` and `consolidationExcess`
as decimal strings. Use `null` for the initial inhibitor. All user calls
revert while inhibited. The first system call then starts the queue with
excess zero. The reserved system address is excluded from ordinary calls.

Each row takes lists of `withdrawals` and `consolidations` with
`source_address`, `data` and a decimal uint256 `value` in wei. Empty calldata
with value zero queries the fee. Request calls require the correct length
and at least the quoted amount. Reverts do not increment the counter.
The example starts at withdrawal excess 17, where the fee is 2 wei. It
shows a rejected 1-wei call and an accepted 2-wei call. In block two,
three consolidations enter the queue and the third waits one more block.

Output includes the fee, per-call results, admitted and emitted counts,
queue size, next excess and exact `executionRequests` per block. The final
`remaining` contains typed records. Both contracts use the integer
`fake_exponential(1, excess, 17)` for a whole block. The next excess is
`max(0, excess + admitted - target)`, with targets 2 and 1 respectively.
The limits of 16 and 2 govern emission only. See the
[withdrawal contract](https://eips.ethereum.org/EIPS/eip-7002) and
[consolidation contract](https://eips.ethereum.org/EIPS/eip-7251).

The CLI checks the **0–2048** fee profile before and after each block.
Larger excess causes exit 2, outside the proof and distinct from an EIP
rejection. Use `produce` for already admitted calls regardless of the fee.
The Python wrapper validates its input with Lean before using hashlib.
It returns one commitment per block for `queues` and a single commitment
for any other accepted input.

## Production certificates

Use `encode`, `produce` or `queues` in the original single-document format.
Certificate mode requires exactly the documented fields at every level.
The optional observation file has two fields. `input` holds the complete
parsed original document. `observed` holds the normalized result with
`valid: true` and every output field from the selected mode. The source
and observation are separate byte snapshots. The verifier rejects a
changed request even if its result happens to be identical.

```sh
lake build
d=$(mktemp -d)
f=examples/evm-queues
.lake/build/bin/requests --certificate "$d/History.lean" "$f.json" --observed "$f.observed.json"
python3 scripts/verify.py "$f.json" "$d/History.lean" --observed "$f.observed.json"

# With Node and the pinned dependencies, collect an independent report.
node scripts/compare.mjs --observe "$f.json" > "$d/Recording.json"
cmp "$d/Recording.json" "$f.observed.json"
```

For a local proof without an external observation, omit `--observed` from
both commands. Use a fresh output path. Only the second command checks
the kernel proof. Python independently parses the event slots, converts
the withdrawal amount from big endian, runs the fee loop to termination,
drains both queues, packs SSZ records and checks the complete report.
[ProductionCertificate.lean](../Prague/ProductionCertificate.lean) and
[the verifier](../scripts/verify.py) independently serialize the literal
inputs and observed outputs. The verifier compares both reconstructions
and the supplied bytes. It runs Lean only on its own numeric reconstruction.
Certificates contain the entire original input in hex. Treat them as
sensitively as the documents they describe.

In [Production.lean](../Prague/Production.lean), `encode_sound` connects
the observed bytes to the specific supplied records. `produce_sound`
relates every relevant log to a decoded deposit, preserves multiplicity
and checks the raw FIFO suffix of already admitted calls. `queues_sound`
derives the following facts from successful computation of the entire
recorded report.

* Every user value fits uint256 and the caller differs from the system
  address. The first and last excess and every intermediate excess are in
  the checked range. A live price satisfies the terminating integer fee
  loop. Every reported call is classified under that block's price.
* Each frame contains the exact SSZ payload from the logs and dequeued
  records. Its counts, remaining lengths and next excess agree with
  admissions. A call that reverts never enters the admitted sequence.
* Decode all reported groups, concatenate the records of each queue in
  order and append the observed final tail. The result equals the sequence
  of admitted records in that queue, including duplicates.

The [three captured examples](../tests/evm_diff.mjs) share a block.
The real deposit runtime supplies a receipt log for the pinned EELS
parser. The initial queues have withdrawal excess 17 and a consolidation
inhibitor. A fresh VM retains both queues across three block-ending calls.
The middle block supplies the producer's admitted inputs from contract
logs, emitted bytes from system returns and the unserved suffix from storage.
Its three groups are also decoded and serialized with Lodestar. In the
final block two identical withdrawals are admitted and one record of each
type stays queued. The [driver](../tests/evm_driver.mjs) compares return
words on queries, admission logs, storage counts, head and tail, and every
live waiting slot after each block. The certificate includes the projected
statuses and fees, group bytes, counts and final typed tails. Intermediate
storage words and raw call logs are checked by the driver.

For custom captures, `--observe` uses the same independent adapters as
`compare.mjs`. Only `queues` runs both EVM contracts. `produce` starts from
caller-supplied admissions. `encode` starts from caller-supplied records.
The Bash commands above need no network or SDK for offline verification.
The kernel does not authenticate the collector, prove runtime bytecode,
or establish that all calls or logs were supplied. No balances, gas,
receipt proofs or historical mainnet state are modeled.

[Regression tests](../tests/test_production.py) alter every field in the
three recordings, edit raw whitespace, swap observations and append
untrusted code. They also change 11 literals in controlled templates,
including fee, excess, reply, system caller, overflow, wire and tail values,
and require direct kernel rejection.

## What the theorems cover

* [Codec](../Prague/Codec.lean) constructs bijections between records and
  fixed-width bytes. [Batch](../Prague/Batch.lean) proves that checking the
  nonzero length, divisibility and cap accepts precisely decodable groups.
* [Electra](../Prague/Electra.lean) proves `valid_payload`, `decodePayload_iff`
  and `payload_unique`. Every accepted list represents exactly one in-bounds
  payload. Decoding followed by encoding reproduces every byte. Encoding and
  decoding preserve every record and its position.
* [Diagnostics](../Prague/Diagnostics.lean) proves `first_fault` for a
  declarative witness consisting of a valid prefix, the offending group
  and any suffix. Length is checked before tag order. `rpc_iff` and
  `group_iff` distinguish envelope errors from the first undecodable group
  of an otherwise valid envelope. `accepted_payload` connects the full
  diagnostic path used by the CLI to the typed payload theorem.
* [Producer](../Prague/Producer.lean) proves withdrawal endian conversion,
  consolidation key order, prefix and tail preservation across blocks, and
  block decodability under the deposit bound. `extract_layout` allows arbitrary
  padding. `collect_iff` relates the entire output to the filtered input,
  preserving order and duplicates.
* [Fee](../Prague/Fee.lean) proves the integer recurrence monotone in excess.
  For all excesses in the profile the current term reaches zero in at most
  328 iterations, all arithmetic fits uint256, and further iterations do
  not change the result. A kernel computation checks the upper endpoint.
* [Queue](../Prague/Queue.lean) proves admission and query conditions,
  `price_iff`, activation, excess updates and `history_fifo` across arbitrary
  histories. `no_starvation` states that all initially waiting requests are
  emitted in order once total block capacity covers them, even under new
  arrivals. `payload_decodes` connects both queues to the typed wire codec.
  `payload_commitment` in Electra proves the grouping of hash inputs for
  any hash function.

The model starts with decoded bytes and trusted emitter/caller metadata.
It does not check receipts against a trie, validate individual signatures,
execute consensus state transitions, check gas or balances, or validate
an entire block. Storage counters and queue indices are mathematical
naturals. System calls must run once at every block end. The JSON adapter
is tested outside the proof.

## Compare one custom block or history

After building and installing the Node dependencies, edit a copy of an
example and use the [comparison command](../scripts/compare.mjs).

```sh
node scripts/compare.mjs examples/queues.json
node scripts/compare.mjs examples/produce.json
node scripts/compare.mjs examples/electra.json
python3 tests/test_compare.py
```

The [reference harness](../tests/reference.mjs) selects the applicable
upstream components. The first downloads require HTTPS. The raw array,
`check` and `electra` modes require rustc for the Reth validator. The other
three modes use Python and Node only, in addition to the Lean binary.

| Input | Independent observation |
| --- | --- |
| Generic array | Reth result and error label. The index is the end of the shortest failing prefix. The host computes the diagnostic list after empty-group filtering. |
| check, electra | Reth first, then Lodestar field widths and limits. Decode the present groups with SSZ for electra. |
| encode | Serialize each typed list and omit empty groups. |
| produce | Parse deposit logs with execution-specs. Interpret already admitted withdrawal and consolidation calldata, then encode the two capped lists. |
| queues | Parse logs with execution-specs and run the two pinned queue runtimes in a fresh Prague VM. Preserve storage between calls. Reset transaction-specific storage and gas refund tracking. |

For accepted typed groups the harness also decodes and re-encodes every
byte. It reports `lodestar` for the original codecs and
`chainsafe-deposit-bigint` when a full-width deposit amount requires the
adapter below. The resulting input lists go through the execution-specs
commitment function and are compared to the Python wrapper's digest.

`match` describes equality of the projected results. `observed.valid`
describes the actual verdict. Two agreeing rejections produce `match:true`
and no commitment. A mismatch includes the Lean result for diagnosis.
Commitments are always an array, one per successful block, or null for
invalid or mismatched results. Exit codes are 0 for agreement, 1 for a
difference, and 2 for input or adapter errors.

## Reproduce independent checks

From the repository root, after `lake build`, use Python 3.10+, Node 24, npm
and HTTPS. The lockfile pins Lodestar 2.1.1 and EthereumJS EVM 10.2.0. No
Ethereum RPC endpoint, accounts with funds, signing keys or wallet are needed.

```sh
npm ci --ignore-scripts
npm test
node tests/evm_diff.mjs --certify
```

* [Receipt tests](../tests/deposit_diff.py) run `parse_deposit_requests` and
  `extract_deposit_data` plus `compute_requests_hash` from [execution-specs](https://github.com/ethereum/execution-specs/blob/a7c0f8f66608c9c4d0f0a77a03abfdb3754adb58/src/ethereum/forks/prague/requests.py).
  The test takes the three functions and their constants verbatim from the
  parsed Python source. Integer, byte, receipt and trie types are stand-ins.
  All 714 batches agree, including one mutation at every byte of the 576-byte
  event and 326 rejections. Eight example commitments agree byte for byte across six files.
* [Lodestar comparison](../tests/lodestar_diff.mjs) uses both directions of
  [the Electra SSZ list codecs](https://www.npmjs.com/package/@lodestar/types/v/2.1.1).
  It checks 307 payloads with 12,545 records, including a full 8192/16/2 block.
  Address case is normalized only when comparing JSON. Deposit amounts in
  this comparison stay in the exact JavaScript Number range. Withdrawal
  amounts and deposit indices use bigint.
* A separate [ChainSafe SSZ adapter](../tests/helpers.mjs) preserves the
  Lodestar container fields and replaces the deposit amount type with
  `UintBigintType(8)` from [SSZ 1.9.4](https://www.npmjs.com/package/@chainsafe/ssz/v/1.9.4).
  Both codecs agree on the 307 original blocks. The adapted codec and Lean
  agree in both directions on 702 distinct amounts across the uint64
  range, including 2^64−1. The Python and EELS checks cover wide values too.
* [EVM comparison](../tests/evm_diff.mjs) installs all three
  [official Prague runtimes](https://github.com/ethereum/execution-specs/tree/a7c0f8f66608c9c4d0f0a77a03abfdb3754adb58/packages/testing/src/execution_testing/forks/forks/eips/prague/contracts)
  in an in-memory Prague EVM with zeroed storage. It sends synthetic
  `deposit` calldata with Lodestar-computed roots, reads the queue fees,
  enqueues paid calls, and makes block-end system calls. The comparison
  uses actual events, returned bytes, original input records, and the
  queues across 13 simulated blocks. It covers 17 deposits, 105 accepted
  queue calls and 18 malformed lengths. The [saved second block](../examples/evm-electra.json)
  combines an execution-specs parse of actual EVM deposit logs with both system
  returns. The test reproduces its exact bytes and checks the Lodestar encoding.
  Use `node tests/evm_diff.mjs --capture` to write the recording to stdout.
* The same harness runs five further histories with explicit initial storage
  ranging from the inhibitor through live excess 2048. In 21 blocks it checks
  111 admissions, 80 fee queries, 174 reverts, the admission counter before
  and after the system call, excess, head/tail distance, emitted bytes and
  unserved records. The VM skips balance checks. Constructors are omitted.
* The optional `--certify` run checks 34 independent production reports
  with the kernel. It certifies both production and encoding for each of
  the 13 blocks, all five fee histories and the three published captures.

[Fixture loader](../tests/upstream.py) pins the execution-specs revision and
checks SHA-256 before using downloaded or cached files. These are bounded
interoperability tests. They add no EVM or external implementation axioms.

Related work includes [EthLib request extraction](https://ethereum.github.io/EthLib/Execution/Blocks/Requests/)
and [its deposit contract proofs](https://ethereum.github.io/EthLib/Engine/Proofs/DepositContract/).
This repository focuses on the executable boundary between an Engine API list,
three SSZ codecs and the concrete producers above.
