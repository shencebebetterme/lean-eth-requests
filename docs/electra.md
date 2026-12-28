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

## What the theorems cover

* [Codec](../Prague/Codec.lean) constructs bijections between records and
  fixed-width bytes. [Batch](../Prague/Batch.lean) proves that checking the
  nonzero length, divisibility and cap accepts precisely decodable groups.
* [Electra](../Prague/Electra.lean) proves `valid_payload`, `decodePayload_iff`
  and `payload_unique`. Every accepted list represents exactly one in-bounds
  payload. Decoding followed by encoding reproduces every byte. Encoding and
  decoding preserve every record and its position.
* [Producer](../Prague/Producer.lean) proves withdrawal endian conversion,
  consolidation key order, prefix and tail preservation across blocks, and
  block decodability under the deposit bound. `extract_layout` allows arbitrary
  padding. `collect_iff` relates the entire output to the filtered input,
  preserving order and duplicates.

The model starts with decoded bytes and trusted emitter/caller metadata.
It does not check receipts against a trie, validate individual signatures,
execute consensus state transitions, decide admission fees or validate an
entire block. The JSON adapter is tested outside the proof.

## Reproduce independent checks

From the repository root, after `lake build`, use Python 3.10+, Node 24, npm
and HTTPS. The lockfile pins Lodestar 2.1.1 and EthereumJS EVM 10.2.0. No
Ethereum RPC endpoint, accounts with funds, signing keys or wallet are needed.

```sh
npm ci --ignore-scripts
npm test
```

* [Receipt tests](../tests/deposit_diff.py) run `parse_deposit_requests` and
  `extract_deposit_data` from [execution-specs](https://github.com/ethereum/execution-specs/blob/a7c0f8f66608c9c4d0f0a77a03abfdb3754adb58/src/ethereum/forks/prague/requests.py).
  The test takes the two functions and their constants verbatim from the
  parsed Python source. Integer, byte, receipt and trie types are stand-ins.
  All 714 batches agree, including one mutation at every byte of the 576-byte
  event and 326 rejections.
* [Lodestar comparison](../tests/lodestar_diff.mjs) uses both directions of
  [the Electra SSZ list codecs](https://www.npmjs.com/package/@lodestar/types/v/2.1.1).
  It checks 307 payloads with 12,545 records, including a full 8192/16/2 block.
  Address case is normalized only when comparing JSON. Deposit amounts in
  this comparison stay in the exact JavaScript Number range. Withdrawal
  amounts and deposit indices use bigint. The offline Python suite and
  receipt tests cover deposit amounts beyond 2^53.
* [EVM comparison](../tests/evm_diff.mjs) installs all three
  [official Prague runtimes](https://github.com/ethereum/execution-specs/tree/a7c0f8f66608c9c4d0f0a77a03abfdb3754adb58/packages/testing/src/execution_testing/forks/forks/eips/prague/contracts)
  in an in-memory Prague EVM with zeroed storage. It sends synthetic
  `deposit` calldata with Lodestar-computed roots, reads the queue fees,
  enqueues paid calls, and makes block-end system calls. The comparison
  uses actual events, returned bytes, original input records, and the
  queues across 13 simulated blocks. It covers 17 deposits, 105 accepted
  queue calls and 18 malformed lengths. It assumes initialized empty queues,
  skips caller balance checks and omits constructor and activation behavior.

[Fixture loader](../tests/upstream.py) pins the execution-specs revision and
checks SHA-256 before using downloaded or cached files. These are bounded
interoperability tests. They add no EVM or external implementation axioms.

Related work includes [EthLib request extraction](https://ethereum.github.io/EthLib/Execution/Blocks/Requests/)
and [its deposit contract proofs](https://ethereum.github.io/EthLib/Engine/Proofs/DepositContract/).
This repository focuses on the executable boundary between an Engine API list,
three SSZ codecs and the concrete producers above.
