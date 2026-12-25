# KCP 协议栈接口约定

本包只包含 KCP 协议核心及其验证依赖。核心 TX/RX 都传输完整 UDP 载荷数据报，采用 64 位 AXI-Stream，不包含 UDP/IP/以太网头。集成层负责解析和生成 UDP 头，并向核心提供正确的数据报边界、载荷长度和背压。

## 多会话共享 RAM 顶层 `kcp_stack`

`rtl/kcp_stack.sv` 默认例化 4 个 `kcp_session`，可通过 `NUM_SESSIONS >= 1` 设置会话数，数量不要求是 2 的幂；各数量及参数组合的实际验证范围见 `docs/verification.md`。每个会话独立保存 conv、消息/stream 模式、SN/UNA、RTT/RTO、重传、窗口、错误和统计状态；重传与拥塞控制配置由 stack 全局输入广播。

应用端口按会话打包，例如 `s_tx_axis_tdata[session*64 +: 64]`、`cfg_conv[session*32 +: 32]`。网络侧只有一组 UDP 载荷 AXI-Stream：

- RX 在数据报首拍按 KCP `conv` 选择 session，并保持路由到 `tlast`；未知 conv 的整包排空并计入 `stat_unknown_session_count`。
- TX 按完整 UDP 数据报轮询调度 session，背压期间不改变会话选择，不交叉拼接不同会话的数据报。每个 session 的网络输出先进入两项全寄存 FIFO，支持连续每拍写入和读出；帧长边带在该帧首个输入拍锁存，后续拍保持一致。当前帧末拍被接受时，仲裁器按各 FIFO 的下一拍占用预选下一会话，已有后续数据时可直接衔接新帧。
- 默认 `NUM_BANKS=4`，RX/TX 各有一组全局动态多 bank payload RAM。任意 session 可获得任意 bank 的空闲槽，不绑定 session 地址区间。
- 每 bank 独立执行读写轮询仲裁，一拍可并行服务多个 session。写路径缓存当前本地槽对应的物理槽，读路径把物理槽、偏移和字节数锁入每会话两项请求 FIFO，再参与 bank 仲裁；接收信用按下一拍占用寄存，`mem_read_ready` 只由当前读槽的寄存映射缓存、槽号命中和寄存信用产生，不经过当拍 bank grant 组合回传。读写授权字段先经三级低扇出 bank 寄存器，再经一级子 bank 分发寄存器驱动 RAM；前两级 `max_fanout=16`、后两级 `max_fanout=8`，从而分离映射、仲裁和 BRAM 地址路径并缩短高扇出布线。每个大 bank 在容量允许时拆为 4 个子 bank；原始 BRAM 返回先经子 bank 本地寄存器，再经 bank 选择和会话输出寄存器，短读清零移到会话输出末级，`mem_read_response_valid` 通过独立移位管线与实际返回数据同拍。空闲槽搜索在后台执行，依次经过空闲位采样、候选编码和结果提交三个寄存阶段，并预取一项空闲物理槽。写请求先寄存再仲裁；仅当请求仍有效时才消费预取候选，当拍提交写缓存和已用计数，下一拍提交 `pool_used` 与读映射。后续搜索与映射提交并行，满池扫描会回绕以发现之后释放的槽。`mem_read_ready` 表示请求缓冲可接受新命令，消费端只有真实响应到达才弹出有序元数据并写入输出 FIFO。pending/回收使新映射无效，回收扫描先寄存本地槽和物理槽，下一拍再提交释放；新分配在映射寄存后的下一拍才参与读请求，禁止返回旧槽数据。每个 reader 的非零读命令先进入本地两项 FIFO；零长度段在显式响应模式下等待早期读全部完成，避免与 RAM 响应竞争。
- 独立 `kcp_session` 的四个 RAM ready 输入固定为 1，保持原有单会话时序；stack 内由 bank 仲裁器驱动。
- stack 接受某会话的 RESET 前，若该会话已被 TX 仲裁器选中，会先让当前网络帧完整排空，并暂停选择该会话的新帧；输出 FIFO 保留到 RESET 握手时才清空。RESET 请求期间收到的该会话 RX 残帧直接排空。关闭会话会释放其 TX 选择，集成方需按外部事务中止规则处理被关闭会话的未完成帧。

`RX_POOL_SLOTS/TX_POOL_SLOTS` 分别设置两个全局物理池容量，独立于每会话的 `RCV_SLOTS/SND_SLOTS` 元数据容量。分配器返回全局物理槽，session 保存本地 SN 槽到物理槽的映射：

```text
bank_id   = global_slot % NUM_BANKS
bank_slot = global_slot / NUM_BANKS
local SN slot -> {bank_id, bank_slot}
```

载荷数据存放在各子 bank 的 Block RAM 中。`local SN slot -> physical_slot` 映射表由 Vivado 推断为小型多读 LUTRAM，供读映射缓存、写缓存和回收扫描并行访问；`map_valid` 和 `release_pending` 使用寄存器。资源报告分别统计 Block RAM 与 Distributed RAM。

分配请求先锁存一个 RR 获胜 session/local slot，每拍最多扫描 8 个物理槽，组内平衡优先树选择首个空闲槽，未找到则继续下一组，扫完整池未找到后回到 idle 重试。该有界 FSM 保留 rotating first-free 顺序，空闲池首次命中增加一拍控制延迟；仲裁请求和 grant 使用打包向量。分配提交后的下一空闲指针在独立拍更新，该拍阻止新分配，避免扫描优先编码直接驱动 `alloc_ptr` 的长组合路径。TX 元数据被 ACK/UNA 退休、RX 元数据被应用释放或坏包回滚后，对应映射先进入 `release_pending`；每个 session 每拍回收一个 pending 槽，回收完成前禁止该旧映射的新读写，RESET/关闭会话也通过同一机制最终回收全部映射。信用在回收完成前保持保守占用。仿真检查两轮流量后 `pool_used=0`，并在 2/4/8 bank 配置下检查所有 bank 都被使用及同拍并行授权。

