`timescale 1ns / 1ps
`default_nettype none

module kcp_tx_top_tb (
    input  wire logic clk,
    input  wire logic rst,
    input  wire logic session_enable,
    input  wire logic session_reconnect_valid,
    input  wire logic cfg_reconnect_mode,
    output wire logic session_reconnect_ready,
    input  wire logic [31:0] current_ms,
    input  wire logic s_msg_valid,
    output wire logic s_msg_ready,
    input  wire logic [31:0] s_msg_length,
    input  wire logic [63:0] s_tx_axis_tdata,
    input  wire logic [7:0] s_tx_axis_tkeep,
    input  wire logic s_tx_axis_tvalid,
    output wire logic s_tx_axis_tready,
    input  wire logic s_tx_axis_tlast,
    input  wire logic m_udp_axis_tready,
    output wire logic m_udp_axis_tvalid,
    output wire logic [3:0] error_code,
    output wire logic error_valid,
    output wire logic error_sticky,
    output wire logic session_active,
    output wire logic dbg_tx_error_sticky,
    output wire logic dbg_rx_error_sticky,
    output wire logic [31:0] snd_nxt
);
    kcp_session #(
        .RCV_SLOTS(8), .SND_SLOTS(8), .MSS(16), .MTU(96)
    ) dut (
        .clk(clk), .rst(rst), .session_enable(session_enable),
        .session_reconnect_valid(session_reconnect_valid),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode(cfg_reconnect_mode), .cfg_conv(32'h11223344),
        .cfg_snd_wnd(16'd128), .cfg_rcv_wnd(16'd128), .cfg_nocwnd(1'b1),
        .cfg_stream(1'b0),
        .rx_payload_write_ready(1'b1), .rx_mem_read_ready(1'b1),
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1), .cfg_nodelay(2'd0),
        .cfg_fastresend(32'd1000), .cfg_fastlimit(32'd0), .cfg_dead_link(32'd10),
        .cfg_interval_ms(32'd100), .cfg_min_rto_ms(32'd10),
        .cfg_keepalive_interval_ms(32'd0), .cfg_keepalive_timeout_ms(32'd0),
        .current_ms(current_ms),
        .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
        .s_msg_valid(s_msg_valid), .s_msg_ready(s_msg_ready), .s_msg_length(s_msg_length),
        .s_tx_axis_tdata(s_tx_axis_tdata), .s_tx_axis_tkeep(s_tx_axis_tkeep),
        .s_tx_axis_tvalid(s_tx_axis_tvalid), .s_tx_axis_tready(s_tx_axis_tready),
        .s_tx_axis_tlast(s_tx_axis_tlast), .tx_msg_done(),
        .m_msg_valid(), .m_msg_ready(1'b0), .m_msg_length(), .m_msg_fragments(),
        .m_rx_axis_tdata(), .m_rx_axis_tkeep(), .m_rx_axis_tvalid(),
        .m_rx_axis_tready(1'b0), .m_rx_axis_tlast(), .rx_msg_done(),
        .s_udp_axis_tdata(64'd0), .s_udp_axis_tkeep(8'd0), .s_udp_axis_tvalid(1'b0),
        .s_udp_axis_tready(), .s_udp_axis_tlast(1'b0), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(), .m_udp_axis_tkeep(), .m_udp_axis_tvalid(m_udp_axis_tvalid),
        .m_udp_axis_tready(m_udp_axis_tready), .m_udp_axis_tlast(), .m_udp_axis_tuser(),
        .rx_payload_write(), .rx_payload_slot(), .rx_payload_offset(), .rx_payload_data(),
        .rx_payload_keep(), .rx_payload_last(), .rx_mem_read_valid(), .rx_mem_read_slot(),
        .rx_mem_read_offset(), .rx_mem_read_bytes(), .rx_mem_read_data(64'd0),
        .tx_payload_write(), .tx_payload_slot(), .tx_payload_offset(), .tx_payload_data(),
        .tx_payload_keep(), .tx_payload_last(), .tx_mem_read_valid(), .tx_mem_read_slot(),
        .tx_mem_read_offset(), .tx_mem_read_bytes(), .tx_mem_read_data(64'd0),
        .snd_una(), .snd_nxt(snd_nxt), .rcv_nxt(), .rmt_wnd(), .rcv_wnd(),
        .inflight_count(), .queued_count(), .slot_count(), .srtt_ms(), .rttval_ms(),
        .rto_ms(), .dead_link(), .stat_timeout_count(), .stat_fast_count(),
        .stat_ack_datagram_count(), .stat_ack_segment_count(), .stat_packet_error_count(),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(), .session_active(session_active)
    );

    assign dbg_tx_error_sticky = dut.tx_error_sticky;
    assign dbg_rx_error_sticky = dut.rx_error_sticky;
endmodule

`default_nettype wire
