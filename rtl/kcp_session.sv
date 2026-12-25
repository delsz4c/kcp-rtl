`timescale 1ns / 1ps
`default_nettype none

// Single-session bidirectional KCP protocol core with selectable message and
// byte-stream application semantics. The RX datapath parses, deduplicates and
// reorders datagrams before message reassembly or per-segment stream delivery;
// the TX datapath uses message fragmentation or stream packing before SN
// allocation, send windows, RTT/RTO, fast/timeout retransmission, zero-window
// probing and ACK aggregation. RX forwards each committed segment's
// cmd/ts/sn/una/wnd to TX through one control-event buffer and committed
// (sn,ts) ACK samples through a dedicated queue. TX uses RX-side rcv_nxt/rcv_wnd
// as una/wnd in outgoing headers; rmt_wnd learned from input events is the peer's
// advertised receive window. Payload bytes live in external slot RAMs reached via
// the rx/tx_payload_* write and configurable-latency rx/tx_mem_read_* interfaces.
// session_enable low or an accepted RESET-mode reconnect resets both halves;
// RESUME waits for both halves to report a safe boundary first.
module kcp_session #(
    // Per-direction storage slots, power of two (slot index = SN mod N);
    // runtime cfg_snd_wnd <= SND_SLOTS and cfg_rcv_wnd <= RCV_SLOTS/2.
    parameter int unsigned RCV_SLOTS = 2048,
    parameter int unsigned SND_SLOTS = 1024,
    // MTU bounds one UDP payload datagram; MSS is the max application payload
    // per segment and the per-slot RAM allocation unit.
    parameter int unsigned MTU = 1400,
    parameter int unsigned MSS = MTU - kcp_pkg::KCP_OVERHEAD,
    // RX queue depths default to kcp_mtu_queue_depth(MTU): smallest
    // power-of-two >= 64 covering every segment of one max-size datagram.
    parameter int unsigned RX_ACK_DEPTH = kcp_pkg::kcp_mtu_queue_depth(MTU),
    parameter int unsigned RX_EVENT_DEPTH = kcp_pkg::kcp_mtu_queue_depth(MTU),
    parameter int unsigned RX_PENDING_DEPTH = kcp_pkg::kcp_mtu_queue_depth(MTU),
    parameter int unsigned MEM_READ_LATENCY = 1
) (
    input  wire logic         clk,
    input  wire logic         rst,
    // Session control: session_enable low resets the local session and gates
    // every external handshake. A reconnect request is accepted on one
    // valid/ready handshake: RESET rebuilds from SN 0, while RESUME starts
    // rescheduling unacked segments once both halves reach a safe boundary.
    input  wire logic         session_enable,
    input  wire logic         session_reconnect_valid,
    output logic              session_reconnect_ready,
    input  wire logic         cfg_reconnect_mode,
    // Session config with official KCP meanings (nodelay/fastresend/etc.).
    // cfg_stream selects per-segment byte streaming instead of complete
    // messages and is sampled while session_enable is low. Other config is
    // changed only while idle. cfg_nocwnd=0 enables normal congestion control.
    input  wire logic [31:0]  cfg_conv,
    input  wire logic [15:0]  cfg_snd_wnd,
    input  wire logic [15:0]  cfg_rcv_wnd,
    input  wire logic         cfg_nocwnd,
    input  wire logic         cfg_stream,
    input  wire logic [1:0]   cfg_nodelay,
    input  wire logic [31:0]  cfg_fastresend,
    input  wire logic [31:0]  cfg_fastlimit,
    input  wire logic [31:0]  cfg_dead_link,
    input  wire logic [31:0]  cfg_interval_ms,
    input  wire logic [31:0]  cfg_min_rto_ms,
    // Keepalive: WASK probe per interval_ms; timeout_ms without RX sets the
    // sticky keepalive_dead_link. interval 0 disables both, timeout 0 keeps
    // probing but never flags a dead link.
    input  wire logic [31:0]  cfg_keepalive_interval_ms,
    input  wire logic [31:0]  cfg_keepalive_timeout_ms,
    // Monotonic free-running ms time (mod 2^32), supplied externally.
    input  wire logic [31:0]  current_ms,
    // Initial local rcv_nxt; loadable only while RX is idle with empty queues
    // (busy=0, queued_count=0, slot_count=0).
    input  wire logic         cfg_rcv_nxt_valid,
    input  wire logic [31:0]  cfg_rcv_nxt,
    // Application TX: message mode commits a length descriptor followed by
    // exactly that many bytes. Stream mode ignores the descriptor; TLAST closes
    // the current partial segment. tx_msg_done is message-mode only and is not
    // a peer ACK indication.
    input  wire logic         s_msg_valid,
    output logic              s_msg_ready,
    input  wire logic [31:0]  s_msg_length,
    input  wire logic [63:0]  s_tx_axis_tdata,
    input  wire logic [7:0]   s_tx_axis_tkeep,
    input  wire logic         s_tx_axis_tvalid,
    output logic              s_tx_axis_tready,
    input  wire logic         s_tx_axis_tlast,
    output logic              tx_msg_done,
    // Application RX: message mode emits a complete-message descriptor before
    // its payload. Stream mode suppresses the descriptor and emits ordered
    // segment payloads directly; TLAST then marks only the segment boundary.
    // rx_msg_done is message-mode only.
    output logic              m_msg_valid,
    input  wire logic         m_msg_ready,
    output logic [31:0]       m_msg_length,
    output logic [7:0]        m_msg_fragments,
    output logic [63:0]       m_rx_axis_tdata,
    output logic [7:0]        m_rx_axis_tkeep,
    output logic              m_rx_axis_tvalid,
    input  wire logic         m_rx_axis_tready,
    output logic              m_rx_axis_tlast,
    output logic              rx_msg_done,
    // Network RX: whole UDP payload datagrams; tuser marks a peripheral
    // receive error and discards the datagram.
    input  wire logic [63:0]  s_udp_axis_tdata,
    input  wire logic [7:0]   s_udp_axis_tkeep,
    input  wire logic         s_udp_axis_tvalid,
    output logic              s_udp_axis_tready,
    input  wire logic         s_udp_axis_tlast,
    input  wire logic         s_udp_axis_tuser,
    // Network TX: one datagram per PUSH segment, ACKs aggregated into frames
    // of up to floor(MTU/24) segments; m_udp_axis_frame_len is a sideband
    // valid on the first accepted beat giving the datagram byte count.
    output logic [63:0]       m_udp_axis_tdata,
    output logic [7:0]        m_udp_axis_tkeep,
    output logic              m_udp_axis_tvalid,
    input  wire logic         m_udp_axis_tready,
    output logic              m_udp_axis_tlast,
    output logic              m_udp_axis_tuser,
    output logic [15:0]       m_udp_axis_frame_len,
    // External RX payload RAM: write/read requests may be backpressured by a
    // shared-RAM arbiter. Fixed-latency mode returns after MEM_READ_LATENCY
    // cycles; zero selects the explicit response-valid input below.
    // Slot = SN mod RCV_SLOTS, >= MSS bytes per slot.
    output logic              rx_payload_write,
    output logic [$clog2(RCV_SLOTS)-1:0] rx_payload_slot,
    output logic [15:0]       rx_payload_offset,
    output logic [63:0]       rx_payload_data,
    output logic [7:0]        rx_payload_keep,
    output logic              rx_payload_last,
    input  wire logic         rx_payload_write_ready,
    output logic              rx_mem_read_valid,
    input  wire logic         rx_mem_read_ready,
    output logic [$clog2(RCV_SLOTS)-1:0] rx_mem_read_slot,
    output logic [15:0]       rx_mem_read_offset,
    output logic [3:0]        rx_mem_read_bytes,
    input  wire logic [63:0]  rx_mem_read_data,
    input  wire logic         rx_mem_read_response_valid,
    // External TX payload RAM, with the same posted-write/configurable-read contract.
    output logic              tx_payload_write,
    output logic [$clog2(SND_SLOTS)-1:0] tx_payload_slot,
    output logic [15:0]       tx_payload_offset,
    output logic [63:0]       tx_payload_data,
    output logic [7:0]        tx_payload_keep,
    output logic              tx_payload_last,
    input  wire logic         tx_payload_write_ready,
    output logic              tx_mem_read_valid,
    input  wire logic         tx_mem_read_ready,
    output logic [$clog2(SND_SLOTS)-1:0] tx_mem_read_slot,
    output logic [15:0]       tx_mem_read_offset,
    output logic [3:0]        tx_mem_read_bytes,
    input  wire logic [63:0]  tx_mem_read_data,
    input  wire logic         tx_mem_read_response_valid,
    // Protocol/window status for polling, registered at the core boundary;
    // changes become visible one cycle after the internal event. inflight_count
    // is modular snd_nxt - snd_una; peer_seen/last_rx_ms track peer activity.
    output logic [31:0]       snd_una,
    output logic [31:0]       snd_nxt,
    output logic [31:0]       rcv_nxt,
    output logic [15:0]       rmt_wnd,
    output logic [15:0]       rcv_wnd,
    output logic [31:0]       inflight_count,
    output logic [15:0]       queued_count,
    output logic [15:0]       slot_count,
    output logic [RCV_SLOTS-1:0] rx_slot_allocated,
    output logic [SND_SLOTS-1:0] tx_slot_valid,
    output logic signed [31:0] srtt_ms,
    output logic signed [31:0] rttval_ms,
    output logic signed [31:0] rto_ms,
    output logic [31:0]       cwnd,
    output logic [31:0]       ssthresh,
    output logic              dead_link,
    output logic              peer_seen,
    output logic [31:0]       last_rx_ms,
    output logic              keepalive_dead_link,
    // Statistics counters and error reporting: pulses vs sticky flags, and
    // the two link-death indicators; cleared by rst, session close, RESET,
    // or RESUME reconnect.
    output logic [31:0]       stat_keepalive_count,
    output logic [31:0]       stat_timeout_count,
    output logic [31:0]       stat_fast_count,
    output logic [31:0]       stat_ack_datagram_count,
    output logic [31:0]       stat_ack_segment_count,
    output logic [31:0]       stat_packet_error_count,
    output logic              error_valid,
    output logic [3:0]        error_code,
    output logic              error_sticky,
    output logic              busy,
    output logic              session_active
);
    initial begin
        if (MTU < 48 || MTU > 65535) begin
            $error("MTU must be in the range 48..65535");
        end
        if (MSS < 1 || MSS > MTU - kcp_pkg::KCP_OVERHEAD) begin
            $error("MSS must be in the range 1..MTU minus KCP overhead");
        end
        if (RX_ACK_DEPTH < (MTU + kcp_pkg::KCP_OVERHEAD - 1) / kcp_pkg::KCP_OVERHEAD ||
            RX_EVENT_DEPTH < (MTU + kcp_pkg::KCP_OVERHEAD - 1) / kcp_pkg::KCP_OVERHEAD ||
            RX_PENDING_DEPTH < (MTU + kcp_pkg::KCP_OVERHEAD - 1) / kcp_pkg::KCP_OVERHEAD) begin
            $error("RX queues must hold every segment in a maximum-size datagram");
        end
    end

    // Internal session reset merging rst, a disabled session and RESET-mode
    // reconnects; drives both instances below. reconnect_reset/resume are the
    // qualified handshake results; tx/rx_reconnect_ready report the per-half
    // safe boundaries consulted for RESUME.
    logic core_rst;
    logic mode_stream;
    logic reconnect_reset;
    logic reconnect_resume;
    logic tx_reconnect_ready;
    logic rx_reconnect_ready;
    logic tx_s_msg_ready;
    logic tx_s_axis_tready;
    logic tx_m_udp_axis_tvalid;
    logic rx_s_udp_axis_tready;
    logic rx_m_msg_valid;
    logic rx_m_axis_tvalid;
    // RX->TX plumbing: per-segment control micro-ops (cmd/ts/sn/una/wnd) in
    // datagram order, the committed ACK (sn,ts) queue whose pending count
    // snapshots each ACK datagram's size, and the datagram commit handshake.
    // ACK/UNA/wnd events drive slot retirement, retransmission and RTT/RTO;
    // WASK requests a WINS reply, and every consumed event refreshes keepalive.
    logic input_valid;
    logic input_ready;
    logic [7:0] input_cmd;
    logic [31:0] input_ts;
    logic [31:0] input_sn;
    logic [31:0] input_una;
    logic [15:0] input_wnd;
    logic packet_done;
    logic packet_ready;
    logic ack_valid;
    logic ack_ready;
    logic [31:0] ack_sn;
    logic [31:0] ack_ts;
    logic [15:0] ack_pending;
    logic rx_error_valid;
    logic [3:0] rx_error_code;
    logic rx_error_sticky;
    logic tx_error_valid;
    logic [1:0] tx_error_code;
    logic tx_error_sticky;
    logic rx_busy;
    logic tx_busy;

    logic [31:0] snd_una_int;
    logic [31:0] snd_nxt_int;
    logic [31:0] rcv_nxt_int;
    logic [15:0] rmt_wnd_int;
    logic [15:0] rcv_wnd_int;
    logic [31:0] inflight_count_int;
    logic [15:0] queued_count_int;
    logic [15:0] slot_count_int;
    logic signed [31:0] srtt_ms_int;
    logic signed [31:0] rttval_ms_int;
    logic signed [31:0] rto_ms_int;
    logic [31:0] cwnd_int;
    logic [31:0] ssthresh_int;
    logic dead_link_int;
    logic peer_seen_int;
    logic [31:0] last_rx_ms_int;
    logic keepalive_dead_link_int;
    logic [31:0] stat_keepalive_count_int;
    logic [31:0] stat_timeout_count_int;
    logic [31:0] stat_fast_count_int;
    logic [31:0] stat_ack_datagram_count_int;
    logic [31:0] stat_ack_segment_count_int;
    logic [31:0] stat_packet_error_count_int;
    logic error_valid_int;
    logic [3:0] error_code_int;
    logic error_sticky_int;
    logic busy_int;

    // Reconnect arbitration: RESUME needs both halves at a safe boundary while
    // RESET fires immediately; core_rst folds that together with rst and the
    // session-enable gate, and every external handshake below is additionally
    // gated on session_active so streams stall while the core is down.
    assign session_reconnect_ready = !rst && session_enable &&
                                     (cfg_reconnect_mode == kcp_pkg::KCP_RECONNECT_RESET ||
                                      (tx_reconnect_ready && rx_reconnect_ready));
    assign reconnect_reset = session_reconnect_valid && session_reconnect_ready &&
                             cfg_reconnect_mode == kcp_pkg::KCP_RECONNECT_RESET;
    assign reconnect_resume = session_reconnect_valid && session_reconnect_ready &&
                              cfg_reconnect_mode == kcp_pkg::KCP_RECONNECT_RESUME;
    assign core_rst = rst || !session_enable || reconnect_reset;
    assign session_active = !core_rst;

    // Configuration is sampled while the session is closed and stays stable
    // across RESUME, which preserves the selected frontend and its contents.
    always_ff @(posedge clk) begin
        if (rst || !session_enable || reconnect_reset) begin
            mode_stream <= cfg_stream;
        end
    end

    assign s_msg_ready = session_active && tx_s_msg_ready;
    assign s_tx_axis_tready = session_active && tx_s_axis_tready;
    assign s_udp_axis_tready = session_active && rx_s_udp_axis_tready;
    assign m_msg_valid = session_active && rx_m_msg_valid;
    assign m_rx_axis_tvalid = session_active && rx_m_axis_tvalid;
    assign m_udp_axis_tvalid = session_active && tx_m_udp_axis_tvalid;

    // Receive datapath: parse datagrams, dedup/reorder PUSH segments into the
    // external RX slots, reassemble messages and queue ACKs/window updates.
    kcp_rx_core #(
        .RCV_SLOTS(RCV_SLOTS), .ACK_DEPTH(RX_ACK_DEPTH),
        .EVENT_DEPTH(RX_EVENT_DEPTH), .PENDING_DEPTH(RX_PENDING_DEPTH),
        .MAX_PAYLOAD_BYTES(MSS), .MEM_READ_LATENCY(MEM_READ_LATENCY)
    ) rx (
        .clk(clk), .rst(core_rst), .cfg_conv(cfg_conv), .cfg_rcv_wnd(cfg_rcv_wnd),
        .cfg_stream(mode_stream),
        .cfg_rcv_nxt_valid(cfg_rcv_nxt_valid), .cfg_rcv_nxt(cfg_rcv_nxt),
        .s_udp_axis_tdata(s_udp_axis_tdata), .s_udp_axis_tkeep(s_udp_axis_tkeep),
        .s_udp_axis_tvalid(s_udp_axis_tvalid), .s_udp_axis_tready(rx_s_udp_axis_tready),
        .s_udp_axis_tlast(s_udp_axis_tlast), .s_udp_axis_tuser(s_udp_axis_tuser),
        .m_msg_valid(rx_m_msg_valid), .m_msg_ready(m_msg_ready),
        .m_msg_length(m_msg_length), .m_msg_fragments(m_msg_fragments),
        .m_axis_tdata(m_rx_axis_tdata), .m_axis_tkeep(m_rx_axis_tkeep),
        .m_axis_tvalid(rx_m_axis_tvalid), .m_axis_tready(m_rx_axis_tready),
        .m_axis_tlast(m_rx_axis_tlast), .msg_done(rx_msg_done),
        .m_payload_write(rx_payload_write), .m_payload_slot(rx_payload_slot),
        .m_payload_offset(rx_payload_offset), .m_payload_data(rx_payload_data),
        .m_payload_keep(rx_payload_keep), .m_payload_last(rx_payload_last),
        .m_payload_write_ready(rx_payload_write_ready),
        .m_mem_read_valid(rx_mem_read_valid), .m_mem_read_ready(rx_mem_read_ready),
        .m_mem_read_slot(rx_mem_read_slot),
        .m_mem_read_offset(rx_mem_read_offset), .m_mem_read_bytes(rx_mem_read_bytes),
        .s_mem_read_data(rx_mem_read_data), .s_mem_read_response_valid(rx_mem_read_response_valid),
        .m_ack_valid(ack_valid), .m_ack_ready(ack_ready),
        .m_ack_sn(ack_sn), .m_ack_ts(ack_ts), .m_ack_pending(ack_pending),
        .m_input_valid(input_valid), .m_input_ready(input_ready),
        .m_input_cmd(input_cmd), .m_input_ts(input_ts), .m_input_sn(input_sn),
        .m_input_una(input_una), .m_input_wnd(input_wnd),
        .m_packet_done(packet_done), .m_packet_ready(packet_ready),
        .rcv_nxt(rcv_nxt_int), .rcv_wnd(rcv_wnd_int), .queued_count(queued_count_int),
        .slot_count(slot_count_int), .rx_slot_allocated(rx_slot_allocated),
        .error_valid(rx_error_valid), .error_code(rx_error_code),
        .error_sticky(rx_error_sticky), .stat_packet_error_count(stat_packet_error_count_int),
        .busy(rx_busy), .reconnect_ready(rx_reconnect_ready)
    );

    // Transmit datapath: fragmentation, send window, RTT/RTO, fast/timeout
    // retransmission, zero-window probing and ACK aggregation; consumes the
    // RX-side control events, ACK samples and rcv_nxt/rcv_wnd from above.
    kcp_tx_core #(
        .SND_SLOTS(SND_SLOTS), .MSS(MSS), .MTU(MTU), .MEM_READ_LATENCY(MEM_READ_LATENCY)
    ) tx (
        .clk(clk), .rst(core_rst), .cfg_conv(cfg_conv), .cfg_snd_wnd(cfg_snd_wnd),
        .cfg_nocwnd(cfg_nocwnd), .cfg_stream(mode_stream), .cfg_nodelay(cfg_nodelay),
        .cfg_fastresend(cfg_fastresend), .cfg_fastlimit(cfg_fastlimit), .cfg_dead_link(cfg_dead_link),
        .cfg_interval_ms(cfg_interval_ms), .cfg_min_rto_ms(cfg_min_rto_ms),
        .cfg_keepalive_interval_ms(cfg_keepalive_interval_ms),
        .cfg_keepalive_timeout_ms(cfg_keepalive_timeout_ms),
        .current_ms(current_ms), .session_resume(reconnect_resume),
        .session_flush(session_reconnect_valid &&
                        cfg_reconnect_mode == kcp_pkg::KCP_RECONNECT_RESUME),
        .rx_nxt(rcv_nxt), .rx_wnd(rcv_wnd),
        .s_msg_valid(s_msg_valid), .s_msg_ready(tx_s_msg_ready),
        .s_msg_length(s_msg_length), .s_axis_tdata(s_tx_axis_tdata),
        .s_axis_tkeep(s_tx_axis_tkeep), .s_axis_tvalid(s_tx_axis_tvalid),
        .s_axis_tready(tx_s_axis_tready), .s_axis_tlast(s_tx_axis_tlast),
        .tx_msg_done(tx_msg_done),
        .s_input_valid(input_valid), .s_input_ready(input_ready),
        .s_input_cmd(input_cmd), .s_input_ts(input_ts), .s_input_sn(input_sn),
        .s_input_una(input_una), .s_input_wnd(input_wnd),
        .s_packet_done(packet_done), .s_packet_ready(packet_ready),
        .s_ack_valid(ack_valid), .s_ack_ready(ack_ready),
        .s_ack_sn(ack_sn), .s_ack_ts(ack_ts), .s_ack_pending(ack_pending),
        .m_udp_axis_tdata(m_udp_axis_tdata), .m_udp_axis_tkeep(m_udp_axis_tkeep),
        .m_udp_axis_tvalid(tx_m_udp_axis_tvalid), .m_udp_axis_tready(m_udp_axis_tready),
        .m_udp_axis_tlast(m_udp_axis_tlast), .m_udp_axis_tuser(m_udp_axis_tuser),
        .m_udp_axis_frame_len(m_udp_axis_frame_len),
        .m_payload_write(tx_payload_write), .m_payload_slot(tx_payload_slot),
        .m_payload_offset(tx_payload_offset), .m_payload_data(tx_payload_data),
        .m_payload_keep(tx_payload_keep), .m_payload_last(tx_payload_last),
        .m_payload_write_ready(tx_payload_write_ready),
        .m_mem_read_valid(tx_mem_read_valid), .m_mem_read_ready(tx_mem_read_ready),
        .m_mem_read_slot(tx_mem_read_slot),
        .m_mem_read_offset(tx_mem_read_offset), .m_mem_read_bytes(tx_mem_read_bytes),
        .s_mem_read_data(tx_mem_read_data), .s_mem_read_response_valid(tx_mem_read_response_valid), .snd_una(snd_una_int), .snd_nxt(snd_nxt_int),
        .rmt_wnd(rmt_wnd_int), .srtt_ms(srtt_ms_int), .rttval_ms(rttval_ms_int), .rto_ms(rto_ms_int),
        .cwnd(cwnd_int), .ssthresh(ssthresh_int), .tx_slot_valid(tx_slot_valid),
        .dead_link(dead_link_int), .peer_seen(peer_seen_int), .last_rx_ms(last_rx_ms_int),
        .keepalive_dead_link(keepalive_dead_link_int),
        .stat_keepalive_count(stat_keepalive_count_int),
        .stat_timeout_count(stat_timeout_count_int), .stat_fast_count(stat_fast_count_int),
        .stat_ack_datagram_count(stat_ack_datagram_count_int),
        .stat_ack_segment_count(stat_ack_segment_count_int), .error_valid(tx_error_valid),
        .error_code(tx_error_code), .error_sticky(tx_error_sticky), .busy(tx_busy),
        .reconnect_ready(tx_reconnect_ready)
    );

    // In-flight segments as a modular 32-bit difference.
    assign inflight_count_int = snd_nxt_int - snd_una_int;
    // Merged errors: RX wins a same-cycle code collision (RX codes are 4 bit,
    // TX 2 bit); sticky flags and busy OR across both halves.
    assign error_valid_int = rx_error_valid || tx_error_valid;
    assign error_code_int = rx_error_valid ? rx_error_code : {2'b0, tx_error_code};
    assign error_sticky_int = rx_error_sticky || tx_error_sticky;
    assign busy_int = rx_busy || tx_busy;

    // Pollable protocol state and errors cross the core boundary through one
    // register stage. Real-time control and streaming handshakes stay direct.
    always_ff @(posedge clk) begin
        if (core_rst) begin
            snd_una <= 0;
            snd_nxt <= 0;
            rcv_nxt <= 0;
            rmt_wnd <= 128;
            rcv_wnd <= cfg_rcv_wnd;
            inflight_count <= 0;
            queued_count <= 0;
            slot_count <= 0;
            srtt_ms <= 0;
            rttval_ms <= 0;
            rto_ms <= kcp_pkg::KCP_RTO_DEFAULT;
            cwnd <= 1;
            ssthresh <= 2;
            dead_link <= 1'b0;
            peer_seen <= 1'b0;
            last_rx_ms <= 0;
            keepalive_dead_link <= 1'b0;
            stat_keepalive_count <= 0;
            stat_timeout_count <= 0;
            stat_fast_count <= 0;
            stat_ack_datagram_count <= 0;
            stat_ack_segment_count <= 0;
            stat_packet_error_count <= 0;
            error_valid <= 1'b0;
            error_code <= 0;
            error_sticky <= 1'b0;
            busy <= 1'b0;
        end else begin
            snd_una <= snd_una_int;
            snd_nxt <= snd_nxt_int;
            rcv_nxt <= rcv_nxt_int;
            rmt_wnd <= rmt_wnd_int;
            rcv_wnd <= rcv_wnd_int;
            inflight_count <= inflight_count_int;
            queued_count <= queued_count_int;
            slot_count <= slot_count_int;
            srtt_ms <= srtt_ms_int;
            rttval_ms <= rttval_ms_int;
            rto_ms <= rto_ms_int;
            cwnd <= cwnd_int;
            ssthresh <= ssthresh_int;
            dead_link <= dead_link_int;
            peer_seen <= peer_seen_int;
            last_rx_ms <= last_rx_ms_int;
            keepalive_dead_link <= keepalive_dead_link_int;
            stat_keepalive_count <= stat_keepalive_count_int;
            stat_timeout_count <= stat_timeout_count_int;
            stat_fast_count <= stat_fast_count_int;
            stat_ack_datagram_count <= stat_ack_datagram_count_int;
            stat_ack_segment_count <= stat_ack_segment_count_int;
            stat_packet_error_count <= stat_packet_error_count_int;
            error_valid <= error_valid_int;
            error_code <= error_code_int;
            error_sticky <= error_sticky_int;
            busy <= busy_int;
        end
    end

`ifdef KCP_ENABLE_SVA
    kcp_handshake_sva #(.PAYLOAD_W(32)) sva_s_msg (
        .clk(clk), .rst(core_rst), .valid(s_msg_valid), .ready(s_msg_ready),
        .payload(s_msg_length)
    );
    kcp_handshake_sva #(.PAYLOAD_W(40)) sva_m_msg (
        .clk(clk), .rst(core_rst), .valid(m_msg_valid), .ready(m_msg_ready),
        .payload({m_msg_fragments, m_msg_length})
    );
    kcp_axis_sva sva_s_tx_axis (
        .clk(clk), .rst(core_rst), .data(s_tx_axis_tdata), .keep(s_tx_axis_tkeep),
        .valid(s_tx_axis_tvalid), .ready(s_tx_axis_tready), .last(s_tx_axis_tlast),
        .user(1'b0), .frame_len(16'd0)
    );
    kcp_axis_sva sva_m_rx_axis (
        .clk(clk), .rst(core_rst), .data(m_rx_axis_tdata), .keep(m_rx_axis_tkeep),
        .valid(m_rx_axis_tvalid), .ready(m_rx_axis_tready), .last(m_rx_axis_tlast),
        .user(1'b0), .frame_len(16'd0)
    );
    kcp_axis_sva #(.USER_EN(1'b1)) sva_s_udp_axis (
        .clk(clk), .rst(core_rst), .data(s_udp_axis_tdata), .keep(s_udp_axis_tkeep),
        .valid(s_udp_axis_tvalid), .ready(s_udp_axis_tready), .last(s_udp_axis_tlast),
        .user(s_udp_axis_tuser), .frame_len(16'd0)
    );
    kcp_axis_sva #(.USER_EN(1'b1), .FRAME_LEN_EN(1'b1)) sva_m_udp_axis (
        .clk(clk), .rst(core_rst), .data(m_udp_axis_tdata), .keep(m_udp_axis_tkeep),
        .valid(m_udp_axis_tvalid), .ready(m_udp_axis_tready), .last(m_udp_axis_tlast),
        .user(m_udp_axis_tuser), .frame_len(m_udp_axis_frame_len)
    );
`endif
endmodule

`default_nettype wire
