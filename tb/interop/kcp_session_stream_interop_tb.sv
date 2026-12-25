`timescale 1ns / 1ps
`default_nettype none

module kcp_session_stream_interop_tb;
    localparam logic [31:0] CONV = 32'h11223344;
    localparam int unsigned MSS = 64;
    localparam int unsigned MTU = MSS + 24;
    localparam int unsigned MAX_STREAM = 8192;
    localparam int unsigned MAX_FRAME = 1024;
    localparam int unsigned MAX_GOLD_SEGMENTS = 64;

    import "DPI-C" function int kcp_dpi_create_full(input int unsigned conv, input int no_cwnd, input int stream);
    import "DPI-C" function void kcp_dpi_destroy();
    import "DPI-C" function int kcp_dpi_set_mtu(input int mtu);
    import "DPI-C" function int kcp_dpi_send(input byte unsigned data[], input int length);
    import "DPI-C" function int kcp_dpi_recv(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_input(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_update(input int unsigned current_ms);
    import "DPI-C" function void kcp_dpi_flush();
    import "DPI-C" function int kcp_dpi_output_read(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_waitsnd();
    import "DPI-C" function int kcp_dpi_output_overflow();
    import "DPI-C" function int kcp_dpi_gold_create_full(input int unsigned conv, input int no_cwnd, input int stream);
    import "DPI-C" function void kcp_dpi_gold_destroy();
    import "DPI-C" function int kcp_dpi_gold_set_mtu(input int mtu);
    import "DPI-C" function int kcp_dpi_gold_send(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_gold_update(input int unsigned current_ms);
    import "DPI-C" function int kcp_dpi_gold_output_read(output byte unsigned data[]);

    logic clk = 0;
    logic rst = 1;
    logic session_enable = 0;
    logic session_reconnect_valid = 0;
    logic cfg_reconnect_mode = 1;
    wire session_reconnect_ready;
    wire session_active;
    always #5 clk = ~clk;

    logic [31:0] sim_ms = 0;
    logic [63:0] udp_rx_tdata = 0;
    logic [7:0] udp_rx_tkeep = 0;
    logic udp_rx_tvalid = 0;
    wire udp_rx_tready;
    logic udp_rx_tlast = 0;
    wire [63:0] udp_tx_tdata;
    wire [7:0] udp_tx_tkeep;
    wire udp_tx_tvalid;
    wire udp_tx_tlast;
    wire udp_tx_tuser;
    logic udp_random_stall = 0;
    wire udp_tx_ready = !udp_random_stall;

    logic [63:0] app_tx_tdata = 0;
    logic [7:0] app_tx_tkeep = 0;
    logic app_tx_tvalid = 0;
    wire app_tx_tready;
    logic app_tx_tlast = 0;
    wire app_msg_ready;
    wire tx_msg_done;
    wire msg_valid;
    wire [31:0] msg_length;
    wire [7:0] msg_fragments;
    wire rx_msg_done;
    wire [63:0] msg_tdata;
    wire [7:0] msg_tkeep;
    wire msg_tvalid;
    wire msg_tlast;
    logic app_data_allow = 1;
    logic app_data_random_ready = 1;
    wire app_data_ready = app_data_allow && app_data_random_ready;
    logic random_backpressure_enable = 0;
    logic [31:0] backpressure_lfsr = 32'h4d595df4;

    wire rx_write;
    wire [4:0] rx_write_slot;
    wire [15:0] rx_write_offset;
    wire [63:0] rx_write_data;
    wire [7:0] rx_write_keep;
    wire rx_read_valid;
    wire [4:0] rx_read_slot;
    wire [15:0] rx_read_offset;
    wire [3:0] rx_read_bytes;
    logic [63:0] rx_read_data;
    wire tx_write;
    wire [4:0] tx_write_slot;
    wire [15:0] tx_write_offset;
    wire [63:0] tx_write_data;
    wire [7:0] tx_write_keep;
    wire tx_read_valid;
    wire [4:0] tx_read_slot;
    wire [15:0] tx_read_offset;
    wire [3:0] tx_read_bytes;
    logic [63:0] tx_read_data;
    byte unsigned rx_memory [0:31][0:MSS-1];
    byte unsigned tx_memory [0:31][0:MSS-1];

    wire [31:0] snd_una;
    wire [31:0] snd_nxt;
    wire [31:0] rcv_nxt;
    wire [15:0] rmt_wnd;
    wire [15:0] rcv_wnd;
    wire [31:0] inflight_count;
    wire [15:0] queued_count;
    wire [15:0] slot_count;
    wire [31:0] rx_slot_allocated;
    wire [31:0] tx_slot_valid;
    wire signed [31:0] rto_ms;
    wire [31:0] timeout_count;
    wire [31:0] fast_count;
    wire [31:0] packet_error_count;
    wire error_valid;
    wire [3:0] error_code;
    wire error_sticky;
    wire dead_link;
    wire peer_seen;
    wire [31:0] last_rx_ms;
    wire keepalive_dead_link;
    wire [31:0] stat_keepalive_count;
    wire [31:0] stat_ack_datagram_count;
    wire [31:0] stat_ack_segment_count;
    wire busy;

    kcp_session #(
        .RCV_SLOTS(32), .SND_SLOTS(32), .MSS(MSS), .MTU(MTU)
    ) dut (
        .clk(clk), .rst(rst), .session_enable(session_enable),
        .session_reconnect_valid(session_reconnect_valid),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode(cfg_reconnect_mode), .cfg_conv(CONV),
        .cfg_snd_wnd(16'd16), .cfg_rcv_wnd(16'd16), .cfg_nocwnd(1'b1),
        .cfg_stream(1'b1), .rx_payload_write_ready(1'b1), .rx_mem_read_ready(1'b1),
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1),
        .cfg_nodelay(2'd1), .cfg_fastresend(32'd2), .cfg_fastlimit(32'd5),
        .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10), .cfg_min_rto_ms(32'd30),
        .cfg_keepalive_interval_ms(32'd0), .cfg_keepalive_timeout_ms(32'd0),
        .current_ms(sim_ms), .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
        .s_msg_valid(1'b0), .s_msg_ready(app_msg_ready), .s_msg_length(32'd0),
        .s_tx_axis_tdata(app_tx_tdata), .s_tx_axis_tkeep(app_tx_tkeep),
        .s_tx_axis_tvalid(app_tx_tvalid), .s_tx_axis_tready(app_tx_tready),
        .s_tx_axis_tlast(app_tx_tlast), .tx_msg_done(tx_msg_done),
        .m_msg_valid(msg_valid), .m_msg_ready(1'b0), .m_msg_length(msg_length),
        .m_msg_fragments(msg_fragments), .m_rx_axis_tdata(msg_tdata),
        .m_rx_axis_tkeep(msg_tkeep), .m_rx_axis_tvalid(msg_tvalid),
        .m_rx_axis_tready(app_data_ready), .m_rx_axis_tlast(msg_tlast),
        .rx_msg_done(rx_msg_done), .s_udp_axis_tdata(udp_rx_tdata),
        .s_udp_axis_tkeep(udp_rx_tkeep), .s_udp_axis_tvalid(udp_rx_tvalid),
        .s_udp_axis_tready(udp_rx_tready), .s_udp_axis_tlast(udp_rx_tlast),
        .s_udp_axis_tuser(1'b0), .m_udp_axis_tdata(udp_tx_tdata),
        .m_udp_axis_tkeep(udp_tx_tkeep), .m_udp_axis_tvalid(udp_tx_tvalid),
        .m_udp_axis_tready(udp_tx_ready), .m_udp_axis_tlast(udp_tx_tlast),
        .m_udp_axis_tuser(udp_tx_tuser), .m_udp_axis_frame_len(),
        .rx_payload_write(rx_write), .rx_payload_slot(rx_write_slot),
        .rx_payload_offset(rx_write_offset), .rx_payload_data(rx_write_data),
        .rx_payload_keep(rx_write_keep), .rx_payload_last(),
        .rx_mem_read_valid(rx_read_valid), .rx_mem_read_slot(rx_read_slot),
        .rx_mem_read_offset(rx_read_offset), .rx_mem_read_bytes(rx_read_bytes),
        .rx_mem_read_data(rx_read_data), .rx_mem_read_response_valid(1'b0),
        .tx_payload_write(tx_write), .tx_payload_slot(tx_write_slot),
        .tx_payload_offset(tx_write_offset), .tx_payload_data(tx_write_data),
        .tx_payload_keep(tx_write_keep), .tx_payload_last(),
        .tx_mem_read_valid(tx_read_valid), .tx_mem_read_slot(tx_read_slot),
        .tx_mem_read_offset(tx_read_offset), .tx_mem_read_bytes(tx_read_bytes),
        .tx_mem_read_data(tx_read_data), .tx_mem_read_response_valid(1'b0),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rcv_nxt(rcv_nxt),
        .rmt_wnd(rmt_wnd), .rcv_wnd(rcv_wnd), .inflight_count(inflight_count),
        .queued_count(queued_count), .slot_count(slot_count),
        .rx_slot_allocated(rx_slot_allocated), .tx_slot_valid(tx_slot_valid),
        .srtt_ms(), .rttval_ms(), .rto_ms(rto_ms), .cwnd(), .ssthresh(),
        .dead_link(dead_link), .peer_seen(peer_seen), .last_rx_ms(last_rx_ms),
        .keepalive_dead_link(keepalive_dead_link),
        .stat_keepalive_count(stat_keepalive_count), .stat_timeout_count(timeout_count),
        .stat_fast_count(fast_count), .stat_ack_datagram_count(stat_ack_datagram_count),
        .stat_ack_segment_count(stat_ack_segment_count),
        .stat_packet_error_count(packet_error_count), .error_valid(error_valid),
        .error_code(error_code), .error_sticky(error_sticky), .busy(busy),
        .session_active(session_active)
    );

    byte unsigned io_buffer [0:MAX_FRAME-1];
    byte unsigned recv_buffer [0:MAX_STREAM-1];
    byte unsigned app_buffer [0:MAX_STREAM-1];
    byte unsigned c_buffer [0:MAX_STREAM-1];
    byte unsigned tx_frame [0:MAX_FRAME-1];
    integer tx_frame_length = 0;
    byte unsigned gold_segments [0:MAX_GOLD_SEGMENTS-1][0:MSS+23];
    integer gold_lengths [0:MAX_GOLD_SEGMENTS-1];
    integer gold_segment_count = 0;
    integer gold_compare_index = 0;
    integer gold_ms = 0;
    logic gold_compare_enable = 1;

    byte unsigned rtl_expected [0:MAX_STREAM-1];
    byte unsigned c_expected [0:MAX_STREAM-1];
    byte unsigned c_received [0:MAX_STREAM-1];
    byte unsigned rtl_received [0:MAX_STREAM-1];
    integer rtl_expected_count = 0;
    integer c_expected_count = 0;
    integer c_received_count = 0;
    integer rtl_received_count = 0;
    integer c_recv_calls = 0;
    integer rtl_tx_segments = 0;
    integer rtl_tx_full_segments = 0;
    integer rtl_tx_partial_segments = 0;
    integer rtl_rx_segments = 0;
    integer rtl_rx_full_segments = 0;
    integer rtl_rx_partial_segments = 0;
    integer rx_segment_byte_count = 0;
    integer slot_release_count = 0;
    integer protocol_errors = 0;
    integer network_stall_cycles = 0;
    integer app_stall_cycles = 0;

    logic network_damage_enable = 0;
    integer rtl_push_ordinal = 0;
    integer c_push_ordinal = 0;
    integer rtl_c_drop_count = 0;
    integer rtl_c_duplicate_count = 0;
    integer rtl_c_delay_count = 0;
    integer rtl_c_reorder_count = 0;
    integer c_rtl_drop_count = 0;
    integer c_rtl_duplicate_count = 0;
    integer c_rtl_delay_count = 0;
    integer c_rtl_reorder_count = 0;

    logic rtl_delay_valid = 0;
    byte unsigned rtl_delay_frame [0:MAX_FRAME-1];
    integer rtl_delay_length = 0;
    integer rtl_delay_due = 0;
    logic rtl_reorder_valid = 0;
    byte unsigned rtl_reorder_frame [0:MAX_FRAME-1];
    integer rtl_reorder_length = 0;
    integer rtl_reorder_since = 0;
    logic c_delay_valid = 0;
    byte unsigned c_delay_frame [0:MAX_FRAME-1];
    integer c_delay_length = 0;
    integer c_delay_due = 0;
    logic c_reorder_valid = 0;
    byte unsigned c_reorder_frame [0:MAX_FRAME-1];
    integer c_reorder_length = 0;
    integer c_reorder_since = 0;

    byte unsigned manual_frames [0:15][0:MAX_FRAME-1];
    integer manual_lengths [0:15];
    integer manual_count = 0;
    integer resume_count = 0;
    integer resume_flush_segments = 0;
    logic resume_verify_enable = 0;
    integer rtl_sender_done = 1;
    integer result;
    integer byte_index;
    integer chunk_index;
    integer base_count;
    integer target_count;
    integer segment_count_before;
    integer boundary_lengths [0:7];

    function automatic integer keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1)
                keep_count = keep_count + keep[lane];
        end
    endfunction

    function automatic byte unsigned stream_pattern(input integer index, input integer salt);
        stream_pattern = (index * 29 + (index >> 8) * 17 + salt) & 8'hff;
    endfunction

    always @(negedge clk) begin
        if (rst) begin
            udp_random_stall <= 0;
            app_data_random_ready <= 1;
            backpressure_lfsr <= 32'h4d595df4;
        end else if (random_backpressure_enable) begin
            backpressure_lfsr <= {backpressure_lfsr[30:0],
                                  backpressure_lfsr[31] ^ backpressure_lfsr[21] ^
                                  backpressure_lfsr[1] ^ backpressure_lfsr[0]};
            udp_random_stall <= backpressure_lfsr[1:0] == 0;
            app_data_random_ready <= backpressure_lfsr[5] || backpressure_lfsr[2];
        end else begin
            udp_random_stall <= 0;
            app_data_random_ready <= 1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            rx_read_data <= 0;
            tx_read_data <= 0;
        end else begin
            if (rx_write) begin
                for (int lane = 0; lane < 8; lane = lane + 1)
                    if (rx_write_keep[lane])
                        rx_memory[rx_write_slot][rx_write_offset + lane] <= rx_write_data[lane*8 +: 8];
            end
            if (rx_read_valid) begin
                for (int lane = 0; lane < 8; lane = lane + 1)
                    rx_read_data[lane*8 +: 8] <= lane < rx_read_bytes ?
                        rx_memory[rx_read_slot][rx_read_offset + lane] : 0;
            end
            if (tx_write) begin
                for (int lane = 0; lane < 8; lane = lane + 1)
                    if (tx_write_keep[lane])
                        tx_memory[tx_write_slot][tx_write_offset + lane] <= tx_write_data[lane*8 +: 8];
            end
            if (tx_read_valid) begin
                for (int lane = 0; lane < 8; lane = lane + 1)
                    tx_read_data[lane*8 +: 8] <= lane < tx_read_bytes ?
                        tx_memory[tx_read_slot][tx_read_offset + lane] : 0;
            end
        end
    end

    task automatic c_input_frame(input byte unsigned data[], input int length);
        begin
            result = kcp_dpi_input(data, length);
            if (result != 0) $fatal(1, "official C rejected RTL datagram: %0d", result);
        end
    endtask

    task automatic inspect_rtl_frame(input byte unsigned data[], input int length);
        integer offset;
        integer payload_length;
        integer gold_index;
        begin
            offset = 0;
            while (offset < length) begin
                if (offset + 24 > length) $fatal(1, "truncated RTL KCP header");
                if (data[offset + 4] == 81) begin
                    if (data[offset + 5] != 0) $fatal(1, "stream PUSH has nonzero FRG");
                    payload_length = data[offset + 20] |
                                     (data[offset + 21] << 8) |
                                     (data[offset + 22] << 16) |
                                     (data[offset + 23] << 24);
                    if (payload_length > MSS || offset + 24 + payload_length > length)
                        $fatal(1, "invalid RTL stream PUSH length %0d", payload_length);
                    rtl_tx_segments = rtl_tx_segments + 1;
                    if (payload_length == MSS) rtl_tx_full_segments = rtl_tx_full_segments + 1;
                    else rtl_tx_partial_segments = rtl_tx_partial_segments + 1;
                    if (resume_verify_enable && payload_length == 8)
                        resume_flush_segments = resume_flush_segments + 1;
                    if (gold_compare_enable) begin
                        gold_index = gold_compare_index;
                        if (gold_index >= gold_segment_count ||
                            gold_lengths[gold_index] != payload_length + 24)
                            $fatal(1, "RTL/gold stream segment length mismatch at %0d", gold_index);
                        for (int lane = 0; lane < payload_length; lane = lane + 1)
                            if (data[offset + 24 + lane] != gold_segments[gold_index][24 + lane])
                                $fatal(1, "RTL/gold stream payload mismatch segment=%0d byte=%0d",
                                       gold_index, lane);
                        gold_compare_index = gold_compare_index + 1;
                    end
                    offset = offset + 24 + payload_length;
                end else begin
                    offset = offset + 24;
                end
            end
        end
    endtask

    task automatic route_rtl_frame(input byte unsigned data[], input int length);
        integer selector;
        begin
            inspect_rtl_frame(data, length);
            if (!network_damage_enable || data[4] != 81) begin
                c_input_frame(data, length);
            end else begin
                rtl_push_ordinal = rtl_push_ordinal + 1;
                if (rtl_reorder_valid) begin
                    c_input_frame(data, length);
                    c_input_frame(rtl_reorder_frame, rtl_reorder_length);
                    rtl_reorder_valid = 0;
                    rtl_c_reorder_count = rtl_c_reorder_count + 1;
                end else begin
                    selector = rtl_push_ordinal % 12;
                    case (selector)
                        1: rtl_c_drop_count = rtl_c_drop_count + 1;
                        4: begin
                            c_input_frame(data, length);
                            c_input_frame(data, length);
                            rtl_c_duplicate_count = rtl_c_duplicate_count + 1;
                        end
                        6: begin
                            if (!rtl_delay_valid) begin
                                rtl_delay_length = length;
                                rtl_delay_due = sim_ms + 20;
                                for (int lane = 0; lane < length; lane = lane + 1)
                                    rtl_delay_frame[lane] = data[lane];
                                rtl_delay_valid = 1;
                                rtl_c_delay_count = rtl_c_delay_count + 1;
                            end else c_input_frame(data, length);
                        end
                        8: begin
                            rtl_reorder_length = length;
                            rtl_reorder_since = sim_ms;
                            for (int lane = 0; lane < length; lane = lane + 1)
                                rtl_reorder_frame[lane] = data[lane];
                            rtl_reorder_valid = 1;
                        end
                        default: c_input_frame(data, length);
                    endcase
                end
            end
        end
    endtask

    task automatic rtl_input_frame(input byte unsigned data[], input int length);
        integer offset;
        integer count;
        integer wait_cycles;
        begin
            offset = 0;
            while (offset < length) begin
                count = length - offset;
                if (count > 8) count = 8;
                @(negedge clk);
                udp_rx_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1)
                    udp_rx_tdata[lane*8 +: 8] = data[offset + lane];
                udp_rx_tkeep = (9'h001 << count) - 1'b1;
                udp_rx_tvalid = 1;
                udp_rx_tlast = offset + count == length;
                begin : wait_udp_ready
                    for (wait_cycles = 0; wait_cycles < 10000; wait_cycles = wait_cycles + 1) begin
                        @(posedge clk);
                        if (udp_rx_tready) disable wait_udp_ready;
                    end
                    $fatal(1, "RTL UDP input stalled");
                end
                offset = offset + count;
            end
            @(negedge clk);
            udp_rx_tvalid = 0;
            udp_rx_tlast = 0;
            udp_rx_tkeep = 0;
            begin : wait_parser_done
                for (wait_cycles = 0; wait_cycles < 10000; wait_cycles = wait_cycles + 1) begin
                    if (dut.rx.parser_done) disable wait_parser_done;
                    @(posedge clk);
                end
                $fatal(1, "RTL parser completion timeout");
            end
            @(negedge clk);
        end
    endtask

    task automatic route_c_frame(input byte unsigned data[], input int length);
        integer selector;
        begin
            if (!network_damage_enable || data[4] != 81) begin
                rtl_input_frame(data, length);
            end else begin
                c_push_ordinal = c_push_ordinal + 1;
                if (c_reorder_valid) begin
                    rtl_input_frame(data, length);
                    rtl_input_frame(c_reorder_frame, c_reorder_length);
                    c_reorder_valid = 0;
                    c_rtl_reorder_count = c_rtl_reorder_count + 1;
                end else begin
                    selector = c_push_ordinal % 12;
                    case (selector)
                        1: c_rtl_drop_count = c_rtl_drop_count + 1;
                        4: begin
                            rtl_input_frame(data, length);
                            rtl_input_frame(data, length);
                            c_rtl_duplicate_count = c_rtl_duplicate_count + 1;
                        end
                        6: begin
                            if (!c_delay_valid) begin
                                c_delay_length = length;
                                c_delay_due = sim_ms + 20;
                                for (int lane = 0; lane < length; lane = lane + 1)
                                    c_delay_frame[lane] = data[lane];
                                c_delay_valid = 1;
                                c_rtl_delay_count = c_rtl_delay_count + 1;
                            end else rtl_input_frame(data, length);
                        end
                        8: begin
                            c_reorder_length = length;
                            c_reorder_since = sim_ms;
                            for (int lane = 0; lane < length; lane = lane + 1)
                                c_reorder_frame[lane] = data[lane];
                            c_reorder_valid = 1;
                        end
                        default: rtl_input_frame(data, length);
                    endcase
                end
            end
        end
    endtask

    task automatic drain_c_output;
        integer length;
        begin
            while (1) begin
                length = kcp_dpi_output_read(io_buffer);
                if (length < 0) break;
                route_c_frame(io_buffer, length);
            end
        end
    endtask

    task automatic service_delayed_frames;
        begin
            if (rtl_delay_valid && sim_ms >= rtl_delay_due) begin
                c_input_frame(rtl_delay_frame, rtl_delay_length);
                rtl_delay_valid = 0;
            end
            if (rtl_reorder_valid && sim_ms >= rtl_reorder_since + 50) begin
                c_input_frame(rtl_reorder_frame, rtl_reorder_length);
                rtl_reorder_valid = 0;
            end
            if (c_delay_valid && sim_ms >= c_delay_due) begin
                rtl_input_frame(c_delay_frame, c_delay_length);
                c_delay_valid = 0;
            end
            if (c_reorder_valid && sim_ms >= c_reorder_since + 50) begin
                rtl_input_frame(c_reorder_frame, c_reorder_length);
                c_reorder_valid = 0;
            end
        end
    endtask

    task automatic collect_c_received;
        integer length;
        begin
            while (1) begin
                length = kcp_dpi_recv(recv_buffer);
                if (length == -1) break;
                if (length < -1) $fatal(1, "official C receive error %0d", length);
                c_recv_calls = c_recv_calls + 1;
                for (int lane = 0; lane < length; lane = lane + 1) begin
                    if (c_received_count >= MAX_STREAM || c_received_count >= rtl_expected_count)
                        $fatal(1, "unexpected or excess RTL->C byte at %0d", c_received_count);
                    c_received[c_received_count] = recv_buffer[lane];
                    if (recv_buffer[lane] != rtl_expected[c_received_count])
                        $fatal(1, "RTL->C byte mismatch at %0d actual=%02x expected=%02x",
                               c_received_count, recv_buffer[lane], rtl_expected[c_received_count]);
                    c_received_count = c_received_count + 1;
                end
            end
        end
    endtask

    task automatic tick(input integer cycles);
        begin
            repeat (cycles) @(negedge clk);
            sim_ms = sim_ms + 1;
            service_delayed_frames();
            kcp_dpi_update(sim_ms);
            kcp_dpi_flush();
            drain_c_output();
            service_delayed_frames();
            collect_c_received();
        end
    endtask

    task automatic wait_c_bytes(input integer target);
        integer wait_cycles;
        begin : wait_for_c
            for (wait_cycles = 0; wait_cycles < 5000; wait_cycles = wait_cycles + 1) begin
                if (c_received_count >= target) disable wait_for_c;
                tick(1);
            end
            $fatal(1, "RTL->C timeout received=%0d expected=%0d", c_received_count, target);
        end
    endtask

    task automatic wait_rtl_bytes(input integer target);
        integer wait_cycles;
        begin : wait_for_rtl
            for (wait_cycles = 0; wait_cycles < 5000; wait_cycles = wait_cycles + 1) begin
                if (rtl_received_count >= target) disable wait_for_rtl;
                tick(1);
            end
            $fatal(1, "C->RTL timeout received=%0d expected=%0d", rtl_received_count, target);
        end
    endtask

    task automatic wait_streams_quiet(input integer require_sender);
        integer wait_cycles;
        begin : wait_for_quiet
            for (wait_cycles = 0; wait_cycles < 10000; wait_cycles = wait_cycles + 1) begin
                collect_c_received();
                if ((!require_sender || rtl_sender_done) &&
                    c_received_count == rtl_expected_count &&
                    rtl_received_count == c_expected_count &&
                    kcp_dpi_waitsnd() == 0 && snd_una == snd_nxt &&
                    inflight_count == 0 && queued_count == 0 && slot_count == 0 &&
                    !rtl_delay_valid && !rtl_reorder_valid && !c_delay_valid && !c_reorder_valid)
                    disable wait_for_quiet;
                tick(1);
            end
            $fatal(1, "stream drain timeout sender=%0d C=%0d/%0d RTL=%0d/%0d waitsnd=%0d una/nxt=%0d/%0d slots=%0d pending=%0d%0d%0d%0d",
                   rtl_sender_done, c_received_count, rtl_expected_count,
                   rtl_received_count, c_expected_count, kcp_dpi_waitsnd(),
                   snd_una, snd_nxt, slot_count, rtl_delay_valid,
                   rtl_reorder_valid, c_delay_valid, c_reorder_valid);
        end
    endtask

    task automatic wait_resume(input integer target);
        integer wait_cycles;
        begin : wait_for_resume
            for (wait_cycles = 0; wait_cycles < 1000; wait_cycles = wait_cycles + 1) begin
                if (resume_count >= target) disable wait_for_resume;
                tick(1);
            end
            $fatal(1, "RESUME handshake timeout");
        end
    endtask

    task automatic load_gold_segments;
        integer length;
        integer offset;
        integer payload_length;
        begin
            while (1) begin
                length = kcp_dpi_gold_output_read(io_buffer);
                if (length < 0) break;
                offset = 0;
                while (offset < length) begin
                    if (offset + 24 > length || io_buffer[offset + 4] != 81)
                        $fatal(1, "invalid gold stream datagram");
                    payload_length = io_buffer[offset + 20] |
                                     (io_buffer[offset + 21] << 8) |
                                     (io_buffer[offset + 22] << 16) |
                                     (io_buffer[offset + 23] << 24);
                    if (gold_segment_count >= MAX_GOLD_SEGMENTS ||
                        offset + 24 + payload_length > length)
                        $fatal(1, "gold stream segment overflow");
                    gold_lengths[gold_segment_count] = payload_length + 24;
                    for (int lane = 0; lane < payload_length + 24; lane = lane + 1)
                        gold_segments[gold_segment_count][lane] = io_buffer[offset + lane];
                    gold_segment_count = gold_segment_count + 1;
                    offset = offset + 24 + payload_length;
                end
            end
        end
    endtask

    task automatic send_rtl_chunk(input byte unsigned data[], input int length, input logic last);
        integer offset;
        integer count;
        integer wait_cycles;
        begin
            offset = 0;
            while (offset < length) begin
                count = length - offset;
                if (count > 8) count = 8;
                @(negedge clk);
                app_tx_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1)
                    app_tx_tdata[lane*8 +: 8] = data[offset + lane];
                app_tx_tkeep = (9'h001 << count) - 1'b1;
                app_tx_tlast = last && offset + count == length;
                app_tx_tvalid = 1;
                begin : wait_app_ready
                    for (wait_cycles = 0; wait_cycles < 10000; wait_cycles = wait_cycles + 1) begin
                        @(posedge clk);
                        if (app_tx_tready) disable wait_app_ready;
                    end
                    $fatal(1, "RTL application input stalled");
                end
                offset = offset + count;
            end
            @(negedge clk);
            app_tx_tvalid = 0;
            app_tx_tlast = 0;
            app_tx_tkeep = 0;
        end
    endtask

    task automatic send_rtl_bytes(input integer length, input logic last, input logic mirror_gold);
        integer start;
        begin
            start = rtl_expected_count;
            if (length <= 0 || start + length > MAX_STREAM) $fatal(1, "invalid RTL stream chunk");
            for (int lane = 0; lane < length; lane = lane + 1) begin
                app_buffer[lane] = stream_pattern(start + lane, 3);
                rtl_expected[start + lane] = app_buffer[lane];
            end
            rtl_expected_count = start + length;
            if (mirror_gold) begin
                result = kcp_dpi_gold_send(app_buffer, length);
                if (result != length) $fatal(1, "gold stream send failed: %0d", result);
                gold_ms = gold_ms + 10;
                kcp_dpi_gold_update(gold_ms);
                load_gold_segments();
            end
            send_rtl_chunk(app_buffer, length, last);
        end
    endtask

    task automatic send_c_bytes(input integer length);
        integer start;
        begin
            start = c_expected_count;
            if (length <= 0 || start + length > MAX_STREAM) $fatal(1, "invalid C stream chunk");
            for (int lane = 0; lane < length; lane = lane + 1) begin
                c_buffer[lane] = stream_pattern(start + lane, 97);
                c_expected[start + lane] = c_buffer[lane];
            end
            c_expected_count = start + length;
            result = kcp_dpi_send(c_buffer, length);
            if (result != length) $fatal(1, "official C stream send failed: %0d", result);
        end
    endtask

    task automatic queue_c_output;
        integer length;
        begin
            manual_count = 0;
            while (1) begin
                length = kcp_dpi_output_read(io_buffer);
                if (length < 0) break;
                if (manual_count >= 16) $fatal(1, "manual network queue overflow");
                manual_lengths[manual_count] = length;
                for (int lane = 0; lane < length; lane = lane + 1)
                    manual_frames[manual_count][lane] = io_buffer[lane];
                manual_count = manual_count + 1;
            end
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            tx_frame_length = 0;
        end else begin
            if (udp_tx_tvalid && udp_tx_ready) begin
                for (int lane = 0; lane < 8; lane = lane + 1)
                    if (udp_tx_tkeep[lane]) begin
                        if (tx_frame_length >= MAX_FRAME) $fatal(1, "RTL TX frame overflow");
                        tx_frame[tx_frame_length] = udp_tx_tdata[lane*8 +: 8];
                        tx_frame_length = tx_frame_length + 1;
                    end
                if (udp_tx_tlast) begin
                    if (udp_tx_tuser) $fatal(1, "RTL UDP TX error");
                    route_rtl_frame(tx_frame, tx_frame_length);
                    tx_frame_length = 0;
                end
            end
            if (udp_tx_tvalid && !udp_tx_ready)
                network_stall_cycles = network_stall_cycles + 1;
            if (msg_tvalid && !app_data_ready)
                app_stall_cycles = app_stall_cycles + 1;
            if (msg_tvalid && app_data_ready) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (msg_tkeep[lane]) begin
                        if (rtl_received_count >= MAX_STREAM || rtl_received_count >= c_expected_count)
                            $fatal(1, "unexpected or excess C->RTL byte at %0d", rtl_received_count);
                        rtl_received[rtl_received_count] = msg_tdata[lane*8 +: 8];
                        if (msg_tdata[lane*8 +: 8] != c_expected[rtl_received_count])
                            $fatal(1, "C->RTL byte mismatch at %0d actual=%02x expected=%02x",
                                   rtl_received_count, msg_tdata[lane*8 +: 8],
                                   c_expected[rtl_received_count]);
                        rtl_received_count = rtl_received_count + 1;
                        rx_segment_byte_count = rx_segment_byte_count + 1;
                    end
                end
                if (msg_tlast) begin
                    rtl_rx_segments = rtl_rx_segments + 1;
                    if (rx_segment_byte_count == MSS) rtl_rx_full_segments = rtl_rx_full_segments + 1;
                    else rtl_rx_partial_segments = rtl_rx_partial_segments + 1;
                    rx_segment_byte_count = 0;
                end
            end
            if (dut.rx.release_valid) slot_release_count = slot_release_count + 1;
            if (error_valid) protocol_errors = protocol_errors + 1;
            if (msg_valid || tx_msg_done || rx_msg_done)
                $fatal(1, "message interface active in stream mode");
        end
    end

    initial begin
        boundary_lengths[0] = 1;
        boundary_lengths[1] = 7;
        boundary_lengths[2] = 8;
        boundary_lengths[3] = 9;
        boundary_lengths[4] = MSS - 1;
        boundary_lengths[5] = MSS;
        boundary_lengths[6] = MSS + 1;
        boundary_lengths[7] = 2 * MSS + 5;

        if (kcp_dpi_create_full(CONV, 1, 1) != 0) $fatal(1, "failed to create C stream peer");
        if (kcp_dpi_gold_create_full(CONV, 1, 1) != 0) $fatal(1, "failed to create gold stream peer");
        if (kcp_dpi_set_mtu(MTU) != 0 || kcp_dpi_gold_set_mtu(MTU) != 0)
            $fatal(1, "failed to configure stream MTU");

        repeat (5) @(posedge clk);
        @(negedge clk);
        rst = 0;
        repeat (2) @(posedge clk);
        if (!dut.mode_stream || session_active) $fatal(1, "stream mode was not sampled while closed");
        @(negedge clk);
        session_enable = 1;
        repeat (2) @(posedge clk);
        if (!session_active) $fatal(1, "stream session did not open");

        for (chunk_index = 0; chunk_index < 8; chunk_index = chunk_index + 1) begin
            send_rtl_bytes(boundary_lengths[chunk_index], 1, 1);
            tick(1);
        end
        wait_c_bytes(rtl_expected_count);
        wait_streams_quiet(0);
        if (gold_compare_index != gold_segment_count || gold_segment_count == 0)
            $fatal(1, "gold stream comparison incomplete %0d/%0d", gold_compare_index, gold_segment_count);
        if (rtl_tx_full_segments == 0 || rtl_tx_partial_segments == 0)
            $fatal(1, "RTL TLAST/full-MSS coverage missing");
        gold_compare_enable = 0;

        random_backpressure_enable = 1;
        base_count = rtl_received_count;
        send_c_bytes(2 * MSS + 17);
        sim_ms = sim_ms + 1;
        kcp_dpi_update(sim_ms);
        kcp_dpi_flush();
        queue_c_output();
        if (manual_count != 3) $fatal(1, "expected three C stream datagrams, got %0d", manual_count);
        rtl_input_frame(manual_frames[0], manual_lengths[0]);
        wait_rtl_bytes(base_count + MSS);
        if (rtl_received_count >= base_count + 2 * MSS + 17)
            $fatal(1, "first segment was not delivered independently");
        rtl_input_frame(manual_frames[1], manual_lengths[1]);
        rtl_input_frame(manual_frames[2], manual_lengths[2]);
        wait_rtl_bytes(c_expected_count);
        wait_streams_quiet(0);
        if (rtl_rx_full_segments < 2 || slot_release_count == 0)
            $fatal(1, "C full-MSS/slot-release coverage missing");
        random_backpressure_enable = 0;

        segment_count_before = rtl_tx_segments;
        target_count = c_received_count + 8;
        send_rtl_bytes(8, 0, 0);
        repeat (6) @(negedge clk);
        collect_c_received();
        if (rtl_tx_segments != segment_count_before || c_received_count != target_count - 8)
            $fatal(1, "partial stream segment escaped before RESUME");
        resume_verify_enable = 1;
        @(negedge clk);
        session_reconnect_valid = 1;
        fork
            begin : resume_driver
                integer wait_cycles;
                begin : wait_resume_ready
                    for (wait_cycles = 0; wait_cycles < 1000; wait_cycles = wait_cycles + 1) begin
                        @(posedge clk);
                        if (session_reconnect_ready) disable wait_resume_ready;
                    end
                    $fatal(1, "RESUME ready timeout");
                end
                @(negedge clk);
                session_reconnect_valid = 0;
                resume_count = resume_count + 1;
            end
        join_none
        wait_resume(1);
        wait fork;
        wait_c_bytes(target_count);
        wait_streams_quiet(0);
        resume_verify_enable = 0;
        if (resume_flush_segments != 1 || c_received_count != target_count)
            $fatal(1, "RESUME partial flush mismatch segments=%0d bytes=%0d",
                   resume_flush_segments, c_received_count);
        tick(5);
        if (c_received_count != target_count) $fatal(1, "duplicate stream bytes after RESUME");

        network_damage_enable = 1;
        random_backpressure_enable = 1;
        rtl_sender_done = 0;
        fork
            begin
                send_rtl_bytes(2 * MSS + 3, 1, 0);
                send_rtl_bytes(MSS + 17, 1, 0);
                send_rtl_bytes(3 * MSS + 5, 1, 0);
                send_rtl_bytes(2 * MSS, 1, 0);
                send_rtl_bytes(5 * MSS + 9, 1, 0);
                rtl_sender_done = 1;
            end
        join_none
        send_c_bytes(MSS - 1);
        send_c_bytes(7);
        send_c_bytes(8);
        send_c_bytes(9);
        send_c_bytes(MSS + 1);
        send_c_bytes(4 * MSS + 7);
        send_c_bytes(3 * MSS + 19);
        send_c_bytes(2 * MSS + 8);
        tick(1);
        wait_streams_quiet(1);
        wait fork;
        network_damage_enable = 0;
        random_backpressure_enable = 0;
        tick(5);

        if (rtl_c_drop_count == 0 || c_rtl_drop_count == 0 ||
            rtl_c_duplicate_count == 0 || c_rtl_duplicate_count == 0 ||
            rtl_c_delay_count == 0 || c_rtl_delay_count == 0 ||
            rtl_c_reorder_count == 0 || c_rtl_reorder_count == 0)
            $fatal(1, "bidirectional network impairment coverage missing drop=%0d/%0d dup=%0d/%0d delay=%0d/%0d reorder=%0d/%0d",
                   rtl_c_drop_count, c_rtl_drop_count, rtl_c_duplicate_count,
                   c_rtl_duplicate_count, rtl_c_delay_count, c_rtl_delay_count,
                   rtl_c_reorder_count, c_rtl_reorder_count);
        if (timeout_count + fast_count == 0)
            $fatal(1, "neither RTO nor FAST retransmission occurred");
        if (network_stall_cycles == 0 || app_stall_cycles == 0)
            $fatal(1, "network/application backpressure coverage missing");
        if (rtl_rx_full_segments < 2 || rtl_rx_partial_segments == 0 ||
            rtl_tx_full_segments < 2 || rtl_tx_partial_segments == 0 ||
            resume_count == 0 || slot_release_count == 0)
            $fatal(1, "stream feature coverage missing");
        if (protocol_errors != 0 || error_sticky || dead_link || packet_error_count != 0 ||
            queued_count != 0 || slot_count != 0 || inflight_count != 0 ||
            rx_slot_allocated != 0 || tx_slot_valid != 0)
            $fatal(1, "final protocol/resource error errors=%0d sticky=%0d dead=%0d packets=%0d q/s/i=%0d/%0d/%0d",
                   protocol_errors, error_sticky, dead_link, packet_error_count,
                   queued_count, slot_count, inflight_count);
        if (kcp_dpi_output_overflow() != 0) begin
            kcp_dpi_gold_destroy();
            kcp_dpi_destroy();
            $fatal(1, "DPI output overflow");
        end

        $display("KCP_STREAM_INTEROP_PASS rtl_to_c=%0d c_to_rtl=%0d recv_calls=%0d gold_segments=%0d full=%0d/%0d partial=%0d/%0d early_first=%0d resume=%0d resume_flush=%0d retrans=%0d drop=%0d/%0d duplicate=%0d/%0d delay=%0d/%0d reorder=%0d/%0d net_stalls=%0d app_stalls=%0d slot_releases=%0d overflow=0",
                 rtl_expected_count, c_expected_count, c_recv_calls, gold_segment_count,
                 rtl_tx_full_segments, rtl_rx_full_segments,
                 rtl_tx_partial_segments, rtl_rx_partial_segments, MSS,
                 resume_count, resume_flush_segments, timeout_count + fast_count,
                 rtl_c_drop_count, c_rtl_drop_count,
                 rtl_c_duplicate_count, c_rtl_duplicate_count,
                 rtl_c_delay_count, c_rtl_delay_count,
                 rtl_c_reorder_count, c_rtl_reorder_count,
                 network_stall_cycles, app_stall_cycles, slot_release_count);
        kcp_dpi_gold_destroy();
        kcp_dpi_destroy();
        $finish;
    end

    initial begin
        #20000000;
        $fatal(1, "KCP stream interoperability timeout");
    end
endmodule

`default_nettype wire
