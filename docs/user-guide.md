# `kcp_session` User Guide

## 1. Introduction

`kcp_session` 是单会话、双向、消息/字节流双模式的 KCP 协议核心，采用 64 位数据通路。核心完成消息分片或 stream 组包、发送窗口、ACK/UNA、重传、RTT/RTO、接收查重与重排、消息重组或保序段交付和窗口探测。

应用侧通过 `cfg_stream` 选择“消息描述符 + AXI-Stream 消息数据”或无总长度描述符的 AXI-Stream 字节块。网络侧传输完整 KCP/UDP 载荷数据报，不包含 UDP/IP/以太网头。两个方向的 payload RAM 位于核心外部。

## 2. Features

- 单条双向 KCP 会话，支持多条应用消息；
- 消息模式 `stream=0`，支持零长度消息和最多 127 个 MSS 分片；
- 字节流模式 `stream=1`，所有 PUSH `frg=0`，按保序段交付，不需要提前知道总长度；
- PUSH、ACK、WASK、WINS 四类命令；
- 一个 UDP 数据报内多个 KCP 段的接收解析；
- SN 分配、UNA/ACK 退休、乱序接收、重复段抑制和保序交付；
- 超时重传、保守快速 ACK、快速重传、RTT/RTO 和失连检测；
- normal 拥塞控制及 `nocwnd=1` 模式；
- 零窗口 WASK/WINS、可选保活、RESET/RESUME 重连接；
- 应用和网络接口背压、有界队列、错误脉冲及粘滞状态。

核心不包含通用多会话连接表、加密、认证、FEC、PMTU 探测或 UDP/IP/MAC/PHY。独立例化多个核心时，每个实例需要独立配置、状态和 payload RAM；固定数量多会话也可使用 `rtl/kcp_stack.sv`，由 stack 按 conv 路由并共享全局动态多 bank RAM。`kcp_stack` 不是按任意五元组动态创建连接的连接表。

## 3. Source Files

按以下顺序编译；`kcp_pkg.sv` 必须先编译：

```text
rtl/common/kcp_pkg.sv              : KCP 常量、模 32 位比较和队列深度函数
rtl/common/kcp_rto_estimator.sv    : RTT/RTO 估计
rtl/rx/kcp_rx_parser.sv            : UDP 载荷中的 KCP 段解析
rtl/rx/kcp_rx_dispatch.sv          : 段头缓冲、控制事件和提交
rtl/rx/kcp_rx_reorder.sv           : 查重、接收窗口、ACK 和乱序重排
rtl/rx/kcp_rx_message.sv           : 完整消息重组
rtl/rx/kcp_rx_stream.sv            : 保序段字节流交付
rtl/rx/kcp_rx_core.sv              : RX 数据通路
rtl/tx/kcp_tx_message.sv           : 应用消息 MSS 分片
rtl/tx/kcp_tx_stream.sv            : 应用字节流组包
rtl/tx/kcp_tx_window.sv            : SN、窗口、ACK/UNA 和重传状态
rtl/tx/kcp_tx_payload.sv           : TX payload 读取
rtl/tx/kcp_tx_segment.sv           : KCP 段编码
rtl/tx/kcp_tx_ack_aggregate.sv     : ACK 聚合
rtl/tx/kcp_tx_probe.sv             : WASK/WINS 控制帧
rtl/tx/kcp_tx_arbiter.sv           : 整帧发送仲裁
rtl/tx/kcp_tx_core.sv              : TX 数据通路
rtl/kcp_session.sv                    : 单会话双向协议顶层
rtl/common/kcp_stack_rr_arbiter.sv    : bank 内轮询仲裁
rtl/common/kcp_stack_ram_pool.sv      : 全局动态多 bank RAM 池
rtl/kcp_stack.sv                      : 多会话与共享 RAM 顶层
```

