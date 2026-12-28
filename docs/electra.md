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
