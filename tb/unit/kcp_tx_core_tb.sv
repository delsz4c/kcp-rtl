`timescale 1ns / 1ps
`default_nettype none

module kcp_tx_core_tb #(
    parameter int unsigned SND_SLOTS = 8,
    parameter int unsigned MSS = 16,
    parameter int unsigned MTU = 96
) (
    input  wire logic clk,
    input  wire logic rst,
    input  wire logic [31:0] cfg_conv,
    input  wire logic [15:0] cfg_snd_wnd,
    input  wire logic cfg_nocwnd,
    input  wire logic cfg_stream,
    input  wire logic [1:0] cfg_nodelay,
    input  wire logic [31:0] cfg_fastresend,
    input  wire logic [31:0] cfg_fastlimit,
    input  wire logic [31:0] cfg_dead_link,
    input  wire logic [31:0] cfg_interval_ms,
    input  wire logic [31:0] cfg_min_rto_ms,
    input  wire logic [31:0] cfg_keepalive_interval_ms,
    input  wire logic [31:0] cfg_keepalive_timeout_ms,
    input  wire logic [31:0] current_ms,
    input  wire logic session_resume,
    input  wire logic session_flush,
    input  wire logic [31:0] rx_nxt,
    input  wire logic [15:0] rx_wnd,
    input  wire logic s_msg_valid,
    output wire logic s_msg_ready,
    input  wire logic [31:0] s_msg_length,
    input  wire logic [63:0] s_axis_tdata,
    input  wire logic [7:0] s_axis_tkeep,
    input  wire logic s_axis_tvalid,
    output wire logic s_axis_tready,
    input  wire logic s_axis_tlast,
    output wire logic tx_msg_done,
    input  wire logic s_input_valid,
    output wire logic s_input_ready,
    input  wire logic [7:0] s_input_cmd,
    input  wire logic [31:0] s_input_ts,
    input  wire logic [31:0] s_input_sn,
    input  wire logic [31:0] s_input_una,
    input  wire logic [15:0] s_input_wnd,
    input  wire logic s_packet_done,
    output wire logic s_packet_ready,
    input  wire logic s_ack_valid,
    output wire logic s_ack_ready,
    input  wire logic [31:0] s_ack_sn,
    input  wire logic [31:0] s_ack_ts,
    // Committed ACK inventory: acks handed to the core minus acks already
    // emitted in datagrams, mirroring what rx reorder reports in a system.
    input  wire logic [15:0] s_ack_pending,
    output wire logic [63:0] m_udp_axis_tdata,
    output wire logic [7:0] m_udp_axis_tkeep,
    output wire logic m_udp_axis_tvalid,
    input  wire logic m_udp_axis_tready,
    output wire logic m_udp_axis_tlast,
    output wire logic m_udp_axis_tuser,
    output wire logic m_payload_write,
    output wire logic [$clog2(SND_SLOTS)-1:0] m_payload_slot,
    output wire logic [15:0] m_payload_offset,
    output wire logic [63:0] m_payload_data,
    output wire logic [7:0] m_payload_keep,
    output wire logic m_payload_last,
    output wire logic m_mem_read_valid,
    output wire logic [$clog2(SND_SLOTS)-1:0] m_mem_read_slot,
    output wire logic [15:0] m_mem_read_offset,
    output wire logic [3:0] m_mem_read_bytes,
    input  wire logic [63:0] s_mem_read_data,
    output wire logic [31:0] snd_una,
    output wire logic [31:0] snd_nxt,
    output wire logic [15:0] rmt_wnd,
    output wire logic signed [31:0] rto_ms,
    output wire logic [31:0] cwnd,
    output wire logic [31:0] ssthresh,
    output wire logic dead_link,
    output wire logic peer_seen,
    output wire logic [31:0] last_rx_ms,
    output wire logic keepalive_dead_link,
    output wire logic [31:0] stat_keepalive_count,
    output wire logic [31:0] stat_timeout_count,
    output wire logic [31:0] stat_fast_count,
    output wire logic error_valid,
    output wire logic [1:0] error_code,
    output wire logic error_sticky,
    output wire logic busy,
    output wire logic reconnect_ready,
    output wire logic dbg_slot0_valid,
    output wire logic dbg_slot0_ready,
    output wire logic dbg_slot0_busy,
    output wire logic dbg_slot0_acked,
    output wire logic [31:0] dbg_slot0_ts,
    output wire logic [31:0] dbg_slot0_resendts,
    output wire logic [31:0] dbg_slot0_xmit,
    output wire logic [31:0] dbg_slot0_fastack,
    output wire logic dbg_slot1_valid,
    output wire logic dbg_slot1_ready,
    output wire logic dbg_slot1_busy,
    output wire logic dbg_slot1_acked,
    output wire logic [31:0] dbg_slot1_xmit,
    output wire logic [31:0] dbg_slot1_fastack,
    output wire logic dbg_slot2_valid,
    output wire logic dbg_slot2_busy,
    output wire logic [31:0] dbg_slot2_fastack,
    output wire logic [1:0] dbg_window_state,
    output wire logic dbg_fast_candidate,
    output wire logic [31:0] dbg_fast_maxack,
    output wire logic dbg_req_valid,
    output wire logic [31:0] dbg_req_sn,
    output wire logic [1:0] dbg_req_reason,
    output wire logic dbg_active_valid,
    output wire logic [31:0] dbg_active_sn,
    output wire logic [31:0] dbg_active_len,
    output wire logic [1:0] dbg_active_reason,
    output wire logic dbg_req_transfer,
    output wire logic dbg_request_start,
    output wire logic dbg_request_done,
    output wire logic dbg_done_transfer,
    output wire logic dbg_message_error_sticky,
    output wire logic dbg_window_error_sticky,
    output wire logic [31:0] dbg_incr,
    output wire logic dbg_ca_busy,
    output wire logic [2:0] dbg_ca_state,
    output wire logic dbg_retrans_round_active,
    output wire logic dbg_retrans_round_boundary,
    output wire logic dbg_retrans_round_change,
    output wire logic dbg_retrans_round_lost,
    output wire logic dbg_retrans_round_commit,
    output wire logic [1:0] dbg_data_beat_index
);
    wire logic signed [31:0] srtt_ms;
    wire logic signed [31:0] rttval_ms;
    wire logic [31:0] stat_ack_datagram_count;
    wire logic [31:0] stat_ack_segment_count;

    kcp_tx_core #(
        .SND_SLOTS(SND_SLOTS), .MSS(MSS), .MTU(MTU)
    ) dut (
        .clk(clk), .rst(rst), .cfg_conv(cfg_conv), .cfg_snd_wnd(cfg_snd_wnd),
        .cfg_nocwnd(cfg_nocwnd), .cfg_stream(cfg_stream), .cfg_nodelay(cfg_nodelay),
        .cfg_fastresend(cfg_fastresend),
        .cfg_fastlimit(cfg_fastlimit), .cfg_dead_link(cfg_dead_link),
        .cfg_interval_ms(cfg_interval_ms), .cfg_min_rto_ms(cfg_min_rto_ms),
        .cfg_keepalive_interval_ms(cfg_keepalive_interval_ms),
        .cfg_keepalive_timeout_ms(cfg_keepalive_timeout_ms),
        .current_ms(current_ms), .session_resume(session_resume),
        .session_flush(session_flush), .rx_nxt(rx_nxt), .rx_wnd(rx_wnd),
        .s_msg_valid(s_msg_valid), .s_msg_ready(s_msg_ready), .s_msg_length(s_msg_length),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready),
        .s_axis_tlast(s_axis_tlast), .tx_msg_done(tx_msg_done),
        .s_input_valid(s_input_valid), .s_input_ready(s_input_ready),
        .s_input_cmd(s_input_cmd), .s_input_ts(s_input_ts), .s_input_sn(s_input_sn),
        .s_input_una(s_input_una), .s_input_wnd(s_input_wnd),
        .s_packet_done(s_packet_done), .s_packet_ready(s_packet_ready),
        .s_ack_valid(s_ack_valid), .s_ack_ready(s_ack_ready),
        .s_ack_sn(s_ack_sn), .s_ack_ts(s_ack_ts), .s_ack_pending(s_ack_pending),
        .m_udp_axis_tdata(m_udp_axis_tdata), .m_udp_axis_tkeep(m_udp_axis_tkeep),
        .m_udp_axis_tvalid(m_udp_axis_tvalid), .m_udp_axis_tready(m_udp_axis_tready),
        .m_udp_axis_tlast(m_udp_axis_tlast), .m_udp_axis_tuser(m_udp_axis_tuser),
        .m_payload_write(m_payload_write), .m_payload_slot(m_payload_slot),
        .m_payload_offset(m_payload_offset), .m_payload_data(m_payload_data),
        .m_payload_keep(m_payload_keep), .m_payload_last(m_payload_last),
        .m_payload_write_ready(1'b1), .m_mem_read_ready(1'b1),
        .m_mem_read_valid(m_mem_read_valid), .m_mem_read_slot(m_mem_read_slot),
        .m_mem_read_offset(m_mem_read_offset), .m_mem_read_bytes(m_mem_read_bytes),
        .s_mem_read_data(s_mem_read_data), .snd_una(snd_una), .snd_nxt(snd_nxt),
        .rmt_wnd(rmt_wnd), .srtt_ms(srtt_ms), .rttval_ms(rttval_ms), .rto_ms(rto_ms),
        .cwnd(cwnd), .ssthresh(ssthresh),
        .dead_link(dead_link), .peer_seen(peer_seen), .last_rx_ms(last_rx_ms),
        .keepalive_dead_link(keepalive_dead_link),
        .stat_keepalive_count(stat_keepalive_count),
        .stat_timeout_count(stat_timeout_count), .stat_fast_count(stat_fast_count),
        .stat_ack_datagram_count(stat_ack_datagram_count),
        .stat_ack_segment_count(stat_ack_segment_count),
        .error_valid(error_valid), .error_code(error_code),
        .error_sticky(error_sticky), .busy(busy), .reconnect_ready(reconnect_ready)
    );

    assign dbg_slot0_valid = dut.window.slot_valid[0];
    assign dbg_slot0_ready = dut.window.slot_ready[0];
    assign dbg_slot0_busy = dut.window.slot_busy[0];
    assign dbg_slot0_acked = dut.window.slot_acked[0];
    assign dbg_slot0_ts = dut.window.slot_ts[0];
    assign dbg_slot0_resendts = dut.window.slot_resendts[0];
    assign dbg_slot0_xmit = dut.window.slot_xmit[0];
    assign dbg_slot0_fastack = dut.window.slot_fastack[0];
    assign dbg_slot1_valid = dut.window.slot_valid[1];
    assign dbg_slot1_ready = dut.window.slot_ready[1];
    assign dbg_slot1_busy = dut.window.slot_busy[1];
    assign dbg_slot1_acked = dut.window.slot_acked[1];
    assign dbg_slot1_xmit = dut.window.slot_xmit[1];
    assign dbg_slot1_fastack = dut.window.slot_fastack[1];
    assign dbg_slot2_valid = dut.window.slot_valid[2];
    assign dbg_slot2_busy = dut.window.slot_busy[2];
    assign dbg_slot2_fastack = dut.window.slot_fastack[2];
    assign dbg_window_state = dut.window.state_reg;
    assign dbg_fast_candidate = dut.window.fast_candidate_reg;
    assign dbg_fast_maxack = dut.window.fast_maxack_reg;
    assign dbg_req_valid = dut.req_valid;
    assign dbg_req_sn = dut.req_sn;
    assign dbg_req_reason = dut.req_reason;
    assign dbg_active_valid = dut.window.request_active_reg;
    assign dbg_active_sn = dut.active_req_sn;
    assign dbg_active_len = dut.active_req_len;
    assign dbg_active_reason = dut.window.active_req_reason_reg;
    assign dbg_req_transfer = dut.req_valid && dut.req_ready;
    assign dbg_request_start = dut.request_start;
    assign dbg_request_done = dut.request_done;
    assign dbg_done_transfer = dut.request_done && dut.req_valid && dut.req_ready;
    assign dbg_message_error_sticky = dut.message_error_sticky;
    assign dbg_window_error_sticky = dut.window_error_sticky;
    assign dbg_incr = dut.window.incr;
    assign dbg_ca_busy = dut.window.ca_state_reg != 0;
    assign dbg_ca_state = dut.window.ca_state_reg;
    assign dbg_retrans_round_active = dut.window.retrans_round_active_reg;
    assign dbg_retrans_round_boundary = dut.window.retrans_round_boundary_reg;
    assign dbg_retrans_round_change = dut.window.retrans_round_change_reg;
    assign dbg_retrans_round_lost = dut.window.retrans_round_lost_reg;
    assign dbg_retrans_round_commit = dut.window.retrans_round_commit;
    assign dbg_data_beat_index = dut.data_beat_index_reg;
endmodule

`default_nettype wire
