# KCP RTL 协议栈使用说明 — 0.2.0rc1

**简体中文** | [English](USAGE.en.md)

本包提供单会话 `rtl/kcp_session.sv` 和多会话 `rtl/kcp_stack.sv`。核心处理完整 KCP/UDP 载荷数据报，不包含 UDP/IP/以太网头。完整端口和微架构约定以 `docs/user-guide.md`、`spec/interfaces.md` 及源码为准。

仓库克隆后先初始化官方 KCP 子模块（或使用 `git clone --recursive`）；DPI-C 和 `reference/kcp` 相关测试依赖该子模块：

```bash
git submodule update --init --recursive
```

## 顶层与编译

| 顶层 | 用途 |
|---|---|
| `kcp_session` | 单会话、双向 message/stream、64 位数据通路、外部 payload RAM |
| `kcp_stack` | 参数化会话数量、conv 路由、整帧轮询和共享动态多 bank RAM |

KCP 核心编译顺序：

```text
rtl/common/kcp_pkg.sv
rtl/common/kcp_rto_estimator.sv
rtl/rx/kcp_rx_parser.sv
rtl/rx/kcp_rx_dispatch.sv
rtl/rx/kcp_rx_reorder.sv
rtl/rx/kcp_rx_message.sv
rtl/rx/kcp_rx_stream.sv
rtl/rx/kcp_rx_core.sv
rtl/tx/kcp_tx_message.sv
rtl/tx/kcp_tx_stream.sv
rtl/tx/kcp_tx_window.sv
rtl/tx/kcp_tx_payload.sv
rtl/tx/kcp_tx_segment.sv
rtl/tx/kcp_tx_ack_aggregate.sv
rtl/tx/kcp_tx_probe.sv
rtl/tx/kcp_tx_arbiter.sv
rtl/tx/kcp_tx_core.sv
rtl/kcp_session.sv
```

stack 还需 `rtl/common/kcp_stack_rr_arbiter.sv`、`rtl/common/kcp_stack_ram_pool.sv`、`rtl/host/kcp_payload_ram.sv` 和 `rtl/kcp_stack.sv`。接口断言使用 `rtl/common/kcp_axis_sva.sv` 并定义 `KCP_ENABLE_SVA`。

DPI-C 测试库还需要 `model/kcp_dpi.c`、`model/kcp_stack_dpi.c`、`model/kcp_ref.c` 和 `reference/kcp/ikcp.c`；它们只用于仿真，不属于可综合 RTL。

## 参数与存储

单会话默认值：

| 参数 | 默认值 | 约束 |
|---|---:|---|
| `RCV_SLOTS` | 2048 | 2 的幂，`cfg_rcv_wnd <= RCV_SLOTS/2` |
| `SND_SLOTS` | 1024 | 2 的幂，`cfg_snd_wnd <= SND_SLOTS` |
| `MTU` | 1400 | KCP/UDP 载荷上限，48–65535 字节 |
| `MSS` | `MTU-24` | 单段最大应用载荷和每槽最小分配单位 |
| `MEM_READ_LATENCY` | 1 | RAM 固定读延迟拍数；0 表示使用显式响应 valid 模式，大于 1 按固定拍数返回 |

```text
RX RAM bytes >= RCV_SLOTS * MSS
TX RAM bytes >= SND_SLOTS * MSS
```

`kcp_stack` 默认 `NUM_SESSIONS=4`、`NUM_BANKS=4`、每会话 RCV/SND=256/128，物理池默认分别为 `NUM_SESSIONS*RCV_SLOTS` 和 `NUM_SESSIONS*SND_SLOTS`。会话数量不要求是 2 的幂；当前回归覆盖 N=1/2/3/4/8，未列数量及组合需另行验证。动态池路径为每个 `kcp_session` 设置 `MEM_READ_LATENCY=0` 并使用池提供的 `rx/tx_mem_read_response_valid`；`NUM_BANKS=0` 的静态对照路径使用 `MEM_READ_LATENCY=1`。

```text
Σ min(RCV_SLOTS, 2 * cfg_rcv_wnd) <= RX_POOL_SLOTS
Σ cfg_snd_wnd <= TX_POOL_SLOTS
```