`rtl/host/kcp_payload_ram.sv` 提供符合接口约定的可选 payload RAM。仿真启用接口断言时，加入 `rtl/common/kcp_axis_sva.sv` 并定义 `KCP_ENABLE_SVA`。

完整整核例化和激励见 `tb/interop/kcp_session_interop_tb.sv`。

## 4. Parameters

| Parameter | Default | Description |
|---|---:|---|
| `RCV_SLOTS` | 2048 | RX payload 槽数，必须为 2 的幂；运行时 `cfg_rcv_wnd <= RCV_SLOTS/2` |
| `SND_SLOTS` | 1024 | TX payload 槽数，必须为 2 的幂；运行时 `cfg_snd_wnd <= SND_SLOTS` |
| `MTU` | 1400 | 最大 KCP/UDP 载荷字节数，范围 48 到 65535 |
| `MSS` | `MTU-24` | 单个 PUSH 的最大应用 payload，也是每个槽的最小分配单位 |
| `RX_ACK_DEPTH` | 按 MTU 推导 | ACK 队列深度 |
| `RX_EVENT_DEPTH` | 按 MTU 推导 | 单个数据报的控制事件队列深度 |
| `RX_PENDING_DEPTH` | 按 MTU 推导 | 单个数据报的临时接收槽队列深度 |
| `MEM_READ_LATENCY` | 1 | RAM 固定读延迟拍数；0 表示使用 `rx/tx_mem_read_response_valid` 显式响应模式 |

三个 RX 队列默认取不小于 `ceil(MTU/24)` 的最小 2 次幂且至少为 64。显式覆盖时也必须容纳一个最大数据报中的全部 KCP 段。

外部 RAM 最小容量：

```text
RX RAM bytes = RCV_SLOTS * MSS
TX RAM bytes = SND_SLOTS * MSS
```

默认配置合计约 4.032 MiB；`RCV_SLOTS=256`、`SND_SLOTS=128`、MSS=1376 时合计为 516 KiB。

## 5. Common Interface Conventions

所有信号均以 `clk` 上升沿为基准，`rst` 为同步高有效复位。核心内部不隐藏 CDC；其他时钟域的数据必须先经过适当的 FIFO 或同步桥。

普通描述符接口的传输条件：

```text
transfer = valid && ready
```

AXI-Stream 接口的传输条件：

```text
transfer = tvalid && tready
```

未发生传输时，源端必须保持 valid 及关联字段稳定。非末尾 AXI-Stream 拍必须 `tkeep=8'hff`；末拍使用连续低位 `tkeep`。字节 0 位于 `tdata[7:0]`。

## 6. Signal Descriptions

方向均相对于 `kcp_session`。

### 6.1 Clock, Reset, Session and Time

| Signal | Dir | Width | Description |
|---|---|---:|---|
| `clk` | in | 1 | 核心时钟 |
| `rst` | in | 1 | 同步高有效复位 |
| `session_enable` | in | 1 | 低电平复位并关闭本地会话，重新拉高后开启新会话 |
| `session_active` | out | 1 | 当前会话处于活动状态，实时输出 |
| `session_reconnect_valid` | in | 1 | 重连接请求，保持到 ready 握手 |
| `session_reconnect_ready` | out | 1 | 可以接收重连接请求 |
| `cfg_reconnect_mode` | in | 1 | 0=RESET，1=RESUME |
| `current_ms` | in | 32 | 外部毫秒时间，模 32 位递增 |
| `busy` | out | 1 | 核心内部仍有活动或排队状态 |

`current_ms` 用于协议时间戳、重传和保活，不能保持常数。未使用重连接时，将 `session_reconnect_valid` 和 `cfg_reconnect_mode` 置 0。

### 6.2 Configuration

