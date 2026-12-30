# Lean Ethereum Execution Requests · 以太坊执行请求

在 Engine API 边界核验 Prague 执行请求，追溯队列中的请求最初来自哪个区块。

[English](README.md) · [队列重放](#重组后恢复队列) · [Engine API](#只有类型字节的请求) · [LeanFactory](https://github.com/shencebebetterme/LeanFactory/blob/main/README.zh-CN.md)

> **两条分支从队列槽位 3 取出的字节完全相同。旧缓存把区块 30 的请求记到了已废弃的区块 20。**

这次 EthereumJS 重放用 20 和 30 标记同一高度的两个分叉区块。如果索引器按高度和槽位缓存请求来源，发布索引前应将每笔出队请求与选定分支的入队日志核对。

用 Elan 安装 [Lean 4.35.0](lean-toolchain)，准备 Python 3.10 及以上版本。在仓库根目录运行，构建后的两条命令都会离线核验证明，只需 Python 标准库。

```sh
lake build
python3 -S scripts/fork.py examples/fork.json

# 反例，预期退出码 1
python3 -S scripts/fork.py examples/fork-stale.json
```

| 合并队列 | 区块 30 第二笔输出的来源 | 退出码 | 结果 |
| --- | --- | ---: | --- |
| [正确索引](examples/fork.json) | `[30,0,3]` | 0 | 入队 10 笔，出队 9 笔，等待 1 笔 |
| [复用旧缓存](examples/fork-stale.json) | `[20,0,3]` | 1 | `error=returnSource`、`index=0`、`row=1` |

三个数依次是入队区块、块内从 0 开始的入队序号和槽位。**两份文件只差一个区块标签。** 把区块身份纳入[缓存键](tests/fork_capture.mjs#L53)就能区分这两笔请求。

[检查器](Prague/Fork.lean#L134)先比对返回字节，再核对来源。[反例证明](Prague/Fork.lean#L428)确认索引里仍有一笔请求指向废弃分支。

## 只有类型字节的请求

核验以太坊 Prague Engine API 接收的执行请求，并重建区块承诺使用的条目。Lean 还可对照 EVM 实测输出，检查 [Electra 请求编码、生成和队列账目](#核验生产历史)。

```sh
lake build
lake exe requests examples/tag-only.json
python3 scripts/commitment.py examples/valid.json
scripts/check.sh
python3 tests/reth_diff.py
```

第一个示例的第二项只有类型字节。EIP-7685 构造承诺时跳过它，Prague
的 RPC 校验则返回 -32602。诊断里的 index 从 0 开始，commitmentEntries
展示过滤结果，不能用来悄悄修复输入。计算哈希的 Python 脚本只接受有效列表。

直接传入 engine_newPayloadV4 的第四个参数。无文件参数时按行读 JSON。
空数组合法，null 非法。默认给出判定时退出码为 0，解析错为 2。
默认检查需要 Lean 4.35.0 和 Python 3.10+。差分测试另需 rustc 和网络，
会核对固定版本的源码摘要，编译原始函数并比较 2,809 组输入的结果、错误名和第一个失败位置。

证明覆盖字节级编解码、相邻比较与全局有序等价、过滤和参数化承诺。
[错误定位定理](Prague/Diagnostics.lean)把返回下标与合法前缀和第一个出错项联系起来。
同一项优先报长度错误，整份列表的 RPC 错误优先于记录解码错误。
JSON、十六进制解析、SHA-256 实现和 Reth 集成通过测试对照。

## 离线证书和 CI

```sh
lake build
d=$(mktemp -d)
.lake/build/bin/requests --strict examples/valid.json
.lake/build/bin/requests --certificate "$d/Requests.lean" examples/valid.json
python3 scripts/verify.py examples/valid.json "$d/Requests.lean"
.lake/build/bin/requests --certificate "$d/Evm.lean" examples/evm-electra.json
python3 scripts/verify.py examples/evm-electra.json "$d/Evm.lean"
.lake/build/bin/requests --strict examples/tag-only.json  # 预期退出 1
```

`--strict` 适用于六种输入，校验通过返回 0，语义拒绝返回 1，格式、调用或读写错误返回 2。
省略文件名时逐行处理，返回最大的退出码。单个 `-` 从标准输入读取一份完整文档。
[有深度限制的 JSON 解析器](Prague/Input.lean)拒绝重复键，包括嵌套对象内或转义后才相同的键。
独立对照和承诺工具都会先用 Lean 检查原始文档，防止其他 JSON 解析器悄悄覆盖重复字段。

**六种接口在本文列明的模型内达到 L5。** `--certificate` 自动使用严格退出码，目标路径必须尚不存在。
检查接口的输入可为数组，或仅含 `mode`（`check` 或 `electra`）与 `executionRequests` 的对象。
Lean 内核用 `decide +kernel` 计算诊断扫描器，再用[证据定理](Prague/Evidence.lean)推导结论。

* `envelope_sound` 证明 Prague 数组各项都有数据，类型严格递增且唯一，过滤不改变模型中任意承诺函数的输入。
* `Electra.payload_sound` 进一步证明主网记录存在唯一满足容量限制的载荷，解码器会返回该载荷，重新编码能恢复原始字节。

[复核脚本](scripts/verify.py)读取一份原文快照，用 CLI 重新生成证书，同时在 Python 中独立构造只含固定语法、十六进制注释和数值字节的 Lean 证明。
它还使用小端序结构体重解码并核对 CLI 输出。收到的文件只用于字节比较。
脚本只将自己在私有临时目录重建的模板交给 Lean，并核对公理依赖。
改动证书或只在有效原文后追加一个换行就会返回 1 并输出 `certificate_mismatch`。
内核拒绝也返回 1，格式或读写错误返回 2。

原文字节绑定由复核器执行。JSON、十六进制解析和输出比对位于内核之外。
大输入可能超出内核资源限制，原生程序已有满容量往返测试。

## 核验生产历史

运行 `lake build` 后可直接使用 Python 标准库离线核验仓库中的 EVM 和 SSZ 记录。
如果只想证明本地 CLI 的结果，可以在两条命令中同时省略 `--observed`。

```sh
d=$(mktemp -d)
for mode in encode produce queues; do
  f="examples/evm-$mode"
  .lake/build/bin/requests --certificate "$d/$mode.lean" "$f.json" --observed "$f.observed.json"
  python3 scripts/verify.py "$f.json" "$d/$mode.lean" --observed "$f.observed.json"
done
```

| 原始输入和独立输出 | [Production.lean](Prague/Production.lean) 中的内核结论 |
| --- | --- |
| [结构化记录](examples/evm-encode.json) 与 [Lodestar 编码](examples/evm-encode.observed.json) | `encode_sound` 证明观察到的字节可解码回原始载荷，且载荷唯一。 |
| [日志与已入队调用](examples/evm-produce.json) 与 [系统调用输出](examples/evm-produce.observed.json) | `produce_sound` 逐条核对相关日志、按容量截取的队首和完整的剩余调用数据。 |
| [连续三块的付费调用](examples/evm-queues.json) 与 [本地 EVM 记录](examples/evm-queues.observed.json) | `queues_sound` 核对逐次调用判定、费用、超额量、区块请求字节和队列计数。所有区块解码得到的记录依次拼上末尾等待列表，恰好是入队序列，重复项也保留。 |

三份样例共享中间区块。末块有 17 次提款入队，两类队列各剩一条。
[EVM 驱动](tests/evm_driver.mjs)逐块读取合约存储中的等待条目。
观察文件必须恰含原始请求 `input` 和独立输出 `observed`，每个输入对象只接受约定字段。
复验器先用 Python 独立重算事件布局、费用、先入先出顺序和小端编码，再核对证明。
两份输入内容不一致时返回 1 并输出 `observation_mismatch`。
JSON 输出中的 `at` 指向首个差异字段，例如 `observed.blocks[0].withdrawals.admitted`。
任一原文仅追加换行后，旧证书也会以 `certificate_mismatch` 被拒绝。

记录由本地 EVM、执行规范解析器和 Lodestar 生成。`npm test` 会逐字节复现，
也可以用 `node scripts/compare.mjs --observe examples/evm-queues.json` 重新采集队列记录。
运行 `node tests/evm_diff.mjs --certify` 可对 13 个生产区块逐个核验生产与编码证书，
再核验 5 组多区块费用历史和上述 3 份样例，共 34 份内核证书。
内核检查规范化的数据，假设起始队列为空，每块末尾有一次系统调用。
日志完整性、调用者身份、采集来源以及 EVM、合约存储、余额和 gas 的真实性都在证明之外。
详见[采集格式和复验边界](docs/electra.md#production-certificates)。

## 重组后恢复队列

开头两份记录的系统调用返回值、准入日志和存活队列字节完全一致。要保存证明，可在 `lake build` 后执行以下命令。这条**有界 L5** 路径覆盖 EIP-7251 合并队列和 [EIP-7002 提款队列](examples/fork-withdrawal.json)。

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

[库定理](Prague/Fork.lean#L357)覆盖新旧两条历史的每个前缀。已出队项接上等待项，按先入先出顺序恰好还原每一笔准入，保留来源区块和块内序号。定理还确定了各块的出队槽位。回退状态等于从头重建共同前缀的结果，选定分支上没有来自废弃区块的请求。

`Stale.lean` 中的 `ForkReplay.discrepancy` 将错误定位到替换分支第一个区块的第二笔输出，`ForkReplay.notRecovered` 则证明这份记录不满足恢复条件。

`fork.py` 所有模式都调用 `lean --trust=0`，`--write` 需要全新路径。通过返回 0，已核验的业务拒绝返回 1，
输入、证明或工具错误返回 2。篡改证明或在原文后追加一个换行，旧证书都会报
`certificate mismatch`。检查器只编译自己重新生成的证明。

模型从空队列开始，假设每块末尾执行一次系统调用，信任有序完整的准入日志、存储快照和分支选择。
[本地采集器](tests/fork_capture.mjs)用 EthereumJS 建立检查点和回退，在另一个 EVM
从头重放，并运行测试索引器。块号是本地标签。15 次分支执行共 91 个区块，已有的 `produce`
检查器核对请求字节和剩余队列均一致，包括来源缓存错误的那次执行。
详见[输入格式与边界](docs/fork.md)。

```sh
# 可选复采，使用 Node 24.15.0 和锁文件
npm ci --ignore-scripts
node tests/fork_capture.mjs "$(mktemp -d)/records"
node tests/fork_capture.mjs --diff
```

## Electra 主网的三类请求

```sh
lake exe requests examples/produce.json
lake exe requests examples/electra.json
lake exe requests examples/encode.json
```

三个例子对应同一份合成区块数据。第一个从存款事件和已入队的调用生成请求，
第二个把字节列表解码为结构化记录，第三个将记录编码回原列表。金额与索引采用
十进制字符串以保留完整的 uint64 精度。另有 `check` 模式只校验字节列表。

| 类型 | 记录宽度 | 主网每块上限 | 生成规则 |
| --- | ---: | ---: | --- |
| 00 · EIP-6110 | 192 | 8192 | 按收据和日志顺序筛选，检查 576 字节 ABI 布局 |
| 01 · EIP-7002 | 76 | 16 | 将调用中的大端金额转成小端，并在前面加上调用者地址 |
| 02 · EIP-7251 | 116 | 2 | 保留来源公钥、目标公钥顺序，并在前面加上调用者地址 |

通用数组接口只检查结构，允许未知类型。Electra 模式按上表检查，省略空组。
`remaining` 返回超过本块容量的队尾，下一块应把新调用接在队尾之后。
Lean 证明严格校验通过当且仅当存在唯一的合规载荷，重编码逐字节还原。
还证明了事件提取保序和跨块出队性质。当区块总处理能力足以覆盖
初始队列时，即使持续有新请求，初始队列也一定按序出清。模型假设日志和调用者
信息可信，每块末尾都执行系统调用，不判断签名、验证者状态或整个区块的有效性。
详见[字段布局、输入契约和定理索引](docs/electra.md)。

## 费用与多区块执行

```sh
lake exe requests examples/queues.json
python3 scripts/commitment.py examples/queues.json
```

`produce` 接受已经入队的调用。`queues` 从空队列开始，逐块处理带有 `value`
的原始调用，金额用十进制字符串表示，单位是 wei。初始 `excess` 为 `null` 时
普通调用全部回退，首次系统调用后激活。示例中的提款费为 2 wei，支付 1 wei
的请求回退，支付 2 wei 的请求成功。下一个区块入队 3 笔合并，最后 1 笔顺延。

同块费用固定，下一块的超额量取决于本块入队数，提款和合并的目标分别为 2 和 1。
Lean 证明了在 `excess` 为 0 至 2048 的范围内，整数费用循环最多执行 328 步，
中间值不会超出 uint256。超出证明范围时 CLI 返回输入错误，不能据此判定协议违规。
Python 脚本对所有输入模式先做 Lean 校验，再输出区块承诺。

构建后使用 Node 24 执行 `npm ci --ignore-scripts && npm test`。独立对照包括
官方执行规范的 714 批收据、Lodestar 的 307 份载荷，以及在本地 EVM 执行三个官方
合约的 13 个模拟区块。另有 21 个费用模拟区块，对照了 111 次入队、
80 次询价、174 次回退，以及系统调用前后的存储和出队结果。首次运行需要联网下载固定版本的源码和字节码，每次核对摘要。
无需钱包或 RPC。原版 Lodestar 的存款金额限于 JavaScript 安全整数。
另一个适配器仅将该字段改为 ChainSafe 的 bigint 类型，已在全部 307 份载荷上
交叉验证，并与 Lean 双向核对 702 个不同金额，包含 uint64 最大值。

[本地 EVM 样例](examples/evm-electra.json)包含执行规范解析器从真实 EVM 存款日志得到的记录，以及两个队列合约的系统调用返回值。
`npm test` 会复现其原始字节。也可以运行 `node tests/evm_diff.mjs --capture | cmp - examples/evm-electra.json`
和 `node scripts/compare.mjs examples/evm-electra.json`。调用数据由固定种子生成，采用本地执行记录，未采集主网历史区块。

## 对照自定义区块

```sh
node scripts/compare.mjs examples/queues.json
python3 tests/test_compare.py
```

[六种输入和输出字段](docs/electra.md#compare-one-custom-block-or-history)。
复制示例后可替换日志和调用。数组、`check` 和 `electra` 对照需要 rustc。
返回码 0 表示 Lean 和独立实现一致，1 表示差异，2 表示输入或工具失败。
`observed.valid` 给出实际是否通过。无效输入或结果不一致时不输出承诺。
`codecs` 逐块标明使用原版 Lodestar 还是单字段 bigint 适配器。

## 证明检查

[规范与证明索引](README.md#evidence) · [在 LeanFactory 复验证明](https://github.com/shencebebetterme/LeanFactory/blob/main/PROJECTS.md#lean-eth-requests)

`scripts/check.sh` 使用 `leanchecker` 重放库和命令行模块。
[依赖审计](tests/Audit.lean)遍历项目导入的全部定理，包括私有辅助证明和自动生成的引理。
发现新增公理或依赖 `propext`、`Classical.choice`、`Quot.sound` 之外的公理时，检查失败。

JSON 解析器改编自 Apache-2.0 项目 [lean-reorg](https://github.com/shencebebetterme/lean-reorg/blob/2f5661f8282d3b4d9f6d41a8546f05c4d616c14e/Reorg/Json.lean)。
