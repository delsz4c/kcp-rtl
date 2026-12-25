# FPGA RTL 实现约束

## 数据通路

- 可综合 SystemVerilog，单时钟 `clk`、高有效同步复位 `rst`，与 `verilog-ethernet` 惯例一致。
- 流接口使用 `tdata/tkeep/tvalid/tready/tlast/tuser`。字节 0 位于 `tdata[7:0]`，先发字节位于低 lane。
- `tkeep` 只在一帧末尾允许出现连续低位有效；非末尾拍必须全 1。
- 一拍的传输只发生在 `valid && ready`。未被接收时，所有输出字段保持稳定。
- 协议状态和数据存储分开。大范围随机访问使用同步 RAM 友好的数组，不用链表、指针或动态内存。
- 10G 基线为 64bit/156.25MHz。数据路径目标是一拍 8 字节，协议控制目标是一拍一个段微操作。

## 时序与复位

- 时序逻辑使用 `always_ff` 和非阻塞赋值；组合逻辑使用 `always_comb`，完整默认赋值。
- 不用 `#delay`、不可综合初始化、文件操作或仿真系统任务构建协议功能。
- 参数合法性使用 elaboration 检查；复位清除有效位、信用和事件队列，无需清空载荷 RAM。
- 跨时钟必须经过明确的 FIFO/同步器；协议模块内部不隐藏 CDC。
- 对可变移位、宽比较器和退休扫描单独检查 Fmax，不用无边界组合 for 循环实现算法遍历。

## 算术和状态

- 所有字段和中间量显式位宽；乘加中间结果先扩位，常数除法只使用协议允许的移位。
- SN 和时间统一使用模 `2^32` 的有符号差比较，禁止直接无符号比较跨回绕序号。
- 同拍 ACK、退休、重传扫描和发射更新必须有固定优先级；出队重传时重新验证槽位。
- 存储槽必须有完整 SN 标签或世代号，不能只依赖回绕后的低位地址。
- 状态机采用具名 `localparam`/enum，非法状态回到安全状态并报告错误。

## Xilinx 实现验收

- 最终综合、布局布线和时序以 Vivado 为目标器件上的结果为准，记录版本、器件、速度等级和全部约束。
- 协议核心先以 out-of-context 模式综合；10G 的 `clk` 约束为 6.400ns，1G 为 8.000ns。
- Xilinx 7 系列属于首版必测器件：1G 参考 KC705 `xc7k325tffg900-2`，10G 参考 NetFPGA SUME `xc7vx690tffg1761-3`；UltraScale/UltraScale+ 可复用同一协议核心。
- 7 系列协议核心只使用通用逻辑和 36Kb BRAM 可推断结构，不使用 UltraScale 专用原语，也不把 URAM 作为必要条件。
- 10G 板级适配要求具体器件具有足够的 GTX/GTH 线速、参考时钟和 SFP+ 通路；Artix-7 等低速收发器器件只承诺 1G 目标。
- 必须检查 Vivado 的 multi-driver、latch、black box、unconstrained path 和 methodology 报告。
- 模块/OOC 优化目标为 WNS 不小于 2.000 ns；完整实现工程目标为 WNS 不小于 2.000 ns、WHS 不小于 0，硬性签核仍要求建立和保持时间均不小于 0，TNS/THS 和失败端点数为 0。
- `vivado_synth.tcl` 默认按 2.000 ns 门槛检查，可用 `KCP_MIN_WNS` 显式调整；`vivado_pnr.tcl` 默认按 WNS 2.000 ns、WHS 0 检查，可用 `KCP_PNR_MIN_WNS`、`KCP_PNR_MIN_WHS` 调整；`KCP_PNR_IMPLEMENTATION_PERIOD_NS` 可在实现阶段加严时钟后恢复报告周期。不得通过放宽时钟或虚假时序例外达标。
- 当前 RTL 主仿真使用统一自检 SystemVerilog testbench，支持 Vivado XSIM 和 Icarus；XSIM 另启用 SVA/DPI-C，Yosys 仅作辅助交叉检查，均不替代 Vivado 验收。

## 验证和文件

- 每个模块提供纯 SystemVerilog 定向、背压和复位测试，主回归支持 XSIM/Icarus；协议运算通过 XSIM DPI-C 或显式向量与官方 C 对照。另有可选 cocotb 对照用例。
- 仿真构建输出写入 `build/`，不混入 RTL 目录。
- 文件使用 `` `default_nettype none``，末尾恢复为 `wire`。
- 不在协议核心中例化厂商原语；板级 GT、时钟和存储原语放在 `fpga/` 适配层。