| Signal | Dir | Width | Description |
|---|---|---:|---|
| `cfg_conv` | in | 32 | KCP 会话 ID，双方必须一致 |
| `cfg_snd_wnd` | in | 16 | 本地发送窗口，单位为段 |
| `cfg_rcv_wnd` | in | 16 | 本地接收窗口，单位为段 |
| `cfg_nocwnd` | in | 1 | 0=normal 拥塞控制，1=绕过 cwnd |
| `cfg_stream` | in | 1 | 0=消息模式，1=字节流模式；会话关闭时采样 |
| `cfg_nodelay` | in | 2 | 官方 KCP nodelay 配置 |
| `cfg_fastresend` | in | 32 | 快速重传阈值 |
| `cfg_fastlimit` | in | 32 | 快速重传次数上限 |
| `cfg_dead_link` | in | 32 | 重传失连阈值 |
| `cfg_interval_ms` | in | 32 | KCP interval，同时参与 RTO 计算 |
| `cfg_min_rto_ms` | in | 32 | 最小 RTO |
| `cfg_keepalive_interval_ms` | in | 32 | 保活探测间隔，0 关闭保活和接收超时 |
| `cfg_keepalive_timeout_ms` | in | 32 | 接收超时，0 表示只探测、不判接收超时 |
| `cfg_rcv_nxt_valid` | in | 1 | 装载初始 RX SN 的请求 |
| `cfg_rcv_nxt` | in | 32 | 初始 RX SN |

配置只能在会话空闲时修改。正常新会话从 SN 0 开始，保持 `cfg_rcv_nxt_valid=0`。只有 RX 空闲且 `busy=0`、`queued_count=0`、`slot_count=0` 时才能装载其他初始 SN。

首次互通可使用 `conv=0x11223344`、双向窗口 128、`nocwnd=1`、`nodelay=0`、`fastresend=2`、`fastlimit=5`、`dead_link=20`、`interval=100 ms`、`min_rto=10 ms`，保活两个配置均置 0。

### 6.3 Application TX

| Signal | Dir | Width | Description |
|---|---|---:|---|
| `s_msg_valid` | in | 1 | TX 消息描述符有效 |
| `s_msg_ready` | out | 1 | 核心可以接受描述符 |
| `s_msg_length` | in | 32 | 完整消息字节数，0 到 `127*MSS` |
| `s_tx_axis_tdata` | in | 64 | 消息数据 |
| `s_tx_axis_tkeep` | in | 8 | 消息数据有效字节 |
| `s_tx_axis_tvalid` | in | 1 | 消息数据有效 |
| `s_tx_axis_tready` | out | 1 | 核心可以接受消息数据 |
| `s_tx_axis_tlast` | in | 1 | 完整消息末尾 |
| `tx_msg_done` | out | 1 | 最后分片已进入发送窗口的单拍脉冲 |

先提交描述符，再输入恰好 `s_msg_length` 字节。零长度消息只有描述符，没有数据拍。`tx_msg_done` 允许应用复用输入缓冲，但不表示对端已经 ACK。

Stream 模式下 `s_msg_ready=0`，应用直接发送任意长度数据块。内部满段或输入 `tlast` 会封闭当前段，所有线上 PUSH 的 `frg=0`；`tlast` 只表示本地 flush，不保留为对端应用消息边界。非末拍仍需 `tkeep=8'hff`。组包使用两个内部段缓冲，要求 `MSS>=8`，非 8 倍数 MSS 的满段长度向下对齐到 8。`tx_msg_done` 在 stream 模式保持为 0。

### 6.4 Application RX

| Signal | Dir | Width | Description |
|---|---|---:|---|
| `m_msg_valid` | out | 1 | 完整消息描述符有效 |
| `m_msg_ready` | in | 1 | 应用可以接受描述符 |
| `m_msg_length` | out | 32 | 重组后的完整消息字节数 |
| `m_msg_fragments` | out | 8 | 消息分片数 |
| `m_rx_axis_tdata` | out | 64 | 消息数据 |
| `m_rx_axis_tkeep` | out | 8 | 消息数据有效字节 |
| `m_rx_axis_tvalid` | out | 1 | 消息数据有效 |
| `m_rx_axis_tready` | in | 1 | 应用可以接受消息数据 |
| `m_rx_axis_tlast` | out | 1 | 完整消息末尾 |
| `rx_msg_done` | out | 1 | 消息已交付且 payload 槽已释放的单拍脉冲 |

