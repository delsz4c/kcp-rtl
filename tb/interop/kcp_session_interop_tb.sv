`timescale 1ns / 1ps
`default_nettype none

module kcp_session_interop_tb;
    localparam logic [31:0] CONV = 32'h11223344;
    localparam int unsigned MAX_PAYLOAD = 1376;
    localparam int unsigned MAX_MESSAGE = 127 * MAX_PAYLOAD;

    import "DPI-C" function int kcp_dpi_create(input int unsigned conv);
    import "DPI-C" function int kcp_dpi_create_mode(input int unsigned conv, input int no_cwnd);
    import "DPI-C" function void kcp_dpi_destroy();
    import "DPI-C" function int kcp_dpi_send(input byte unsigned data[], input int length);
    import "DPI-C" function int kcp_dpi_recv(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_input(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_update(input int unsigned current_ms);
    import "DPI-C" function void kcp_dpi_flush();
    import "DPI-C" function int kcp_dpi_output_read(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_waitsnd();
    import "DPI-C" function int kcp_dpi_output_overflow();
    import "DPI-C" function int kcp_dpi_gold_create(input int unsigned conv);
    import "DPI-C" function int kcp_dpi_gold_create_mode(input int unsigned conv, input int no_cwnd);
    import "DPI-C" function void kcp_dpi_gold_destroy();
    import "DPI-C" function int kcp_dpi_gold_send(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_gold_update(input int unsigned current_ms);
    import "DPI-C" function int kcp_dpi_gold_output_read(output byte unsigned data[]);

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
    logic network_pause = 0;
    logic cfg_nocwnd = 1;
    logic [31:0] cfg_keepalive_interval_ms = 0;
    logic [31:0] cfg_keepalive_timeout_ms = 0;
    logic random_backpressure_enable = 0;
    logic udp_random_stall = 0;
    logic app_msg_random_ready = 1;
    logic app_data_random_ready = 1;
    logic app_msg_allow = 1;
    logic app_data_allow = 1;
    logic [31:0] backpressure_lfsr = 32'h4d595df4;
    wire udp_tx_ready = !network_pause && !udp_random_stall;
    wire rx_msg_ready = app_msg_allow && app_msg_random_ready;
    wire app_data_ready = app_data_allow && app_data_random_ready;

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
    byte unsigned rx_memory [0:255][0:MAX_PAYLOAD-1];
    byte unsigned tx_memory [0:127][0:MAX_PAYLOAD-1];

    logic [31:0] sim_ms = 0;
    logic [31:0] snd_una;
    logic [31:0] snd_nxt;
    logic [31:0] rcv_nxt;
    logic [31:0] inflight_count;
    logic [15:0] queued_count;
    logic [15:0] slot_count;
    logic [15:0] rmt_wnd;
    logic [15:0] rcv_wnd;
    logic signed [31:0] rto_ms;
    logic [31:0] timeout_count;
    logic [31:0] fast_count;
    logic error_valid;
    logic [3:0] error_code;
    logic error_sticky;
    logic dead_link;
    logic peer_seen;
    logic [31:0] last_rx_ms;
    logic keepalive_dead_link;
    logic [31:0] stat_keepalive_count;
    logic [31:0] packet_error_count;

    byte unsigned io_buffer [0:4095];
    byte unsigned recv_buffer [0:MAX_MESSAGE-1];
    byte unsigned app_buffer [0:MAX_MESSAGE-1];
    byte unsigned gold_buffer [0:4095];
    byte unsigned tx_frame [0:2047];
    integer tx_frame_length = 0;
    byte unsigned gold_segments [0:31][0:MAX_PAYLOAD+23];
    integer gold_lengths [0:31];
    integer gold_segment_count = 0;
    integer tx_push_count = 0;
    logic gold_compare_enable = 1;
    logic drop_next_push = 0;
    logic retrans_compare_pending = 0;
    byte unsigned dropped_frame [0:2047];
    integer dropped_frame_length = 0;
    logic [31:0] dropped_sn = 0;
    integer drop_count = 0;
    logic random_network_enable = 0;
    integer random_tx_datagrams = 0;
    integer random_rx_datagrams = 0;
    integer random_tx_drops = 0;
    integer random_rx_drops = 0;
    integer random_tx_duplicates = 0;
    integer random_rx_duplicates = 0;
    integer rtl_ack_datagrams = 0;
    integer rtl_ack_segments = 0;
    integer max_ack_burst = 0;
    integer rtl_wask_count = 0;
    integer rtl_wins_count = 0;
    integer wask_count_before;
    integer wins_count_before;
    integer push_count_before;
    integer received_count_before;
    integer fast_initial_sn;
    integer fast_initial_push;
    integer ack_offset;
    integer ack_burst;

    byte unsigned software_messages [0:3][0:MAX_MESSAGE-1];
    integer software_lengths [0:3];
    byte unsigned rtl_messages [0:2][0:MAX_MESSAGE-1];
    integer rtl_lengths [0:2];
    byte unsigned rtl_received [0:63][0:MAX_MESSAGE-1];
    integer rtl_received_length [0:63];
    integer rtl_received_count = 0;
    logic rx_capture_enable = 1;
    integer app_active_length = -1;
    integer app_byte_count = 0;
    logic app_last_seen = 0;
    byte unsigned retrans_message [0:99];
    byte unsigned fast_message [0:2999];
    byte unsigned boundary_message [0:MAX_MESSAGE-1];
    integer boundary_lengths [0:7];
    localparam int unsigned RANDOM_COUNT = 12;
    byte unsigned random_sw_messages [0:RANDOM_COUNT-1][0:4095];
    byte unsigned random_rtl_messages [0:RANDOM_COUNT-1][0:4095];
    integer random_sw_lengths [0:RANDOM_COUNT-1];
    integer random_rtl_lengths [0:RANDOM_COUNT-1];
    integer random_seed;
    integer random_rtl_sent = 0;
    byte unsigned network_queue [0:127][0:2047];
    byte unsigned control_frame [0:23];
    integer network_lengths [0:127];
    integer network_count = 0;

    integer result;
    integer message_index;
    integer byte_index;
    integer wait_cycles;
    integer probe_wait_ms;
    integer beat_count;
    integer protocol_errors = 0;
    string text;

    kcp_session #(
        .RCV_SLOTS(256), .SND_SLOTS(128), .MSS(MAX_PAYLOAD), .MTU(1400)
    ) core (
        .clk(clk), .rst(rst), .session_enable(1'b1),
        .session_reconnect_valid(1'b0), .cfg_reconnect_mode(1'b0),
        .cfg_conv(CONV), .cfg_snd_wnd(16'd128),
        .cfg_rcv_wnd(16'd128), .cfg_nocwnd(cfg_nocwnd), .cfg_stream(1'b0),
        .rx_payload_write_ready(1'b1), .rx_mem_read_ready(1'b1),
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1),
        .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(cfg_keepalive_interval_ms),
        .cfg_keepalive_timeout_ms(cfg_keepalive_timeout_ms), .current_ms(sim_ms),
        .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
        .s_msg_valid(app_msg_valid), .s_msg_ready(app_msg_ready),
        .s_msg_length(app_msg_length), .s_tx_axis_tdata(app_tx_tdata),
        .s_tx_axis_tkeep(app_tx_tkeep), .s_tx_axis_tvalid(app_tx_tvalid),
        .s_tx_axis_tready(app_tx_tready), .s_tx_axis_tlast(app_tx_tlast),
        .tx_msg_done(tx_msg_done), .m_msg_valid(msg_valid), .m_msg_ready(rx_msg_ready),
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
        .rcv_nxt(rcv_nxt), .rmt_wnd(rmt_wnd), .rcv_wnd(rcv_wnd), .inflight_count(inflight_count),
        .queued_count(queued_count), .slot_count(slot_count), .srtt_ms(), .rttval_ms(),
        .rto_ms(rto_ms), .dead_link(dead_link), .peer_seen(peer_seen),
        .last_rx_ms(last_rx_ms), .keepalive_dead_link(keepalive_dead_link),
        .stat_keepalive_count(stat_keepalive_count), .stat_timeout_count(timeout_count),
        .stat_fast_count(fast_count), .stat_ack_datagram_count(), .stat_ack_segment_count(),
        .stat_packet_error_count(packet_error_count), .error_valid(error_valid),
        .error_code(error_code), .error_sticky(error_sticky), .busy()
    );

    always @(negedge clk) begin
        if (rst) begin
            udp_random_stall <= 0;
            app_msg_random_ready <= 1;
            app_data_random_ready <= 1;
            backpressure_lfsr <= 32'h4d595df4;
        end else if (random_backpressure_enable) begin
            backpressure_lfsr <= {backpressure_lfsr[30:0],
                                  backpressure_lfsr[31] ^ backpressure_lfsr[21] ^
                                  backpressure_lfsr[1] ^ backpressure_lfsr[0]};
            udp_random_stall <= backpressure_lfsr[1:0] == 0;
            app_msg_random_ready <= backpressure_lfsr[3:2] != 0;
            app_data_random_ready <= backpressure_lfsr[5] || backpressure_lfsr[2];
        end else begin
            udp_random_stall <= 0;
            app_msg_random_ready <= 1;
            app_data_random_ready <= 1;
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
        if (!rst) begin
            if (udp_tx_tvalid && udp_tx_ready) begin
                beat_count = 0;
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (udp_tx_tkeep[lane]) begin
                        tx_frame[tx_frame_length + beat_count] = udp_tx_tdata[lane*8 +: 8];
                        beat_count = beat_count + 1;
                    end
                end
                tx_frame_length = tx_frame_length + beat_count;
                if (udp_tx_tlast) begin
                    if (udp_tx_tuser) begin
                        $fatal(1, "core UDP TX error");
                    end
                    if (tx_frame[4] == 81) begin
                        if (!cfg_nocwnd) begin
                            if ({tx_frame[7], tx_frame[6]} > 128)
                                $fatal(1, "PUSH %0d has invalid dynamic wnd", tx_push_count);
                            if ({tx_frame[19], tx_frame[18], tx_frame[17], tx_frame[16]} > rcv_nxt)
                                $fatal(1, "PUSH %0d has UNA ahead of rcv_nxt", tx_push_count);
                        end
                        if (gold_compare_enable) begin
                            if (tx_push_count >= gold_segment_count ||
                                tx_frame_length != gold_lengths[tx_push_count]) begin
                                $fatal(1, "PUSH %0d length %0d differs from C gold %0d (SN=%0d)",
                                       tx_push_count, tx_frame_length, gold_lengths[tx_push_count],
                                       {tx_frame[15], tx_frame[14], tx_frame[13], tx_frame[12]});
                            end
                            for (int lane = 0; lane < tx_frame_length; lane = lane + 1) begin
                                if ((cfg_nocwnd ||
                                     ((lane < 6 || lane > 7) && (lane < 16 || lane > 19))) &&
                                    tx_frame[lane] != gold_segments[tx_push_count][lane]) begin
                                    $fatal(1, "PUSH %0d byte %0d differs from C gold: actual=%02x expected=%02x length=%0d SN=%0d",
                                           tx_push_count, lane, tx_frame[lane],
                                           gold_segments[tx_push_count][lane], tx_frame_length,
                                           {tx_frame[15], tx_frame[14], tx_frame[13], tx_frame[12]});
                                end
                            end
                        end
                        if (retrans_compare_pending &&
                            {tx_frame[15], tx_frame[14], tx_frame[13], tx_frame[12]} == dropped_sn) begin
                            if (tx_frame_length != dropped_frame_length) begin
                                $fatal(1, "retransmission length mismatch");
                            end
                            for (int lane = 0; lane < tx_frame_length; lane = lane + 1) begin
                                if ((lane < 8 || lane > 11) && tx_frame[lane] != dropped_frame[lane]) begin
                                    $fatal(1, "retransmission mismatch at byte %0d", lane);
                                end
                            end
                            retrans_compare_pending = 0;
                        end
                        tx_push_count = tx_push_count + 1;
                        if (random_network_enable) begin
                            random_tx_datagrams = random_tx_datagrams + 1;
                        end
                        if (random_network_enable && random_tx_datagrams % 7 == 0) begin
                            random_tx_drops = random_tx_drops + 1;
                        end else if (drop_next_push) begin
                            drop_next_push = 0;
                            drop_count = drop_count + 1;
                            dropped_frame_length = tx_frame_length;
                            dropped_sn = {tx_frame[15], tx_frame[14], tx_frame[13], tx_frame[12]};
                            for (int lane = 0; lane < tx_frame_length; lane = lane + 1) begin
                                dropped_frame[lane] = tx_frame[lane];
                            end
                            retrans_compare_pending = 1;
                        end else begin
                            result = kcp_dpi_input(tx_frame, tx_frame_length);
                            if (result != 0) begin
                                $fatal(1, "software rejected PUSH: %0d", result);
                            end
                            if (random_network_enable && random_tx_datagrams % 5 == 0) begin
                                result = kcp_dpi_input(tx_frame, tx_frame_length);
                                if (result != 0) $fatal(1, "software rejected duplicate PUSH");
                                random_tx_duplicates = random_tx_duplicates + 1;
                            end
                        end
                    end else begin
                        if (tx_frame[4] == 82) begin
                            ack_offset = 0;
                            ack_burst = 0;
                            while (ack_offset + 24 <= tx_frame_length &&
                                   tx_frame[ack_offset + 4] == 82) begin
                                ack_offset = ack_offset + 24;
                                ack_burst = ack_burst + 1;
                            end
                            if (ack_offset != tx_frame_length || ack_burst == 0)
                                $fatal(1, "invalid aggregated ACK datagram");
                            rtl_ack_datagrams = rtl_ack_datagrams + 1;
                            rtl_ack_segments = rtl_ack_segments + ack_burst;
                            if (ack_burst > max_ack_burst) max_ack_burst = ack_burst;
                        end
                        if (tx_frame[4] == 83) rtl_wask_count = rtl_wask_count + 1;
                        if (tx_frame[4] == 84) rtl_wins_count = rtl_wins_count + 1;
                        result = kcp_dpi_input(tx_frame, tx_frame_length);
                        if (result != 0) begin
                            $fatal(1, "software rejected control datagram: %0d", result);
                        end
                    end
                    tx_frame_length = 0;
                end
            end

            if (error_valid) begin
                protocol_errors = protocol_errors + 1;
            end
            if (rx_msg_done) begin
                if (app_active_length < 0 || app_byte_count != app_active_length ||
                    app_last_seen != (app_active_length != 0)) begin
                    $fatal(1, "RX message boundary error");
                end
                if (rx_capture_enable) begin
                    rtl_received_length[rtl_received_count] = app_byte_count;
                    for (int lane = 0; lane < app_byte_count; lane = lane + 1) begin
                        rtl_received[rtl_received_count][lane] = app_buffer[lane];
                    end
                end
                rtl_received_count = rtl_received_count + 1;
                app_active_length = -1;
            end
            if (msg_valid && rx_msg_ready) begin
                app_active_length = msg_length;
                app_byte_count = 0;
                app_last_seen = 0;
            end
            if (msg_tvalid && app_data_ready) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (msg_tkeep[lane]) begin
                        app_buffer[app_byte_count] = msg_tdata[lane*8 +: 8];
                        app_byte_count = app_byte_count + 1;
                    end
                end
                if (msg_tlast) begin
                    app_last_seen = 1;
                end
            end
        end
    end

    task automatic parser_send_datagram(input byte unsigned data[], input int length);
        integer offset;
        integer count;
        begin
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

    task automatic send_control_command(input byte unsigned command, input logic [15:0] wnd);
        begin
            for (int lane = 0; lane < 24; lane = lane + 1) control_frame[lane] = 0;
            control_frame[0] = CONV[7:0];
            control_frame[1] = CONV[15:8];
            control_frame[2] = CONV[23:16];
            control_frame[3] = CONV[31:24];
            control_frame[4] = command;
            control_frame[6] = wnd[7:0];
            control_frame[7] = wnd[15:8];
            parser_send_datagram(control_frame, 24);
        end
    endtask

    task automatic drain_software_output;
        integer length;
        begin
            while (1) begin
                length = kcp_dpi_output_read(io_buffer);
                if (length < 0) break;
                if (random_network_enable) random_rx_datagrams = random_rx_datagrams + 1;
                if (random_network_enable && random_rx_datagrams % 11 == 0) begin
                    random_rx_drops = random_rx_drops + 1;
                end else begin
                    parser_send_datagram(io_buffer, length);
                    if (random_network_enable && random_rx_datagrams % 6 == 0) begin
                        parser_send_datagram(io_buffer, length);
                        random_rx_duplicates = random_rx_duplicates + 1;
                    end
                end
            end
        end
    endtask

    task automatic queue_software_output;
        integer length;
        begin
            network_count = 0;
            while (1) begin
                length = kcp_dpi_output_read(io_buffer);
                if (length < 0) break;
                if (network_count >= 128) $fatal(1, "network queue overflow");
                network_lengths[network_count] = length;
                for (int lane = 0; lane < length; lane = lane + 1)
                    network_queue[network_count][lane] = io_buffer[lane];
                network_count = network_count + 1;
            end
        end
    endtask

    task automatic load_gold_segments;
        integer length;
        integer offset;
        integer payload_length;
        integer index;
        begin
            while (1) begin
                length = kcp_dpi_gold_output_read(gold_buffer);
                if (length < 0) break;
                offset = 0;
                while (offset < length) begin
                    if (offset + 24 > length) $fatal(1, "truncated C gold segment");
                    payload_length = gold_buffer[offset + 20] |
                                     (gold_buffer[offset + 21] << 8) |
                                     (gold_buffer[offset + 22] << 16) |
                                     (gold_buffer[offset + 23] << 24);
                    if (offset + 24 + payload_length > length) $fatal(1, "C gold length overflow");
                    gold_lengths[gold_segment_count] = 24 + payload_length;
                    for (index = 0; index < 24 + payload_length; index = index + 1) begin
                        gold_segments[gold_segment_count][index] = gold_buffer[offset + index];
                    end
                    gold_segment_count = gold_segment_count + 1;
                    offset = offset + 24 + payload_length;
                end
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
        cfg_nocwnd = !$test$plusargs("NORMAL");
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

        software_lengths[0] = 0;
        text = "hello from software";
        software_lengths[1] = text.len();
        for (byte_index = 0; byte_index < software_lengths[1]; byte_index = byte_index + 1)
            software_messages[1][byte_index] = text.getc(byte_index);
        software_lengths[2] = 3000;
        software_lengths[3] = 5000;
        for (byte_index = 0; byte_index < software_lengths[2]; byte_index = byte_index + 1)
            software_messages[2][byte_index] = byte_index & 8'hff;
        for (byte_index = 0; byte_index < software_lengths[3]; byte_index = byte_index + 1)
            software_messages[3][byte_index] = (byte_index * 7) & 8'hff;

        rtl_lengths[0] = 0;
        text = "hello from RTL";
        rtl_lengths[1] = text.len();
        for (byte_index = 0; byte_index < rtl_lengths[1]; byte_index = byte_index + 1)
            rtl_messages[1][byte_index] = text.getc(byte_index);
        rtl_lengths[2] = 2000;
        for (byte_index = 0; byte_index < rtl_lengths[2]; byte_index = byte_index + 1)
            rtl_messages[2][byte_index] = (byte_index * 3) & 8'hff;
        for (byte_index = 0; byte_index < 100; byte_index = byte_index + 1)
            retrans_message[byte_index] = (byte_index * 5) & 8'hff;
        for (byte_index = 0; byte_index < 3000; byte_index = byte_index + 1)
            fast_message[byte_index] = (byte_index * 11) & 8'hff;

        if (kcp_dpi_create_mode(CONV, cfg_nocwnd) != 0) $fatal(1, "failed to create software KCP");
        if (kcp_dpi_gold_create(CONV) != 0) $fatal(1, "failed to create C gold KCP");
        for (message_index = 0; message_index < 3; message_index = message_index + 1) begin
            result = kcp_dpi_gold_send(rtl_messages[message_index], rtl_lengths[message_index]);
            if (result != rtl_lengths[message_index]) $fatal(1, "C gold send failed");
        end
        kcp_dpi_gold_update(0);
        load_gold_segments();
        if (gold_segment_count != 4) $fatal(1, "C gold segment count mismatch");

        repeat (5) @(posedge clk);
        @(negedge clk);
        rst = 0;
        for (message_index = 0; message_index < 4; message_index = message_index + 1) begin
            result = kcp_dpi_send(software_messages[message_index], software_lengths[message_index]);
            if (result != software_lengths[message_index]) $fatal(1, "software send failed");
        end
        fork
            begin
                if (!cfg_nocwnd) begin
                    while (tx_push_count < gold_segment_count || rtl_received_count < 4 ||
                           kcp_dpi_waitsnd() != 0 || snd_una != 4) begin
                        kcp_dpi_update(0);
                        kcp_dpi_flush();
                        drain_software_output();
                        repeat (2) @(posedge clk);
                    end
                end
            end
        join_none
        for (message_index = 0; message_index < 3; message_index = message_index + 1)
            send_rtl_message(rtl_messages[message_index], rtl_lengths[message_index]);
        wait fork;

        wait_cycles = 0;
        while (tx_push_count < gold_segment_count && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (tx_push_count != gold_segment_count) $fatal(1, "initial TX did not finish");

        kcp_dpi_update(0);
        drain_software_output();
        wait_cycles = 0;
        while ((rtl_received_count < 4 || kcp_dpi_waitsnd() != 0 || snd_una != 4) &&
               wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        kcp_dpi_flush();
        drain_software_output();
        repeat (20) @(posedge clk);

        if (rtl_received_count != 4) $fatal(1, "RTL message count mismatch");
        for (message_index = 0; message_index < 4; message_index = message_index + 1) begin
            if (rtl_received_length[message_index] != software_lengths[message_index])
                $fatal(1, "RTL message length mismatch");
            for (byte_index = 0; byte_index < software_lengths[message_index]; byte_index = byte_index + 1)
                if (rtl_received[message_index][byte_index] != software_messages[message_index][byte_index])
                    $fatal(1, "RTL payload mismatch");
        end
        for (message_index = 0; message_index < 3; message_index = message_index + 1) begin
            result = kcp_dpi_recv(recv_buffer);
            if (result != rtl_lengths[message_index]) $fatal(1, "software receive mismatch");
            for (byte_index = 0; byte_index < rtl_lengths[message_index]; byte_index = byte_index + 1)
                if (recv_buffer[byte_index] != rtl_messages[message_index][byte_index])
                    $fatal(1, "software payload mismatch");
        end
        if (kcp_dpi_recv(recv_buffer) != -1) $fatal(1, "extra software message");
        if (kcp_dpi_waitsnd() != 0 || snd_una != 4 || snd_nxt != 4)
            $fatal(1, "initial window did not drain");
        if (protocol_errors != 0 || error_sticky || dead_link || packet_error_count != 0 ||
            queued_count != 0 || slot_count != 0 || inflight_count != 0)
            $fatal(1, "initial protocol/resource error");

        gold_compare_enable = 0;
        drop_next_push = 1;
        send_rtl_message(retrans_message, 100);
        wait_cycles = 0;
        while (tx_push_count < 5 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (drop_count != 1 || tx_push_count != 5) $fatal(1, "timeout drop failed");
        sim_ms = rto_ms - 1;
        repeat (50) @(posedge clk);
        if (tx_push_count != 5) $fatal(1, "PUSH retransmitted before RTO");
        sim_ms = sim_ms + 2;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (tx_push_count < 6 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (tx_push_count != 6 || timeout_count != 1) $fatal(1, "timeout retransmission missing");
        result = kcp_dpi_recv(recv_buffer);
        if (result != 100) $fatal(1, "missing timeout-retransmitted message");
        for (byte_index = 0; byte_index < 100; byte_index = byte_index + 1)
            if (recv_buffer[byte_index] != retrans_message[byte_index])
                $fatal(1, "timeout payload mismatch");
        if (kcp_dpi_recv(recv_buffer) != -1) $fatal(1, "duplicate timeout message");
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (snd_una != 5 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (snd_una != 5 || snd_nxt != 5) $fatal(1, "timeout SN not acknowledged");

        if (!cfg_nocwnd) begin
            for (message_index = 0; message_index < 2; message_index = message_index + 1) begin
                send_rtl_message(retrans_message, 100);
                sim_ms = sim_ms + 1;
                kcp_dpi_update(sim_ms);
                kcp_dpi_flush();
                drain_software_output();
                wait_cycles = 0;
                result = -1;
                while (result < 0 && wait_cycles < 5000) begin
                    repeat (5) @(posedge clk);
                    sim_ms = sim_ms + 1;
                    kcp_dpi_update(sim_ms);
                    drain_software_output();
                    result = kcp_dpi_recv(recv_buffer);
                    wait_cycles = wait_cycles + 1;
                end
                if (result != 100) $fatal(1, "missing normal CA warmup message");
                kcp_dpi_flush();
                drain_software_output();
                wait_cycles = 0;
                while (snd_una != 6 + message_index && wait_cycles < 5000) begin
                    @(posedge clk);
                    wait_cycles = wait_cycles + 1;
                end
                if (snd_una != 6 + message_index || snd_nxt != 6 + message_index)
                    $fatal(1, "normal CA warmup SN not acknowledged");
            end
            wait_cycles = 0;
            while (core.cwnd < 3 && wait_cycles < 5000) begin
                @(posedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (core.cwnd < 3) $fatal(1, "normal CA did not open the fast-test window");
        end

        fast_initial_sn = snd_nxt;
        fast_initial_push = tx_push_count;
        drop_next_push = 1;
        send_rtl_message(fast_message, 3000);
        wait_cycles = 0;
        while (tx_push_count < fast_initial_push + 1 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        network_pause = 1;
        if (drop_count != 2 || tx_push_count != fast_initial_push + 1) $fatal(1, "fast drop failed");

        sim_ms = sim_ms + 1;
        network_pause = 0;
        wait_cycles = 0;
        while (tx_push_count < fast_initial_push + 2 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        network_pause = 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        repeat (20) @(posedge clk);

        sim_ms = sim_ms + 1;
        network_pause = 0;
        wait_cycles = 0;
        while (tx_push_count < fast_initial_push + 3 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        network_pause = 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        network_pause = 0;
        wait_cycles = 0;
        while (fast_count != 1 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (fast_count != 1 || timeout_count != 1)
            $fatal(1, "fast retransmit mismatch fast=%0d timeout=%0d pushes=%0d",
                   fast_count, timeout_count, tx_push_count);
        network_pause = 0;
        wait_cycles = 0;
        while (tx_push_count < fast_initial_push + 4 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        result = kcp_dpi_recv(recv_buffer);
        if (result != 3000) $fatal(1, "missing fast-retransmitted message");
        for (byte_index = 0; byte_index < 3000; byte_index = byte_index + 1)
            if (recv_buffer[byte_index] != fast_message[byte_index])
                $fatal(1, "fast payload mismatch");
        if (kcp_dpi_recv(recv_buffer) != -1) $fatal(1, "duplicate fast message");
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (snd_una != fast_initial_sn + 3 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (snd_una != fast_initial_sn + 3 || snd_nxt != fast_initial_sn + 3 ||
            protocol_errors != 0 || error_sticky || dead_link)
            $fatal(1, "fast SN not acknowledged");
        if (kcp_dpi_output_overflow()) $fatal(1, "DPI output overflow");

        boundary_lengths[0] = 1;
        boundary_lengths[1] = 7;
        boundary_lengths[2] = 8;
        boundary_lengths[3] = 9;
        boundary_lengths[4] = MAX_PAYLOAD - 1;
        boundary_lengths[5] = MAX_PAYLOAD;
        boundary_lengths[6] = MAX_PAYLOAD + 1;
        boundary_lengths[7] = 2 * MAX_PAYLOAD;
        for (message_index = 0; message_index < 8; message_index = message_index + 1) begin
            for (byte_index = 0; byte_index < boundary_lengths[message_index]; byte_index = byte_index + 1)
                boundary_message[byte_index] = (byte_index * 13 + message_index * 29) & 8'hff;
            send_rtl_message(boundary_message, boundary_lengths[message_index]);
            wait_cycles = 0;
            while (wait_cycles < 1000) begin
                result = kcp_dpi_recv(recv_buffer);
                if (result >= 0) break;
                repeat (5) @(posedge clk);
                sim_ms = sim_ms + 1;
                kcp_dpi_update(sim_ms);
                drain_software_output();
                wait_cycles = wait_cycles + 1;
            end
            if (result != boundary_lengths[message_index])
                $fatal(1, "boundary RTL->C length %0d mismatch", boundary_lengths[message_index]);
            for (byte_index = 0; byte_index < boundary_lengths[message_index]; byte_index = byte_index + 1)
                if (recv_buffer[byte_index] != boundary_message[byte_index])
                    $fatal(1, "boundary RTL->C payload mismatch");

            for (byte_index = 0; byte_index < boundary_lengths[message_index]; byte_index = byte_index + 1)
                boundary_message[byte_index] = (byte_index * 17 + message_index * 31) & 8'hff;
            result = kcp_dpi_send(boundary_message, boundary_lengths[message_index]);
            if (result != boundary_lengths[message_index]) $fatal(1, "boundary C send failed");
            sim_ms = sim_ms + 1;
            kcp_dpi_update(sim_ms);
            kcp_dpi_flush();
            drain_software_output();
            wait_cycles = 0;
            while (rtl_received_count < 5 + message_index && wait_cycles < 5000) begin
                @(posedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (rtl_received_count != 5 + message_index ||
                rtl_received_length[4 + message_index] != boundary_lengths[message_index])
                $fatal(1, "boundary C->RTL length mismatch index=%0d expected_len=%0d received_count=%0d actual_len=%0d snd_nxt=%0d rcv_nxt=%0d",
                       message_index, boundary_lengths[message_index], rtl_received_count,
                       rtl_received_length[4 + message_index], snd_nxt, rcv_nxt);
            for (byte_index = 0; byte_index < boundary_lengths[message_index]; byte_index = byte_index + 1)
                if (rtl_received[4 + message_index][byte_index] != boundary_message[byte_index])
                    $fatal(1, "boundary C->RTL payload mismatch");
        end

        for (byte_index = 0; byte_index < 5000; byte_index = byte_index + 1)
            boundary_message[byte_index] = (byte_index * 19 + 7) & 8'hff;
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        result = kcp_dpi_send(boundary_message, 5000);
        if (result != 5000) $fatal(1, "reorder test C send failed");
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        queue_software_output();
        if (network_count != 4) $fatal(1, "reorder test expected four datagrams, got %0d", network_count);
        parser_send_datagram(network_queue[1], network_lengths[1]);
        parser_send_datagram(network_queue[0], network_lengths[0]);
        parser_send_datagram(network_queue[1], network_lengths[1]);
        parser_send_datagram(network_queue[3], network_lengths[3]);
        repeat (30) @(posedge clk);
        if (rtl_received_count != 12) $fatal(1, "message delivered across a sequence gap");
        sim_ms = sim_ms + 1000;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (rtl_received_count < 13 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rtl_received_count != 13 || rtl_received_length[12] != 5000)
            $fatal(1, "reorder/loss recovery message mismatch");
        for (byte_index = 0; byte_index < 5000; byte_index = byte_index + 1)
            if (rtl_received[12][byte_index] != boundary_message[byte_index])
                $fatal(1, "reorder/loss recovery payload mismatch");

        for (byte_index = 0; byte_index < 3000; byte_index = byte_index + 1)
            boundary_message[byte_index] = (byte_index * 23 + 11) & 8'hff;
        app_msg_allow = 0;
        app_data_allow = 0;
        result = kcp_dpi_send(boundary_message, 3000);
        if (result != 3000) $fatal(1, "backpressure test C send failed");
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (!msg_valid && wait_cycles < 5000) begin
            if (!cfg_nocwnd) begin
                sim_ms = sim_ms + 1;
                kcp_dpi_update(sim_ms);
                kcp_dpi_flush();
            end
            drain_software_output();
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (!msg_valid) $fatal(1, "message descriptor missing under backpressure");
        repeat (50) @(posedge clk);
        if (rtl_received_count != 13 || !msg_valid || msg_length != 3000)
            $fatal(1, "message descriptor did not remain stable under backpressure");
        app_msg_allow = 1;
        app_data_allow = 1;
        random_backpressure_enable = 1;
        wait_cycles = 0;
        while (rtl_received_count < 14 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        random_backpressure_enable = 0;
        if (rtl_received_count != 14 || rtl_received_length[13] != 3000)
            $fatal(1, "application backpressure recovery failed");
        for (byte_index = 0; byte_index < 3000; byte_index = byte_index + 1)
            if (rtl_received[13][byte_index] != boundary_message[byte_index])
                $fatal(1, "application backpressure payload mismatch");

        rx_capture_enable = 0;
        rtl_received_count = 0;
        max_ack_burst = 0;
        for (message_index = 0; message_index < 70; message_index = message_index + 1) begin
            result = kcp_dpi_send(software_messages[0], 0);
            if (result != 0) $fatal(1, "ACK aggregation C send failed");
        end
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (rtl_received_count < 70 && wait_cycles < 10000) begin
            if (!cfg_nocwnd) begin
                sim_ms = sim_ms + 1;
                kcp_dpi_update(sim_ms);
                kcp_dpi_flush();
            end
            drain_software_output();
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        repeat (50) @(posedge clk);
        if (rtl_received_count != 70 || max_ack_burst < 2)
            $fatal(1, "ACK aggregation failed count=%0d max_burst=%0d", rtl_received_count, max_ack_burst);
        rx_capture_enable = 1;
        rtl_received_count = 0;

        random_seed = 32'h18e2afea;
        random_seed = $urandom(random_seed);
        for (message_index = 0; message_index < RANDOM_COUNT; message_index = message_index + 1) begin
            random_sw_lengths[message_index] = $urandom_range(4095, 0);
            random_rtl_lengths[message_index] = $urandom_range(4095, 0);
            for (byte_index = 0; byte_index < random_sw_lengths[message_index]; byte_index = byte_index + 1)
                random_sw_messages[message_index][byte_index] = $urandom;
            for (byte_index = 0; byte_index < random_rtl_lengths[message_index]; byte_index = byte_index + 1)
                random_rtl_messages[message_index][byte_index] = $urandom;
        end
        random_network_enable = 1;
        random_backpressure_enable = 1;
        random_rtl_sent = 0;
        fork
            begin
                for (int random_index = 0; random_index < RANDOM_COUNT; random_index = random_index + 1) begin
                    send_rtl_message(random_rtl_messages[random_index], random_rtl_lengths[random_index]);
                    random_rtl_sent = random_rtl_sent + 1;
                end
            end
        join_none
        for (message_index = 0; message_index < RANDOM_COUNT; message_index = message_index + 1) begin
            result = kcp_dpi_send(random_sw_messages[message_index], random_sw_lengths[message_index]);
            if (result != random_sw_lengths[message_index]) $fatal(1, "random C send failed");
        end
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while ((random_rtl_sent < RANDOM_COUNT || rtl_received_count < RANDOM_COUNT ||
                kcp_dpi_waitsnd() != 0 || snd_una != snd_nxt) && wait_cycles < 20000) begin
            repeat (10) @(posedge clk);
            sim_ms = sim_ms + 5;
            kcp_dpi_update(sim_ms);
            kcp_dpi_flush();
            drain_software_output();
            wait_cycles = wait_cycles + 1;
        end
        if (random_rtl_sent != RANDOM_COUNT || rtl_received_count != RANDOM_COUNT ||
            kcp_dpi_waitsnd() != 0 || snd_una != snd_nxt)
            $fatal(1, "random bidirectional test timeout rtl_sent=%0d rtl_recv=%0d waitsnd=%0d una=%0d nxt=%0d",
                   random_rtl_sent, rtl_received_count, kcp_dpi_waitsnd(), snd_una, snd_nxt);
        wait fork;
        random_network_enable = 0;
        random_backpressure_enable = 0;
        for (message_index = 0; message_index < RANDOM_COUNT; message_index = message_index + 1) begin
            result = kcp_dpi_recv(recv_buffer);
            if (result != random_rtl_lengths[message_index])
                $fatal(1, "random RTL->C message %0d length mismatch", message_index);
            for (byte_index = 0; byte_index < random_rtl_lengths[message_index]; byte_index = byte_index + 1)
                if (recv_buffer[byte_index] != random_rtl_messages[message_index][byte_index])
                    $fatal(1, "random RTL->C payload mismatch");
            if (rtl_received_length[message_index] != random_sw_lengths[message_index])
                $fatal(1, "random C->RTL message %0d length mismatch", message_index);
            for (byte_index = 0; byte_index < random_sw_lengths[message_index]; byte_index = byte_index + 1)
                if (rtl_received[message_index][byte_index] != random_sw_messages[message_index][byte_index])
                    $fatal(1, "random C->RTL payload mismatch");
        end
        if (kcp_dpi_recv(recv_buffer) != -1) $fatal(1, "extra random software message");
        if (random_tx_drops == 0 || random_rx_drops == 0 ||
            random_tx_duplicates == 0 || random_rx_duplicates == 0)
            $fatal(1, "random network coverage was not exercised");

        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        send_control_command(8'd84, 16'd0);
        wait_cycles = 0;
        while (rmt_wnd != 0 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rmt_wnd != 0) $fatal(1, "zero remote window was not accepted");
        push_count_before = tx_push_count;
        wask_count_before = rtl_wask_count;
        fork
            send_rtl_message(boundary_message, 100);
        join_none
        repeat (100) @(posedge clk);
        if (tx_push_count != push_count_before || app_msg_ready)
            $fatal(1, "PUSH was not blocked by a zero remote window");
        sim_ms = sim_ms + 5000;
        wait_cycles = 0;
        while (rtl_wask_count == wask_count_before && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rtl_wask_count == wask_count_before) $fatal(1, "zero-window WASK was not emitted");
        for (int probe_index = 1; probe_index <= 8; probe_index++) begin
            case (probe_index)
                1: probe_wait_ms = 7500;
                2: probe_wait_ms = 11250;
                3: probe_wait_ms = 16875;
                4: probe_wait_ms = 25312;
                5: probe_wait_ms = 37968;
                6: probe_wait_ms = 56952;
                7: probe_wait_ms = 85428;
                default: probe_wait_ms = 120000;
            endcase
            wask_count_before = rtl_wask_count;
            sim_ms = sim_ms + probe_wait_ms;
            wait_cycles = 0;
            while (rtl_wask_count == wask_count_before && wait_cycles < 5000) begin
                @(posedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (rtl_wask_count != wask_count_before + 1)
                $fatal(1, "zero-window WASK backoff step %0d missing", probe_index);
        end
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while ((rmt_wnd == 0 || tx_push_count == push_count_before) && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rmt_wnd == 0 || tx_push_count == push_count_before)
            $fatal(1, "official C WINS did not resume RTL transmission");
        wait fork;
        wait_cycles = 0;
        while (wait_cycles < 1000) begin
            result = kcp_dpi_recv(recv_buffer);
            if (result >= 0) break;
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (result != 100) $fatal(1, "zero-window resumed message missing");
        for (byte_index = 0; byte_index < 100; byte_index = byte_index + 1)
            if (recv_buffer[byte_index] != boundary_message[byte_index])
                $fatal(1, "zero-window resumed payload mismatch");
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (snd_una != snd_nxt && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (snd_una != snd_nxt) $fatal(1, "zero-window resumed PUSH was not acknowledged");

        wins_count_before = rtl_wins_count;
        send_control_command(8'd83, 16'd128);
        wait_cycles = 0;
        while (rtl_wins_count == wins_count_before && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rtl_wins_count == wins_count_before) $fatal(1, "WASK did not trigger WINS");

        for (byte_index = 0; byte_index < 127 * MAX_PAYLOAD; byte_index = byte_index + 1)
            boundary_message[byte_index] = (byte_index * 7 + (byte_index >> 8) * 11 + 3) & 8'hff;
        fast_initial_sn = snd_nxt + 127;
        fork
            begin
                if (!cfg_nocwnd) begin
                    while (snd_una < fast_initial_sn) begin
                        sim_ms = sim_ms + 1;
                        kcp_dpi_update(sim_ms);
                        kcp_dpi_flush();
                        drain_software_output();
                        repeat (2) @(posedge clk);
                    end
                end
            end
        join_none
        send_rtl_message(boundary_message, 127 * MAX_PAYLOAD);
        wait fork;
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (wait_cycles < 5000) begin
            result = kcp_dpi_recv(recv_buffer);
            if (result >= 0) break;
            repeat (10) @(posedge clk);
            sim_ms = sim_ms + 1;
            kcp_dpi_update(sim_ms);
            kcp_dpi_flush();
            drain_software_output();
            wait_cycles = wait_cycles + 1;
        end
        if (result != 127 * MAX_PAYLOAD) $fatal(1, "127-fragment RTL->C message missing");
        for (byte_index = 0; byte_index < 127 * MAX_PAYLOAD; byte_index = byte_index + 1)
            if (recv_buffer[byte_index] != boundary_message[byte_index])
                $fatal(1, "127-fragment RTL->C payload mismatch");

        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        received_count_before = rtl_received_count;
        for (byte_index = 0; byte_index < 127 * MAX_PAYLOAD; byte_index = byte_index + 1)
            boundary_message[byte_index] = (byte_index * 5 + (byte_index >> 8) * 13 + 9) & 8'hff;
        result = kcp_dpi_send(boundary_message, 127 * MAX_PAYLOAD);
        if (result != 127 * MAX_PAYLOAD) $fatal(1, "127-fragment C send failed");
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (rtl_received_count == received_count_before && wait_cycles < 50000) begin
            if (!cfg_nocwnd) begin
                sim_ms = sim_ms + 1;
                kcp_dpi_update(sim_ms);
                kcp_dpi_flush();
            end
            drain_software_output();
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rtl_received_count != received_count_before + 1 ||
            rtl_received_length[received_count_before] != 127 * MAX_PAYLOAD)
            $fatal(1, "127-fragment C->RTL message missing expected_count=%0d actual_count=%0d actual_len=%0d overflow=%0d rcv_nxt=%0d queued=%0d slots=%0d",
                   received_count_before + 1, rtl_received_count,
                   rtl_received_length[received_count_before], kcp_dpi_output_overflow(),
                   rcv_nxt, queued_count, slot_count);
        for (byte_index = 0; byte_index < 127 * MAX_PAYLOAD; byte_index = byte_index + 1)
            if (rtl_received[received_count_before][byte_index] != boundary_message[byte_index])
                $fatal(1, "127-fragment C->RTL payload mismatch");
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while ((kcp_dpi_waitsnd() != 0 || snd_una != snd_nxt) && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (kcp_dpi_waitsnd() != 0 || snd_una != snd_nxt)
            $fatal(1, "127-fragment queues did not drain");

        repeat (50) @(posedge clk);
        if (protocol_errors != 0 || error_sticky || dead_link || packet_error_count != 0 ||
            queued_count != 0 || slot_count != 0 || inflight_count != 0)
            $fatal(1, "final protocol/resource error");
        if (kcp_dpi_output_overflow()) $fatal(1, "DPI output overflow");

        wask_count_before = rtl_wask_count;
        @(negedge clk);
        cfg_keepalive_interval_ms = 5;
        cfg_keepalive_timeout_ms = 50;
        @(posedge clk);
        @(negedge clk);
        sim_ms = sim_ms + 5;
        wait_cycles = 0;
        while (rtl_wask_count == wask_count_before && wait_cycles < 100) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rtl_wask_count != wask_count_before + 1 || stat_keepalive_count != 1)
            $fatal(1, "keepalive WASK was not generated exactly once");
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (last_rx_ms != sim_ms && wait_cycles < 100) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (!peer_seen || last_rx_ms != sim_ms || keepalive_dead_link || dead_link)
            $fatal(1, "software WINS did not refresh keepalive activity");
        @(negedge clk);
        sim_ms = sim_ms + 100;
        repeat (2) @(posedge clk);
        @(negedge clk);
        if (!keepalive_dead_link) $fatal(1, "keepalive timeout did not latch dead link");
        cfg_keepalive_interval_ms = 0;
        cfg_keepalive_timeout_ms = 0;

        $display("KCP_INTEROP_PASS nocwnd=%0d sw_to_rtl=%0d rtl_to_sw=%0d waitsnd=%0d gold_segments=%0d timeout_retrans=1 fast_retrans=1 max_fragments=127 ack_burst=%0d random_drops=%0d/%0d random_dups=%0d/%0d wask=%0d wins=%0d keepalive=%0d seed=18e2afea",
                 cfg_nocwnd, RANDOM_COUNT, RANDOM_COUNT, kcp_dpi_waitsnd(), gold_segment_count,
                 max_ack_burst, random_tx_drops, random_rx_drops,
                 random_tx_duplicates, random_rx_duplicates, rtl_wask_count, rtl_wins_count,
                 stat_keepalive_count);
        kcp_dpi_gold_destroy();
        kcp_dpi_destroy();
        $finish;
    end

    initial begin
        #50000000;
        $fatal(1, "KCP core interoperability timeout");
    end
endmodule

`default_nettype wire