为保证 RX 已通告窗口始终有物理容量，集成配置必须满足：

```text
Σ min(RCV_SLOTS, 2 * cfg_rcv_wnd) <= RX_POOL_SLOTS
Σ cfg_snd_wnd <= TX_POOL_SLOTS              // TX 全配置窗口无分配停滞的保证条件
```

RX 每 session 的物理信用为 `min(RCV_SLOTS, 2*cfg_rcv_wnd)`，因为官方 KCP 的已交付队列与乱序重排缓存可以各占用一个接收窗口。默认 `cfg_rcv_wnd<=RCV_SLOTS/2` 时，`NUM_SESSIONS*RCV_SLOTS` 的默认 RX 池正好满足该保证。池容量可以小于所有 session 元数据槽数之和，但不能小于上述实际信用总和。stack 要求 MSS 为 8 的倍数，bank 数为 2 的幂且池容量能被 bank 数整除。`NUM_BANKS=0` 为静态分区对照路径；当前主实现和回归使用动态池。

可运行工程为 `build/kcp_stack_sim_prj/kcp_stack_sim.xpr`，由 `scripts/create_stack_sim_prj.tcl` 生成；默认仿真顶层 `tb/interop/kcp_stack_interop_tb.sv` 固定四个 message session，通过 `model/kcp_stack_dpi.c` 为每个 session 连接独立的官方 `ikcp.c` 实例，执行四路并发双向消息互通、逐字节数据比对、ACK 收敛和动态池释放检查。使用 `scripts/create_stack_sim_prj.tcl -tclargs -run` 创建并运行时，脚本自动调用 `xsc` 构建 DPI 库，成功标志为 `KCP_STACK_INTEROP_PASS sessions=4`。TB 默认在共享网络边界逐段解码并打印双向 `KCP_PKT` 日志，包含方向、session、数据报长度、段索引、conv、PUSH/ACK/WASK/WINS、frg、wnd、ts、sn、una 和 len；在 XSim 选项中添加 `-testplusarg KCP_PKT_QUIET` 可关闭打印。工程同时保留 `tb/stack/kcp_stack_demo_tb.sv` 的纯 SystemVerilog 四会话 stream 闭环、两轮分配/回收及多 bank 并行检查，可将其设为 `sim_1` 顶层，成功标志为 `KCP_STACK_SIM_PASS sessions=4`。

## 统一双向核心 `kcp_session`

`kcp_session` 是单会话、消息/字节流双模式、64 位数据通路的双向 KCP 核心。默认 `RCV_SLOTS=2048`、`SND_SLOTS=1024`、`MTU=1400`、`MSS=MTU-24=1376`；槽数必须为 2 的幂，运行时接收窗口不超过 `RCV_SLOTS/2`。`RX_ACK_DEPTH/RX_EVENT_DEPTH/RX_PENDING_DEPTH` 默认按 MTU 自动取不小于 `ceil(MTU/24)` 的最小 2 次幂且至少为 64。`MEM_READ_LATENCY` 默认 1（固定一拍读延迟）；0 表示使用 `rx/tx_mem_read_response_valid` 显式响应；大于 1 按固定拍数返回。核心实现消息分片或 stream 组包、SN 分配、本地/远端发送窗口、ACK/UNA 退休、RTT/RTO、超时和快速重传、接收查重/重排、消息重组或保序段交付、ACK 聚合及零窗口探测。

| 接口组 | 主要信号 | 约定 |
|---|---|---|
| 时钟复位 | `clk/rst` | 单时钟、同步高有效复位 |
| 会话控制 | `session_enable/session_active` | 低电平持续复位本地会话并门控外部流握手；重新拉高后从全新会话开始 |
| 重连接 | `session_reconnect_valid/session_reconnect_ready/cfg_reconnect_mode` | 每次 valid/ready 握手执行一次；mode 0 清除重建，mode 1 保留会话并重发未确认段 |
| 会话配置 | `cfg_conv/cfg_snd_wnd/cfg_rcv_wnd` | 会话空闲时修改；`cfg_conv` 匹配本端和对端线格式 |
| 应用模式 | `cfg_stream` | 0 消息模式，1 字节流模式；会话关闭时采样，会话期间及 RESUME 保持稳定 |
| 重传配置 | `cfg_nodelay/cfg_fastresend/cfg_fastlimit/cfg_dead_link/cfg_interval_ms/cfg_min_rto_ms/cfg_nocwnd` | 含义与官方 KCP 对应；`cfg_nocwnd=0` 启用 normal 拥塞控制，1 禁用 |
| 保活配置 | `cfg_keepalive_interval_ms/cfg_keepalive_timeout_ms` | 会话空闲时修改；interval 为 0 关闭保活及对应超时，timeout 为 0 只探测不判接收超时 |
| 虚拟时间 | `current_ms` | 外部提供单调模 32 位毫秒时间，用于时间戳、重传和保活 |
| RX 初始序号 | `cfg_rcv_nxt_valid/cfg_rcv_nxt` | 仅在 RX 空闲且接收队列为空时装载；调用方以 `busy=0`、`queued_count=0`、`slot_count=0` 确认，正常从 0 开始 |
| 应用 TX 描述符 | `s_msg_valid/s_msg_ready/s_msg_length` | 消息模式先提交一条消息长度，0 到 `127*MSS` 字节；stream 模式不使用 |
| 应用 TX 数据 | `s_tx_axis_*` | 消息模式输入恰好描述符长度；stream 模式以 `tlast` 封闭当前部分段 |
| 应用 RX 描述符 | `m_msg_valid/m_msg_ready/m_msg_length/m_msg_fragments` | 消息模式完整消息收齐后输出，背压时保持稳定；stream 模式不使用 |
| 应用 RX 数据 | `m_rx_axis_*` | 消息模式输出完整消息；stream 模式按保序段输出，均支持任意应用背压 |
| 网络 RX | `s_udp_axis_*` | 一个完整 UDP 载荷数据报；`tuser` 指示外围接收错误 |
| 网络 TX | `m_udp_axis_*`、`m_udp_axis_frame_len` | 一个完整 KCP 数据报；PUSH 每段一个数据报，ACK 可聚合至多 `floor(MTU/24)` 段；`m_udp_axis_frame_len` 在每帧首拍给出帧长 |
| 状态 | `snd_una/snd_nxt/rcv_nxt/rmt_wnd/rcv_wnd/cwnd/ssthresh/inflight_count/queued_count/slot_count/peer_seen/last_rx_ms` | 用户态软件或 RTL 可轮询可靠传输、窗口、拥塞进度和对端活动 |
| 动态池元数据 | `rx_slot_allocated/tx_slot_valid` | 每本地槽 1 bit；stack 用于回收全局物理槽，独立集成可悬空 |
| 统计/错误 | `stat_*`、`error_valid/error_code/error_sticky/dead_link/keepalive_dead_link/busy` | 错误脉冲与粘滞状态分开；复位或关闭会话清除会话状态 |

