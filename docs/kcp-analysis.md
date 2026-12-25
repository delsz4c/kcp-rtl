# KCP 协议栈源码分析

本文记录协议源码分析和设计依据。当前 RTL 的实际支持范围及故意保留的差异以 `spec/compatibility.md` 为准，集成操作见 `docs/user-guide.md`。

## 1. 分析基线与结论

本文基于官方 [skywind3000/kcp](https://github.com/skywind3000/kcp) `master` 提交 `b1a7a2101dcbb96017681a500d6b82bbe5a88766`，对应本仓库 git submodule `reference/kcp`（克隆后执行 `git submodule update --init --recursive`）。该提交的 `ikcp.c`、`ikcp.h`、`protocol.txt` 与标签 `2.1.1` 一致，因此以 **KCP 2.1.1 线协议和内置算法**为兼容基线。官方 Wiki 可参考上游仓库（本发布包不包含 Wiki 内容）。

KCP 是建立在 UDP 等不可靠报文服务上的可靠 ARQ 协议。它本身不负责 UDP/IP、MAC、握手、MTU 探测、加密或认证。原版把底层输出、当前时间和内存分配交给调用者；RTL 版本需要自行实现时钟、存储管理和调度。

对 FPGA 实现而言，24 字节报头的解析很简单，真正的工作量是：

- 发送窗口内的随机 ACK 删除、UNA 连续释放和重传元数据管理；
- 接收窗口内的乱序缓存、去重、连续提交和应用背压；
- 每段独立的超时、快速重传、时间戳和发送次数；
- 一个 UDP 数据报内多个 KCP 段的流式解析与聚合发送；
- 大窗口下的存储容量、存储带宽及定时器规模。

因此实现目标应是**与官方实现互操作**，而不是把 C 的链表逐条翻译成 RTL。

## 2. 线协议格式

源码位置：`reference/kcp/ikcp.c:25-46`、`reference/kcp/ikcp.c:53-121`、`reference/kcp/ikcp.c:949-959`。

### 2.1 24 字节段头

| 字节偏移 | 长度 | 字段 | 含义 |
|---:|---:|---|---|
| 0 | 4 | `conv` | 会话 ID；收发双方必须一致 |
| 4 | 1 | `cmd` | 命令 |
| 5 | 1 | `frg` | 消息剩余分片数；消息模式使用 |
| 6 | 2 | `wnd` | 当前可用接收窗口，单位为段 |
| 8 | 4 | `ts` | 发送时间；ACK 原样回显被确认段的值 |
| 12 | 4 | `sn` | 数据段序号，或 ACK 所确认的序号 |
| 16 | 4 | `una` | 接收端下一个期待序号，表示此前序号均连续收到 |
| 20 | 4 | `len` | 本段载荷字节数 |
| 24 | `len` | `data` | 可选载荷 |

所有多字节字段都是**小端序**，这与 IP/UDP 头的网络大端序不同。`wnd` 编码时截为 16 位。`sn`、`una`、`ts` 均为 32 位模数。

命令值如下：

| 命令 | 十进制 | 十六进制 | 用途 |
|---|---:|---:|---|
| `IKCP_CMD_PUSH` | 81 | `0x51` | 数据段 |
| `IKCP_CMD_ACK` | 82 | `0x52` | 选择确认一个 `sn`，回显其 `ts` |
| `IKCP_CMD_WASK` | 83 | `0x53` | 请求对端报告窗口 |
| `IKCP_CMD_WINS` | 84 | `0x54` | 主动报告窗口或响应 WASK |

每个发出的段都编码 `una`；接收端也在识别命令之前统一处理 `una`，包括 ACK、WASK 和 WINS。RTL 不应只给 PUSH 实现 UNA。

### 2.2 UDP 数据报与 KCP 段的关系

`ikcp_input` 在一个输入缓冲区中循环解析“24 字节头 + `len` 字节载荷”，直到剩余数据不足 24 字节。`ikcp_flush` 则把多个段尽量合并，每次输出不超过 `kcp->mtu`。因此：

- 一个 UDP 数据报可以承载一个或多个 KCP 段；
- ACK 很适合聚合，纯 ACK 数据报可含 `floor(mtu / 24)` 个 ACK；
- 数据段 `len` 可以小于 MSS；控制段正常发送时 `len=0`；
- KCP 的 `mtu=1400` 指 **KCP 输出缓冲区的最大字节数，即 UDP 载荷上限**，不是以太网帧长；
- 默认 `MSS = mtu - 24 = 1376` 字节；
- KCP 不处理 IP 分片，下层配置必须避免 IP 分片。

`protocol.txt` 只描述了头和少数字段，远不足以独立实现兼容协议。可执行语义必须从 `ikcp.c` 提取。

### 2.3 手工编码示例

对 `conv=0x11223344`、`cmd=PUSH`、`frg=0`、`wnd=128`、`ts=0x01020304`、`sn=5`、`una=3`、`len=8`，段头应为：

```text
44 33 22 11  51 00 80 00
04 03 02 01  05 00 00 00
03 00 00 00  08 00 00 00
```

该例已用于 RTL 编解码测试：`tb/unit/test_kcp_rx_parser.py` 构造对应输入头，`tb/unit/test_kcp_tx_segment.py` 检查对应编码输出。

## 3. 软件对象到硬件状态的映射

`IKCPCB` 的关键状态见 `reference/kcp/ikcp.h:321-352`。

| 软件对象 | 作用 | 建议硬件实现 |
|---|---|---|
| `snd_queue` / `nsnd_que` | 尚未分配 SN 的应用数据 | 应用 TX 消息队列和描述符 FIFO |
| `snd_buf` / `nsnd_buf` | 已分配 SN、尚未确认的数据 | 以 SN 哈希到槽位的重传环形表 + 载荷存储 |
| `rcv_buf` / `nrcv_buf` | 已收到但不连续的数据 | SN 索引的乱序接收槽 + 有效位图 |
| `rcv_queue` / `nrcv_que` | 已连续、等待应用读取的数据 | 保序交付 FIFO / 描述符队列 |
| `acklist` / `ackcount` | 待发送的 `(sn,ts)` | 有界 ACK FIFO，聚合后发出 |
| 每段 `resendts,rto,fastack,xmit` | 重传控制 | 发送元数据 RAM / 位图 / 扫描器 |
| `rx_srtt,rx_rttval,rx_rto` | RTT 与基础 RTO | 整数数据通路和寄存器 |
| `cwnd,ssthresh,incr` | 内置拥塞控制 | 32 位整数状态机 |
| `current,ts_flush,ts_probe` | 毫秒调度 | 本地 32 位毫秒计数器 |

固定槽位和预分配存储替代 `malloc/free` 与双向链表。每个槽位必须保存完整 SN 标签或世代号，防止旧 ACK、旧描述符和重用槽位之间发生串扰。

## 4. 发送路径

### 4.1 应用发送与分片

`ikcp_send` 位于 `reference/kcp/ikcp.c:475-550`。

消息模式 `stream=0` 下：

1. `count = max(1, ceil(len / mss))`；
2. `count >= 128` 被拒绝，所以单次消息最多 127 个分片；
3. 第 `i` 个分片从 0 开始，`frg=count-i-1`；最后一个分片 `frg=0`；
4. 新段进入 `snd_queue`，此时尚未分配 `sn`；
5. 零长度消息也产生一个 `len=0,frg=0` 的 PUSH 段。

流模式会尝试扩充前一个段，并把全部 `frg` 设为 0。当前核心通过 `cfg_stream` 同时支持消息和流模式；流模式 RX 按保序段输出字节，应用消息边界由上层协议定义。

应用发送窗口满时，C 接口仍可能继续把数据放入 `snd_queue`。硬件存储必须有界，因此 RTL 应使用 `ready/credit` 背压，不能模仿无限等待队列。

### 4.2 从发送队列进入重传窗口

`ikcp_flush` 的移动逻辑位于 `reference/kcp/ikcp.c:1072-1098`。

有效发送窗口为：

```text
normal: min(snd_wnd, rmt_wnd, cwnd)
nocwnd: min(snd_wnd, rmt_wnd)
```

只有 `snd_nxt < snd_una + effective_window` 时，才把段从 `snd_queue` 移到 `snd_buf`。移动时分配递增的 `snd_nxt`，初始化每段的 RTO、快速 ACK 计数和发送次数。`nocwnd=1` 只是不使用拥塞窗口，本地发送窗口和远端接收窗口仍然有效。

### 4.3 首发、超时重传和快速重传

核心循环位于 `reference/kcp/ikcp.c:1112-1189`。

- **首发**：`xmit=0` 时发送，记录当前基础 `rx_rto`；普通模式的首次截止时间为 `current + rto + (rx_rto >> 3)`，快速模式没有该附加项。
- **超时重传**：`current >= resendts` 时发送并增加 `xmit`。
- **快速重传**：`fastack >= fastresend` 且未超过 `fastlimit` 时发送，重置 `fastack`，不增加该段 RTO。
- 每次实际调度发送都刷新 `ts=current`、`wnd` 和 `una`；重传保留原 `sn` 和载荷。
- `xmit >= dead_link` 时把会话状态置为 `-1`，默认阈值为 20。C 代码设置状态后仍可继续输出；硬件需要提供清晰的错误中断及复位/关闭策略。

普通模式超时时：

```text
segment.rto += max(segment.rto, rx_rto)
```

`nodelay=1` 时约增加本段 RTO 的 1/2；`nodelay>=2` 时增加当前基础 `rx_rto` 的 1/2。它们并不完全相同，实现和测试必须区分。

## 5. 接收与保序交付

### 5.1 数据段处理

`ikcp_input` 的 PUSH 分支位于 `reference/kcp/ikcp.c:857-882`，重排位于 `reference/kcp/ikcp.c:714-774`。

1. 若 `sn < rcv_nxt + rcv_wnd`（模 32 位比较），先登记 ACK，即使它是低于 `rcv_nxt` 的重复旧段。
2. 若 `sn < rcv_nxt`，不再保存数据。
3. 若 `sn >= rcv_nxt + rcv_wnd`，不登记 ACK，也不保存。
4. 窗口内的新段按 SN 插入 `rcv_buf`；重复段只保留 ACK，不重复存数据。
5. 当队首段 `sn == rcv_nxt` 且 `rcv_queue` 有空间时，移动到 `rcv_queue` 并递增 `rcv_nxt`；遇到空洞立即停止。
6. 应用通过 `ikcp_recv` 消费完整消息；消费后继续从 `rcv_buf` 补齐连续数据。

这意味着 ACK 和“交付给应用”是两个独立事件：乱序段也会被确认，可靠性依靠发送端保留窗口内未确认段实现。

### 5.2 消息重组

`ikcp_recv` 和 `ikcp_peeksize` 位于 `reference/kcp/ikcp.c:364-469`。

- 单个分片以 `frg=0` 结束；一次接收返回一条完整消息；
- 分片不足时等待，不能提前输出部分消息；
- 应用缓冲区不足时，C 返回错误且不消费；
- 应用读走消息后，如果接收队列从满变为非满，设置 `IKCP_ASK_TELL`，随后主动发送 WINS；
- 官方 C 对异常 `frg` 序列的校验很少。硬件需要增加长度、计数和存储边界保护，同时用合法官方流量验证兼容性。

### 5.3 接收窗口的硬件容量陷阱

通告窗口来自 `rcv_wnd - nrcv_que`，只扣除等待应用消费的连续队列，见 `reference/kcp/ikcp.c:962-968`。但 `rcv_buf` 中还可有接近一个窗口的乱序段。

当 `rcv_queue` 已满、`rcv_nxt` 停止推进时，发送端仍可能填满位于 `[rcv_nxt, rcv_nxt+rcv_wnd)` 的其余槽位。因此接收载荷总容量不能只按 `rcv_wnd` 份分配。首版应按至少 `2*rcv_wnd` 个段槽做容量推导，或用等价的独立乱序区、交付区和全局信用证明安全。

## 6. ACK、UNA 与快速重传

### 6.1 ACK 和 UNA 的不同作用

源码位置：`reference/kcp/ikcp.c:576-638`。

- ACK 指定一个 SN，可从 `snd_buf` 中随机删除一个未确认段；
- UNA 表示其之前的序号均收到，可释放连续前缀；
- 每次处理后 `snd_una` 移到发送链表中第一个仍未确认段的 SN；若为空则等于 `snd_nxt`；
- ACK 乱序到达会形成空洞，不能简单只用“最高已确认 SN”表示全部状态。

硬件可采用 ACK 位图加连续头指针，但头指针必须跳过已经确认的洞。需要定义每拍退休数量，并证明 ACK 高峰时释放速度足够。

### 6.2 快速 ACK 计数不是简单的最大 SN

源码位置：`reference/kcp/ikcp.c:640-662`、`reference/kcp/ikcp.c:780-943`。

当前源码定义了 `IKCP_FASTACK_CONSERVE`，行为为：

1. 一个输入 UDP 数据报内，首个 ACK 成为候选 `(maxack,latest_ts)`；后续 ACK 只有在 `sn > maxack` 且 `ts > latest_ts`（均为模 32 位比较）时才同时替换这两个值。因此保守模式下的候选不一定等于所有 ACK 中的最大 SN。
2. 数据报解析结束后，才对发送窗口中 **SN 小于 maxack** 的段增加 `fastack`。
3. 只有 `ts >= segment.ts`（模 32 位比较）才增加。
4. 新分配段 `fastack=0`；快速重传后也清零。
5. `fastresend=0` 在 flush 中转为 `0xffffffff`，等价于关闭正常快速重传。

因此不能把“每收到一个 ACK 就给所有更小 SN 加一”当成完全等价实现。当前 RTL 按数据报解析和提交保守 fastack 候选，再更新发送窗口；实现差异、边界顺序和重传竞争由定向测试及官方 C 互通检查，详见 `docs/verification.md`。

### 6.3 ACK 延迟的真实含义

`ikcp_input` 只把 `(sn,ts)` 放入 ACK 列表，真正输出在 `ikcp_flush`。所以“非延迟 ACK”并非收到 PUSH 后无条件立即发一个 UDP 包；实际时延还受 `ikcp_update`、应用主动 `ikcp_flush` 和聚合策略影响。RTL 应把 ACK 排队、聚合和发送调度分开设计。

## 7. RTT 与 RTO

`ikcp_update_ack` 位于 `reference/kcp/ikcp.c:556-574`。

收到 ACK 且回显 `ts <= current` 时，以 `rtt=current-ts` 更新。首次样本：

```text
srtt   = rtt
rttval = rtt / 2
```

后续样本使用整数截断：

```text
delta  = abs(rtt - srtt)
rttval = (3 * rttval + delta) / 4
srtt   = (7 * srtt + rtt) / 8
srtt   = max(srtt, 1)
rto    = srtt + max(interval, 4 * rttval)
rx_rto = clamp(rto, rx_minrto, 60000)
```

默认基础 RTO 为 200 ms；普通模式最小 100 ms，启用 nodelay 后最小 30 ms。ACK 的时间戳回显和重传时刷新 `ts` 必须完整实现，否则 RTO 会失真。KCP 此处没有 TCP Karn 算法那样的重传二义性规避，不能擅自改算法后仍声称逐算法兼容。

## 8. 流控、拥塞控制与零窗口

### 8.1 内置拥塞控制

源码位置：`reference/kcp/ikcp.c:906-940`、`reference/kcp/ikcp.c:1197-1229`。

- 初始 `cwnd=0`、`ssthresh=2`，首次 flush 末尾至少把 `cwnd` 提到 1；
- 仅当一个输入数据报使 `snd_una` 前进时，执行一次内置窗口增长；
- 慢启动阶段每个这样的输入数据报 `cwnd++`，不是每个 ACK 段都加一；
- 拥塞避免使用 `incr` 的整数定点式累加；
- 快速重传后 `ssthresh=max(inflight/2,2)`，`cwnd=ssthresh+fastresend`；
- 超时后 `ssthresh=max(prior_cwnd/2,2)`，`cwnd=1`；
- V2 的 `ccops` 回调可替换上述算法，但不改变线报文格式。

### 8.2 零窗口探测

源码位置：`reference/kcp/ikcp.c:1026-1070`。

- 当 `rmt_wnd=0`，首次设置 5000 ms 探测等待；
- 到期后等待时间增加 1/2，最大 120000 ms，并发送 WASK；
- 收到 WASK 后应发送 WINS；
- `rmt_wnd` 非零时清除探测状态；
- 接收队列从满恢复到非满时也主动发 WINS。

## 9. 时间、序号和默认值

- 所有 SN/时间比较通过 `(IINT32)(later-earlier)` 完成，必须实现模 `2^32` 的有符号差比较，禁止直接做无符号大小比较。
- 32 位毫秒计数约 49.71 天回绕，回绕测试是必测项。
- `ikcp_update` 使用 `ts_flush` 和 `interval` 调度；首次调用后立即可 flush。
- `ikcp_nodelay` 把 `interval` 限制在 10–5000 ms；硬件若提供更快定时器，应标为扩展配置。
- 实际源码默认 `snd_wnd=32`、`rcv_wnd=128`、`rmt_wnd=128`。头文件注释和 README 对默认接收窗口为 32 的描述与代码不一致，RTL 以代码行为为准。
- `ikcp_wndsize` 会把接收窗口至少提高到 128；一次消息最多 127 个分片。

## 10. 异常报文与资源安全

官方输入函数会检查最小长度、会话 ID、命令值和 `len` 是否越界，但它是逐段直接修改状态的：如果一个多段数据报后部损坏，前面的 ACK/UNA 可能已经生效。硬件可先缓存并完整校验一个 UDP 数据报再提交事件，以提高原子性；合法流量不受影响，但异常报文行为会不同，需写入兼容说明。

建议 RTL 强制做到：

- `conv` 不匹配、未知命令、截断头和越界 `len` 都有独立错误计数；
- 待处理 ACK、TX 描述符和重传队列均有明确满策略及统计；
- 非预期控制段载荷可以按 C 行为跳过，默认不因 `len!=0` 拒绝整个数据报；
- 校验消息重组长度、`frg` 和槽位边界，任何异常不得造成存储越界；
- UDP/IP 校验、长度错误由下层过滤，并能把下层丢包/错误计数暴露给软件；
- KCP 没有内建认证，开放网络部署需要上层/下层安全机制。

## 11. 兼容实现的边界

当前采用以下兼容性判据：

1. 与官方 2.1.1 在相同合法输入下，可靠、保序、不重复地交付消息或字节序列；
2. 正确识别和生成四类命令、多段数据报、ACK/UNA、分片、窗口及重传；
3. 对需要逐段比较的测试，由 testbench 固定输入数据报边界、毫秒时间和 update/flush 调用，再与官方模型比较字段和载荷；核心本身没有独立严格运行时模式；
4. 允许合法互通中的发送调度、聚合边界和队列容量不同，但这些差异不得改变可靠性语义；
5. 对 C 中依赖动态内存、异常输入顺序效应或应用关闭策略的部分，逐项记录硬件行为，不隐式改变。

不推荐把“每次输出的 UDP 数据报永远逐字节等于 C”作为所有场景的唯一判据，因为调用时序本身会改变聚合边界。定向逐段差分和互操作测试需要同时保留。
