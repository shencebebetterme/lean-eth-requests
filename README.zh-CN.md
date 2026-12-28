# Ethereum 执行请求的 Lean 验证器

[English](README.md) · [规范与证明索引](README.md#evidence)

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
空数组合法，null 非法。程序正常给出判定时退出码为 0，解析错为 2。
默认检查需要 Lean 4.35.0 和 Python 3.10+。差分测试另需 rustc 和网络，
会核对固定版本的源码摘要，编译原始函数并比较 2,809 组输入的结果与错误名。

证明覆盖字节级编解码、相邻比较与全局有序等价、过滤和参数化承诺。
JSON、十六进制解析、SHA-256 实现和 Reth 集成通过测试对照。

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

通用数组接口只检查结构，允许未知类型。严格模式按上表检查，省略空组。
`remaining` 返回超过本块容量的队尾，下一块应把新调用接在队尾之后。
Lean 证明严格校验通过当且仅当存在唯一的合规载荷，重编码逐字节还原。
还证明了事件提取保序和跨块出队性质。模型假设日志元数据可信、调用已经入队，
不判断费用、签名、验证者状态或整个区块的有效性。
详见[字段布局、输入契约和定理索引](docs/electra.md)。

构建后使用 Node 24 执行 `npm ci --ignore-scripts && npm test`。独立对照包括
官方执行规范的 714 批收据、Lodestar 的 307 份载荷，以及在本地 EVM 执行三个官方
合约的 13 个模拟区块。首次运行需要联网下载固定版本的源码和字节码，每次核对摘要。
无需钱包或 RPC。Lodestar 的存款金额只测 JavaScript 安全整数范围，
超出范围的金额用 Python 测试和官方收据解析器核对。
