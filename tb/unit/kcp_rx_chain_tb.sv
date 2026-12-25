`timescale 1ns / 1ps
`default_nettype none

module kcp_rx_chain_tb #(
    parameter int unsigned RCV_SLOTS = 128,
    parameter int unsigned MAX_PAYLOAD_BYTES = 1376
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [15:0]  cfg_rcv_wnd,
    input  wire logic         cfg_rcv_nxt_valid,
    input  wire logic [31:0]  cfg_rcv_nxt,

    input  wire logic         s_seg_valid,
    output wire logic         s_seg_ready,
    output wire logic         s_seg_overflow,
    input  wire logic [7:0]   s_seg_frg,
    input  wire logic [31:0]  s_seg_ts,
    input  wire logic [31:0]  s_seg_sn,
    input  wire logic [31:0]  s_seg_len,
    input  wire logic [63:0]  s_payload_axis_tdata,
    input  wire logic [7:0]   s_payload_axis_tkeep,
    input  wire logic         s_payload_axis_tvalid,
    output wire logic         s_payload_axis_tready,
    input  wire logic         s_payload_axis_tlast,
    input  wire logic         packet_done,
    input  wire logic         packet_error,
    output wire logic         packet_ready,

    output wire logic         m_ack_valid,
    input  wire logic         m_ack_ready,
    output wire logic [31:0]  m_ack_sn,
    output wire logic [31:0]  m_ack_ts,

    output wire logic         m_msg_valid,
    input  wire logic         m_msg_ready,
    output wire logic [31:0]  m_msg_length,
    output wire logic [7:0]   m_msg_fragments,
    output wire logic [63:0]  m_axis_tdata,
    output wire logic [7:0]   m_axis_tkeep,
    output wire logic         m_axis_tvalid,
    input  wire logic         m_axis_tready,
    output wire logic         m_axis_tlast,
    output wire logic         msg_done,

    output wire logic         mem_write_valid,
    output wire logic [$clog2(RCV_SLOTS)-1:0] mem_write_slot,
    output wire logic [15:0]  mem_write_offset,
    output wire logic [63:0]  mem_write_data,
    output wire logic [7:0]   mem_write_keep,
    output wire logic         mem_read_valid,
    output wire logic [$clog2(RCV_SLOTS)-1:0] mem_read_slot,
    output wire logic [15:0]  mem_read_offset,
    output wire logic [3:0]   mem_read_bytes,
    input  wire logic [63:0]  mem_read_data,

    output wire logic [31:0]  rcv_nxt,
    output wire logic [15:0]  rcv_wnd,
    output wire logic [15:0]  queued_count,
    output wire logic [15:0]  slot_count,
    output wire logic         busy,
    output wire logic         reorder_error_valid,
    output wire logic [2:0]   reorder_error_code,
    output wire logic         message_error_valid,
    output wire logic [2:0]   message_error_code
);
    logic reorder_busy;
    logic message_busy;
    logic config_ready;
    logic seg_valid;
    logic seg_ready;
    logic [7:0] seg_frg;
    logic [$clog2(RCV_SLOTS)-1:0] seg_slot;
    logic [15:0] seg_len;
    logic release_valid;
    logic [$clog2(RCV_SLOTS)-1:0] release_slot;
    logic [15:0] pending_count;
    logic [15:0] ack_count;
    logic [15:0] segment_count;
    logic [15:0] message_count;
    logic message_error_sticky;
    logic [31:0] unused [0:8];

    kcp_rx_reorder #(
        .RCV_SLOTS(RCV_SLOTS),
        .ACK_DEPTH(64),
        .PENDING_DEPTH(64),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES)
    ) reorder (
        .clk(clk),
        .rst(rst),
        .cfg_rcv_wnd(cfg_rcv_wnd),
        .cfg_rcv_nxt_valid(cfg_rcv_nxt_valid),
        .cfg_rcv_nxt(cfg_rcv_nxt),
        .config_ready(config_ready),
        .s_seg_valid(s_seg_valid),
        .s_seg_ready(s_seg_ready),
        .s_seg_overflow(s_seg_overflow),
        .s_seg_frg(s_seg_frg),
        .s_seg_ts(s_seg_ts),
        .s_seg_sn(s_seg_sn),
        .s_seg_len(s_seg_len),
        .s_payload_axis_tdata(s_payload_axis_tdata),
        .s_payload_axis_tkeep(s_payload_axis_tkeep),
        .s_payload_axis_tvalid(s_payload_axis_tvalid),
        .s_payload_axis_tready(s_payload_axis_tready),
        .s_payload_axis_tlast(s_payload_axis_tlast),
        .m_payload_write(mem_write_valid),
        .m_payload_slot(mem_write_slot),
        .m_payload_offset(mem_write_offset),
        .m_payload_data(mem_write_data),
        .m_payload_keep(mem_write_keep),
        .m_payload_last(), .m_payload_write_ready(1'b1),
        .packet_done(packet_done),
        .packet_error(packet_error),
        .packet_ready(packet_ready),
        .packet_fault(),
        .m_ack_valid(m_ack_valid),
        .m_ack_ready(m_ack_ready),
        .m_ack_sn(m_ack_sn),
        .m_ack_ts(m_ack_ts),
        .m_seg_valid(seg_valid),
        .m_seg_ready(seg_ready),
        .m_seg_slot(seg_slot),
        .m_seg_sn(),
        .m_seg_frg(seg_frg),
        .m_seg_len(seg_len),
        .release_valid(release_valid),
        .release_slot(release_slot),
        .rcv_nxt(rcv_nxt),
        .rcv_wnd(rcv_wnd),
        .queued_count(queued_count),
        .slot_count(slot_count),
        .pending_count(pending_count),
        .ack_count(ack_count),
        .busy(reorder_busy),
        .error_valid(reorder_error_valid),
        .error_code(reorder_error_code),
        .stat_duplicate_count(unused[0]),
        .stat_old_count(unused[1]),
        .stat_outside_count(unused[2]),
        .stat_commit_count(unused[3]),
        .stat_abort_count(unused[4]),
        .stat_error_count(unused[5])
    );

    kcp_rx_message #(
        .RCV_SLOTS(RCV_SLOTS),
        .SEG_DEPTH(128),
        .MSG_DEPTH(16),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES)
    ) message (
        .clk(clk),
        .rst(rst),
        .s_seg_valid(seg_valid),
        .s_seg_ready(seg_ready),
        .s_seg_frg(seg_frg),
        .s_seg_slot(seg_slot),
        .s_seg_len(seg_len),
        .m_msg_valid(m_msg_valid),
        .m_msg_ready(m_msg_ready),
        .m_msg_length(m_msg_length),
        .m_msg_fragments(m_msg_fragments),
        .m_mem_read_valid(mem_read_valid), .m_mem_read_ready(1'b1),
        .m_mem_read_slot(mem_read_slot),
        .m_mem_read_offset(mem_read_offset),
        .m_mem_read_bytes(mem_read_bytes),
        .s_mem_read_data(mem_read_data),
        .m_axis_tdata(m_axis_tdata),
        .m_axis_tkeep(m_axis_tkeep),
        .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready),
        .m_axis_tlast(m_axis_tlast),
        .release_valid(release_valid),
        .release_slot(release_slot),
        .msg_done(msg_done),
        .busy(message_busy),
        .segment_count(segment_count),
        .message_count(message_count),
        .error_valid(message_error_valid),
        .error_code(message_error_code),
        .error_sticky(message_error_sticky),
        .stat_message_count(unused[6]),
        .stat_fragment_count(unused[7]),
        .stat_error_count(unused[8])
    );

    assign busy = reorder_busy || message_busy;
endmodule

`default_nettype wire
