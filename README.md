# KCP 纯 RTL 协议栈

**简体中文** | [English](README.en.md) · [使用说明](USAGE.md) · 版本 `0.2.0rc1`

可综合的 KCP 纯 RTL 协议栈发布包，包含单会话 `kcp_session`、参数化多会话 `kcp_stack`、共享动态 payload RAM、官方 C/Python 模型及相关验证。

当前统一回归包含 17 个 XSIM 阶段和 16 个 Icarus 纯 SV 阶段（`--bank-matrix` 另计 1 个阶段），覆盖 N=1/2/3/4/8 会话场景；XSIM 另启用 SVA 和五套官方 C DPI-C 互通。目标板验证、当前配置完整 P&R 和稳定版发布验收仍待完成。

## 功能

| 模块 | 当前能力 |
|---|---|
| `kcp_session` | 双向 message/stream、四类 KCP 命令、ACK/UNA、查重重排、RTT/RTO、超时及快速重传 |
| 流控与恢复 | normal/`nocwnd`、WASK/WINS、可选保活、RESET/RESUME |
| `kcp_stack` | 参数化会话数量、conv RX 路由、整帧 TX 轮询、全局动态多 bank payload RAM（子 bank 流水和显式响应 valid） |
| 数据通路 | 64 位 AXI-Stream、完整 KCP/UDP 载荷数据报、应用和网络背压、可配置 payload RAM 读延迟 |
| 验证 | N=1/2/3/4 小配置、N=3/4 大配置、N=3/4 bank matrix、独立 N=8 并发、官方 C 五套 DPI-C 互通和 XSIM 覆盖率采集 |

核心处理 UDP 载荷中的 KCP 协议。通用动态连接表、加密、认证、FEC、握手、NAT 穿越和 PMTU 探测不在当前范围内。

## 目录

```text
rtl/common/         协议常量、RTT/RTO、共享 RAM 和仲裁
rtl/rx/             KCP 接收、查重重排和消息/stream 交付
rtl/tx/             KCP 分片、发送窗口、重传和段编码
rtl/kcp_session.sv  单会话双向协议核心
rtl/kcp_stack.sv    多会话与共享 RAM 顶层
rtl/host/           仅 kcp_payload_ram.sv 协议载荷存储
model/              官方 C/Python 参考模型、DPI-C 及 kcp_stack_dpi.c
tb/                 统一纯 SV、五套 DPI-C 互通和 cocotb 对照测试
scripts/            仿真、回归、覆盖率、OOC 和 P&R 流程
spec/               接口、协议差异和 RTL 约束
docs/               用户指南、协议分析和验证记录
reference/          官方 KCP 子模块与第三方来源记录
USAGE.md            中文集成与操作说明
USAGE.en.md         English integration and usage guide
VERSION             包版本（0.2.0rc1）
MANIFEST.sha256     包内文件 SHA-256 清单
```

发布范围不包含 DMA/GDMA、VFIO 主机工具、Taxi 或 UDP 适配器。板级 UDP/IP/MAC/PHY 由集成方按 `reference/SOURCES.md` 固定的 `verilog-ethernet` 提交提供。

## 快速开始

首次克隆后先初始化官方 KCP 子模块（或克隆时使用 `git clone --recursive`）：

```bash
git submodule update --init --recursive
```