协议状态、统计和错误输出在 `kcp_session` 边界统一经过一级寄存器，内部事件发生后下一拍更新外部读值；`error_valid` 仍保持单拍脉冲，`error_code` 与其对齐。`session_active/session_reconnect_ready` 是实时控制信号，不经过该状态寄存器级。RX/TX 内部控制仍使用未延迟的实时状态，顶层状态寄存器只用于外部观察。

### 接口 SVA 调试

`rtl/common/kcp_axis_sva.sv` 提供 AXI-Stream 和普通 valid/ready 握手检查，覆盖控制信号未知态、valid 有效时的载荷未知态、停顿期间 valid/载荷稳定性、连续低位 `tkeep`、非末拍全 1 `tkeep`、`tuser` 和帧长边带。`kcp_session` 的应用 TX/RX、网络 TX/RX 和消息描述符接口均已接入。

定义 `KCP_ENABLE_SVA` 后启用断言；`scripts/xsim_interop.sh` 默认定义该宏。其他仿真器需要同时加入 `rtl/common/kcp_axis_sva.sv` 并定义该宏。`tvalid=0` 时不检查数据载荷是否未知，因此复位后未初始化 FIFO 造成的空闲 X 不会误报；`tvalid=1` 时出现未知态或停顿中载荷变化会立即报错。

`session_enable` 是本地会话的关闭和重开控制，不产生非标准的 FIN/CLOSE 线报文，也不代替双方的应用层关闭协调。`session_active=0` 时核心边界不接收或发起流握手，内部序号、队列、错误和失连状态在时钟上升沿复位。多会话系统按会话例化独立 `kcp_session`，每个实例保存一套协议状态。

### 重连接与缓存策略

`kcp_pkg` 提供 `KCP_RECONNECT_RESET=0` 和 `KCP_RECONNECT_RESUME=1`。请求方保持 `session_reconnect_valid=1` 且 mode 稳定，直到 `session_reconnect_ready=1` 的时钟上升沿完成握手；每次握手执行一次重连接。`session_enable=0` 始终强制执行完整复位，与 mode 无关。

| 场景 | 推荐模式 | 本地缓存和协议状态 |
|---|---|---|
| 对端重启、切换对端、重新协商 conv/SN、无法确认对端状态 | RESET | 清除全部 TX/RX 元数据、SN、队列、统计和错误；旧数据不再发送，从 SN 0 开始 |
| 同一对端、同一 conv，仅链路或 UDP/IP 路径暂时中断，双方会话均保留 | RESUME | 保留 TX/RX SN、未确认 TX 槽、载荷、RX 队列、RTT 和拥塞状态；重新调度所有尚未 ACK 的有效 TX 段 |

独立 `kcp_session` 的 RESET 可以在核心活动时立即复位，多会话 stack 则按上述规则先排出已选中的 TX 帧；集成方负责处理被终止的其他外部事务。RESUME 会等待当前应用分片、网络帧、RX 解析提交及 TX 控制请求到达安全边界，因此未确认槽存在时仍允许握手。已 ACK 的槽不会重发；扫描遇到已退休空洞会跳过。恢复扫描期间暂停新的窗口分配和控制输入，恢复段按首轮发送重新建立 `xmit/fastack/RTO/resendts`，不增加超时或快速重传统计。

RESUME 同时清除重传和保活失连标志，保留统计和 `peer_seen`，并以当前时间重起保活基线。请求完成后 `session_reconnect_ready` 会在恢复发送期间降为 0，下次变为 1 表示重新到达安全边界。若对端已丢失 `rcv_nxt` 或接收槽状态，应选择 RESET；继续使用 RESUME 可能使旧 SN 被对端丢弃。

两种模式都不会逐字节擦除外部载荷 RAM。RESET 通过使元数据和槽标签失效完成逻辑丢弃；如需物理清零，由外部 RAM 控制器另行执行。

保活复用标准 KCP `WASK/WINS`，可直接与原版 KCP 对端互通。`cfg_keepalive_interval_ms!=0` 后，以当前时间为初始基线；距最近接收段和最近探测均达到 interval 时发送一个 WASK，下游背压期间保持帧稳定。每个成功提交并进入 TX 控制路径的有效 PUSH/ACK/WASK/WINS 段刷新 `last_rx_ms` 并置位 `peer_seen`。保活仍要求 `current_ms` 持续推进，interval/timeout 必须小于 `2^31` ms，通常配置 timeout 大于 interval。

