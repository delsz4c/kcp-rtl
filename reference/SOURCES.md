# 第三方参考源码来源

## KCP 官方协议实现

- 项目：[skywind3000/kcp](https://github.com/skywind3000/kcp)
- 仓库：`https://github.com/skywind3000/kcp.git`
- 引用方式：git submodule，路径 `reference/kcp`
- 分支：`master`
- 固定提交（HEAD）：`b1a7a2101dcbb96017681a500d6b82bbe5a88766`
- 最新标签：`2.1.1`，标签提交 `fbd716b257628036375b94061a38a188ea4ed0c8`
- 版本关系：HEAD 为 `2.1.1-8-gb1a7a21`；从 2.1.1 到 HEAD 仅有 README 改动，`ikcp.c`、`ikcp.h`、`protocol.txt` 与标签一致。
- 许可证：MIT，原文位于子模块内 `reference/kcp/LICENSE`；著作权为 Lin Wei / skywind3000。

上游提交中核心文件 SHA-256（原始换行格式）：

```text
8654038a70d1bbe605aa94f066554ffb30bf28580a58769970221de3ba5027f0  ikcp.c
d67a0e67ba5701f1e882894b4415c4d3ad3d7d9f7231dd2ca68c6037c5217933  ikcp.h
246d3375e9d0d0b146c08a7d2455432885602f6b0ce550e2b70586bcdc1f2055  protocol.txt
```

上述 SHA-256 按上游提交原始内容计算。官方仓库中这些文件使用 CRLF 换行，子模块工作树换行符由本地 Git 配置决定，但内容由固定的上游提交保证一致；`reference/kcp` 不进入 `MANIFEST.sha256`。

首次克隆后执行 `git submodule update --init --recursive`（或在克隆时使用 `git clone --recursive`）获取子模块。协议分析以子模块中的这些文件为准。后续修改包装或测试时，不直接改变官方算法文件；升级参考实现必须重新审查差异和全部兼容性测试。

## KCP 官方 Wiki

- 仓库：`https://github.com/skywind3000/kcp.wiki.git`
- 固定提交：`584ddf56ec9ecd8160ca7d2a61ec39f9d9fda5d5`
- 用途：配置、流控、最佳实践和集成背景；可执行协议语义仍以 `ikcp.c` 为准。
- 许可证：固定提交中未发现 `LICENSE` 或 `COPYING`。本发布包不包含 Wiki 内容，只保留上游仓库链接。

## Verilog Ethernet 外围协议栈

- 项目：[alexforencich/verilog-ethernet](https://github.com/alexforencich/verilog-ethernet)
- 仓库：`https://github.com/alexforencich/verilog-ethernet.git`
- 固定提交：`77320a9471d19c7dd383914bc049e02d9f4f1ffb`
- 首版选用：1G 使用 `udp_complete`，10G 使用 `udp_complete_64`；MAC/PHY 按目标板卡例程选择。
- 许可证：MIT，根目录 `COPYING` 和源码文件头均包含许可文本，例如 `rtl/udp_complete_64.v:1-23`。复制源码时必须保留版权和许可文本。

相关文件 SHA-256：

```text
94c2f9a93a07256493c2f87e77444cc14cec686247f653d5a769264a43a9faee  rtl/udp_complete.v
36fcef96414f9bcf002568bc3797a5d6b401417485d96553e581cef450a3ba06  rtl/udp_complete_64.v
0b9dec3e97967f59776231e7101ff2f2a7a54a3e15c9b77dcf7dbc4ade4480ff  README.md
```

官方 README 已声明该仓库停止维护，后继项目为 [fpganinja/taxi](https://github.com/fpganinja/taxi)。本发布包只包含 KCP 协议栈及其验证依赖，不复制 `verilog-ethernet` 或 Taxi 源码；板级 UDP/IP/MAC/PHY 由集成方按上述固定提交获取并保留 MIT 许可。

## 使用要求

- 官方 KCP 通过 git submodule 引用，保持其 MIT 许可证和版权声明；分发或归档时须保留 `.gitmodules` 并初始化子模块。
- 本发布包新增内容采用包根目录的 MIT License。
- `verilog-ethernet` 和 KCP Wiki 不随包复制；集成方按上述固定提交获取外围源码并独立审查许可证。
- 引用官方性能描述时注明来源；本项目的 1G/10G 结论只来自本项目可复现的仿真和实板测试，不能引用上游性能描述替代验收。
