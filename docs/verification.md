# KCP 协议栈验证、实现报告与时序说明

本文只描述本发布包包含的 `kcp_session`、`kcp_stack`、payload RAM、官方模型和协议测试，所有说明以当前发布版本为准。功能仿真、官方 C 互通、OOC 和完整 P&R 分别记录；引用结果时应同时保留工具版本、器件、参数和实现阶段。

## 1. 验证入口

### 统一纯 SystemVerilog 主回归

KCP 主回归由 `scripts/unified_all.sh` 和同一份自检 SystemVerilog testbench 驱动，可在 Windows 或 Linux 的 Vivado XSIM，以及 Linux/WSL 的 Icarus 中运行：

```bash
# Windows 或 Linux Vivado XSIM；默认就是 --sim xsim
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/unified_all.sh --sim xsim
# WSL/Linux Icarus 12.0
bash scripts/unified_all.sh --sim icarus
# 额外的 N=3/4、2/8 bank 矩阵
bash scripts/unified_all.sh --sim xsim --only bank_matrix --bank-matrix
bash scripts/unified_all.sh --sim icarus --only bank_matrix --bank-matrix
```

`VIVADO_ROOT` 指向 Vivado 安装根目录，脚本自动选择 Windows `.bat` 或 Linux 可执行文件；若工具已在 `PATH` 中也可省略。`scripts/xsim_all.sh` 和 `scripts/xsim_*.sh` 提供上述入口的便捷封装。单项使用 `--only stack`、`stack_n8`、`stream_demo`、`ram_pool`、`tx_window`、`rto_estimator`、`misc_coverage`、`stream_coverage`、`tx_message`、`tx_ack_wait`、`tx_resume`、`rx_reorder`、`rx_atomic`、`duplex`、`duplex_credit_recovery`、`resume_perf` 或 `official_interop`。

XSIM 主回归共 17 个阶段：stack 会话矩阵、N=8 并发、独立 RAM stream demo、动态池 2/4/8 bank、TX 窗口、RTO estimator、TX 仲裁/payload RAM、RX/TX stream 参数与错误、TX 消息、ACK 聚合等待与 MTU 边界、活动帧 RESUME、RX reorder 定向覆盖、RX 原子提交、双 stack、SN5 信用恢复、RESUME/小消息性能，以及官方 C 的五套 DPI-C 互通。Icarus 运行前 16 个纯 SV 阶段，不执行 DPI-C；XSIM 编译时启用 SVA。成功总标志（未计 bank matrix）分别为 `XSIM_ALL_PASS stages=17` 和 `UNIFIED_ALL_PASS stages=16`，`--bank-matrix` 单独计一个阶段。本发布包不包含 UDP 适配器，因此官方互通只有五套协议套件。

`scripts/eda_run.sh` 统一编译、elaboration、运行及日志检查。每项要求唯一 PASS，编译和仿真日志不得含 Fatal/ERROR，且进程必须正常退出；XSIM 遇到 `$fatal` 时也可能返回状态 0，不能只检查退出码。日志集中在 `build/unified/<simulator>/`，官方互通日志仍在 `build/xsim_interop/`。