核心只在一条消息完整收齐后输出描述符。应用先接受描述符，再接收恰好 `m_msg_length` 字节。零长度消息只有描述符，没有数据拍。消息模式的 `m_rx_axis_tlast` 是原始消息边界，不是 MSS 分段边界。

Stream 模式下 `m_msg_valid=0`，保序段在所在数据报提交后即可输出，不等待原始发送块。`m_rx_axis_tlast` 只表示当前 KCP 段末，应用拼接所有数据块得到连续字节序列，并自行使用长度前缀或其他帧格式恢复应用消息。零长度段只释放槽，不产生输出拍；`rx_msg_done` 保持为 0。

### 6.5 Network RX and TX

| Signal | Dir | Width | Description |
|---|---|---:|---|
| `s_udp_axis_tdata` | in | 64 | 输入 UDP 载荷 |
| `s_udp_axis_tkeep` | in | 8 | 输入有效字节 |
| `s_udp_axis_tvalid` | in | 1 | 输入数据有效 |
| `s_udp_axis_tready` | out | 1 | 核心可以接受输入数据 |
| `s_udp_axis_tlast` | in | 1 | 输入 UDP 数据报末尾 |
| `s_udp_axis_tuser` | in | 1 | 外围接收错误，导致当前数据报被丢弃 |
| `m_udp_axis_tdata` | out | 64 | 输出 UDP 载荷 |
| `m_udp_axis_tkeep` | out | 8 | 输出有效字节 |
| `m_udp_axis_tvalid` | out | 1 | 输出数据有效 |
| `m_udp_axis_tready` | in | 1 | 下游可以接受输出数据 |
| `m_udp_axis_tlast` | out | 1 | 输出 UDP 数据报末尾 |
| `m_udp_axis_tuser` | out | 1 | 输出帧错误 |
| `m_udp_axis_frame_len` | out | 16 | UDP 载荷总字节数，在首拍接受时有效 |

网络侧不包含 UDP/IP/以太网头。输入数据报可以包含多个 KCP 段，解析器根据 24 字节段头及 `len` 恢复分段边界。当前 TX 每个 PUSH 段生成一个 UDP 数据报，ACK 数据报最多聚合 `floor(MTU/24)` 个 ACK。

无外围 RX 错误时，将 `s_udp_axis_tuser` 置 0。不使用帧长边带的消费者可以悬空 `m_udp_axis_frame_len`。

### 6.6 External Payload RAM

RX 和 TX 各有一组写接口和读接口，信号语义相同：

| Signal (`rx_`/`tx_` prefix) | Dir | Width | Description |
|---|---|---:|---|
| `payload_write` | out | 1 | payload 写使能 |
| `payload_slot` | out | `$clog2(SLOTS)` | 槽号，等于 SN 模槽数 |
| `payload_offset` | out | 16 | 槽内字节偏移 |
| `payload_data` | out | 64 | 写数据 |
| `payload_keep` | out | 8 | 写字节使能，未使能字节保持不变 |
| `payload_last` | out | 1 | 当前分段的最后一个写拍 |
| `mem_read_valid` | out | 1 | payload 读请求 |
| `mem_read_slot` | out | `$clog2(SLOTS)` | 读槽号 |
| `mem_read_offset` | out | 16 | 槽内字节偏移 |
| `mem_read_bytes` | out | 4 | 请求字节数，1 到 8 |
| `mem_read_data` | in | 64 | 读数据，固定延迟模式按参数返回，显式响应模式随响应脉冲有效 |
| `mem_read_response_valid` | in | 1 | 显式响应脉冲；`MEM_READ_LATENCY=0` 时与读数据同拍有效，固定延迟模式置 0 |

