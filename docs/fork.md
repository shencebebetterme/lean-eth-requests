# Queue forks and provenance · 队列重组与请求来源

[English walkthrough](../README.md#recover-a-queue-after-a-fork) · [中文复验](../README.zh-CN.md#重组后恢复队列) · [Lean](../Prague/Fork.lean) · [CLI](../scripts/fork.py) · [EVM](../tests/fork_capture.mjs)

## How the failure survives a byte comparison · 为什么字节对照仍能通过

The consolidation contract serves two requests per block. Block 10 admits
three. After its system call the live interval is `[2,3)`. An EthereumJS
checkpoint preserves this state. The next two blocks run, then the harness
reverts and executes four replacements. A second EVM starts from empty
storage and executes the common and replacement blocks directly.

合并合约每块最多处理两笔。区块 10 准入三笔，系统调用后的存活区间为 `[2,3)`。
EthereumJS 在此建立检查点。执行两个区块后，采集器回退并运行四个替换区块。
另一个独立 EVM 从空存储直接执行共同前缀和替换分支。

| Stage · 阶段 | Block label · 区块标签 | Admissions · 准入数 | Emitted slots · 出队槽位 | Live interval · 存活区间 |
|---|---|---:|---|---|
| Common · 共同 | 10 | 3 | 0, 1 | [2,3) |
| Abandoned · 废弃 | 20 | 3 | 2, 3 | [4,6) |
| Abandoned · 废弃 | 21 | 1 | 4, 5 | [6,7) |
| Restore · 回退 | 10 | — | — | [2,3) |
| Replacement · 替换 | 30 | 3 | 2, 3 | [4,6) |
| Replacement · 替换 | 31 | 1 | 4, 5 | [6,7) |
| Replacement · 替换 | 32 | 0 | 6 | [0,0) |
| Replacement · 替换 | 33 | 3 | 0, 1 | [2,3) |

Blocks 20 and 30 have the same parent and height. Both submit the same
request at ordinal 0 and slot 3. The faulty test indexer caches the source
under height and slot and accepts a hit when the complete return bytes match.
This gives `[20,0,3]` for the second output of block 30. The correct key
uses the block's identity. The [accepted](../examples/fork.json) and
[rejected](../examples/fork-stale.json) captures differ in one label.
The refusal proves that this particular index contains an orphan.

区块 20 与 30 的父块和高度相同，各自的第 0 笔准入请求字节相同，都写入槽位 3。
测试索引器的错误版本按高度与槽位缓存来源，在完整返回字节相同时复用缓存。
因此区块 30 的第二笔输出被标为 `[20,0,3]`。正确的缓存键包含区块身份。
两份实测记录只有一个来源标签不同。拒绝证明还确认了该索引中存在废弃分支来源。

The [withdrawal run](../examples/fork-withdrawal.json) admits 17 in one
block. The contract serves 16 and restores `[16,17)` on rollback. The
next canonical block drains the retained entry and one new request.
The amount probes include 0, `0x0102030405060708` and the uint64 maximum.

[提款队列](../examples/fork-withdrawal.json)在一块内准入 17 笔，出队 16 笔。
回退时恢复 `[16,17)`，随后第一个规范区块取出保留项和一笔新请求。
金额探针覆盖 0、`0x0102030405060708` 和 uint64 最大值。

## Input contract · 输入约定

Supply a single UTF-8 JSON object. Each object has exactly the fields below.
Indices are zero-based. A source is a triple `[block, ordinal, slot]`. The
ordinal counts admissions in the selected queue within that block. Slots
are queue indices before multiplication by the contract's storage stride.

每次输入一份 UTF-8 JSON 对象，字段须与下表完全一致。编号从 0 开始。
来源三元组 `[block, ordinal, slot]` 依次记录区块标签、该块中本队列准入的序号、
队列下标。存储地址还需根据合约布局乘以每项占用的字数并加上基址。

| Object · 对象 | Fields · 字段 | Meaning · 含义 |
|---|---|---|
| Trace | `kind` | `withdrawal` for EIP-7002 or `consolidation` for EIP-7251. 每份记录只选一种队列。 |
| Trace | `common`, `abandoned`, `replacement` | Arrays of frames in execution order. The two suffixes must be nonempty. 按执行顺序列出共同前缀、废弃分支和替换分支，两个分支都需非空。 |
| Trace | `restored` | Snapshot after reverting and before the first replacement. 回退后、首次重放前的快照。 |
| Frame | `parent`, `events` | Parent label and ordered array of successful admission log bodies. 父块标签与有序准入日志体。 |
| Frame | `returns`, `sources` | Raw system return and one source triple per returned record. Empty output uses `"0x"` and `[]`. 原始系统调用返回值与逐项来源，没有请求类型前缀。 |
| Frame | `after` | Snapshot after the system call. 系统调用完成后的快照。 |
| Snapshot | `tip`, `head`, `tail`, `live` | Block label, storage slots 2 and 3, ordered live entries. 区块标签、存储槽 2 和 3 的值、按队列顺序排列的存活项。 |
| Live entry · 存活项 | `entry`, `source` | Bytes read from live storage in event layout, plus a source triple from the index. 从合约存储读取并按日志布局排列的字节及索引来源。 |

Start with label, head and tail all zero and an empty queue. Each subsequent
block has a distinct nonzero label. Both suffixes descend from the common
tip. A body includes the 20-byte caller, the 48-byte public key and either
an 8-byte amount or a second 48-byte public key. Only the returned amount
uses little-endian order. Event and storage amounts use big-endian order.
Each string has a lowercase `0x` prefix followed by full hexadecimal bytes.

起始标签和队首、队尾均为 0，队列为空。后续各块标签均非零且互异。
两条分支都接在共同前缀之后。每条记录含 20 字节调用者地址、48 字节公钥，
以及 8 字节金额或另一把 48 字节公钥。返回金额使用小端序，日志与存储使用大端序。
字节串使用小写前缀 `0x`，每字节两个十六进制字符。

The CLI bounds one document to 256 KiB, 32 frames in total and 64 events,
returns or live rows per list. Across the trace it accepts at most 256
rows counting all events, returned records and every live snapshot entry,
including the restore. JSON numbers must be integers from 0 through
`2^53 - 1`. Duplicate fields, floats, unknown fields and width errors fail
before any proof is issued. The Lean theorem works for arbitrary finite
lists of the typed values.

CLI 限制每份文件最多 256 KiB、各段合计最多 32 帧、每个事件或输出或存活项列表最多 64 项。
准入事件、返回记录及全部快照中的存活项总计最多 256 项，回退快照也计入。
JSON 数字只接受 0 到 `2^53 - 1` 的整数。重复字段、浮点数、未知字段与宽度错误均在签发前拒绝。
Lean 定理适用于任意有限长度的类型化列表。

## What the kernel checks · 内核证据

[Prague.Electra.Fork.scan](../Prague/Fork.lean) looks at one local
transition at a time, with separate checks for parent links, FIFO payloads,
source assignments, pointers and rollback. The first failure includes a
stage, frame index and reason. A source mismatch adds the actual and
expected triples. Lean checks these triples with `sourcePair`.

`scan` 逐帧检查局部转移，分别核对父块、出队内容、请求来源、指针和回退。
首个故障给出阶段、帧号和原因。来源错误额外提供实测与预期三元组，
由 Lean 的 `sourcePair` 核验。

* `sound` turns a successful scan into `Recovered`. Every old and canonical
  prefix has an ordered bijection between its admissions and all outputs
  followed by its live tail. The key is the pair of block label and ordinal.
  The proof also covers capacity, contiguous slots and pointer resets.
* `complete` proves the converse. Cancelling the unchanged part of consecutive
  prefix ledgers determines the output requests. The service law supplies
  their slots. These facts recover every local check.
* `Recovered.resume` equates checkpoint-based replay, each observed replacement
  prefix's pending state and a fresh rebuild of the full canonical prefix.
* `History.wire` relates the raw system return words and encoded live tail
  to the full event list. `withdrawal_word` proves the numeric byte reversal
  for every uint64 amount.
* `orphan_refutes` disproves recovery when a canonical entry cites the
  abandoned branch. The observed failure includes this proof. For other
  failures, `reject_refutes` uses completeness to prove `¬Recovered sample`
  from the recorded diagnosis.

`sound` 从局部检查推出全局结论。新旧历史的每个前缀中，所有输出接上等待项，
与准入事件按顺序一一对应。唯一键由区块标签和块内序号组成。容量、连续槽位与清空时指针归零也在证明中。
`complete` 证明逆向蕴含。对相邻前缀消去相同部分即可确定出队请求，再由服务规则确定槽位，从而还原各项局部检查。
`Recovered.resume` 证明从检查点重放、每个替换前缀的实测等待状态和从头重建一致。
`History.wire` 将原始返回字和等待项编码对应到完整事件列表，
`withdrawal_word` 覆盖全部 uint64 金额的字节序转换。
`orphan_refutes` 用废弃来源证明恢复条件不成立，实测负例带有这一证明。
其他故障的拒绝证书通过 `reject_refutes` 和完备性证明该记录不满足恢复条件。

The verifier binds the original bytes with SHA-256, embeds the typed
record in a fixed Lean template, compares any supplied proof byte for
byte and checks only the regenerated source. The host handles JSON, fixed
widths, hexadecimal decoding, digests and summary counts. Assume authentic,
complete ordered admissions, storage observations and system-call returns,
one final call per block, and a trusted assignment of branch identities
and canonical choice. The harness creates local labels and uses synthetic
callers. Consensus, fee admission policy, storage proofs, EVM execution,
gas and funds lie outside this proof. The fault is in the test indexer.

复验器以 SHA-256 绑定原文字节，把类型化记录嵌入固定 Lean 模板，逐字节比较收到的证明，
只编译重新生成的源码。JSON、定长检查、十六进制解码、摘要和汇总计数由宿主负责。
假设准入日志完整有序，存储和系统调用观测真实，每块末尾恰好一次系统调用，
区块身份及规范分支选择可信。采集器使用本地标签和合成调用者。
共识、费用准入策略、存储证明、EVM 执行、gas 和资金均在证明之外。故障来自测试索引器。

## Reproduction · 复采

Use Node 24.15.0, npm 11.12.1 and the [lockfile](../package-lock.json).
EthereumJS 10.2.0 executes the Prague runtimes. Lodestar 2.1.1 independently
decodes each nonempty return. The [loader](../tests/upstream.py) checks
the runtime bytecodes against fixed SHA-256 digests from
[execution-specs a7c0f8f](https://github.com/ethereum/execution-specs/tree/a7c0f8f66608c9c4d0f0a77a03abfdb3754adb58/packages/testing/src/execution_testing/forks/forks/eips/prague/contracts).
First use needs HTTPS for dependencies and runtime bytes. All EVM calls
execute in memory. The output directory must be empty or absent.

使用 Node 24.15.0、npm 11.12.1 和仓库锁文件。EthereumJS 10.2.0 执行 Prague 合约，
Lodestar 2.1.1 独立解码每个非空返回值。首次运行需要 HTTPS 获取依赖和固定版本合约字节码，
采集器逐个检查 SHA-256。EVM 调用均在内存中执行。输出目录必须为空或尚不存在。

```sh
lake build
npm ci --ignore-scripts
out=$(mktemp -d)
node tests/fork_capture.mjs "$out"
for name in fork fork-withdrawal fork-stale; do
  cmp "examples/$name.json" "$out/$name.json"
done
node tests/fork_capture.mjs --diff
```

`--diff` compares 15 forks with clean replays and Lean, including the faulty
indexer and 12 extra capacity and backlog cases. It also checks all 91
blocks against the existing `produce` command, which sees admission and
output bytes but has no branch labels. The [offline suite](../tests/test_fork.py)
checks the three recordings, all six crossed certificates, two input
boundaries, 280 typed fault cases and 27 malformed documents. Its separate
control swaps the ordinals of byte-identical requests, keeping every slot,
payload and key uniqueness intact. Lean refutes both the scanner witness
and the FIFO conclusion.

`--diff` 对照 15 次分支执行、独立从头重放和 Lean，其中含错误索引器及 12 组额外的容量和积压场景。
还会对照 `produce` 的全部 91 份区块结果，该命令只看准入和出队字节，不使用分支标签。
离线测试验证三份记录、六组证书交叉错配、两组输入上界、280 项类型化故障和 27 份非法文档。
独立对照还交换了两笔相同请求的准入序号，保留槽位、载荷和键的唯一性。
Lean 证明修改后检查器拒绝，先入先出结论也不再成立。
