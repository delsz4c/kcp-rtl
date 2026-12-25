`timescale 1ns / 1ps
`default_nettype none

module kcp_tx_resume_frame_tb;
    logic clk = 0;
    logic rst = 1;
    logic session_enable = 1;
    logic session_reconnect_valid = 0;
    logic cfg_reconnect_mode = 1;
    logic [31:0] current_ms = 0;
    logic s_msg_valid = 0;
    logic [31:0] s_msg_length = 0;
    logic [63:0] s_tx_axis_tdata = 0;
    logic [7:0] s_tx_axis_tkeep = 0;
    logic s_tx_axis_tvalid = 0;
    logic s_tx_axis_tlast = 0;
    logic m_udp_axis_tready = 1;
    wire logic s_msg_ready;
    wire logic s_tx_axis_tready;
    wire logic session_reconnect_ready;
    wire logic m_udp_axis_tvalid;
    wire logic session_active;
    wire logic [31:0] snd_nxt;
    wire logic error_sticky;

    always #5 clk = ~clk;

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
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1),
        .cfg_nodelay(2'd0), .cfg_fastresend(32'd1000), .cfg_fastlimit(32'd0),
        .cfg_dead_link(32'd10), .cfg_interval_ms(32'd100), .cfg_min_rto_ms(32'd10),
        .cfg_keepalive_interval_ms(32'd0), .cfg_keepalive_timeout_ms(32'd0),
        .current_ms(current_ms), .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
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
        .error_valid(), .error_code(), .error_sticky(error_sticky),
        .busy(), .session_active(session_active)
    );

    task automatic send_message;
        begin
            @(negedge clk);
            s_msg_length = 8;
            s_msg_valid = 1'b1;
            begin : wait_msg_ready
                while (1) begin
                    @(posedge clk);
                    if (s_msg_ready) disable wait_msg_ready;
                end
            end
            @(negedge clk);
            s_msg_valid = 1'b0;
            s_tx_axis_tdata = 64'h626c6f636b656421;
            s_tx_axis_tkeep = 8'hff;
            s_tx_axis_tlast = 1'b1;
            s_tx_axis_tvalid = 1'b1;
            begin : wait_tx_ready
                while (1) begin
                    @(posedge clk);
                    if (s_tx_axis_tready) disable wait_tx_ready;
                end
            end
            @(negedge clk);
            s_tx_axis_tvalid = 1'b0;
            s_tx_axis_tlast = 1'b0;
            s_tx_axis_tkeep = 0;
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst = 1'b0;
        m_udp_axis_tready = 1'b0;
        send_message();
        begin : wait_frame
            for (int timeout = 0; timeout < 100; timeout = timeout + 1) begin
                @(posedge clk);
                if (m_udp_axis_tvalid) disable wait_frame;
                @(negedge clk);
            end
            $fatal(1, "message did not produce a network frame");
        end
        @(negedge clk);
        session_reconnect_valid = 1'b1;
        repeat (10) begin
            @(posedge clk);
            if (session_reconnect_ready !== 1'b0 || snd_nxt != 1) begin
                $fatal(1, "RESUME accepted before the active network frame drained");
            end
        end
        @(negedge clk);
        m_udp_axis_tready = 1'b1;
        begin : wait_resume
            for (int timeout = 0; timeout < 100; timeout = timeout + 1) begin
                @(posedge clk);
                if (session_reconnect_ready) disable wait_resume;
                @(negedge clk);
            end
            $fatal(1, "stalled frame did not reach reconnect boundary");
        end
        @(negedge clk);
        session_reconnect_valid = 1'b0;
        if (!session_active || snd_nxt != 1 || error_sticky) begin
            $fatal(1, "RESUME changed session state unexpectedly");
        end
        $display("KCP_TX_RESUME_FRAME_PASS");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "RESUME frame test timeout");
    end
endmodule

`default_nettype wire