stack 要求 MSS 为 8 的倍数，bank 数为 2 的幂且池容量能被 bank 数整除。每个大 bank 在容量允许时拆为 4 个子 bank，读写授权和返回数据经过低扇出寄存器流水。`NUM_BANKS=0` 仅保留静态分区对照路径。

## 应用和 RAM 握手

- 所有状态使用同一 `clk`，`rst` 为同步高有效复位；`current_ms` 必须持续推进。
- 消息模式先提交 `s_msg_valid/s_msg_ready + s_msg_length`，再输入恰好该长度的数据；支持零长度和最多 127 个 MSS 分片。
- `cfg_stream=1` 时直接输入字节流，`tlast` 封闭当前段；接收侧按保序段交付，应用自行恢复帧边界。
- `tx_msg_done` 表示最后分片进入发送窗口，不表示对端 ACK。
- 网络侧 `s_udp_axis_*` 和 `m_udp_axis_*` 传输完整 UDP 载荷数据报；TX 每个 PUSH 段一个数据报，纯 ACK 最多聚合 `floor(MTU/24)` 个 ACK。

外部 RAM：

```text
写接受 = payload_write && payload_write_ready
读接受 = mem_read_valid && mem_read_ready
固定延迟：读数据在 MEM_READ_LATENCY 拍后有效（默认 1，即下一拍）
显式响应：MEM_READ_LATENCY=0 时，读数据随 mem_read_response_valid 同拍有效
```

独立 RAM 将 ready 固定为 1，共享 RAM 由仲裁驱动。显式响应模式使用十六项输出预取信用，固定一拍延迟使用三项；应用持续就绪且 RAM 持续授权时可连续每拍输出 64 位。可变延迟存储应提供响应 valid，或先落入满足固定延迟的暂存 RAM。

## 会话与保活

RESET 清除本地协议状态并从 SN 0 重建。RESUME 保留同一会话、未确认 TX 段和统计，并重发未确认段；仅适用于同一对端、同一 conv 且双方状态均保留的场景。两种模式都不逐字节擦除 payload RAM。

`cfg_keepalive_interval_ms=0` 关闭保活和接收超时。启用后通过标准 WASK/WINS 探测；接收超时设置 `keepalive_dead_link`，核心只上报，不自动重连。

## 运行验证

统一纯 SystemVerilog 主回归：

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/unified_all.sh --sim xsim
bash scripts/unified_all.sh --sim icarus
bash scripts/unified_all.sh --sim xsim --only bank_matrix --bank-matrix
bash scripts/unified_all.sh --sim icarus --only bank_matrix --bank-matrix
# 单项示例
bash scripts/unified_all.sh --sim icarus --only stack_n8
bash scripts/unified_all.sh --sim xsim --only rx_atomic
```

XSIM 共 17 个阶段（16 个纯 SV 阶段加官方 C DPI-C 互通），成功标志为 `XSIM_ALL_PASS stages=17`；Icarus 共 16 个纯 SV 阶段，成功标志为 `UNIFIED_ALL_PASS stages=16`。`--bank-matrix` 另计一个阶段，总计 18/17。每项还要求唯一 PASS，日志位于 `build/unified/<simulator>/`。XSIM 另启用 SVA 并执行五套官方 C DPI-C 互通，Icarus 不执行 DPI-C。`VIVADO_ROOT` 支持 Windows 或 Linux Vivado 安装根目录，`scripts/xsim_all.sh` 和 `scripts/xsim_*.sh` 提供便捷入口封装。

当前矩阵包括 N=1/2/3/4 小配置、N=3/4 大配置、N=3/4 的 2/8 bank、独立动态池 2/4/8 bank、TX 窗口、RTO estimator、TX 仲裁/payload RAM、RX/TX stream 参数与错误、TX 消息、ACK 聚合等待、活动帧 RESUME、RX reorder 定向覆盖、RX 原子提交、双 stack、SN5 信用恢复、RESUME/性能以及 N=8 并发。N=1 持续段门槛为 85%，N≥2 为 95%。

模型、统一 Icarus 回归和官方 C/C++ 三种模式：

```bash
bash scripts/test.sh
bash scripts/test_reference.sh
```

当前 `test.sh` 不要求 cocotb，先运行 7 项 Python 模型测试再调用统一 Icarus 回归；`test_reference.sh` 检查 default/normal/fast 三种模式（本包复跑 3010 条回显消息）。cocotb 对照通过 `bootstrap_wsl.sh` 准备环境后直接运行 `tools/wsl-venv/bin/python tb/run_tests.py`（本包注册 15 组 KCP 协议配置），详细结果和覆盖率见 `docs/verification.md`。

覆盖率采集：

```bash
XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1 bash scripts/xsim_coverage.sh --bank-matrix
```

`XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1` 只跳过 `kcp_software_rtl_tb` 的覆盖数据库（XSIM 2026.2 插桩与该 TB 存在已复现行为差异），普通回归仍执行该套件。

Vivado 仿真工程：

```bash
vivado -mode batch -source scripts/create_session_sim_prj.tcl -tclargs -run
vivado -mode batch -source scripts/create_stack_sim_prj.tcl -tclargs -run
```

单会话工程顶层为 `kcp_stream_demo_tb`（`KCP_STREAM_SIM_PASS`）。stack 工程默认顶层为 `kcp_stack_interop_tb`，脚本调用 `xsc` 构建 `model/kcp_stack_dpi.c`、`model/kcp_ref.c` 和官方 `reference/kcp/ikcp.c` 的 DPI 库，四路并发消息与 golden C 逐字节互通，成功标志为 `KCP_STACK_INTEROP_PASS sessions=4`；切换 `sim_1` 顶层到 `kcp_stack_demo_tb` 可运行纯 SV demo（`KCP_STACK_SIM_PASS sessions=4`）。

## Vivado OOC 与 P&R

支持的 `VIVADO_TOPS`：`kcp_rto_estimator`、`kcp_rx_parser`、`kcp_rx_reorder`、`kcp_rx_message`、`kcp_tx_message`、`kcp_tx_segment`、`kcp_session`、`kcp_stack`。

单会话 OOC：

```bash
VIVADO=/path/to/vivado VIVADO_TOPS=kcp_session \
KCP_RCV_SLOTS=256 KCP_SND_SLOTS=128 KCP_MTU=1400 \
    bash scripts/vivado_synth.sh xc7vx690tffg1761-3 6.400