官方 C 的模块级、标准消息整核、normal、stream 和 9000 MTU 巨帧五套 DPI-C 互通可单独运行：

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/xsim_interop.sh
```

通过条件是模块级、消息整核、normal 和 jumbo 日志包含唯一 `KCP_INTEROP_PASS`，stream 日志包含唯一 `KCP_STREAM_INTEROP_PASS` 且实际记录重传与双向损伤，normal 日志还必须包含 `nocwnd=0`，且所有套件日志均不得包含 Fatal/ERROR。对应文件为 `build/xsim_interop/xsim_run.log`、`xsim_core_run.log`、`xsim_normal_run.log`、`xsim_stream_run.log` 和 `xsim_jumbo_run.log`。这些路径只是日志保存位置；存在日志本身不构成当前源码的通过证据。

### 模型与官方 C/C++ 测试

以下入口不使用 cocotb：

```bash
bash scripts/test.sh
bash scripts/test_reference.sh
```

当前 `scripts/test.sh` 先构建 C/Python 模型并运行标准库 `unittest`（7 项），再调用同一套纯 SV 回归，默认使用 Icarus：

```bash
bash scripts/test.sh
SIM=xsim bash scripts/test.sh
```

`scripts/test_reference.sh` 编译并运行官方 `test.cpp`，检查 default/normal/fast 三种模式的回显消息。

### 可选 Icarus/cocotb 对照

`tb/run_tests.py` 提供基于 cocotb 的 Icarus 对照测试：Icarus 编译 Verilog/SystemVerilog，Python 由 cocotb 通过 VPI 与仿真器联合运行。准备环境和运行命令为：

```bash
bash scripts/bootstrap_wsl.sh
tools/wsl-venv/bin/python tb/run_tests.py
# 单项示例
tools/wsl-venv/bin/python tb/run_tests.py kcp_stream_core kcp_rx_reorder
```

本发布包的 `tb/run_tests.py` 注册 15 组 KCP 协议配置（不含 UDP 适配器和 DMA 相关用例）。`requirements.txt` 的 `cocotb==1.8.1` 仅供该对照使用，不是 `test.sh` 或 `unified_all.sh` 的依赖；统一回归结果以 `test.sh` 或 `unified_all.sh` 为准。

### 发布包复验

已从本发布包独立目录完成以下验证：

- Windows Vivado XSIM 2026.2：`bash scripts/unified_all.sh --sim xsim` 得到 `XSIM_ALL_PASS stages=17`；`--only bank_matrix --bank-matrix` 通过；
- 同次 XSIM 官方 C 互通五套全部通过：模块级、消息整核（`nocwnd=1`）、normal（`nocwnd=0`）、stream（1224/907 字节、4 次真实重传、`drop=2/2 duplicate=2/1 reorder=1/1`）和 MTU=9000 巨帧；
- WSL Icarus 12.0：`bash scripts/unified_all.sh --sim icarus` 得到 `UNIFIED_ALL_PASS stages=16`；`--only bank_matrix --bank-matrix` 通过；
- Python 模型测试 7/7 通过，官方 C/C++ default/normal/fast 共 3010 条回显消息通过；
- Vivado 仿真工程：`scripts/create_session_sim_prj.tcl -tclargs -run` 输出 `KCP_STREAM_SIM_PASS a_to_b=100 b_to_a=73 a_chunks=3 b_chunks=4`；`scripts/create_stack_sim_prj.tcl -tclargs -run` 输出 `KCP_STACK_INTEROP_PASS sessions=4 gold_c=ikcp rtl_to_c=4 c_to_rtl=4 rtl_datagrams=59 c_datagrams=41`。

## 2. 已实现的验证覆盖

当前测试源码覆盖以下场景，实际通过状态以重新运行结果为准：

- KCP 24 字节头、四类命令、消息模式 MSS 分片/零长度消息/127 分片，以及 stream 模式 `frg=0` 组包和保序段交付；
- SN/时间回绕、重复、乱序、丢包、超时和快速重传；
- normal 拥塞控制、`nocwnd=1`、零窗口 WASK/WINS 和可选保活；
- 多段数据报、ACK 聚合、UDP/应用背压、异常长度和原子回滚；
- RESET/RESUME 重连接、未确认段重放、stream 部分段 flush 和活跃帧安全边界；
- 9000 字节 UDP 载荷配置及官方 C 对端互通；纯 SV stream 整核/stack 用例覆盖双向字节序列、首段提前交付、应用背压、超时重传、空段释放和非法 AXI 输入；官方 C `stream=1` 双向直接对照已纳入统一 DPI-C 套件，覆盖不同应用切块、双向丢包、复制、延迟、乱序、网络/应用背压、RTO/FAST 及部分段 RESUME flush；
- 多会话 `kcp_stack` 的并发 message/stream、conv RX 路由、按数据报 TX 轮询、全局动态槽分配、2/4/8 bank 并行读写、子 bank 流水、槽回收/重分配、数据完整性和全会话 ACK 收敛；压测另覆盖连续满拍输入、消息边界与多段消息、随机网络/应用背压、丢包/重复/乱序、未知 conv、活动帧 RESET、帧长边带及物理池最终归零；
- 独立动态池逐拍参考模型、物理槽唯一所有权、RR 公平性、池满、信用限制、同拍分配回收和批量失效；读写映射缓存的命中、释放失效、pending 复用，以及空闲读槽号为 X 时不污染仲裁；双 stack 双向独立通道的丢包、复制、乱序、延迟及背压；SN5 信用恢复；
- 独立 TX 窗口的 active/queued 逐槽忙位图、同拍替换/取消、ACK/UNA/done 竞争、UNA 取消时独立 active 保留和未计账槽保留、重复 active ACK 去重、完整 SN 回绕及回绕后复用、首发与独立分配同拍及下一拍元数据写回、描述符延迟一拍提交宽槽元数据、FAST/RTO 轮次和 normal 公式；RX 多段坏包原子回滚、资源溢出及相邻好包恢复；两项弹性载荷 FIFO 的持续 push/pop、满队列背压稳定、完成挂起和 abort flush；两项读命令 FIFO 的游标推进、grant/bank 对齐和零长度互斥；按读路径配置的预取输出（显式响应模式为十六项）、全部在途读信用、真实响应 valid 对齐和全速输出；completion 排队的 PUSH 门控与资源错误修正；消息/stream RESUME 和小消息性能。

随机网络与消息使用固定种子，可复现失败场景。主动丢包、重复包、AXI 错误和错误信号由 testbench/mock 构造，正式 RTL 没有通用注错配置接口。

### 覆盖采集与审查说明

当前验证包含具有发生性计数和正确性断言的定向场景：

- 统一纯 SV 覆盖 RTO estimator、TX 仲裁/payload RAM、RX/TX stream 参数与错误、ACK `WAIT_ACK` 与 MTU 58+12 边界、RX reorder 槽冲突/payload 错误/同拍释放/回绕；TX window 覆盖 deferred ACK、确定性 FAST、payload abort 和 dead-link 场景，RX atomic 包含 91 个场景。
- 官方 C `stream=1` 双向 DPI 互通在 XSIM 下实测 1224/907 字节、4 次真实重传及双向丢包/复制/乱序。
- Python 参考模型包含 7 项测试；官方 C/C++ default/normal/fast 实测 3010 条回显消息。
- `scripts/xsim_coverage.sh` 提供 XSIM/XCRG 可选覆盖采集。XSIM 逐库报告由 `scripts/xsim_coverage_union.py` 按模块和源码位置合并，避免不同参数实例直接合并造成的覆盖丢失。`kcp_software_rtl_tb` 与 XSIM 2026.2 插桩存在已复现的行为差异，覆盖模式可用显式 `XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1` 仅跳过该数据库；默认普通回归仍执行全部五套互通，覆盖报告必须保留这一限制说明。

覆盖复现命令如下：

```bash
XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1 bash scripts/xsim_coverage.sh --bank-matrix
```

使用 XSIM 2026.2 的完整覆盖采集（含 `--bank-matrix`）生成 34 个独立覆盖数据库（其中 1 个为不在本发布包范围内的 UDP 适配器互通数据库）；逐库功能测试均通过，`kcp_software_rtl_tb` 仅在上述显式开关下未纳入 XSIM 覆盖数据库，其普通互通仍通过。XCRG 原生参数合并会出现段错误，因此脚本默认以逐库报告和源码并集为主，`XSIM_COVERAGE_NATIVE_MERGE=1` 仅用于额外诊断。toggle 位形随参数和实例变化，不做不可靠合并。

该并集报告中 KCP 协议模块（不含本包范围外的 `kcp_udp_adapter`）的实际结果为 **LINE=3363/3491 = 96.33%、COND=844/928 = 90.95%、BRANCH=2209/2303 = 95.92%**。按模块拆分如下：

| 模块 | LINE | COND | BRANCH |
|---|---:|---:|---:|
| `kcp_payload_ram` | 20/21 95.24% | 5/8 62.50% | 17/17 100.00% |
| `kcp_rto_estimator` | 53/54 98.15% | 8/8 100.00% | 15/16 93.75% |
| `kcp_rx_core` | 383/411 93.19% | 134/150 89.33% | 195/205 95.12% |
| `kcp_rx_message` | 266/276 96.38% | 80/90 88.89% | 95/99 95.96% |
| `kcp_rx_parser` | 200/200 100.00% | 65/66 98.48% | 81/83 97.59% |
| `kcp_rx_reorder` | 295/301 98.01% | 72/80 90.00% | 106/109 97.25% |
| `kcp_rx_stream` | 182/188 96.81% | 56/64 87.50% | 73/77 94.81% |
| `kcp_session` | 63/67 94.03% | 9/12 75.00% | 9/9 100.00% |
| `kcp_stack` | 120/124 96.77% | 25/28 89.29% | 237/246 96.34% |
| `kcp_stack_priority_encoder` | 4/5 80.00% | 2/2 100.00% | 2/2 100.00% |
| `kcp_stack_ram_pool` | 388/402 96.52% | 13/20 65.00% | 492/494 99.60% |
| `kcp_tx_ack_aggregate` | 76/77 98.70% | 13/14 92.86% | 21/21 100.00% |
| `kcp_tx_arbiter` | 47/48 97.92% | 14/14 100.00% | 11/11 100.00% |
| `kcp_tx_core` | 111/113 98.23% | 69/72 95.83% | 77/78 98.72% |
| `kcp_tx_message` | 117/123 95.12% | 32/34 94.12% | 33/34 97.06% |
| `kcp_tx_payload` | 123/127 96.85% | 41/46 89.13% | 59/62 95.16% |
| `kcp_tx_probe` | 115/115 100.00% | 24/24 100.00% | 45/45 100.00% |
| `kcp_tx_stream` | 81/82 98.78% | 29/32 90.62% | 34/35 97.14% |
| `kcp_tx_window` | 719/757 94.98% | 153/164 93.29% | 607/660 91.97% |

以下定向场景已在 Icarus 和 XSIM 实际通过：`kcp_rx_reorder` 的 EXECUTE→ABORT（`EXECUTE_ABORT_COUNTS request=1 transition=1 recovery=1`）、`kcp_rx_dispatch` 的 REPLAY 中途复位（`RESET_COUNTS dispatch_replay_sync=1`）、`kcp_tx_window` 的 CA_DIV_CEIL/CA_EVALUATE 中途复位（各 1 次）、`kcp_tx_message` 的 FRAG1/FRAG2 中途复位（各 1 次），以及 `kcp_stack` 首拍/帧中 RESET（`first_reset=1 mid_reset=1 drop_release=2`）。

当前覆盖边界如下，不能把这些项目简单记成“随机激励不足”：

- `rtl/tx/kcp_tx_window.sv:1404-1495` 的第二扫描快照在正常请求 load/drop 同拍 pop 的条件下不可达，相关 pending/cancel/promote 分支不作虚假覆盖计数。
- `rtl/common/kcp_stack_ram_pool.sv:822-830` 的 full+pop+pending 交换被 registered credit 阻止；定向序列实测 full 时 `accept=0`，属于当前协议不可达分支。
- `rtl/rx/kcp_rx_stream.sv:181`、`rtl/rx/kcp_rx_message.sv:318` 和 `rtl/tx/kcp_tx_payload.sv:103` 的 `direct_bypass` 固定为 0；`rtl/rx/kcp_rx_reorder.sv:687` 的三错误同拍条件中，seg_transfer 与 payload_transfer 所需状态互斥。
- `rtl/tx/kcp_tx_window.sv:681-687` 的远端窗口钳制与既有 `cwnd < rmt_wnd` 条件不相容；`:1246-1247` 的特殊 deferred ACK 分支被输入验证和正常 UNA 退休路径过滤。
- 非法参数 `$error`、非法 FSM default/不存在的状态转移保留给预期失败的 elaboration 或覆盖排除，不要求正常协议测试执行。
- `rtl/kcp_stack.sv:381,411` 的 RX 首拍 RESET/帧中禁用、`kcp_rx_core` 的 q2/tail-error completion 保留路径仍需要可达性审查或新的定向激励，不能用当前总行覆盖率代替这些具体缺口的结论。

### Stack 会话数量与吞吐覆盖

小配置执行 3 轮 stream 和 10 轮 message，覆盖随机背压、丢包、错误 conv、未知 conv、数据比对、ACK 收敛及 RX/TX 池归零；这些变体实际记录 `drops=1 corrupt=1 unknown=1`。

| 会话数 | 已运行配置 | 主要日志与标志 |
|---:|---|---|
| 1 | 4 bank，RCV/SND=8/8，pool=32/16，窗口 4/4；持续段门槛 85% | `stack_stress_n1.log`，`KCP_STACK_STRESS_N1_PASS`，实测 85.68% |
| 2 | 4 bank 小配置；另有 2 bank RESET 专项；持续段门槛 95% | `stack_stress_n2.log`、`stack_reset.log`，`KCP_STACK_RESET_PASS`，实测 95.31% |
| 3 | 4 bank 小配置、2/8 bank 小配置、4 bank 大配置 RCV/SND=256/128、pool=768/384、窗口 64/128 | `stack_stress_n3.log`、`stack_stress_n3_b2.log`、`stack_stress_n3_b8.log`、`stack_stress_n3_large.log`，实测小配置 96.65%、大配置 96.91% |
| 4 | 4 bank 小/大配置、2/8 bank matrix、双 stack 双向及独立动态池 2/4/8 bank | `stack_stress.log`、`stack_stress_large.log`、`stack_stress_b2.log`、`stack_stress_b8.log`，默认四会话实测 97.47% |
| 8 | 4 bank，RCV/SND=8/8，pool=64/32，窗口 4/4；4 个 message 会话加 4 个 stream 会话 | `kcp_stack_n8.log`，`KCP_STACK_N8_PASS` |

N=1 没有跨会话流量填补协议间隙，持续段门槛单独设为 85%；N≥2 使用 95% 门槛。该区分只用于性能判定，功能、故障恢复和池释放检查一致。

N=8 实际并发 8 个应用发送端和 8 个 TX 请求会话，传输 39,478 字节；每个会话分别注入 SN1 丢包、SN2 重复和 SN3 延迟重排，合计 `drops=8 dups=8 reorders=8`，产生 16 次真实重复 SN 重传。还检查随机背压、逐字节数据、未知 conv=1、四 bank 使用及并行访问、ACK 收敛和最终物理池归零；RX/TX 池峰值分别为 14/32，最终均为 0。

压测吞吐口径：`kcp_stack_stress_tb` 使用四会话、四 bank、MTU=1400、MSS=1376，每会话连续发送四个满载 stream 段。持续段测量从第一个网络接受拍到最后一个网络接受拍；完整短突发包含启动和排空。默认四会话小配置持续段为 2922/2848 拍（97.47%，9.418 Gb/s @156.25 MHz），完整短突发 3444 拍（82.69%，7.991 Gb/s）；大配置持续段为 2915/2848 拍（97.70%，9.441 Gb/s），完整短突发 3588 拍（79.38%，7.670 Gb/s）；2 bank 持续段为 2938/2848 拍（96.94%，9.367 Gb/s），8 bank 为 2922/2848 拍（97.47%，9.418 Gb/s）。这些结果来自固定仿真场景，不是所有参数和竞争时刻的穷举证明，也不能替代目标板 1G/10G 或 10 min/24 h 长稳。

## 3. 时序指标

- **OOC**：`synth_design -mode out_of_context` 后的综合时序。适合比较模块关键路径，但不包含最终布局布线结果。
- **完整 P&R**：从 OOC 检查点继续执行 `opt/place/phys_opt/route`，报告 routed 建立和保持时间。
- **WNS/WHS**：最差建立/保持裕度。WNS≥0 且 WHS≥0 是最终硬性要求，TNS/THS 和失败端点数也应为 0。
- **工程优化目标**：模块/OOC WNS≥2.000 ns，完整 P&R WNS≥2.000 ns、WHS≥0。优化目标高于硬性通过线，不能把 routed WNS 为正直接说成达到优化目标。

默认约束为 `xc7vx690tffg1761-3`、6.400 ns，即 156.25 MHz。不同器件、速度等级、MTU、槽数和 Vivado 版本的结果不能直接横向替代。OOC 和 P&R 脚本读取 `check_timing -verbose` 的 loops 计数，发现任意组合环都返回失败，即使 WNS 为正也不能签核；OOC 未施加板级输入/输出延迟的告警单独保留。P&R 还要求可布线网络数等于完全布线网络数且布线错误为 0。

### 当前时序状态

四会话 stack 配置（Vivado 2026.2、6.400 ns、四会话、四 bank、RCV/SND=256/128、RX/TX 动态池 1024/512、MTU=1400、`xc7vx690tffg1761-3`）的参考快照为：

- OOC：**WNS=2.256 ns、TNS=0**，达到 WNS≥2.000 ns 的 OOC 优化目标；
- 完整 P&R：routed **WNS=0.241 ns、TNS=0、WHS=0.042 ns、THS=0**，满足建立/保持时间硬性要求，但未达到 WNS≥2.000 ns 的工程优化目标。

上述快照不能替代当前发布版本的最终签核；请按第 4 节命令重新运行 OOC 和完整 P&R。

## 4. 重新生成报告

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

从检查点继续完整 P&R：

```bash
VIVADO=/path/to/vivado bash scripts/vivado_pnr.sh \
    build/vivado/kcp_stack/kcp_stack_synth.dcp \
    build/vivado/kcp_stack_pnr
