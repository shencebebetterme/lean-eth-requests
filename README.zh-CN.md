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
JSON、十六进制解析、SHA-256 实现、Reth 集成和具体类型的内部格式不在证明范围内。