启用保活且 timeout 非零时，距 `last_rx_ms` 达到 timeout 将粘滞置位 `keepalive_dead_link`，即使没有未确认 PUSH 也能发现对端消失。`dead_link = 原有重传失连 || keepalive_dead_link`；后续接收活动会刷新时间，但两种失连状态均需复位或重开会话清除。核心只上报失连，不自动重连。

`tx_msg_done` 表示最后分片已被发送窗口接受，应用输入缓冲区可以复用；它不是对端 ACK。`rx_msg_done` 表示一条完整消息的数据和全部外部槽均已交付/释放。纯 RTL 系统直接连接上述流接口即可，无需软件协议栈。

应用 TX 流的 `tkeep/tlast` 与描述符长度不一致时，当前消息可能已有前序分片发出，因此按会话级错误处理：`error_sticky` 置位，停止新描述符和新发送请求，未激活的错误分片不得发出；已经激活的输出允许结束，软件或集成层复位会话后恢复。`error_sticky` 合并 RX 和 TX 的粘滞错误。

### Stream 应用模式

`cfg_stream=1` 选择官方 KCP `stream=1` 对应的应用字节序语义，线上仍使用相同的 24 字节 KCP 头，所有 TX PUSH 的 `frg=0`。`cfg_stream` 在 `session_enable=0` 或 RESET 时采样；会话活动期间修改输入不会改变当前模式，RESUME 保持原模式。

- TX 不需要总长度描述符，`s_msg_ready=0`。输入满一个内部段或遇到 `tlast` 时封闭当前段；`tlast` 是本地提交/flush 边界，不形成线上应用消息边界。
- 内部采用两个段缓冲，组包与发送窗口载荷写入可以并行。缓冲占满时通过 `s_tx_axis_tready` 背压；非末拍仍必须 `tkeep=8'hff`，末拍使用非零连续低位 `tkeep`。
- 组包要求 `MSS>=8`，内部满段长度取 `floor(MSS/8)*8`，因此非 8 倍数的 MSS 会使用略短但合法的段。非法输入以 TX error 2 报告；MSS 过小的 stream 输入以 TX error 1 报告。
- RX 不输出消息描述符，`m_msg_valid=0`。当前数据报提交且 SN 连续后即可输出段载荷，无需等待其他段或原始发送块；`m_rx_axis_tlast` 只标记当前 KCP 段结束。
- 应用把 RX 数据块拼接为字节流，并通过固定长度、长度前缀或自定义帧头恢复自己的消息边界。零长度段不产生数据拍，但仍会释放槽位。
- RESUME 请求会暂停新 TX 输入、封闭并排空已接受的部分段，然后到达安全边界；未确认段沿用原有重发流程。RESET 丢弃本地组包状态。

首版 stream 组包不跨输入 `tlast` 追加合并段。官方 C 可以在发送队列中合并多次 `ikcp_send()`，两边 UDP 分段和接收块边界允许不同；互通判据是可靠、有序、无重复的字节序列，而不是每次 `recv` 的块长一致。

### 外部载荷 RAM

- RX 写接口为 `rx_payload_write/slot/offset/data/keep/last/write_ready`，TX 写接口为 `tx_payload_write/*`。写请求在 `write && write_ready` 时被接受；受阻时保持请求和字段。`offset` 是槽内字节偏移，未使能字节保持不变。
- RX 读接口为 `rx_mem_read_valid/slot/offset/bytes/read_ready` 和 `rx_mem_read_data`，TX 读接口为 `tx_mem_read_*`。读请求在 `valid && read_ready` 时接受。`MEM_READ_LATENCY=1` 时返回数据在下一拍有效；大于 1 时由消费端按相同固定拍数返回；等于 0 时由外部存储提供 `rx/tx_mem_read_response_valid`，响应脉冲与数据同拍有效，stack 动态池使用该模式。最后不足 8 字节时，内置 payload RAM 将未请求字节清零，应用只消费 `tkeep` 使能的字节。原始 RAM 数据直接读入输出寄存器，读字节数同拍寄存，短读清零在寄存器后组合完成，避免掩码阻止 BRAM 推断。独立 RAM 将 ready 固定为 1，共享 RAM 由输入缓冲和仲裁器驱动。
- 槽号分别为 SN 模 `RCV_SLOTS/SND_SLOTS`，每个槽必须按至少 `MSS` 字节分配。已交付未释放或未 ACK 的槽不会被新流量覆盖。
- TX/RX RAM 可以独立实现，也可由集成层做多端口复用，但必须保持上述每拍读写语义。
- 每方向都需要一拍网络写入和一拍应用读出能力。RX/TX 各保留两项读命令 FIFO，以及按读路径配置的输出预取缓冲：固定一拍延迟使用三项，显式响应模式使用十六项；输出 FIFO 与全部在途读共享信用，同拍输出可释放一项信用；信用按读接受与释放事件分类更新，不在控制路径中串联多级占用加减运算。游标在本地命令入队时推进，外部接受先写入小组接收寄存器，下一拍进入有序元数据队列，固定延迟或真实响应到达后才弹出元数据。命令始终先进入本地队列，显式响应模式的空输出 FIFO 可直通，背压时落入输出队列。应用持续就绪且 RAM 持续授权时可连续输出 64 bit。可变延迟存储必须提供响应 valid，或先落入满足固定时序的暂存 RAM。
- 槽位采用 SN 低位直接映射并保存完整 SN 标签。合法窗口约束已经排除同槽冲突，因此无需为顺序 SN 窗口增加全相联 CAM 的查找面积；配置必须满足 `cfg_snd_wnd <= SND_SLOTS`、`cfg_rcv_wnd <= RCV_SLOTS/2`。

### 巨帧配置

`kcp_session` 通过 MTU 参数支持巨帧，MSS 默认自动等于 `MTU-24`。9000 字节 KCP/UDP 载荷的配置为：

