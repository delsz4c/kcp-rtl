`timescale 1ns / 1ps
`default_nettype none

module kcp_stream_tb #(
    parameter int unsigned RCV_SLOTS = 32,
    parameter int unsigned SND_SLOTS = 32,
    parameter int unsigned MTU = 56,
    parameter int unsigned MSS = 32
) (
    input  wire logic        clk,
    input  wire logic        rst,
    input  wire logic        session_enable,
    input  wire logic        session_reconnect_valid,
    output wire logic        session_reconnect_ready,
    input  wire logic        cfg_reconnect_mode,
    input  wire logic        cfg_stream,
    output wire logic        stream_active,
    input  wire logic [31:0] current_ms,
    input  wire logic [63:0] s_tx_axis_tdata,
    input  wire logic [7:0]  s_tx_axis_tkeep,
    input  wire logic        s_tx_axis_tvalid,
    output wire logic        s_tx_axis_tready,
    input  wire logic        s_tx_axis_tlast,
    output wire logic        tx_msg_done,
    output wire logic        m_msg_valid,
    output wire logic [63:0] m_rx_axis_tdata,
    output wire logic [7:0]  m_rx_axis_tkeep,
    output wire logic        m_rx_axis_tvalid,
    input  wire logic        m_rx_axis_tready,
    output wire logic        m_rx_axis_tlast,
    output wire logic        rx_msg_done,
    input  wire logic [63:0] s_udp_axis_tdata,
    input  wire logic [7:0]  s_udp_axis_tkeep,
    input  wire logic        s_udp_axis_tvalid,
    output wire logic        s_udp_axis_tready,
    input  wire logic        s_udp_axis_tlast,
    output wire logic [63:0] m_udp_axis_tdata,
    output wire logic [7:0]  m_udp_axis_tkeep,
    output wire logic        m_udp_axis_tvalid,
    input  wire logic        m_udp_axis_tready,
    output wire logic        m_udp_axis_tlast,
    output wire logic        m_udp_axis_tuser,
    output wire logic [31:0] snd_una,
    output wire logic [31:0] snd_nxt,
    output wire logic [31:0] rcv_nxt,
    output wire logic [15:0] queued_count,
    output wire logic [15:0] slot_count,
    output wire logic [31:0] stat_timeout_count,
    output wire logic        error_valid,
    output wire logic [3:0]  error_code,
    output wire logic        error_sticky,
    output wire logic        busy,
    output wire logic        session_active
);
    logic rx_payload_write;
    logic [$clog2(RCV_SLOTS)-1:0] rx_payload_slot;
    logic [15:0] rx_payload_offset;
    logic [63:0] rx_payload_data;
    logic [7:0] rx_payload_keep;
    logic rx_mem_read_valid;
    logic [$clog2(RCV_SLOTS)-1:0] rx_mem_read_slot;
    logic [15:0] rx_mem_read_offset;
    logic [3:0] rx_mem_read_bytes;
    logic [63:0] rx_mem_read_data;
    logic tx_payload_write;
    logic [$clog2(SND_SLOTS)-1:0] tx_payload_slot;
    logic [15:0] tx_payload_offset;
    logic [63:0] tx_payload_data;
    logic [7:0] tx_payload_keep;
    logic tx_mem_read_valid;
    logic [$clog2(SND_SLOTS)-1:0] tx_mem_read_slot;
    logic [15:0] tx_mem_read_offset;
    logic [3:0] tx_mem_read_bytes;
    logic [63:0] tx_mem_read_data;
    logic [7:0] rx_memory [0:RCV_SLOTS-1][0:MSS-1];
    logic [7:0] tx_memory [0:SND_SLOTS-1][0:MSS-1];

    kcp_session #(
        .RCV_SLOTS(RCV_SLOTS), .SND_SLOTS(SND_SLOTS), .MTU(MTU), .MSS(MSS)
    ) session (
        .clk(clk), .rst(rst), .session_enable(session_enable),
        .session_reconnect_valid(session_reconnect_valid),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode(cfg_reconnect_mode), .cfg_conv(32'h11223344),
        .cfg_snd_wnd(16'd16), .cfg_rcv_wnd(16'd16), .cfg_nocwnd(1'b1),
        .cfg_stream(cfg_stream),
        .rx_payload_write_ready(1'b1), .rx_mem_read_ready(1'b1),
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0), .current_ms(current_ms),
        .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
        .s_msg_valid(1'b0), .s_msg_ready(), .s_msg_length(32'd0),
        .s_tx_axis_tdata(s_tx_axis_tdata), .s_tx_axis_tkeep(s_tx_axis_tkeep),
        .s_tx_axis_tvalid(s_tx_axis_tvalid), .s_tx_axis_tready(s_tx_axis_tready),
        .s_tx_axis_tlast(s_tx_axis_tlast), .tx_msg_done(tx_msg_done),
        .m_msg_valid(m_msg_valid), .m_msg_ready(1'b0), .m_msg_length(), .m_msg_fragments(),
        .m_rx_axis_tdata(m_rx_axis_tdata), .m_rx_axis_tkeep(m_rx_axis_tkeep),
        .m_rx_axis_tvalid(m_rx_axis_tvalid), .m_rx_axis_tready(m_rx_axis_tready),
        .m_rx_axis_tlast(m_rx_axis_tlast), .rx_msg_done(rx_msg_done),
        .s_udp_axis_tdata(s_udp_axis_tdata), .s_udp_axis_tkeep(s_udp_axis_tkeep),
        .s_udp_axis_tvalid(s_udp_axis_tvalid), .s_udp_axis_tready(s_udp_axis_tready),
        .s_udp_axis_tlast(s_udp_axis_tlast), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(m_udp_axis_tdata), .m_udp_axis_tkeep(m_udp_axis_tkeep),
        .m_udp_axis_tvalid(m_udp_axis_tvalid), .m_udp_axis_tready(m_udp_axis_tready),
        .m_udp_axis_tlast(m_udp_axis_tlast), .m_udp_axis_tuser(m_udp_axis_tuser),
        .m_udp_axis_frame_len(),
        .rx_payload_write(rx_payload_write), .rx_payload_slot(rx_payload_slot),
        .rx_payload_offset(rx_payload_offset), .rx_payload_data(rx_payload_data),
        .rx_payload_keep(rx_payload_keep), .rx_payload_last(),
        .rx_mem_read_valid(rx_mem_read_valid), .rx_mem_read_slot(rx_mem_read_slot),
        .rx_mem_read_offset(rx_mem_read_offset), .rx_mem_read_bytes(rx_mem_read_bytes),
        .rx_mem_read_data(rx_mem_read_data),
        .tx_payload_write(tx_payload_write), .tx_payload_slot(tx_payload_slot),
        .tx_payload_offset(tx_payload_offset), .tx_payload_data(tx_payload_data),
        .tx_payload_keep(tx_payload_keep), .tx_payload_last(),
        .tx_mem_read_valid(tx_mem_read_valid), .tx_mem_read_slot(tx_mem_read_slot),
        .tx_mem_read_offset(tx_mem_read_offset), .tx_mem_read_bytes(tx_mem_read_bytes),
        .tx_mem_read_data(tx_mem_read_data), .snd_una(snd_una), .snd_nxt(snd_nxt),
        .rcv_nxt(rcv_nxt), .rmt_wnd(), .rcv_wnd(), .inflight_count(),
        .queued_count(queued_count), .slot_count(slot_count), .srtt_ms(), .rttval_ms(),
        .rto_ms(), .cwnd(), .ssthresh(), .dead_link(), .peer_seen(), .last_rx_ms(),
        .keepalive_dead_link(), .stat_keepalive_count(),
        .stat_timeout_count(stat_timeout_count), .stat_fast_count(),
        .stat_ack_datagram_count(), .stat_ack_segment_count(), .stat_packet_error_count(),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(busy), .session_active(session_active)
    );

    assign stream_active = session.mode_stream;

    always_ff @(posedge clk) begin
        if (rst) begin
            rx_mem_read_data <= 0;
            tx_mem_read_data <= 0;
        end else begin
            if (rx_payload_write) begin
                for (int lane = 0; lane < 8; lane++) begin
                    if (rx_payload_keep[lane]) begin
                        rx_memory[rx_payload_slot][rx_payload_offset + lane] <=
                            rx_payload_data[lane*8 +: 8];
                    end
                end
            end
            if (tx_payload_write) begin
                for (int lane = 0; lane < 8; lane++) begin
                    if (tx_payload_keep[lane]) begin
                        tx_memory[tx_payload_slot][tx_payload_offset + lane] <=
                            tx_payload_data[lane*8 +: 8];
                    end
                end
            end
            if (rx_mem_read_valid) begin
                for (int lane = 0; lane < 8; lane++) begin
                    if (lane < rx_mem_read_bytes) begin
                        rx_mem_read_data[lane*8 +: 8] <=
                            rx_memory[rx_mem_read_slot][rx_mem_read_offset + lane];
                    end else begin
                        rx_mem_read_data[lane*8 +: 8] <= 0;
                    end
                end
            end
            if (tx_mem_read_valid) begin
                for (int lane = 0; lane < 8; lane++) begin
                    if (lane < tx_mem_read_bytes) begin
                        tx_mem_read_data[lane*8 +: 8] <=
                            tx_memory[tx_mem_read_slot][tx_mem_read_offset + lane];
                    end else begin
                        tx_mem_read_data[lane*8 +: 8] <= 0;
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