```

stack OOC：

```bash
VIVADO=/path/to/vivado VIVADO_TOPS=kcp_stack \
KCP_RCV_SLOTS=256 KCP_SND_SLOTS=128 KCP_MTU=1400 \
KCP_NUM_BANKS=4 KCP_RX_POOL_SLOTS=1024 KCP_TX_POOL_SLOTS=512 \
    bash scripts/vivado_synth.sh xc7vx690tffg1761-3 6.400
```

可选的综合控制：`KCP_SYNTH_DIRECTIVE`、`KCP_SYNTH_RETIMING`、`KCP_FLATTEN_HIERARCHY` 和 `KCP_MIN_WNS`。

完整 P&R：

```bash
VIVADO=/path/to/vivado bash scripts/vivado_pnr.sh \
    build/vivado/kcp_session/kcp_session_synth.dcp \
    build/vivado/kcp_session_pnr
```

实现阶段可用更紧的时钟周期推动优化，并在报告前恢复目标周期：

```bash
KCP_PNR_REPORT_PERIOD_NS=6.400 \
KCP_PNR_IMPLEMENTATION_PERIOD_NS=4.400 \
    bash scripts/vivado_pnr.sh \
    build/vivado/kcp_stack/kcp_stack_synth.dcp \
    build/vivado/kcp_stack_pnr
```

`KCP_PNR_IMPLEMENTATION_PERIOD_NS` 必须小于报告周期；`KCP_PNR_REPORT_PERIOD_NS` 不得小于 DCP 原周期。还支持 `KCP_PNR_FLOORPLAN_XDC`、`KCP_PNR_PHYSOPT_DIRECTIVE`、`KCP_PNR_MIN_WNS` 和 `KCP_PNR_MIN_WHS`。

OOC 优化目标为 WNS≥2.000 ns；完整 P&R 工程目标为 WNS≥2.000 ns、WHS≥0；最终建立/保持时间均必须非负，组合环和布线错误必须为零。四会话 stack 的 OOC 快照为 WNS=2.256 ns（达到 2.000 ns 优化目标）；routed 快照 WNS=0.241 ns、WHS=0.042 ns 只达到硬性时序。当前发布版本需要按实际参数重新签核，详见 `docs/verification.md`。板级 UDP/IP/MAC/PHY 和 1G/10G 长稳由目标板集成另行验证。