在 Windows 或 Linux Vivado XSIM，以及 Linux/WSL Icarus 中运行同一套纯 SV 场景：

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/unified_all.sh --sim xsim
bash scripts/unified_all.sh --sim icarus
bash scripts/unified_all.sh --sim xsim --only bank_matrix --bank-matrix
bash scripts/unified_all.sh --sim icarus --only bank_matrix --bank-matrix
```

未计 `--bank-matrix` 时，XSIM 和 Icarus 成功总标志分别为 `XSIM_ALL_PASS stages=17` 和 `UNIFIED_ALL_PASS stages=16`，各测试还要求唯一 PASS；计入 bank matrix 后分别为 18 和 17。XSIM 另启用 SVA 并执行五套官方 C DPI-C 互通（模块、消息整核、normal、stream、9000 MTU 巨帧），Icarus 不执行 DPI-C。`scripts/xsim_all.sh` 和 `scripts/xsim_*.sh` 提供便捷入口封装。

XSIM/XCRG 覆盖采集入口：

```bash
XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1 bash scripts/xsim_coverage.sh --bank-matrix
```

XSIM 并集覆盖中 KCP 协议模块 LINE=96.33%、COND=90.95%、BRANCH=95.92%，详细口径和限制见 [验证与时序](docs/verification.md)。

在 Linux/WSL 中运行模型测试、统一 Icarus 回归和官方 C/C++ 三种模式：

```bash
bash scripts/test.sh
bash scripts/test_reference.sh
```

当前 `test.sh` 不要求 cocotb，运行 7 项 Python 模型测试后调用统一 Icarus 回归；`test_reference.sh` 检查 default/normal/fast 三种模式。cocotb 对照通过 `bootstrap_wsl.sh` 准备环境后直接运行 `tools/wsl-venv/bin/python tb/run_tests.py`（本包注册 15 组 KCP 协议配置）。详细结果和覆盖率见 [验证与时序](docs/verification.md)。

Vivado 工程入口：

```bash
vivado -mode batch -source scripts/create_session_sim_prj.tcl -tclargs -run
vivado -mode batch -source scripts/create_stack_sim_prj.tcl -tclargs -run
```

stack 工程默认顶层为 `kcp_stack_interop_tb`，通过 `model/kcp_stack_dpi.c` 为四个会话连接独立的官方 C 金模型，成功标志为 `KCP_STACK_INTEROP_PASS sessions=4`；纯 SV demo 仍保留为可切换顶层 `kcp_stack_demo_tb`。

## 集成与验证文档

- [使用说明](USAGE.md)：顶层、参数、RAM、测试和实现命令；
- [`kcp_session` 用户指南](docs/user-guide.md)：完整端口、握手、配置和操作；
- [接口约定](spec/interfaces.md)：stack、共享 RAM、`MEM_READ_LATENCY` 和各模块语义；
- [协议兼容范围](spec/compatibility.md)：官方 KCP 基线和故意保留的差异；
- [KCP 协议源码分析](docs/kcp-analysis.md)；
- [验证与时序](docs/verification.md)：N=1/2/3/4/8 覆盖矩阵、覆盖率口径和时序说明。

N=1 的独立持续段门槛为 85%，N≥2 为 95%。这些指标来自固定仿真场景，不能替代目标板 1G/10G 或 10 min/24 h 长稳。四会话 stack 的 OOC 快照达到 WNS=2.256 ns（2.000 ns 优化目标），但当前发布版本仍需重新进行 OOC/P&R 签核；默认 2048/1024 单会话配置尚无当前发布版本的完整实现报告。

## 项目缘起

作者在约两三年前通过《原神》了解到 KCP 协议；虽然拥有满命专武草神的账号已经弃坑，这段经历仍是本项目选择实现 KCP 协议栈的起点。开源这个项目是为了帮大家省点 token，并提供一个可参考的实现。

## 第三方与许可证

项目新增内容采用 [MIT License](LICENSE)。官方 KCP 通过 git submodule 固定在提交 `b1a7a2101dcbb96017681a500d6b82bbe5a88766`，MIT 许可证位于子模块 [`reference/kcp/LICENSE`](https://github.com/skywind3000/kcp/blob/b1a7a2101dcbb96017681a500d6b82bbe5a88766/LICENSE)。

外围 `verilog-ethernet` 的固定提交和 MIT 许可见 [`reference/SOURCES.md`](reference/SOURCES.md)，由集成方自行获取并保留版权。

本项目使用 **Kimi / Kimi Code** 辅助开发。
