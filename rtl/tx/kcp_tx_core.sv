`timescale 1ns / 1ps
`default_nettype none

// TX datapath top level: stitches together the selected message/stream
// application frontend, the send window (SN allocation, ACK/UNA retirement,
// retransmit scheduling,
// windows and congestion control), the external payload RAM reader, the
// single-segment PUSH encoder, the ACK aggregator and the window-
// probe/keepalive generator, arbitrated onto the UDP stream as whole frames
// by kcp_tx_arbiter. RX control events (una/ack/probe observations from the
// RX dispatch) enter a one-slot buffer and fan out to the send window and to
// the RTT estimator (ACK events, cmd 82); a datagram completion handshake
// only settles after the buffered event has been consumed.
module kcp_tx_core #(
    // SND_SLOTS is the power-of-two send slot count (sn mod SND_SLOTS
    // indexing); MSS defaults to MTU minus the 24-byte KCP header.
    parameter int unsigned SND_SLOTS = 1024,
    parameter int unsigned MTU = 1400,
    parameter int unsigned MSS = MTU - kcp_pkg::KCP_OVERHEAD,
    parameter int unsigned MEM_READ_LATENCY = 1
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [31:0]  cfg_conv,
    input  wire logic [15:0]  cfg_snd_wnd,
    input  wire logic         cfg_nocwnd,
    input  wire logic         cfg_stream,
    input  wire logic [1:0]   cfg_nodelay,
    input  wire logic [31:0]  cfg_fastresend,
    input  wire logic [31:0]  cfg_fastlimit,
    input  wire logic [31:0]  cfg_dead_link,
    input  wire logic [31:0]  cfg_interval_ms,
    input  wire logic [31:0]  cfg_min_rto_ms,
    input  wire logic [31:0]  cfg_keepalive_interval_ms,
    input  wire logic [31:0]  cfg_keepalive_timeout_ms,
    // current_ms: monotonic mod-2^32 millisecond time. session_resume:
    // RESUME reconnect request (reschedule unACKed segments, keep session
    // state). rx_nxt/rx_wnd: live RX-side state used as una/wnd in outgoing
    // segment headers.
    input  wire logic [31:0]  current_ms,
    input  wire logic         session_resume,
    input  wire logic         session_flush,
    input  wire logic [31:0]  rx_nxt,
    input  wire logic [15:0]  rx_wnd,
    // Application entry: message mode uses a length descriptor followed by
    // exactly that many bytes. Stream mode accepts arbitrary chunks; TLAST
    // closes the current partial KCP segment without creating a wire message.
    // tx_msg_done is message-mode only and is not a peer ACK indication.
    input  wire logic         s_msg_valid,
    output logic              s_msg_ready,
    input  wire logic [31:0]  s_msg_length,
    input  wire logic [63:0]  s_axis_tdata,
    input  wire logic [7:0]   s_axis_tkeep,
    input  wire logic         s_axis_tvalid,
    output logic              s_axis_tready,
    input  wire logic         s_axis_tlast,
    output logic              tx_msg_done,
    // RX control events (segment headers observed by the RX dispatch;
    // cmd/ts/sn/una/wnd as received). One event is buffered here; the
    // s_packet_done handshake completes the originating datagram only after
    // every buffered event has been consumed.
    input  wire logic         s_input_valid,
    output logic              s_input_ready,
    input  wire logic [7:0]   s_input_cmd,
    input  wire logic [31:0]  s_input_ts,
    input  wire logic [31:0]  s_input_sn,
    input  wire logic [31:0]  s_input_una,
    input  wire logic [15:0]  s_input_wnd,
    input  wire logic         s_packet_done,
    output logic              s_packet_ready,
    // ACK inventory from the RX side: (sn, ts) pairs to echo, with
    // s_ack_pending the committed count used by the aggregator snapshot.
    input  wire logic         s_ack_valid,
    output logic              s_ack_ready,
    input  wire logic [31:0]  s_ack_sn,
    input  wire logic [31:0]  s_ack_ts,
    input  wire logic [15:0]  s_ack_pending,
    // Arbitrated UDP-payload datagrams; m_udp_axis_frame_len is valid on the
    // first accepted beat of each frame (cut-through adapter contract).
    output logic [63:0]       m_udp_axis_tdata,
    output logic [7:0]        m_udp_axis_tkeep,
    output logic              m_udp_axis_tvalid,
    input  wire logic         m_udp_axis_tready,
    output logic              m_udp_axis_tlast,
    output logic              m_udp_axis_tuser,
    output logic [15:0]       m_udp_axis_frame_len,
    // External TX payload RAM: unacknowledged write port for accepted
    // fragments; configurable-latency read port below.
    output logic              m_payload_write,
    output logic [$clog2(SND_SLOTS)-1:0] m_payload_slot,
    output logic [15:0]       m_payload_offset,
    output logic [63:0]       m_payload_data,
    output logic [7:0]        m_payload_keep,
    output logic              m_payload_last,
    input  wire logic         m_payload_write_ready,
    output logic              m_mem_read_valid,
    input  wire logic         m_mem_read_ready,
    output logic [$clog2(SND_SLOTS)-1:0] m_mem_read_slot,
    output logic [15:0]       m_mem_read_offset,
    output logic [3:0]        m_mem_read_bytes,
    input  wire logic [63:0]  s_mem_read_data,
    input  wire logic         s_mem_read_response_valid,
    // Pollable protocol, window and congestion status.
    output logic [31:0]       snd_una,
    output logic [31:0]       snd_nxt,
    output logic [15:0]       rmt_wnd,
    output logic signed [31:0] srtt_ms,
    output logic signed [31:0] rttval_ms,
    output logic signed [31:0] rto_ms,
    output logic [31:0]       cwnd,
    output logic [31:0]       ssthresh,
    output logic [SND_SLOTS-1:0] tx_slot_valid,
    // Loss of peer: retransmission exhaustion or keepalive timeout.
    output logic              dead_link,
    output logic              peer_seen,
    output logic [31:0]       last_rx_ms,
    output logic              keepalive_dead_link,
    output logic [31:0]       stat_keepalive_count,
    output logic [31:0]       stat_timeout_count,
    output logic [31:0]       stat_fast_count,
    output logic [31:0]       stat_ack_datagram_count,
    output logic [31:0]       stat_ack_segment_count,
    output logic              error_valid,
    output logic [1:0]        error_code,
    output logic              error_sticky,
    output logic              busy,
    output logic              reconnect_ready
);
    initial begin
        if (MTU < 48 || MTU > 65535) begin
            $error("MTU must be in the range 48..65535");
        end
        if (MSS < 1 || MSS > MTU - kcp_pkg::KCP_OVERHEAD) begin
            $error("MSS must be in the range 1..MTU minus KCP overhead");
        end
    end

    logic rto_ack_ready;
    logic window_input_ready;
    logic input_valid_reg;
    logic [7:0] input_cmd_reg;
    logic [31:0] input_ts_reg;
    logic [31:0] input_sn_reg;
    logic [31:0] input_una_reg;
    logic [15:0] input_wnd_reg;
    logic window_packet_ready;
    logic signed [31:0] rto_value;
    logic seg_valid;
    logic seg_ready;
    logic [7:0] seg_frg;
    logic [31:0] seg_len;
    logic [63:0] seg_payload_tdata;
    logic [7:0] seg_payload_tkeep;
    logic seg_payload_tvalid;
    logic seg_payload_tready;
    logic seg_payload_tlast;
    logic message_seg_valid;
    logic message_seg_ready;
    logic [7:0] message_seg_frg;
    logic [31:0] message_seg_len;
    logic [63:0] message_payload_tdata;
    logic [7:0] message_payload_tkeep;
    logic message_payload_tvalid;
    logic message_payload_tready;
    logic message_payload_tlast;
    logic stream_seg_valid;
    logic stream_seg_ready;
    logic [7:0] stream_seg_frg;
    logic [31:0] stream_seg_len;
    logic [63:0] stream_payload_tdata;
    logic [7:0] stream_payload_tkeep;
    logic stream_payload_tvalid;
    logic stream_payload_tready;
    logic stream_payload_tlast;
    logic message_s_msg_ready;
    logic message_s_axis_tready;
    logic stream_s_axis_tready;
    logic message_done;
    logic message_payload_abort;
    logic message_error_valid;
    logic [1:0] message_error_code;
    logic stream_error_valid;
    logic [1:0] stream_error_code;
    logic stream_error_sticky;
    logic stream_busy;
    logic req_valid;
    logic req_ready;
    logic [31:0] req_sn;
    logic [7:0] req_frg;
    logic [31:0] req_len;
    logic [$clog2(SND_SLOTS)-1:0] req_slot;
    logic [31:0] req_ts;
    logic [31:0] req_una;
    logic [15:0] req_wnd;
    logic [1:0] req_reason;
    logic req_cancel;
    logic [31:0] active_req_sn;
    logic [31:0] active_req_len;
    logic payload_req_ready;
    logic payload_done;
    logic payload_abort;
    logic request_done;
    logic request_start;
    logic hdr_ready;
    logic [63:0] payload_tdata;
    logic [7:0] payload_tkeep;
    logic payload_tvalid;
    logic payload_tready;
    logic payload_tlast;
    logic [63:0] data_tdata;
    logic [63:0] data_output_tdata;
    logic [7:0] data_tkeep;
    logic data_tvalid;
    logic data_tready;
    logic data_tlast;
    logic data_tuser;
    logic data_done;
    logic data_frame_start;
    logic data_busy;
    logic [1:0] data_beat_index_reg;
    logic [31:0] data_ts_reg;
    logic [63:0] ack_tdata;
    logic [7:0] ack_tkeep;
    logic ack_tvalid;
    logic ack_tready;
    logic ack_tlast;
    logic [15:0] ack_frame_len;
    logic ack_busy;
    logic [63:0] probe_tdata;
    logic [7:0] probe_tkeep;
    logic probe_tvalid;
    logic probe_tready;
    logic probe_tlast;
    logic [15:0] probe_frame_len;
    logic probe_busy;
    logic [15:0] data_frame_len;
    logic arbiter_busy;
    logic message_busy;
    logic message_error_sticky;
    logic window_busy;
    logic window_error_sticky;
    logic window_dead_link;
    logic window_reconnect_ready;
    logic payload_busy;
    logic rto_sample_valid;
    logic rto_update_valid;

    // One-slot control event buffer with same-cycle retire-and-load: a new
    // event is accepted only while the window consumes the buffered one, and
    // an ACK event (82 = IKCP_CMD_ACK) additionally requires the RTT
    // estimator to take its timestamp sample in the same beat.
    assign s_input_ready = !input_valid_reg ||
                           (window_input_ready && (input_cmd_reg != 82 || rto_ack_ready));
    // Datagram completion waits until the buffered event has left.
    assign s_packet_ready = !input_valid_reg && window_packet_ready;
    assign rto_value = rto_ms;

    always_ff @(posedge clk) begin
        if (rst) begin
            input_valid_reg <= 1'b0;
            input_cmd_reg <= 0;
            input_ts_reg <= 0;
            input_sn_reg <= 0;
            input_una_reg <= 0;
            input_wnd_reg <= 0;
        end else if (s_input_ready) begin
            input_valid_reg <= s_input_valid;
            if (s_input_valid) begin
                input_cmd_reg <= s_input_cmd;
                input_ts_reg <= s_input_ts;
                input_sn_reg <= s_input_sn;
                input_una_reg <= s_input_una;
                input_wnd_reg <= s_input_wnd;
            end
        end
    end
    // A transmit request completes when its payload read drains, or for a
    // zero-length segment when its encoder frame finishes.
    assign request_done = payload_done || (active_req_len == 0 && data_done);
    // First beat of a DATA frame actually accepted by the arbiter; the
    // window keys its ts/xmit/resendts write-back and its retransmit and
    // dead-link accounting to this beat, so internal queueing and downstream
    // backpressure do not advance the retransmit clock.
    assign request_start = data_frame_start;
    // Header beat 1 carries {sn, ts}; the ts half is substituted with the
    // first-beat acceptance timestamp captured below.
    assign data_output_tdata = data_beat_index_reg == 1 ?
                               {data_tdata[63:32], data_ts_reg} : data_tdata;
    // Application format errors come from the selected message or stream
    // frontend; the window contributes to the sticky merge only.
    assign error_valid = cfg_stream ? stream_error_valid : message_error_valid;
    assign error_code = cfg_stream ? stream_error_code : message_error_code;
    assign error_sticky = (cfg_stream ? stream_error_sticky : message_error_sticky) ||
                          window_error_sticky;

    always_ff @(posedge clk) begin
        if (rst) begin
            data_beat_index_reg <= 0;
            data_ts_reg <= 0;
        end else begin
            if (request_start) begin
                data_ts_reg <= current_ms;
            end
            if (data_tvalid && data_tready) begin
                if (data_tlast) begin
                    data_beat_index_reg <= 0;
                end else if (data_beat_index_reg < 2) begin
                    data_beat_index_reg <= data_beat_index_reg + 1'b1;
                end
            end
        end
    end

    // RTT/RTO estimation from the timestamp of each consumed ACK event;
    // rto_ms feeds new and retransmitted segment scheduling in the window.
    kcp_rto_estimator rto_estimator (
        .clk(clk), .rst(rst),
        .ack_valid(input_valid_reg && window_input_ready && input_cmd_reg == 82),
        .ack_ready(rto_ack_ready), .current_ms(current_ms), .ack_ts(input_ts_reg),
        .interval_ms(cfg_interval_ms), .min_rto_ms(cfg_min_rto_ms),
        .srtt_ms(srtt_ms), .rttval_ms(rttval_ms), .rto_ms(rto_ms),
        .sample_valid(rto_sample_valid), .update_valid(rto_update_valid)
    );

    // The application frontend is selected for the lifetime of a session.
    // Both frontends emit the same segment descriptor/payload contract.
    assign s_msg_ready = !cfg_stream && message_s_msg_ready;
    assign s_axis_tready = cfg_stream ? stream_s_axis_tready : message_s_axis_tready;
    assign tx_msg_done = !cfg_stream && message_done;
    assign seg_valid = cfg_stream ? stream_seg_valid : message_seg_valid;
    assign seg_frg = cfg_stream ? stream_seg_frg : message_seg_frg;
    assign seg_len = cfg_stream ? stream_seg_len : message_seg_len;
    assign seg_payload_tdata = cfg_stream ? stream_payload_tdata : message_payload_tdata;
    assign seg_payload_tkeep = cfg_stream ? stream_payload_tkeep : message_payload_tkeep;
    assign seg_payload_tvalid = cfg_stream ? stream_payload_tvalid : message_payload_tvalid;
    assign seg_payload_tlast = cfg_stream ? stream_payload_tlast : message_payload_tlast;
    assign message_seg_ready = seg_ready && !cfg_stream;
    assign stream_seg_ready = seg_ready && cfg_stream;
    assign message_payload_tready = seg_payload_tready && !cfg_stream;
    assign stream_payload_tready = seg_payload_tready && cfg_stream;
    assign payload_abort = message_payload_abort && !cfg_stream;

    kcp_tx_message #(
        .MSS(MSS)
    ) message (
        .clk(clk), .rst(rst || cfg_stream),
        .s_msg_valid(s_msg_valid && !cfg_stream), .s_msg_ready(message_s_msg_ready),
        .s_msg_length(s_msg_length),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid && !cfg_stream), .s_axis_tready(message_s_axis_tready),
        .s_axis_tlast(s_axis_tlast),
        .m_seg_valid(message_seg_valid), .m_seg_ready(message_seg_ready),
        .m_seg_frg(message_seg_frg), .m_seg_len(message_seg_len),
        .m_payload_axis_tdata(message_payload_tdata),
        .m_payload_axis_tkeep(message_payload_tkeep),
        .m_payload_axis_tvalid(message_payload_tvalid),
        .m_payload_axis_tready(message_payload_tready),
        .m_payload_axis_tlast(message_payload_tlast),
        .payload_abort(message_payload_abort), .msg_done(message_done), .busy(message_busy),
        .error_valid(message_error_valid), .error_code(message_error_code),
        .error_sticky(message_error_sticky)
    );

    kcp_tx_stream #(
        .MSS(MSS)
    ) stream (
        .clk(clk), .rst(rst || !cfg_stream), .flush(session_flush && cfg_stream),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid && cfg_stream), .s_axis_tready(stream_s_axis_tready),
        .s_axis_tlast(s_axis_tlast),
        .m_seg_valid(stream_seg_valid), .m_seg_ready(stream_seg_ready),
        .m_seg_frg(stream_seg_frg), .m_seg_len(stream_seg_len),
        .m_payload_axis_tdata(stream_payload_tdata),
        .m_payload_axis_tkeep(stream_payload_tkeep),
        .m_payload_axis_tvalid(stream_payload_tvalid),
        .m_payload_axis_tready(stream_payload_tready),
        .m_payload_axis_tlast(stream_payload_tlast),
        .busy(stream_busy), .error_valid(stream_error_valid),
        .error_code(stream_error_code), .error_sticky(stream_error_sticky)
    );

    // Send window: fragment queueing, SN allocation, ACK/UNA retirement,
    // retransmit scan, windows and congestion control; emits transmit
    // requests naming external payload slots.
    kcp_tx_window #(
        .SND_SLOTS(SND_SLOTS), .MAX_PAYLOAD_BYTES(MSS)
    ) window (
        .clk(clk), .rst(rst), .current_ms(current_ms), .rx_rto(rto_value),
        .cfg_snd_wnd(cfg_snd_wnd), .cfg_nocwnd(cfg_nocwnd), .cfg_nodelay(cfg_nodelay),
        .cfg_fastresend(cfg_fastresend), .cfg_fastlimit(cfg_fastlimit),
        .cfg_dead_link(cfg_dead_link), .session_resume(session_resume),
        .rx_nxt(rx_nxt), .rx_wnd(rx_wnd),
        .s_seg_valid(seg_valid), .s_seg_ready(seg_ready), .s_seg_frg(seg_frg),
        .s_seg_len(seg_len), .s_payload_axis_tdata(seg_payload_tdata),
        .s_payload_axis_tkeep(seg_payload_tkeep), .s_payload_axis_tvalid(seg_payload_tvalid),
        .s_payload_axis_tready(seg_payload_tready), .s_payload_axis_tlast(seg_payload_tlast),
        .payload_abort(payload_abort),
        .m_payload_write(m_payload_write), .m_payload_slot(m_payload_slot),
        .m_payload_offset(m_payload_offset), .m_payload_data(m_payload_data),
        .m_payload_keep(m_payload_keep), .m_payload_last(m_payload_last),
        .m_payload_write_ready(m_payload_write_ready),
        .input_valid(input_valid_reg), .input_cmd(input_cmd_reg), .input_sn(input_sn_reg),
        .input_ts(input_ts_reg), .input_una(input_una_reg), .input_wnd(input_wnd_reg),
        .input_ready(window_input_ready), .packet_done(s_packet_done),
        .packet_ready(window_packet_ready),
        .m_req_valid(req_valid), .m_req_ready(req_ready), .m_req_sn(req_sn),
        .m_req_frg(req_frg), .m_req_len(req_len), .m_req_slot(req_slot),
        .m_req_ts(req_ts), .m_req_una(req_una), .m_req_wnd(req_wnd),
        .m_req_reason(req_reason), .m_req_cancel(req_cancel), .request_done(request_done),
        .request_done_sn(active_req_sn), .request_start(request_start),
        .active_req_sn(active_req_sn), .active_req_len(active_req_len),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rmt_wnd(rmt_wnd),
        .cwnd(cwnd), .ssthresh(ssthresh),
        .inflight_count(), .slot_valid_vector(tx_slot_valid), .dead_link(window_dead_link), .error_sticky(window_error_sticky),
        .busy(window_busy), .reconnect_ready(window_reconnect_ready),
        .stat_ack_count(), .stat_timeout_count(stat_timeout_count),
        .stat_fast_count(stat_fast_count)
    );

    // Present a transmit request only when the payload reader and the
    // encoder header path can both accept on the same beat; sticky errors
    // and an in-flight payload abort stall new requests.
    assign req_ready = hdr_ready && payload_req_ready && !error_sticky;

    // External payload slot RAM reader (configurable read latency).
    kcp_tx_payload #(
        .SND_SLOTS(SND_SLOTS), .MEM_READ_LATENCY(MEM_READ_LATENCY)
    ) payload_reader (
        .clk(clk), .rst(rst),
        .s_req_valid(req_valid && hdr_ready && !error_sticky && !payload_abort && !req_cancel),
        .s_req_ready(payload_req_ready),
        .s_req_slot(req_slot), .s_req_len(req_len),
        .m_mem_read_valid(m_mem_read_valid), .m_mem_read_ready(m_mem_read_ready),
        .m_mem_read_slot(m_mem_read_slot),
        .m_mem_read_offset(m_mem_read_offset), .m_mem_read_bytes(m_mem_read_bytes),
        .s_mem_read_data(s_mem_read_data), .s_mem_read_response_valid(s_mem_read_response_valid),
        .m_axis_tdata(payload_tdata), .m_axis_tkeep(payload_tkeep),
        .m_axis_tvalid(payload_tvalid), .m_axis_tready(payload_tready),
        .m_axis_tlast(payload_tlast), .request_done(payload_done), .busy(payload_busy)
    );

    // One PUSH segment per datagram; the command byte is fixed to 81
    // (IKCP_CMD_PUSH).
    kcp_tx_segment encoder (
        .clk(clk), .rst(rst),
        .s_hdr_valid(req_valid && payload_req_ready && !error_sticky && !payload_abort && !req_cancel),
        .s_hdr_ready(hdr_ready), .s_hdr_conv(cfg_conv), .s_hdr_cmd(8'd81),
        .s_hdr_frg(req_frg), .s_hdr_wnd(req_wnd), .s_hdr_ts(req_ts),
        .s_hdr_sn(req_sn), .s_hdr_una(req_una), .s_hdr_len(req_len),
        .s_payload_axis_tdata(payload_tdata), .s_payload_axis_tkeep(payload_tkeep),
        .s_payload_axis_tvalid(payload_tvalid), .s_payload_axis_tready(payload_tready),
        .s_payload_axis_tlast(payload_tlast),
        .m_axis_tdata(data_tdata), .m_axis_tkeep(data_tkeep),
        .m_axis_tvalid(data_tvalid), .m_axis_tready(data_tready),
        .m_axis_tlast(data_tlast), .m_axis_tuser(data_tuser),
        .m_axis_frame_len(data_frame_len), .busy(data_busy),
        .frame_done(data_done), .frame_start(data_frame_start), .frame_error()
    );

    // ACK aggregator: batches committed (sn, ts) pairs into MTU-sized
    // datagrams.
    kcp_tx_ack_aggregate #(
        .MTU(MTU)
    ) ack_aggregate (
        .clk(clk), .rst(rst), .cfg_conv(cfg_conv), .rx_nxt(rx_nxt), .rx_wnd(rx_wnd),
        .ack_pending(s_ack_pending),
        .s_ack_valid(s_ack_valid), .s_ack_ready(s_ack_ready),
        .s_ack_sn(s_ack_sn), .s_ack_ts(s_ack_ts),
        .m_axis_tdata(ack_tdata), .m_axis_tkeep(ack_tkeep),
        .m_axis_tvalid(ack_tvalid), .m_axis_tready(ack_tready),
        .m_axis_tlast(ack_tlast), .m_axis_frame_len(ack_frame_len), .busy(ack_busy),
        .stat_ack_count(stat_ack_segment_count), .stat_datagram_count(stat_ack_datagram_count)
    );

    // Zero-window probe and keepalive generator (WASK/WINS per the C probe
    // scheme); tracks peer activity from consumed control events.
    kcp_tx_probe probe (
        .clk(clk), .rst(rst), .current_ms(current_ms), .cfg_conv(cfg_conv),
        .cfg_keepalive_interval_ms(cfg_keepalive_interval_ms),
        .cfg_keepalive_timeout_ms(cfg_keepalive_timeout_ms),
        .rx_nxt(rx_nxt), .rx_wnd(rx_wnd), .rmt_wnd(rmt_wnd),
        .input_event(input_valid_reg && window_input_ready &&
                     (input_cmd_reg != 82 || rto_ack_ready)), .input_cmd(input_cmd_reg),
        .session_resume(session_resume), .m_axis_tdata(probe_tdata), .m_axis_tkeep(probe_tkeep),
        .m_axis_tvalid(probe_tvalid), .m_axis_tready(probe_tready),
        .m_axis_tlast(probe_tlast), .m_axis_frame_len(probe_frame_len),
        .peer_seen(peer_seen), .last_rx_ms(last_rx_ms),
        .keepalive_dead_link(keepalive_dead_link),
        .stat_keepalive_count(stat_keepalive_count), .busy(probe_busy)
    );

    // Retransmission exhaustion or keepalive timeout both report peer loss.
    assign dead_link = window_dead_link || keepalive_dead_link;

    // Whole-frame arbitration of ACK / PUSH data / probe frames onto the
    // UDP stream; ACK datagrams never carry tuser errors.
    kcp_tx_arbiter arbiter (
        .clk(clk), .rst(rst),
        .s_ack_axis_tdata(ack_tdata), .s_ack_axis_tkeep(ack_tkeep),
        .s_ack_axis_tvalid(ack_tvalid), .s_ack_axis_tready(ack_tready),
        .s_ack_axis_tlast(ack_tlast), .s_ack_axis_tuser(1'b0),
        .s_ack_axis_frame_len(ack_frame_len),
        .s_data_axis_tdata(data_output_tdata), .s_data_axis_tkeep(data_tkeep),
        .s_data_axis_tvalid(data_tvalid), .s_data_axis_tready(data_tready),
        .s_data_axis_tlast(data_tlast), .s_data_axis_tuser(data_tuser),
        .s_data_axis_frame_len(data_frame_len),
        .s_probe_axis_tdata(probe_tdata), .s_probe_axis_tkeep(probe_tkeep),
        .s_probe_axis_tvalid(probe_tvalid), .s_probe_axis_tready(probe_tready),
        .s_probe_axis_tlast(probe_tlast), .s_probe_axis_frame_len(probe_frame_len),
        .m_axis_tdata(m_udp_axis_tdata), .m_axis_tkeep(m_udp_axis_tkeep),
        .m_axis_tvalid(m_udp_axis_tvalid), .m_axis_tready(m_udp_axis_tready),
        .m_axis_tlast(m_udp_axis_tlast), .m_axis_tuser(m_udp_axis_tuser),
        .m_axis_frame_len(m_udp_axis_frame_len),
        .busy(arbiter_busy)
    );

    // busy aggregates every submodule; reconnect_ready requires all active TX
    // control/frame operations to reach a safe boundary. Unacked slots may remain.
    assign busy = (cfg_stream ? stream_busy : message_busy) || window_busy || payload_busy ||
                  data_busy || ack_busy || probe_busy || arbiter_busy;
    assign reconnect_ready = !(cfg_stream ? stream_busy : message_busy) && !input_valid_reg &&
                             !s_packet_done && !payload_busy && !data_busy && !ack_busy &&
                             !probe_busy && !arbiter_busy && window_reconnect_ready;
endmodule

`default_nettype wire