```systemverilog
kcp_session #(
    .RCV_SLOTS(256),
    .SND_SLOTS(128),
    .MTU(9000)
) core (
    // ...
);
```

此时 `MSS=8976`，`RX_ACK_DEPTH/RX_EVENT_DEPTH/RX_PENDING_DEPTH` 均自动为 512，TX 每个 ACK 数据报最多聚合 375 个 ACK。每个外部载荷槽需分配至少 8976 字节；若保留默认 2048 RX/1024 TX 槽，两个方向的载荷 RAM 合计约 26.30 MiB，应同时缩小槽数或重新评审存储和带宽。

这里的 9000 是 UDP 载荷长度，不含 UDP/IP/以太网头；无 VLAN 时对应线上 MAC 帧（含 FCS）为 9046 字节。UDP/IP/MAC/PHY、用户态软件和对端必须允许相应帧长。`verilog-ethernet` 的 `UDP_CHECKSUM_PAYLOAD_FIFO_DEPTH` 在 64 位接口下以拍计，默认 2048 拍即 16384 字节，可覆盖该配置；其他 MTU 按至少 `ceil(MTU/8)` 拍核查。当前巨帧功能回归覆盖 9000 MTU，尚未完成巨帧板级 P&R、实板互通和长稳。

### 发送、重传和零窗口

`cfg_nocwnd=1` 时发送窗口取 `min(cfg_snd_wnd,rmt_wnd)`；`cfg_nocwnd=0` 时再取 `cwnd`，并按官方 normal 算法执行 ACK 增长、快速重传和超时退让。拥塞避免使用多拍迭代除法，计算期间反压后续输入事件，已开始的网络发送继续；同一重传扫描轮次的实际 fast/RTO 首拍聚合后提交，轮次启动事件先寄存并低扇出分发，已取消的快照不会开启轮次；多个 RTO 共用本轮 `prior_cwnd`，`lost` 优先于 fast，待完成的 CA 先于本轮 RTO 退让。窗口满时反压新的分片。所有合法输入段（包括 PUSH）的 `wnd/UNA` 都按原顺序送入 TX，ACK 和 UNA 按模 32 位 SN 退休槽位；在输出中的槽收到 ACK 时先标记并按序推进逻辑 `snd_una`/窗口信用，帧结束后再释放物理槽和完整 SN 标签，既避免 RX 控制完成与网络输出形成等待环，也防止旧帧载荷存储被提前复用。首次发送、RTO 超时及保守 fastack 共用一套外部载荷读取和段编码路径。

RX dispatch 与 TX window 之间有一项控制事件弹性缓冲，ACK/UNA/WND 先锁存再更新 TX 状态；缓冲支持同拍消费旧事件和接收新事件。window 在最后一个缓冲事件未离开时先处理该事件，`packet_done` 只在其消费后握手，避免完成信号阻塞最后事件。首发/重传扫描最多锁存两项扫描快照及各自标签命中位，游标只在队列有空间且满足原有请求背压边界时推进；队首结合生成时记录的 busy/acked、RTO 超时、fastack 和 fastlimit 命中位以及后续 ACK/UNA/替换取消事件重验证后进入 queued，原因优先级保持首发/RESUME、RTO、FAST 的顺序；同拍装载请求对应的槽也会标记新快照取消，避免环绕时重复使用同一物理槽；槽标签只能在新分配时改变，而新分配前 valid 必须为 0，因此无需在重验证路径再次读取完整标签。快照的槽已失效或已 ACK 时直接丢弃，避免旧段重发。TX 最多保持一个 active 请求和一个 queued 请求，在当前帧输出时预取下一请求。对应 DATA 首拍被 `m_udp_axis_*` 实际接受时，锁存 SN、原因、当前 RTO 和 `current_ms` 快照，下一拍计算并写回 `ts/xmit/resendts`；重传统计及 dead-link 以真实首拍为准，内部排队和下游背压不推进重传时钟。active 请求的元数据写回拍暂缓接收新的片段分配，使各元数据数组保持每拍单写；首发拍允许独立空闲槽分配，当前分配槽的空闲状态每拍预取，避免 `slot_valid` 查表直接驱动 `s_seg_ready`；active 槽仍由 valid 防止复用；段描述符接受后由 `admit_pending` 在下一拍提交 `slot_valid/slot_ready/slot_acked/slot_sn/slot_frg/slot_len`，pending 期间暂停新分配和头部退休，`ts/xmit/rto/resendts` 等独立元数据仍按原单写优先级在接收拍初始化；queued 输出请求不受影响。queued 请求在 ACK/UNA 后以 `m_req_cancel` 完成一次合法握手，encoder 接收取消但不启动帧；直接 ACK 已计账或已越过 UNA 的物理槽立即释放，尚未被 UNA 计账的取消槽保留到扫描完成；取消 queued 请求不会清除另一个 active 请求，若同拍 active done 则正常完成。已经转为 active 的请求允许以重复帧完成，接收端负责查重，重传统计按真实首拍记录。UNA 扫描会消费已保存的 deferred ACK，避免 done/cancel 同拍漏计或重复计数；重传扫描回绕时，若 UNA 已越过本轮 origin，本轮也会结束，不会因全部请求取消而永久保持 busy。槽 busy 使用与 queued/active 请求同步更新的逐槽寄存位图，避免请求槽号向全部元数据槽广播比较；槽号为 SN 低位，输入 ACK 和扫描标签比较只检查高位，二者共同保证完整 SN 匹配；UNA/deferred ACK 释放则由头指针、已验证的 pending 状态和合法窗口约束确定槽身份，不再重复读取标签。直接 ACK、UNA 和 deferred ACK 的物理释放采用分级 one-hot 流水：接受事件时生成目标槽掩码，以每 8 槽一组并行采样编码器占用状态，下一级合并本地采样与目标掩码后直接提交 `slot_valid/slot_acked`，不增加额外的释放等待拍，不再让宽 busy 查表直接驱动所有槽的写译码；非忙释放必须在提交拍完成，忙槽直到 done/cancel 才释放，UNA 计账识别挂起释放，禁止重复计账、重复释放和过早重发。带前进 UNA 的 ACK 交给 UNA/deferred ACK 顺序计账，不提前设置 ACK flag，重复 active ACK 不重复计数。头部空洞的退休判断先寄存，pending 期间暂停新输入和分配，只在 IDLE 提交，UNA/FAST 状态独立按序推进。当前及待处理 ACK 都会阻止对应 queued 请求或新扫描快照，避免重复发射。同拍取消、完成和扫描互斥直接比较输入 SN 与对应请求的完整 SN，标签命中已在各请求的现有状态中保证，不再把网络 SN 索引的宽槽查表串入这些写使能路径。