```

实现阶段可加严时钟后恢复报告周期：

```bash
KCP_PNR_REPORT_PERIOD_NS=6.400 \
KCP_PNR_IMPLEMENTATION_PERIOD_NS=4.400 \
    bash scripts/vivado_pnr.sh \
    build/vivado/kcp_stack/kcp_stack_synth.dcp \
    build/vivado/kcp_stack_pnr
```

`KCP_PNR_REPORT_PERIOD_NS` 不得小于 DCP 周期，`KCP_PNR_IMPLEMENTATION_PERIOD_NS` 必须更短。默认门槛可用 `KCP_MIN_WNS`、`KCP_PNR_MIN_WNS` 和 `KCP_PNR_MIN_WHS` 显式设置，调整原因必须记录，不能用放宽时钟或虚假时序例外替代关键路径修复。

## 5. 资源和板级结论的边界

- 独立 `kcp_session` 报告不包含集成方外部 payload RAM 的完整存储成本；RX/TX RAM 容量应分别按 `RCV_SLOTS*MSS`、`SND_SLOTS*MSS` 计算。
- 默认 2048/1024 单会话配置尚无当前发布版本的完整实现通过报告；四会话 stack 的 OOC 快照达到 2.000 ns 优化目标，但当前发布版本仍需重新运行 OOC 和完整 P&R 签核；完整 P&R 快照只达到硬性时序，未达到 2.000 ns 工程目标。2/8 bank 大配置需要各自实现报告。
- 当前报告证明的是对应快照和配置的综合/实现结果。目标板 MAC/PHY、目标板完整 P&R、1G/10G 吞吐及 10 min/24 h 长稳仍需要板级验证。
