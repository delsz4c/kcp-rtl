`timescale 1ns / 1ps
`default_nettype none

module kcp_session_jumbo_tb;
    localparam logic [31:0] CONV = 32'h11223344;
    localparam int unsigned JUMBO_MTU = 9000;
    localparam int unsigned JUMBO_MSS = JUMBO_MTU - 24;

    import "DPI-C" function int kcp_dpi_create(input int unsigned conv);
    import "DPI-C" function void kcp_dpi_destroy();
    import "DPI-C" function int kcp_dpi_set_mtu(input int mtu);
    import "DPI-C" function int kcp_dpi_send(input byte unsigned data[], input int length);
    import "DPI-C" function int kcp_dpi_recv(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_input(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_update(input int unsigned current_ms);
    import "DPI-C" function int kcp_dpi_output_read(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_waitsnd();
    import "DPI-C" function int kcp_dpi_output_overflow();

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [63:0] udp_rx_tdata;
    logic [7:0] udp_rx_tkeep;
    logic udp_rx_tvalid;
    logic udp_rx_tready;
    logic udp_rx_tlast;
    logic [63:0] udp_tx_tdata;
    logic [7:0] udp_tx_tkeep;
    logic udp_tx_tvalid;
    logic udp_tx_tlast;
    logic udp_tx_tuser;
    logic backpressure_enable = 0;
    logic [31:0] backpressure_lfsr = 32'h91e10da5;
    wire udp_tx_ready = !backpressure_enable || backpressure_lfsr[0] || backpressure_lfsr[3];
    wire app_data_ready = !backpressure_enable || backpressure_lfsr[2] || backpressure_lfsr[5];

    logic app_msg_valid;
    logic app_msg_ready;
    logic [31:0] app_msg_length;
    logic [63:0] app_tx_tdata;
    logic [7:0] app_tx_tkeep;
    logic app_tx_tvalid;
    logic app_tx_tready;
    logic app_tx_tlast;
    logic tx_msg_done;
    logic msg_valid;
    logic [31:0] msg_length;
    logic [7:0] msg_fragments;
    logic [63:0] msg_tdata;
    logic [7:0] msg_tkeep;
    logic msg_tvalid;
    logic msg_tlast;
    logic rx_msg_done;

    logic rx_write;
    logic [7:0] rx_write_slot;
    logic [15:0] rx_write_offset;
    logic [63:0] rx_write_data;
    logic [7:0] rx_write_keep;
    logic rx_read_valid;
    logic [7:0] rx_read_slot;
    logic [15:0] rx_read_offset;
    logic [3:0] rx_read_bytes;
    logic [63:0] rx_read_data;
    logic tx_write;
    logic [6:0] tx_write_slot;
    logic [15:0] tx_write_offset;
    logic [63:0] tx_write_data;
    logic [7:0] tx_write_keep;
    logic tx_read_valid;
    logic [6:0] tx_read_slot;
    logic [15:0] tx_read_offset;
    logic [3:0] tx_read_bytes;
    logic [63:0] tx_read_data;
    byte unsigned rx_memory [0:255][0:JUMBO_MSS-1];
    byte unsigned tx_memory [0:127][0:JUMBO_MSS-1];

    logic [31:0] sim_ms = 0;
    logic [31:0] snd_una;
    logic [31:0] snd_nxt;
    logic [31:0] inflight_count;
    logic [15:0] queued_count;
    logic [15:0] slot_count;
    logic error_valid;
    logic error_sticky;
    logic dead_link;
    logic [31:0] packet_error_count;

    byte unsigned io_buffer [0:JUMBO_MTU-1];
    byte unsigned recv_buffer [0:JUMBO_MTU-1];
    byte unsigned tx_frame [0:JUMBO_MTU-1];
    byte unsigned software_message [0:JUMBO_MSS];
    byte unsigned rtl_message [0:JUMBO_MSS-1];
    byte unsigned app_buffer [0:JUMBO_MSS];
    integer tx_frame_length = 0;
    integer app_active_length = -1;
    integer app_byte_count = 0;
    integer app_fragments = 0;
    integer software_received = 0;
    integer rtl_received = 0;
    integer protocol_errors = 0;
    integer full_tx_datagrams = 0;
    integer full_rx_datagrams = 0;
    integer result;
    integer byte_index;
    integer wait_cycles;

    kcp_session #(
        .RCV_SLOTS(256), .SND_SLOTS(128), .MTU(JUMBO_MTU)
    ) core (
        .clk(clk), .rst(rst), .session_enable(1'b1),
        .session_reconnect_valid(1'b0), .cfg_reconnect_mode(1'b0),
        .cfg_conv(CONV), .cfg_snd_wnd(16'd128),
        .cfg_rcv_wnd(16'd128), .cfg_nocwnd(1'b1), .cfg_stream(1'b0),
        .rx_payload_write_ready(1'b1), .rx_mem_read_ready(1'b1),
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1),
        .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0), .current_ms(sim_ms),
        .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
        .s_msg_valid(app_msg_valid), .s_msg_ready(app_msg_ready),
        .s_msg_length(app_msg_length), .s_tx_axis_tdata(app_tx_tdata),
        .s_tx_axis_tkeep(app_tx_tkeep), .s_tx_axis_tvalid(app_tx_tvalid),
        .s_tx_axis_tready(app_tx_tready), .s_tx_axis_tlast(app_tx_tlast),
        .tx_msg_done(tx_msg_done), .m_msg_valid(msg_valid), .m_msg_ready(1'b1),
        .m_msg_length(msg_length), .m_msg_fragments(msg_fragments),
        .m_rx_axis_tdata(msg_tdata), .m_rx_axis_tkeep(msg_tkeep),
        .m_rx_axis_tvalid(msg_tvalid), .m_rx_axis_tready(app_data_ready),
        .m_rx_axis_tlast(msg_tlast), .rx_msg_done(rx_msg_done),
        .s_udp_axis_tdata(udp_rx_tdata), .s_udp_axis_tkeep(udp_rx_tkeep),
        .s_udp_axis_tvalid(udp_rx_tvalid), .s_udp_axis_tready(udp_rx_tready),
        .s_udp_axis_tlast(udp_rx_tlast), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(udp_tx_tdata), .m_udp_axis_tkeep(udp_tx_tkeep),
        .m_udp_axis_tvalid(udp_tx_tvalid), .m_udp_axis_tready(udp_tx_ready),
        .m_udp_axis_tlast(udp_tx_tlast), .m_udp_axis_tuser(udp_tx_tuser),
        .rx_payload_write(rx_write), .rx_payload_slot(rx_write_slot),
        .rx_payload_offset(rx_write_offset), .rx_payload_data(rx_write_data),
        .rx_payload_keep(rx_write_keep), .rx_payload_last(),
        .rx_mem_read_valid(rx_read_valid), .rx_mem_read_slot(rx_read_slot),
        .rx_mem_read_offset(rx_read_offset), .rx_mem_read_bytes(rx_read_bytes),
        .rx_mem_read_data(rx_read_data),
        .tx_payload_write(tx_write), .tx_payload_slot(tx_write_slot),
        .tx_payload_offset(tx_write_offset), .tx_payload_data(tx_write_data),
        .tx_payload_keep(tx_write_keep), .tx_payload_last(),
        .tx_mem_read_valid(tx_read_valid), .tx_mem_read_slot(tx_read_slot),
        .tx_mem_read_offset(tx_read_offset), .tx_mem_read_bytes(tx_read_bytes),
        .tx_mem_read_data(tx_read_data), .snd_una(snd_una), .snd_nxt(snd_nxt),
        .rcv_nxt(), .rmt_wnd(), .rcv_wnd(), .inflight_count(inflight_count),
        .queued_count(queued_count), .slot_count(slot_count), .srtt_ms(), .rttval_ms(),
        .rto_ms(), .dead_link(dead_link), .stat_timeout_count(), .stat_fast_count(),
        .stat_ack_datagram_count(), .stat_ack_segment_count(),
        .stat_packet_error_count(packet_error_count), .error_valid(error_valid),
        .error_code(), .error_sticky(error_sticky), .busy()
    );

    always @(negedge clk) begin
        if (rst) begin
            backpressure_lfsr <= 32'h91e10da5;
        end else if (backpressure_enable) begin
            backpressure_lfsr <= {backpressure_lfsr[30:0],
                                  backpressure_lfsr[31] ^ backpressure_lfsr[21] ^
                                  backpressure_lfsr[1] ^ backpressure_lfsr[0]};
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            rx_read_data <= 0;
            tx_read_data <= 0;
        end else begin
            if (rx_write) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (rx_write_keep[lane]) begin
                        rx_memory[rx_write_slot][rx_write_offset + lane] <= rx_write_data[lane*8 +: 8];
                    end
                end
            end
            if (rx_read_valid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (lane < rx_read_bytes) begin
                        rx_read_data[lane*8 +: 8] <= rx_memory[rx_read_slot][rx_read_offset + lane];
                    end else begin
                        rx_read_data[lane*8 +: 8] <= 0;
                    end
                end
            end
            if (tx_write) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (tx_write_keep[lane]) begin
                        tx_memory[tx_write_slot][tx_write_offset + lane] <= tx_write_data[lane*8 +: 8];
                    end
                end
            end
            if (tx_read_valid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (lane < tx_read_bytes) begin
                        tx_read_data[lane*8 +: 8] <= tx_memory[tx_read_slot][tx_read_offset + lane];
                    end else begin
                        tx_read_data[lane*8 +: 8] <= 0;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            tx_frame_length = 0;
        end else if (udp_tx_tvalid && udp_tx_ready) begin
            if (udp_tx_tuser) begin
                protocol_errors = protocol_errors + 1;
            end
            for (int lane = 0; lane < 8; lane = lane + 1) begin
                if (udp_tx_tkeep[lane]) begin
                    if (tx_frame_length >= JUMBO_MTU) $fatal(1, "RTL jumbo output overflow");
                    tx_frame[tx_frame_length] = udp_tx_tdata[lane*8 +: 8];
                    tx_frame_length = tx_frame_length + 1;
                end
            end
            if (udp_tx_tlast) begin
                if (tx_frame_length == JUMBO_MTU && tx_frame[4] == 81) begin
                    full_tx_datagrams = full_tx_datagrams + 1;
                end
                result = kcp_dpi_input(tx_frame, tx_frame_length);
                if (result != 0) $fatal(1, "software KCP rejected RTL datagram: %0d", result);
                tx_frame_length = 0;
            end
        end
        if (!rst && error_valid) begin
            protocol_errors = protocol_errors + 1;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            app_active_length = -1;
            app_byte_count = 0;
        end else begin
            if (msg_valid) begin
                app_active_length = msg_length;
                app_fragments = msg_fragments;
                app_byte_count = 0;
            end
            if (msg_tvalid && app_data_ready) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (msg_tkeep[lane]) begin
                        if (app_byte_count > JUMBO_MSS) $fatal(1, "RTL application output overflow");
                        app_buffer[app_byte_count] = msg_tdata[lane*8 +: 8];
                        app_byte_count = app_byte_count + 1;
                    end
                end
            end
            if (rx_msg_done) begin
                if (app_active_length != JUMBO_MSS + 1 || app_byte_count != JUMBO_MSS + 1 ||
                    app_fragments != 2) begin
                    $fatal(1, "RTL jumbo message metadata mismatch");
                end
                for (int index = 0; index < JUMBO_MSS + 1; index = index + 1) begin
                    if (app_buffer[index] != software_message[index]) begin
                        $fatal(1, "RTL jumbo message data mismatch at %0d", index);
                    end
                end
                rtl_received = rtl_received + 1;
                app_active_length = -1;
            end
        end
    end

    task automatic parser_send_datagram(input byte unsigned data[], input int length);
        integer offset;
        integer count;
        begin
            if (length > JUMBO_MTU) $fatal(1, "software KCP exceeded jumbo MTU");
            if (length == JUMBO_MTU && data[4] == 81) begin
                full_rx_datagrams = full_rx_datagrams + 1;
            end
            offset = 0;
            while (offset < length) begin
                count = length - offset;
                if (count > 8) count = 8;
                @(negedge clk);
                udp_rx_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1) begin
                    udp_rx_tdata[lane*8 +: 8] = data[offset + lane];
                end
                udp_rx_tkeep = (9'h001 << count) - 1'b1;
                udp_rx_tvalid = 1;
                udp_rx_tlast = offset + count == length;
                do @(posedge clk); while (!udp_rx_tready);
                offset = offset + count;
            end
            @(negedge clk);
            udp_rx_tvalid = 0;
            udp_rx_tlast = 0;
            udp_rx_tkeep = 0;
            while (!core.rx.parser_done) @(posedge clk);
            @(negedge clk);
        end
    endtask

    task automatic drain_software_output;
        integer length;
        begin
            while (1) begin
                length = kcp_dpi_output_read(io_buffer);
                if (length < 0) break;
                parser_send_datagram(io_buffer, length);
            end
        end
    endtask

    task automatic send_rtl_message(input byte unsigned data[], input int length);
        integer sent;
        integer count;
        begin
            @(negedge clk);
            app_msg_length = length;
            app_msg_valid = 1;
            do @(posedge clk); while (!app_msg_ready);
            @(negedge clk);
            app_msg_valid = 0;
            sent = 0;
            while (sent < length) begin
                count = length - sent;
                if (count > 8) count = 8;
                app_tx_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1) begin
                    app_tx_tdata[lane*8 +: 8] = data[sent + lane];
                end
                app_tx_tkeep = (9'h001 << count) - 1'b1;
                app_tx_tlast = sent + count == length;
                app_tx_tvalid = 1;
                do @(posedge clk); while (!app_tx_tready);
                sent = sent + count;
                @(negedge clk);
            end
            app_tx_tvalid = 0;
            app_tx_tlast = 0;
            app_tx_tkeep = 0;
            while (!tx_msg_done) @(negedge clk);
        end
    endtask

    initial begin
        udp_rx_tdata = 0;
        udp_rx_tkeep = 0;
        udp_rx_tvalid = 0;
        udp_rx_tlast = 0;
        app_msg_valid = 0;
        app_msg_length = 0;
        app_tx_tdata = 0;
        app_tx_tkeep = 0;
        app_tx_tvalid = 0;
        app_tx_tlast = 0;
        for (byte_index = 0; byte_index < JUMBO_MSS; byte_index = byte_index + 1) begin
            rtl_message[byte_index] = (byte_index * 3) & 8'hff;
            software_message[byte_index] = (byte_index * 7) & 8'hff;
        end
        software_message[JUMBO_MSS] = 8'ha5;

        if (kcp_dpi_create(CONV) != 0) $fatal(1, "failed to create software KCP");
        if (kcp_dpi_set_mtu(JUMBO_MTU) != 0) $fatal(1, "failed to configure software jumbo MTU");
        result = kcp_dpi_send(software_message, JUMBO_MSS + 1);
        if (result != JUMBO_MSS + 1) $fatal(1, "software jumbo send failed");

        repeat (5) @(posedge clk);
        @(negedge clk);
        rst = 0;
        if (core.MSS != JUMBO_MSS || core.rx.ACK_DEPTH != 512 ||
            core.rx.EVENT_DEPTH != 512 || core.rx.PENDING_DEPTH != 512) begin
            $fatal(1, "jumbo parameter derivation failed");
        end
        backpressure_enable = 1;
        send_rtl_message(rtl_message, JUMBO_MSS);

        wait_cycles = 0;
        while (wait_cycles < 5000 &&
               (software_received == 0 || rtl_received == 0 || kcp_dpi_waitsnd() != 0 ||
                inflight_count != 0 || slot_count != 0)) begin
            kcp_dpi_update(sim_ms);
            drain_software_output();
            result = kcp_dpi_recv(recv_buffer);
            if (result >= 0) begin
                if (result != JUMBO_MSS) $fatal(1, "software jumbo receive length mismatch");
                for (int index = 0; index < JUMBO_MSS; index = index + 1) begin
                    if (recv_buffer[index] != rtl_message[index]) begin
                        $fatal(1, "software jumbo receive data mismatch at %0d", index);
                    end
                end
                software_received = software_received + 1;
            end else if (result != -1) begin
                $fatal(1, "software jumbo receive failed: %0d", result);
            end
            sim_ms = sim_ms + 1;
            wait_cycles = wait_cycles + 1;
            @(posedge clk);
        end
        drain_software_output();
        if (software_received != 1 || rtl_received != 1 || kcp_dpi_waitsnd() != 0 ||
            inflight_count != 0) begin
            $fatal(1, "jumbo interoperability did not converge");
        end
        if (full_tx_datagrams == 0 || full_rx_datagrams == 0) begin
            $fatal(1, "full-size jumbo datagram coverage missing");
        end
        if (protocol_errors != 0 || error_sticky || dead_link || packet_error_count != 0 ||
            queued_count != 0 || slot_count != 0 || kcp_dpi_output_overflow()) begin
            $fatal(1, "jumbo protocol/resource error");
        end

        $display("KCP_INTEROP_PASS mtu=%0d mss=%0d rtl_to_sw=%0d sw_to_rtl=%0d fragments=%0d full_tx=%0d full_rx=%0d backpressure=1",
                 JUMBO_MTU, JUMBO_MSS, software_received, rtl_received,
                 app_fragments, full_tx_datagrams, full_rx_datagrams);
        kcp_dpi_destroy();
        $finish;
    end

    initial begin
        #20000000;
        $fatal(1, "KCP jumbo interoperability timeout");
    end
endmodule

`default_nettype wire