`rmt_wnd=0` 时停止 PUSH，按官方 5000ms 初始探测、1.5 倍退避和 120000ms 上限发送 WASK。收到 WASK 时回复 WINS；本地 `rcv_wnd` 从零恢复时主动发送 WINS。ACK、PUSH、窗口控制三类数据报在输出端整帧仲裁，不在背压中切换数据源。ACK 数据报的段数在数据报开始时由已提交未读 ACK 数量（`kcp_rx_core` 的 `m_ack_pending`）快照决定并钳制在单报上限内，此后到达的 ACK 留给下一数据报；数据报帧长边带等于 `24×段数`。

## RX 段解析器

`kcp_rx_parser` 是纯流式语法解析模块：

- 输入为一个 UDP 载荷数据报，不进行跨数据报拼接；
- 输出一个段头握手，随后输出该段的 0..N 个载荷拍；零长度段只有段头；
- 支持一个数据报内多个段，后续段头可以位于任意字节偏移；
- 段头字段按 KCP 小端格式解码；
- 完成条件先登记一拍，再输出 `packet_done`、`packet_error` 和错误码；该流水级只增加数据报提交延迟，不改变载荷拍或段头握手；
- 中止去重状态保持到完成拍结束，避免等待期间重复生成完成事件；
- 输出事件在数据报完整校验前均为临时事件，RX 控制器负责缓存和最终提交；dispatch 和 reorder 使用统一的 parser/reorder 错误决策，同一坏数据报中的控制事件、ACK 和临时槽一起回滚；
- 首段之前不足 24 字节、错误 `conv`、未知命令、载荷长度越界和提前结束均报告错误；
- EVENT/ACK/PENDING 队列无法接收当前段时，注册一拍的中止请求丢弃该数据报剩余部分并以资源错误码 6 结束，同一中止只产生一次完成事件，不能等待队列提交形成死锁；下一数据报可重新接收；
- 已有完整段之后不足 24 字节的尾部按官方 C 行为忽略；
- 控制段的非零载荷按长度跳过，保持官方输入行为。

段头输出字段：`conv/cmd/frg/wnd/ts/sn/una/len`。载荷输出与最近一次已接受段头关联，同一时间最多存在一个未完成的段。

dispatch 入口有一项段头缓冲，parser 的段头 ready 不再组合依赖 reorder 的查重 ready。PUSH 的 `frg/ts/sn/len` 必须使用该缓冲输出，不能回接 parser 的后续段头。当前只允许一个数据报在途，parser 在前一包提交和重放完成前暂停新数据报输入，避免完成事件跨包重叠。`packet_commit` 在当前数据报最后一个缓冲段头已进入 reorder/event 队列后的下一拍产生，同时驱动 TX 重放和 reorder 提交；`packet_commit_error` 与该数据报绑定，后一个坏包不能回滚前一个有效包。parser 的原始 `packet_done` 可提前挂起，坏包在统一提交点回滚。若正常 parser 完成后才发生资源 abort，dispatch 先执行一次回滚，并把该中止随后产生的唯一错误完成作为 `packet_discard` 修正事件消费，不再二次提交；从任一 parser `packet_done` 当拍起暂停下一数据报进入，防止前后包状态重叠。EVENT 重放采用同步预取，首个事件在提交后额外等待一拍，连续消费时每拍一项，背压期间输出保持稳定。

PUSH 载荷在 parser 与 reorder 之间经过两项弹性 FIFO，输入 ready 仅取决于已注册 FIFO 计数和 abort，动态 RAM ready 仅控制 FIFO 输出，持续背压下每拍可 push/pop 一项。重排器出口另有一项弹性写寄存器，外部 ready 时支持同拍弹出旧拍和写入新拍，背压期间保持写有效及 data/keep/last/slot/offset 稳定，待写拍计入 busy；提交/回滚扫描等待最后一个写拍被 RAM 接受后才改变槽状态。原始 parser 完成先进入完成队列，最后一个 PUSH 拍被 reorder 接受后才交给 dispatch，FIFO/完成队列非空时阻止下一数据报进入。正常完成前的 abort 取消普通完成并仅保留错误完成；正常完成已入 dispatch 后的 abort 使用一次早回滚和一次 `packet_discard` 修正，禁止非空 FIFO 提交。completion 已排队时，dispatch 先让完成项出队，再允许对应 PUSH valid 请求重排资源；独立的 `completion_pending_reg` 与完成队列计数同步更新，避免计数比较串入 parser 暂停和资源中止路径。该门控只依赖已寄存的队列状态，不改变 parser 完成脉冲当拍的错误归属；PUSH valid 不再重复引用同义的 `packet_done`，从而切断完成出队、资源中止与 PUSH valid 之间的组合环。FIFO 与 completion 均计入 busy 和 RESUME 安全边界。message/stream 的释放事件先在 `kcp_rx_core` 边界寄存，下一拍再交给重排器完成状态回收，切断读指针、槽号存储和模式选择到重排状态寄存器的组合长路径。重排器的 `s_seg_ready` 只由寄存状态和资源条件决定，不依赖 `s_seg_valid`；传输仍严格发生在 `valid && ready`，避免 valid/ready 组合环。ACK/PENDING 资源阻塞在段分类阶段寄存，ACK 同拍消费、数据报回滚和槽同拍释放均纳入判断，指针差值不再进入 parser 中止组合路径。