写请求在 `payload_write && payload_write_ready` 时被 RAM 接受，读请求在 `mem_read_valid && mem_read_ready` 时被接受。默认 `MEM_READ_LATENCY=1`，读数据在下一拍有效；大于 1 时按参数延迟返回；等于 0 时由存储提供与数据同拍的 `mem_read_response_valid`。独立 RAM 把两个 ready 固定为 1；共享 RAM 使用 ready 反压未获接收的 session，并以响应 valid 对齐实际 bank 返回拍。可变延迟存储应提供响应 valid，或先落入固定延迟暂存 RAM。

`rtl/host/kcp_payload_ram.sv` 可直接实现默认固定一拍接口；其 `SLOT_BYTES` 必须是 8 的倍数。自研 RAM 不受该倍数限制，但必须满足核心的字节写语义，并选择固定延迟或显式响应 valid 协议。

### 6.7 Status, Statistics and Errors

| Signal | Dir | Width | Description |
|---|---|---:|---|
| `snd_una` | out | 32 | 最早未确认 TX SN |
| `snd_nxt` | out | 32 | 下一个待分配 TX SN |
| `rcv_nxt` | out | 32 | 下一个连续交付 RX SN |
| `rmt_wnd` | out | 16 | 对端通告接收窗口 |
| `rcv_wnd` | out | 16 | 当前本地可用接收窗口 |
| `inflight_count` | out | 32 | `snd_nxt-snd_una` 的模 32 位结果 |
| `queued_count` | out | 16 | 已交付但尚未释放的 RX 段数 |
| `slot_count` | out | 16 | 全部分配中的 RX 槽数 |
| `rx_slot_allocated` | out | `RCV_SLOTS` | 每 RX 本地槽的分配状态，供 stack 动态池回收；独立集成可悬空 |
| `tx_slot_valid` | out | `SND_SLOTS` | 每 TX 本地槽的有效状态，供 stack 动态池回收；独立集成可悬空 |
| `srtt_ms` | out | signed 32 | 平滑 RTT |
| `rttval_ms` | out | signed 32 | RTT 偏差 |
| `rto_ms` | out | signed 32 | 当前基础 RTO |
| `cwnd` | out | 32 | 当前拥塞窗口 |
| `ssthresh` | out | 32 | 慢启动阈值 |
| `peer_seen` | out | 1 | 会话中已观察到对端活动 |
| `last_rx_ms` | out | 32 | 最近有效接收活动时间 |
| `dead_link` | out | 1 | 重传失连或保活失连 |
| `keepalive_dead_link` | out | 1 | 保活接收超时 |
| `stat_keepalive_count` | out | 32 | 保活探测统计 |
| `stat_timeout_count` | out | 32 | 超时重传统计 |
| `stat_fast_count` | out | 32 | 快速重传统计 |
| `stat_ack_datagram_count` | out | 32 | ACK 数据报统计 |
| `stat_ack_segment_count` | out | 32 | ACK 段统计 |
| `stat_packet_error_count` | out | 32 | 错误数据报统计 |
| `error_valid` | out | 1 | 错误事件单拍脉冲 |
| `error_code` | out | 4 | 与 `error_valid` 对齐的错误码 |
| `error_sticky` | out | 1 | 会话级粘滞错误 |

协议状态、统计和错误输出在核心边界寄存器化，内部事件在下一拍反映到外部状态。`session_active` 和 `session_reconnect_ready` 为实时控制信号。错误脉冲、粘滞错误和失连状态的恢复语义不同，集成方应分别处理。

## 7. Operation

### 7.1 Reset and Configuration

1. 驱动全部配置输入为确定值，保持 `rst=1`、`session_enable=0`。
2. 启动 `current_ms` 毫秒计数。
3. 设置 conv、窗口、重传参数和 `cfg_stream`；新会话保持 `cfg_rcv_nxt_valid=0`。
4. 连接两个 payload RAM 和应用/网络接口。
5. 释放 `rst`，然后拉高 `session_enable`。

`session_enable=0` 会持续复位本地会话，不发送非标准的 FIN/CLOSE。双方关闭和重新建立会话由应用层协调。

### 7.2 TX Message Example

以下为 18 字节消息、无背拍的逻辑时序。`D0/D1` 为全 8 字节拍，`D2` 只有低 2 字节有效：

```text
cycle              0        1        2        3
                   |        |        |        |
s_msg_valid        1        0        0        0
s_msg_ready        1        -        -        -
s_msg_length       18       -        -        -
                   |        |        |        |
s_tx_axis_tvalid   0        1        1        1
s_tx_axis_tready   -        1        1        1
s_tx_axis_tdata    -        D0       D1       D2
s_tx_axis_tkeep    -        ff       ff       03
s_tx_axis_tlast    0        0        0        1
```

描述符在 cycle 0 接受，数据在 cycle 1 到 3 接受。存在背压时，源端延长 valid 并保持对应字段不变。

### 7.3 RX Reordering and Message Boundaries

RX 根据 KCP `len` 恢复分段边界，根据 SN 查重和重排，再根据递减到 0 的 `frg` 恢复原始消息：

- 窗口内的重复 SN 不重新占用槽，也不覆盖原 payload；
- 已交付的旧重复 SN 不再次交给应用；
- 正常重复段仍再次生成 ACK；
- 只有从 `rcv_nxt` 开始连续的分段才能进入消息重组；
- 收齐 `frg=0` 后才发布完整消息描述符。

因此，64 位 AXIS beat、UDP 数据报、KCP 分段和应用消息是四个不同层次的边界。

### 7.4 Payload RAM Read Example

```text
cycle                  N                         N+1
                       |                           |
mem_read_valid         1                           0
mem_read_ready         1                           -
mem_read_slot          S                           -
mem_read_offset        O                           -
mem_read_bytes         8                           -
mem_read_data          -                           RAM[S][O+7:O]
```

写接口在 `payload_write && payload_write_ready` 的时钟沿更新 `payload_keep` 选中的字节。读请求只在 `mem_read_valid && mem_read_ready` 时被接受；固定延迟模式按 `MEM_READ_LATENCY` 返回，显式响应模式只采用 `mem_read_response_valid=1` 当拍的数据，其他返回数据不被核心采用。

### 7.5 Reconnect and Keepalive

RESET 用于对端重启、切换对端或序号状态不可信的场景，清除本地协议状态并从 SN 0 开始。RESUME 仅用于同一对端、同一 conv 且双方均保留会话状态的场景，保留本地状态并重发全部未确认 TX 段。

请求方保持 `session_reconnect_valid=1` 和 mode 稳定，直到与 `session_reconnect_ready` 完成一次握手。Stream 模式的 RESUME 会先暂停新应用输入、封闭并排空已接受的部分段，再重发未确认段。两种模式都不会逐字节擦除外部 payload RAM。

保活通过标准 WASK/WINS 实现。启用后 `current_ms` 必须持续推进；接收超时设置粘滞 `keepalive_dead_link`，核心只上报，不自动重连。

## 8. Integration Checklist

- `kcp_pkg.sv` 最先编译，所有模块端口连接完整；
- `cfg_snd_wnd <= SND_SLOTS`，`cfg_rcv_wnd <= RCV_SLOTS/2`；
- 两个 RAM 每槽至少 MSS 字节；独立 RAM 的写/读 ready 固定为 1，共享 RAM 正确连接仲裁 ready；固定延迟模式按 `MEM_READ_LATENCY` 返回，显式响应模式连接 `rx/tx_mem_read_response_valid`；
- `current_ms` 每 1 ms 加 1，并允许模 32 位回绕；
- 消息模式应用 TX 长度、`tkeep/tlast` 与描述符一致；stream 模式正确使用 `tlast` 封段，并由应用定义自己的帧边界；
- 网络侧提供完整 UDP 载荷数据报和正确的 `tlast`；
- 所有未使用输入均驱动为确定值；
- 目标器件上重新运行当前源码的功能回归、OOC 和完整 P&R。