## TX 消息分片器

`kcp_tx_message` 提供面向应用的消息入口：先以 `s_msg_valid/ready + s_msg_length` 提交长度，再从 `s_axis_*` 输入恰好该长度的消息。模块按固定参数 `MSS` 分段，通过 `m_seg_valid/ready + m_seg_frg/len` 和 `m_payload_axis_*` 交给发送窗口。

- 消息模式支持 0 长度和最多 127 段，超长消息以 `error_valid/error_code=1` 拒绝；
- 非末载荷拍必须全 `tkeep`，应用 `tlast` 只能出现在整条消息末尾；格式错误以 `error_code=2` 和 `error_sticky` 报告会话级错误，同拍 `payload_abort` 通知发送窗口撤销未激活的错误分片，复位后恢复。非法输入拍即使下游 RAM `ready=0` 也会立即报错并停止会话，不等待该非法拍被接受；
- `msg_done` 表示最后一个片段已被下游接受，应用缓冲区可在该事件后复用；格式错误的消息不产生 `msg_done`。分片长度和消息剩余量在段描述符握手时更新，载荷末拍只关闭当前段，避免 RAM 仲裁 ready 驱动宽计数器的使能路径；
- 分片器不分配 SN，也不负责 ACK 或重传，这些状态由发送窗口管理。

## TX Stream 组包器

`kcp_tx_stream` 接收无总长度描述符的 64 位应用流，以两个内部段缓冲形成 `frg=0` 的段描述符和载荷流。满段或输入 `tlast` 封闭当前段，满段长度不超过 MSS 且为 8 的倍数；另一缓冲可继续接收应用数据。所有输入格式错误在段进入发送窗口前检测并报告粘滞错误。

`flush` 用于 RESUME 安全边界：停止新输入并封闭当前非空部分段，已接受字节全部进入发送窗口后 `busy=0`。该前端不分配 SN，也不改变 ACK、重传或拥塞控制状态。

## TX 段编码器

`kcp_tx_segment` 接收一组段头字段和对应的 64bit 载荷流，输出一个仅含该段的完整 KCP/UDP 载荷数据报。24 字节头固定为三拍，载荷随后输出。

- 段头接受后锁存，输出背压时保持所有字段稳定；
- 正常载荷长度必须与 `s_hdr_len` 一致；零长度段不接收载荷；
- 非末拍必须全 `tkeep`，末拍按剩余字节数设置连续低位 `tkeep`；
- 载荷提前结束、长度不符或 `tkeep/tlast` 非法时，以 `tuser=1` 结束当前帧并置位 `frame_error`；
- `frame_done` 是输出帧结束后的单拍脉冲，`frame_error` 仅与该脉冲联合有效；`frame_start` 在 HEADER 首拍被下游接受时有效，供 TX 窗口按真实网络首拍锁存发送时间和重传快照；
- 当前模块每个 PUSH 段生成一个数据报；ACK 由独立聚合器组成多段数据报，窗口控制帧与上述两类整帧仲裁。

## TX 应用载荷写入

TX window 的应用载荷先进入三项弹性 FIFO，应用 `s_payload_axis_tready` 仅由已注册占用数决定，支持同拍 push/pop 持续满速；`m_payload_write` 由 FIFO 输出驱动，外部 RAM ready 只控制出队。段描述符在 FIFO 排空前不能切换，最后载荷拍被 RAM 接受后先形成完成 pending，下一拍提交 `slot_ready`；扫描将 pending 视同已就绪，保持首发和重传调度节拍。`m_payload_write` 附带槽号、段内字节偏移、64 位数据、字节使能和末拍标志。

## RX 接收重排器

`kcp_rx_reorder` 接收命令分发器筛选后的 PUSH 段，负责接收窗口检查、ACK 事件排队、乱序缓存和连续段交付。载荷存储在模块外部，本模块只保存元数据；`RCV_SLOTS` 必须为 2 的幂，运行时 `cfg_rcv_wnd <= RCV_SLOTS/2`。

- `s_seg_valid/ready` 接收 `sn/ts/frg` 和完整 32 位 `len`，随后的 `s_payload_axis_*` 严格对应该段；零长度段没有载荷拍。只有合法分配槽的载荷长度截存为 16 位，异常超长输入使用完整长度排空并回滚，不能与 parser 的长度状态分裂。一个数据报的所有段都接受后，控制层用 `packet_done/packet_error` 提交或回滚临时事件。
- 默认 64 项 EVENT/ACK/PENDING 深度覆盖 MTU=1400 时最多 58 个零长度段。`kcp_session` 根据 MTU 自动推导这三项深度，9000 MTU 时为 512；显式覆盖参数时仍不得小于 `ceil(MTU/24)`，否则 elaboration 报错。直接例化 `kcp_rx_core` 时需按最大数据报段数配置这些队列；队列不足时按上述资源错误排空数据报，不接收超出容量的下一项后自锁。
- `sn < rcv_nxt+cfg_rcv_wnd` 的 PUSH 均登记 ACK，包括旧重复段；`sn >= rcv_nxt+cfg_rcv_wnd` 的段不登记 ACK，也不占用槽位。比较使用模 32 位差值。
- 格式错误拍可以写入本数据报的 pending 槽，但该数据报随后必定回滚，错误载荷不会作为有效数据提交；写请求仍遵守外部 RAM ready 握手。
- 新段的槽号为 `sn mod RCV_SLOTS`，槽内保存完整 SN 标签。槽状态为 FREE、PENDING、READY、APP；只有 PENDING 可写入新载荷，提交后变为 READY，交付后变为 APP，应用通过 `release_valid/release_slot` 归还载荷槽。
- `m_ack_valid/ready` 输出已提交数据报的 `(sn,ts)`；ACK FIFO 满时反压输入段，不静默丢弃。ACK 存储采用同步预取输出，首个 ACK 额外等待一拍，连续消费时每拍一项，背压期间输出稳定。`m_seg_valid/ready` 只按 `rcv_nxt` 顺序输出 READY 段，每拍最多交付一段；交付增加连续队列占用，释放槽位后减少。
- `rcv_wnd = max(cfg_rcv_wnd-queued_count, 0)`，`rcv_nxt` 只在连续段交付时前进。应用未释放的段仍占物理槽和连续队列信用，避免背压时覆盖载荷。
- 坏数据报回滚其全部临时 ACK 和 PENDING 槽；合法段在坏包之前到达也不会提前交付。提交/回滚逐拍处理临时槽，期间反压下一段输入。
- `MAX_PAYLOAD_BYTES` 限定每个槽的载荷容量，超长段或槽标签冲突会使整个数据报回滚并报告 `error_valid/error_code`，不会覆盖有效槽。载荷 RAM 的分配步长必须至少为该参数。
- `cfg_rcv_nxt_valid` 仅在 `config_ready=1` 的空闲会话中装载初始 `rcv_nxt`；窗口参数也只能在会话空闲时修改。正常复位从 SN 0 开始。
- `packet_done` 是单拍脉冲，只能在当前数据报最后一个段头及其载荷均已接受后发出。`packet_ready=1` 表示当前没有载荷拍或提交/回滚扫描；`busy` 还包含当前数据报已经接收段的状态。
- `error_code`：1 为槽载荷超长，2 为新段槽标签冲突，3 为载荷流长度/格式错误，4 为非法槽释放；错误脉冲不替代 `packet_done/packet_error` 的上游坏包指示。
- `queued_count/slot_count/pending_count` 分别表示已交付未释放、全部已分配和当前临时槽数量；`ack_count` 包含已提交及当前数据报预留的 ACK。重复、旧段、窗口外段及内部错误使用独立 32 位计数器。

## RX 消息重组器

`kcp_rx_message` 接收重排器保证连续的段描述符，将完整消息交给应用。模块内部使用有界段描述符 FIFO 和完整消息摘要 FIFO；载荷仍由外部槽 RAM 保存。

- `s_seg_valid/ready` 接收 `frg/slot/len`。只有收齐 `frg` 到 0 的全部片段后才产生 `m_msg_valid/m_msg_ready` 描述符，摘要包含总字节数和片段数。
- 应用先接受消息描述符，再接收恰好 `m_msg_length` 字节的 `m_axis_*`；`msg_done` 在最后一段释放后产生一个时钟脉冲。零长度消息只有描述符，没有 AXI-Stream 数据拍。
- 外部 RAM 使用 `m_mem_read_valid/m_mem_read_ready/slot/offset/bytes` 和 `s_mem_read_data`。固定延迟模式按 `MEM_READ_LATENCY` 返回，显式响应模式由 `s_mem_read_response_valid` 与数据同拍返回。内部两项读命令 FIFO、有序元数据队列和弹性输出缓冲吸收仲裁及下游停顿，应用 `m_axis_tready=1` 且 RAM 持续授权时，同一片段内可以连续每拍传输 8 字节。
- 一个槽的最后一个输出拍被接受后，通过 `release_valid/release_slot` 归还重排器。零长度片段直接释放；只有全部消息数据交付后才完成该消息。
- 首片段允许 `frg=0..126`，后续 `frg` 必须逐拍递减到 0，单条消息最多 127 段。超长片段、片段序号不连续或内部边界错误置位 `error_valid/error_code` 和粘滞错误，停止输入与输出，复位会话后恢复；不得越界写 FIFO 或覆盖槽。
- `SEG_DEPTH` 至少为 128，`MSG_DEPTH` 和 RAM 槽数均为 2 的幂。`MAX_PAYLOAD_BYTES` 必须与重排器一致，段 FIFO 满或消息摘要 FIFO 满时反压输入。与 `kcp_rx_reorder` 直接连接且需要支持 127 分片消息时，`cfg_rcv_wnd >= 127`；官方 KCP 的最小接收窗口 128 可满足该约束。

## RX Stream 交付器

`kcp_rx_stream` 接收同一重排器的保序段描述符，不做 `frg` 消息重组。按读路径配置的预取缓冲从外部槽 RAM 连续读取数据，显式响应模式为十六项，每个段的最后一拍被应用接受后立即释放槽；零长度段通过内部空标记按序释放。输出 `tlast` 表示段末，段 FIFO 满或应用背压会通过现有重排信用限制接收窗口。

## RTT/RTO 估计器

`kcp_rto_estimator` 通过 `ack_valid/ack_ready` 接收 ACK 时间戳样本，配置为 `interval_ms/min_rto_ms`。仅当 `current_ms >= ack_ts` 的模 32 位比较成立时更新。

为满足 7 系列 156.25MHz 时序，样本经过接受、滤波、限幅三拍流程：空闲时接收，随后计算 SRTT/RTTVAR，最后同时提交 SRTT/RTTVAR/RTO。平均约每三拍可接受一个样本；`sample_valid` 表示样本被接受，`update_valid` 表示最终状态已提交。配置在会话空闲时修改。

输出 `srtt_ms/rttval_ms/rto_ms`。复位值为 `srtt=0`、`rttval=0`、`rto=200`。整数截断、首次样本、上下限和 `nodelay` 对应的最小值由配置决定。

## 协议运算包

`kcp_pkg` 定义四命令、24 字节头长、默认参数和模 32 位比较函数。该包只包含常量与可综合函数，不保存状态。