## 9. Testing

当前 RTL 主回归使用同一套纯 SystemVerilog testbench，可在 Windows/Linux XSIM 和 Linux/WSL Icarus 中运行：

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/unified_all.sh --sim xsim
bash scripts/unified_all.sh --sim icarus
# 额外的 N=3/4、2/8 bank 矩阵
bash scripts/unified_all.sh --sim xsim --only bank_matrix --bank-matrix
bash scripts/unified_all.sh --sim icarus --only bank_matrix --bank-matrix
```

XSIM 共 17 个阶段并启用 SVA 和官方 DPI-C，Icarus 共 16 个纯 SV 阶段；`--bank-matrix` 另计一个阶段。成功总标志分别为 `XSIM_ALL_PASS stages=17` 和 `UNIFIED_ALL_PASS stages=16`，日志位于 `build/unified/<simulator>/`。可用 `--only stack`、`--only rx_atomic`、`--only rx_reorder`、`--only stream_coverage`、`--only duplex` 等运行单项；`scripts/xsim_all.sh` 和 `scripts/xsim_*.sh` 提供便捷入口封装。

`bash scripts/test.sh` 运行模型测试及统一 Icarus 回归，不要求 cocotb。单独运行官方 C 与 RTL 的模块级、标准整核、normal、stream 和巨帧互通：

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/xsim_interop.sh
```

可选覆盖率采集入口为 `XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1 bash scripts/xsim_coverage.sh --bank-matrix`（XSIM/XCRG），详细口径见 `docs/verification.md`。

生成独立 Vivado stream 仿真工程（不依赖 DPI/cocotb）：

```bash
vivado -mode batch -source scripts/create_session_sim_prj.tcl -tclargs -run
```

工程位于 `build/kcp_session_sim_prj/kcp_session_sim.xpr`，仿真顶层为 `kcp_stream_demo_tb`，成功标志为 `KCP_STREAM_SIM_PASS`。四会话共享 RAM stack 工程可用 `scripts/create_stack_sim_prj.tcl -tclargs -run` 创建并运行，默认顶层为 `kcp_stack_interop_tb`；脚本调用 `xsc` 构建 `model/kcp_stack_dpi.c`、`model/kcp_ref.c` 和官方 `reference/kcp/ikcp.c` 的 DPI 库，完成四路并发双向消息与 golden C 的逐字节互通，成功标志为 `KCP_STACK_INTEROP_PASS sessions=4`。默认同时打印双向逐段 `KCP_PKT` 日志，展示 conv、cmd、frg、wnd、ts、sn、una、len 及数据报内段索引；在 XSim 选项中添加 `-testplusarg KCP_PKT_QUIET` 可关闭。原纯 SystemVerilog demo 仍保留，切换 `sim_1` 顶层到 `kcp_stack_demo_tb` 后成功标志为 `KCP_STACK_SIM_PASS sessions=4`。

可选 cocotb 对照通过 `bash scripts/bootstrap_wsl.sh` 准备环境，再直接运行 `tools/wsl-venv/bin/python tb/run_tests.py`。官方 C `stream=1` 双向直接对照已纳入统一 DPI-C，测试顶层为 `kcp_session_stream_interop_tb`，成功标志为 `KCP_STREAM_INTEROP_PASS`；当前统一回归结果和实现报告见 `docs/verification.md`，异常数据报及与官方 C 的行为差异见 `spec/compatibility.md`。
