`timescale 1ns / 1ps
`default_nettype none

module kcp_rx_atomic_xsim_tb;
    localparam logic [31:0] CONV = 32'h11223344;
    localparam int unsigned RCV_SLOTS = 16;
    localparam int unsigned ACK_DEPTH = 8;
    localparam int unsigned EVENT_DEPTH = 8;
    localparam int unsigned PENDING_DEPTH = 4;
    localparam int unsigned MAX_PAYLOAD_BYTES = 64;
    localparam int unsigned RCV_WND = 8;
    localparam int unsigned MAX_EXPECT = 4096;
    localparam int unsigned MAX_MSG_BYTES = 256;
    localparam int unsigned STRESS_ITERATIONS = 64;

    logic clk = 0;
    logic rst = 1;
    logic stress_backpressure_enable = 0;
    string current_case = "initialization";
    integer recorded_failure_count = 0;
    always #5 clk = ~clk;

    logic [31:0] cfg_conv = CONV;
    logic [15:0] cfg_rcv_wnd = RCV_WND;
    logic cfg_stream = 0;
    logic cfg_rcv_nxt_valid = 0;
    logic [31:0] cfg_rcv_nxt = 0;
    logic [63:0] s_udp_axis_tdata = 0;
    logic [7:0] s_udp_axis_tkeep = 0;
    logic s_udp_axis_tvalid = 0;
    wire logic s_udp_axis_tready;
    logic s_udp_axis_tlast = 0;
    logic s_udp_axis_tuser = 0;
    wire logic m_msg_valid;
    logic manual_msg_ready = 1;
    logic stress_msg_ready = 1;
    wire logic m_msg_ready = stress_backpressure_enable ? stress_msg_ready : manual_msg_ready;
    wire logic [31:0] m_msg_length;
    wire logic [7:0] m_msg_fragments;
    wire logic [63:0] m_axis_tdata;
    wire logic [7:0] m_axis_tkeep;
    wire logic m_axis_tvalid;
    logic manual_axis_ready = 1;
    logic stress_axis_ready = 1;
    wire logic m_axis_tready = stress_backpressure_enable ? stress_axis_ready : manual_axis_ready;
    wire logic m_axis_tlast;
    wire logic msg_done;
    wire logic m_payload_write;
    wire logic [$clog2(RCV_SLOTS)-1:0] m_payload_slot;
    wire logic [15:0] m_payload_offset;
    wire logic [63:0] m_payload_data;
    wire logic [7:0] m_payload_keep;
    wire logic m_payload_last;
    wire logic m_mem_read_valid;
    wire logic [$clog2(RCV_SLOTS)-1:0] m_mem_read_slot;
    wire logic [15:0] m_mem_read_offset;
    wire logic [3:0] m_mem_read_bytes;
    wire logic [63:0] s_mem_read_data;
    wire logic m_ack_valid;
    logic manual_ack_ready = 1;
    wire logic m_ack_ready = manual_ack_ready;
    wire logic [31:0] m_ack_sn;
    wire logic [31:0] m_ack_ts;
    wire logic [15:0] m_ack_pending;
    wire logic m_input_valid;
    logic manual_input_ready = 1;
    logic stress_input_ready = 1;
    wire logic m_input_ready = stress_backpressure_enable ? stress_input_ready : manual_input_ready;
    wire logic [7:0] m_input_cmd;
    wire logic [31:0] m_input_ts;
    wire logic [31:0] m_input_sn;
    wire logic [31:0] m_input_una;
    wire logic [15:0] m_input_wnd;
    wire logic m_packet_done;
    logic manual_packet_ready = 1;
    logic stress_packet_ready = 1;
    wire logic m_packet_ready = stress_backpressure_enable ? stress_packet_ready : manual_packet_ready;
    logic manual_payload_write_ready = 1;
    logic stress_payload_write_ready = 1;
    wire logic m_payload_write_ready = stress_backpressure_enable ?
                                       stress_payload_write_ready : manual_payload_write_ready;
    wire logic [31:0] rcv_nxt;
    wire logic [15:0] rcv_wnd;
    wire logic [15:0] queued_count;
    wire logic [15:0] slot_count;
    wire logic [RCV_SLOTS-1:0] rx_slot_allocated;
    wire logic error_valid;
    wire logic [3:0] error_code;
    wire logic error_sticky;
    wire logic [31:0] stat_packet_error_count;
    wire logic busy;
    wire logic reconnect_ready;
    logic [31:0] stress_lfsr = 32'h6d2b79f5;

    kcp_rx_core #(
        .RCV_SLOTS(RCV_SLOTS),
        .ACK_DEPTH(ACK_DEPTH),
        .EVENT_DEPTH(EVENT_DEPTH),
        .PENDING_DEPTH(PENDING_DEPTH),
        .SEG_DEPTH(128),
        .MSG_DEPTH(4),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES)
    ) dut (
        .clk(clk), .rst(rst), .cfg_conv(cfg_conv), .cfg_rcv_wnd(cfg_rcv_wnd),
        .cfg_stream(cfg_stream), .cfg_rcv_nxt_valid(cfg_rcv_nxt_valid),
        .cfg_rcv_nxt(cfg_rcv_nxt),
        .s_udp_axis_tdata(s_udp_axis_tdata), .s_udp_axis_tkeep(s_udp_axis_tkeep),
        .s_udp_axis_tvalid(s_udp_axis_tvalid), .s_udp_axis_tready(s_udp_axis_tready),
        .s_udp_axis_tlast(s_udp_axis_tlast), .s_udp_axis_tuser(s_udp_axis_tuser),
        .m_msg_valid(m_msg_valid), .m_msg_ready(m_msg_ready),
        .m_msg_length(m_msg_length), .m_msg_fragments(m_msg_fragments),
        .m_axis_tdata(m_axis_tdata), .m_axis_tkeep(m_axis_tkeep),
        .m_axis_tvalid(m_axis_tvalid), .m_axis_tready(m_axis_tready),
        .m_axis_tlast(m_axis_tlast), .msg_done(msg_done),
        .m_payload_write(m_payload_write), .m_payload_slot(m_payload_slot),
        .m_payload_offset(m_payload_offset), .m_payload_data(m_payload_data),
        .m_payload_keep(m_payload_keep), .m_payload_last(m_payload_last),
        .m_payload_write_ready(m_payload_write_ready), .m_mem_read_valid(m_mem_read_valid),
        .m_mem_read_ready(1'b1), .m_mem_read_slot(m_mem_read_slot),
        .m_mem_read_offset(m_mem_read_offset), .m_mem_read_bytes(m_mem_read_bytes),
        .s_mem_read_data(s_mem_read_data), .m_ack_valid(m_ack_valid),
        .m_ack_ready(m_ack_ready), .m_ack_sn(m_ack_sn), .m_ack_ts(m_ack_ts),
        .m_ack_pending(m_ack_pending), .m_input_valid(m_input_valid),
        .m_input_ready(m_input_ready), .m_input_cmd(m_input_cmd),
        .m_input_ts(m_input_ts), .m_input_sn(m_input_sn), .m_input_una(m_input_una),
        .m_input_wnd(m_input_wnd), .m_packet_done(m_packet_done),
        .m_packet_ready(m_packet_ready), .rcv_nxt(rcv_nxt), .rcv_wnd(rcv_wnd),
        .queued_count(queued_count), .slot_count(slot_count),
        .rx_slot_allocated(rx_slot_allocated), .error_valid(error_valid),
        .error_code(error_code), .error_sticky(error_sticky),
        .stat_packet_error_count(stat_packet_error_count), .busy(busy),
        .reconnect_ready(reconnect_ready)
    );

    kcp_payload_ram #(
        .SLOTS(RCV_SLOTS), .SLOT_BYTES(MAX_PAYLOAD_BYTES)
    ) payload_ram (
        .clk(clk), .payload_write(m_payload_write && m_payload_write_ready),
        .payload_slot(m_payload_slot),
        .payload_offset(m_payload_offset), .payload_data(m_payload_data),
        .payload_keep(m_payload_keep), .payload_last(m_payload_last),
        .mem_read_valid(m_mem_read_valid), .mem_read_slot(m_mem_read_slot),
        .mem_read_offset(m_mem_read_offset), .mem_read_bytes(m_mem_read_bytes),
        .mem_read_data(s_mem_read_data)
    );

    always @(negedge clk) begin
        if (rst) begin
            stress_lfsr <= 32'h6d2b79f5;
            stress_msg_ready <= 1'b1;
            stress_axis_ready <= 1'b1;
            stress_input_ready <= 1'b1;
            stress_packet_ready <= 1'b1;
            stress_payload_write_ready <= 1'b1;
        end else if (stress_backpressure_enable) begin
            stress_lfsr <= {stress_lfsr[30:0],
                            stress_lfsr[31] ^ stress_lfsr[21] ^ stress_lfsr[1] ^ stress_lfsr[0]};
            stress_msg_ready <= stress_lfsr[0] | stress_lfsr[5];
            stress_axis_ready <= stress_lfsr[1] | stress_lfsr[9];
            stress_input_ready <= stress_lfsr[2] | stress_lfsr[13];
            stress_packet_ready <= stress_lfsr[3] | stress_lfsr[17];
            stress_payload_write_ready <= stress_lfsr[4] | stress_lfsr[19];
        end else begin
            stress_msg_ready <= 1'b1;
            stress_axis_ready <= 1'b1;
            stress_input_ready <= 1'b1;
            stress_packet_ready <= 1'b1;
            stress_payload_write_ready <= 1'b1;
        end
    end

    function automatic integer keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_count = keep_count + keep[lane];
            end
        end
    endfunction

    function automatic byte unsigned pattern_byte(
        input byte unsigned seed,
        input integer index
    );
        begin
            pattern_byte = seed + index * 8'h3d + (index >> 3);
        end
    endfunction

    function automatic string anomaly_name(input integer kind);
        begin
            case (kind)
                0: anomaly_name = "tuser";
                1: anomaly_name = "illegal_tkeep";
                2: anomaly_name = "truncated_len";
                3: anomaly_name = "illegal_conv";
                4: anomaly_name = "unknown_cmd";
                default: anomaly_name = "oversize_len";
            endcase
        end
    endfunction

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE case=%s time=%0t %s", current_case, $time, text);
            $fatal(1, "RX atomic check failed");
        end
    endtask

    task automatic record_case_failure(input string text);
        begin
            recorded_failure_count = recorded_failure_count + 1;
            $display("Error: case=%s time=%0t %s", current_case, $time, text);
        end
    endtask

    byte unsigned tx_packet[$];
    logic inject_user_last = 0;
    logic inject_bad_keep_last = 0;

    logic [7:0] expected_event_cmd [0:MAX_EXPECT-1];
    logic [31:0] expected_event_ts [0:MAX_EXPECT-1];
    logic [31:0] expected_event_sn [0:MAX_EXPECT-1];
    logic [31:0] expected_event_una [0:MAX_EXPECT-1];
    logic [15:0] expected_event_wnd [0:MAX_EXPECT-1];
    logic [31:0] expected_ack_sn [0:MAX_EXPECT-1];
    logic [31:0] expected_ack_ts [0:MAX_EXPECT-1];
    integer expected_msg_len [0:MAX_EXPECT-1];
    integer expected_msg_frags [0:MAX_EXPECT-1];
    byte unsigned expected_msg_data [0:MAX_EXPECT-1][0:MAX_MSG_BYTES-1];

    integer expected_event_count = 0;
    integer expected_ack_count = 0;
    integer expected_msg_count = 0;
    integer expected_packet_done_count = 0;
    integer actual_event_count = 0;
    integer actual_ack_count = 0;
    integer actual_msg_start_count = 0;
    integer actual_msg_done_count = 0;
    integer actual_packet_done_count = 0;
    integer active_msg_index = -1;
    integer active_msg_byte_count = 0;
    logic active_msg_last_seen = 0;

    integer parser_done_total = 0;
    integer parser_discard_total = 0;
    integer expected_parser_corrections = 0;
    integer expected_packet_discards = 0;
    integer dispatch_commit_total = 0;
    integer rollback_total = 0;
    integer rollback_with_slots_total = 0;
    integer rollback_with_acks_total = 0;
    integer rollback_with_events_total = 0;
    integer core_error_total = 0;
    integer payload_write_total = 0;
    integer fifo_push_total = 0;
    integer fifo_pop_total = 0;
    integer fifo_sustained_total = 0;
    integer fifo_full_total = 0;
    integer fifo_stall_total = 0;
    integer fifo_completion_wait_total = 0;
    integer fifo_abort_flush_total = 0;
    integer completion_abort_q0_total = 0;
    integer completion_abort_q1_total = 0;
    integer completion_abort_q2_total = 0;
    integer completion_direct_error_total = 0;
    integer completion_tail_error_total = 0;
    integer completion_head_error_total = 0;
    logic fifo_hold_active = 0;
    logic [63:0] fifo_hold_data = 0;
    logic [7:0] fifo_hold_keep = 0;
    logic fifo_hold_last = 0;
    integer parser_code_hist [0:15];
    integer core_code_hist [0:15];

    integer case_sent_packets = 0;
    integer case_parser_start = 0;
    integer case_parser_discard_start = 0;
    integer case_commit_start = 0;
    integer case_error_start = 0;
    integer case_rollback_start = 0;
    integer case_payload_start = 0;

    logic app_hold_active = 0;
    logic [63:0] app_hold_data = 0;
    logic [7:0] app_hold_keep = 0;
    logic app_hold_last = 0;

    integer cov_multi_segment = 0;
    integer cov_unaligned_header = 0;
    integer cov_zero_length = 0;
    integer cov_duplicate = 0;
    integer cov_old = 0;
    integer cov_out_of_order = 0;
    integer cov_outside = 0;
    integer cov_short_tail = 0;
    integer cov_tuser = 0;
    integer cov_bad_tkeep = 0;
    integer cov_truncated = 0;
    integer cov_bad_conv = 0;
    integer cov_bad_cmd = 0;
    integer cov_bad_len = 0;
    integer cov_short_datagram = 0;
    integer cov_good_bad_good = 0;
    integer cov_event_overflow = 0;
    integer cov_ack_overflow = 0;
    integer cov_pending_overflow = 0;
    integer cov_completion_gate = 0;
    integer cov_app_backpressure = 0;
    integer cov_duplicate_ack = 0;
    integer cov_ack_eval_order = 0;
    integer cov_abort_header_partial = 0;
    integer cov_abort_payload_empty_before = 0;
    integer cov_abort_payload_fifo_before = 0;
    integer cov_abort_after_done_empty = 0;
    integer cov_abort_after_done_fifo = 0;
    integer cov_dispatch_replay_reset = 0;
    integer stress_good_datagrams = 0;
    integer stress_bad_datagrams = 0;

    task automatic expect_event(
        input logic [7:0] cmd,
        input logic [31:0] ts,
        input logic [31:0] sn,
        input logic [31:0] una,
        input logic [15:0] wnd
    );
        begin
            if (expected_event_count >= MAX_EXPECT) begin
                fail("event expectation array full");
            end
            expected_event_cmd[expected_event_count] = cmd;
            expected_event_ts[expected_event_count] = ts;
            expected_event_sn[expected_event_count] = sn;
            expected_event_una[expected_event_count] = una;
            expected_event_wnd[expected_event_count] = wnd;
            expected_event_count = expected_event_count + 1;
        end
    endtask

    task automatic expect_ack(input logic [31:0] sn, input logic [31:0] ts);
        begin
            if (expected_ack_count >= MAX_EXPECT) begin
                fail("ACK expectation array full");
            end
            expected_ack_sn[expected_ack_count] = sn;
            expected_ack_ts[expected_ack_count] = ts;
            expected_ack_count = expected_ack_count + 1;
        end
    endtask

    task automatic expect_message(
        input integer first_len,
        input byte unsigned first_seed,
        input integer second_len,
        input byte unsigned second_seed,
        input integer fragments
    );
        integer index;
        integer msg_index;
        begin
            if (expected_msg_count >= MAX_EXPECT || first_len + second_len > MAX_MSG_BYTES) begin
                fail("message expectation storage full");
            end
            msg_index = expected_msg_count;
            expected_msg_len[msg_index] = first_len + second_len;
            expected_msg_frags[msg_index] = fragments;
            for (index = 0; index < first_len; index = index + 1) begin
                expected_msg_data[msg_index][index] = pattern_byte(first_seed, index);
            end
            for (index = 0; index < second_len; index = index + 1) begin
                expected_msg_data[msg_index][first_len + index] = pattern_byte(second_seed, index);
            end
            expected_msg_count = expected_msg_count + 1;
        end
    endtask

    task automatic expect_single_push(
        input logic [31:0] ts,
        input logic [31:0] sn,
        input logic [31:0] una,
        input logic [15:0] wnd,
        input integer payload_len,
        input byte unsigned seed
    );
        begin
            expect_event(8'd81, ts, sn, una, wnd);
            expect_ack(sn, ts);
            expect_message(payload_len, seed, 0, 0, 1);
        end
    endtask

    task automatic expect_good_packet;
        begin
            expected_packet_done_count = expected_packet_done_count + 1;
        end
    endtask

    task automatic append16(input logic [15:0] value);
        begin
            tx_packet.push_back(value[7:0]);
            tx_packet.push_back(value[15:8]);
        end
    endtask

    task automatic append32(input logic [31:0] value);
        begin
            tx_packet.push_back(value[7:0]);
            tx_packet.push_back(value[15:8]);
            tx_packet.push_back(value[23:16]);
            tx_packet.push_back(value[31:24]);
        end
    endtask

    task automatic append_segment_full(
        input logic [31:0] conv,
        input logic [7:0] cmd,
        input logic [7:0] frg,
        input logic [31:0] ts,
        input logic [31:0] sn,
        input logic [31:0] una,
        input logic [15:0] wnd,
        input logic [31:0] declared_len,
        input integer stored_len,
        input byte unsigned seed
    );
        integer index;
        begin
            append32(conv);
            tx_packet.push_back(cmd);
            tx_packet.push_back(frg);
            append16(wnd);
            append32(ts);
            append32(sn);
            append32(una);
            append32(declared_len);
            for (index = 0; index < stored_len; index = index + 1) begin
                tx_packet.push_back(pattern_byte(seed, index));
            end
        end
    endtask

    task automatic append_segment(
        input logic [7:0] cmd,
        input logic [7:0] frg,
        input logic [31:0] ts,
        input logic [31:0] sn,
        input logic [31:0] una,
        input logic [15:0] wnd,
        input integer payload_len,
        input byte unsigned seed
    );
        begin
            append_segment_full(CONV, cmd, frg, ts, sn, una, wnd,
                                payload_len, payload_len, seed);
        end
    endtask

    task automatic append_tail(input integer count, input byte unsigned seed);
        integer index;
        begin
            for (index = 0; index < count; index = index + 1) begin
                tx_packet.push_back(pattern_byte(seed, index));
            end
        end
    endtask

    task automatic send_current_packet;
        integer offset;
        integer chunk;
        integer beat;
        integer lane;
        logic accepted;
        begin
            if (tx_packet.size() == 0) begin
                fail("attempted to send an empty UDP payload");
            end
            offset = 0;
            beat = 0;
            while (offset < tx_packet.size()) begin
                chunk = tx_packet.size() - offset;
                if (chunk > 8) begin
                    chunk = 8;
                end
                @(negedge clk);
                s_udp_axis_tdata = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (lane < chunk) begin
                        s_udp_axis_tdata[lane*8 +: 8] = tx_packet[offset + lane];
                    end
                end
                s_udp_axis_tkeep = (9'h001 << chunk) - 1'b1;
                s_udp_axis_tlast = offset + chunk == tx_packet.size();
                s_udp_axis_tuser = inject_user_last && s_udp_axis_tlast;
                if (inject_bad_keep_last && s_udp_axis_tlast) begin
                    s_udp_axis_tkeep = 8'h05;
                end
                s_udp_axis_tvalid = 1'b1;
                accepted = 0;
                while (!accepted) begin
                    @(posedge clk);
                    if (s_udp_axis_tready === 1'b1) begin
                        accepted = 1;
                    end
                end
                offset = offset + chunk;
                beat = beat + 1;
            end
            @(negedge clk);
            s_udp_axis_tvalid = 0;
            s_udp_axis_tlast = 0;
            s_udp_axis_tuser = 0;
            s_udp_axis_tkeep = 0;
            s_udp_axis_tdata = 0;
            inject_user_last = 0;
            inject_bad_keep_last = 0;
            case_sent_packets = case_sent_packets + 1;
        end
    endtask

    task automatic begin_case(input string name);
        begin
            current_case = name;
            expected_event_count = 0;
            expected_ack_count = 0;
            expected_msg_count = 0;
            expected_packet_done_count = 0;
            expected_parser_corrections = 0;
            expected_packet_discards = 0;
            actual_event_count = 0;
            actual_ack_count = 0;
            actual_msg_start_count = 0;
            actual_msg_done_count = 0;
            actual_packet_done_count = 0;
            active_msg_index = -1;
            active_msg_byte_count = 0;
            active_msg_last_seen = 0;
            app_hold_active = 0;
            case_sent_packets = 0;
            case_parser_start = parser_done_total;
            case_parser_discard_start = parser_discard_total;
            case_commit_start = dispatch_commit_total;
            case_error_start = core_error_total;
            case_rollback_start = rollback_total;
            case_payload_start = payload_write_total;
            inject_user_last = 0;
            inject_bad_keep_last = 0;
            tx_packet.delete();
        end
    endtask

    task automatic reset_dut;
        begin
            @(negedge clk);
            rst = 1;
            stress_backpressure_enable = 0;
            manual_msg_ready = 1;
            manual_axis_ready = 1;
            manual_ack_ready = 1;
            manual_input_ready = 1;
            manual_packet_ready = 1;
            manual_payload_write_ready = 1;
            cfg_conv = CONV;
            cfg_rcv_wnd = RCV_WND;
            cfg_stream = 0;
            cfg_rcv_nxt_valid = 0;
            cfg_rcv_nxt = 0;
            s_udp_axis_tdata = 0;
            s_udp_axis_tkeep = 0;
            s_udp_axis_tvalid = 0;
            s_udp_axis_tlast = 0;
            s_udp_axis_tuser = 0;
            repeat (5) @(posedge clk);
            @(negedge clk);
            rst = 0;
            repeat (3) @(posedge clk);
            @(negedge clk);
        end
    endtask

    function automatic logic expected_observations_done;
        begin
            expected_observations_done =
                actual_event_count == expected_event_count &&
                actual_ack_count == expected_ack_count &&
                actual_msg_done_count == expected_msg_count &&
                actual_msg_start_count == expected_msg_count &&
                actual_packet_done_count == expected_packet_done_count;
        end
    endfunction

    task automatic wait_all_commits;
        integer timeout;
        logic complete;
        begin
            complete = 0;
            for (timeout = 0; timeout < 30000 && !complete; timeout = timeout + 1) begin
                @(posedge clk);
                if (parser_done_total >= case_parser_start + case_sent_packets &&
                    dispatch_commit_total >= case_commit_start + case_sent_packets) begin
                    complete = 1;
                end
            end
            if (!complete) begin
                fail($sformatf("commit timeout sent=%0d parser=%0d commit=%0d",
                     case_sent_packets, parser_done_total - case_parser_start,
                     dispatch_commit_total - case_commit_start));
            end
        end
    endtask

    task automatic wait_ack_count(input integer target);
        integer timeout;
        begin
            for (timeout = 0; timeout < 30000 && actual_ack_count < target;
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (actual_ack_count != target) begin
                fail($sformatf("ACK wait target=%0d actual=%0d", target, actual_ack_count));
            end
        end
    endtask

    task automatic finish_case(
        input integer expected_bad_packets,
        input logic [31:0] expected_final_rcv_nxt
    );
        integer timeout;
        logic complete;
        integer case_errors;
        integer case_rollbacks;
        begin
            wait_all_commits();
            complete = 0;
            for (timeout = 0; timeout < 30000 && !complete; timeout = timeout + 1) begin
                @(posedge clk);
                if (expected_observations_done()) begin
                    complete = 1;
                end
            end
            if (!complete) begin
                record_case_failure($sformatf("drain timeout ev=%0d/%0d ack=%0d/%0d msg=%0d/%0d done=%0d/%0d anomalies=%0d rollbacks=%0d rcv_nxt=%0d slots=%0d pending=%0d ack_q=%0d",
                     actual_event_count, expected_event_count,
                     actual_ack_count, expected_ack_count,
                     actual_msg_done_count, expected_msg_count,
                     actual_packet_done_count, expected_packet_done_count,
                     core_error_total - case_error_start,
                     rollback_total - case_rollback_start, rcv_nxt, slot_count,
                     dut.reorder.pending_count, dut.reorder.ack_count));
                disable finish_case;
            end
            repeat (8) @(posedge clk);
            if (!expected_observations_done()) begin
                fail("extra output arrived after expected drain");
            end
            if (parser_done_total != case_parser_start + case_sent_packets +
                                      expected_parser_corrections ||
                dispatch_commit_total != case_commit_start + case_sent_packets ||
                parser_discard_total != case_parser_discard_start +
                                         expected_packet_discards) begin
                fail($sformatf("completion count parser=%0d/%0d discards=%0d/%0d dispatch=%0d/%0d",
                     parser_done_total - case_parser_start,
                     case_sent_packets + expected_parser_corrections,
                     parser_discard_total - case_parser_discard_start,
                     expected_packet_discards,
                     dispatch_commit_total - case_commit_start, case_sent_packets));
            end
            case_errors = core_error_total - case_error_start;
            case_rollbacks = rollback_total - case_rollback_start;
            if (case_errors != expected_bad_packets) begin
                fail($sformatf("core anomaly count expected=%0d actual=%0d",
                     expected_bad_packets, case_errors));
            end
            if (case_rollbacks != expected_bad_packets) begin
                fail($sformatf("rollback count expected=%0d actual=%0d",
                     expected_bad_packets, case_rollbacks));
            end
            if (rcv_nxt !== expected_final_rcv_nxt) begin
                fail($sformatf("rcv_nxt expected=%0d actual=%0d",
                     expected_final_rcv_nxt, rcv_nxt));
            end
            if (slot_count !== 0 || queued_count !== 0 || rx_slot_allocated !== 0 ||
                dut.reorder.pending_count !== 0 || dut.reorder.ack_count !== 0) begin
                fail($sformatf("resource leak slots=%0d queued=%0d allocated=%h pending=%0d acks=%0d",
                     slot_count, queued_count, rx_slot_allocated,
                     dut.reorder.pending_count, dut.reorder.ack_count));
            end
            if (error_sticky) begin
                fail("unexpected sticky application error");
            end
            $display("CASE_SUMMARY name=%s packets=%0d bad=%0d anomalies=%0d rollbacks=%0d events=%0d acks=%0d messages=%0d payload_writes=%0d rcv_nxt=%0d",
                     current_case, case_sent_packets, expected_bad_packets,
                     case_errors, case_rollbacks, actual_event_count, actual_ack_count,
                     actual_msg_done_count, payload_write_total - case_payload_start, rcv_nxt);
        end
    endtask

    always @(posedge clk) begin : monitor_outputs
        integer beat_bytes;
        integer lane;
        if (rst) begin
            if (dut.dispatch.state_reg == 1 && dut.dispatch.replay_data_valid_reg) begin
                cov_dispatch_replay_reset = cov_dispatch_replay_reset + 1;
            end
            app_hold_active = 0;
            fifo_hold_active = 0;
            active_msg_index = -1;
            active_msg_byte_count = 0;
            active_msg_last_seen = 0;
        end else begin
            if (fifo_hold_active && !dut.parser_abort) begin
                if (!dut.reorder_payload_tvalid ||
                    dut.reorder_payload_tdata !== fifo_hold_data ||
                    dut.reorder_payload_tkeep !== fifo_hold_keep ||
                    dut.reorder_payload_tlast !== fifo_hold_last) begin
                    fail("payload FIFO output changed while reorder was backpressured");
                end
            end
            fifo_hold_active = dut.reorder_payload_tvalid && !dut.push_payload_ready &&
                               !dut.parser_abort;
            if (fifo_hold_active) begin
                fifo_hold_data = dut.reorder_payload_tdata;
                fifo_hold_keep = dut.reorder_payload_tkeep;
                fifo_hold_last = dut.reorder_payload_tlast;
            end
            if (dut.payload_fifo_push) begin
                fifo_push_total = fifo_push_total + 1;
            end
            if (dut.payload_fifo_pop) begin
                fifo_pop_total = fifo_pop_total + 1;
            end
            if (dut.payload_fifo_push && dut.payload_fifo_pop) begin
                fifo_sustained_total = fifo_sustained_total + 1;
            end
            if (dut.payload_fifo_count == 2) begin
                fifo_full_total = fifo_full_total + 1;
            end
            if (dut.reorder_payload_tvalid && !dut.push_payload_ready) begin
                fifo_stall_total = fifo_stall_total + 1;
            end
            if (dut.payload_fifo_count != 0 && dut.completion_count != 0) begin
                fifo_completion_wait_total = fifo_completion_wait_total + 1;
            end
            if (dut.parser_abort && dut.payload_fifo_count != 0) begin
                fifo_abort_flush_total = fifo_abort_flush_total + 1;
            end
            if (dut.parser_abort) begin
                case (dut.completion_count)
                    0: completion_abort_q0_total = completion_abort_q0_total + 1;
                    1: completion_abort_q1_total = completion_abort_q1_total + 1;
                    2: completion_abort_q2_total = completion_abort_q2_total + 1;
                    default: fail("completion queue exceeded two entries");
                endcase
                if (dut.parser_done && dut.parser_error) begin
                    completion_direct_error_total = completion_direct_error_total + 1;
                end else if (dut.completion_count == 2 &&
                             dut.completion_error_mem[dut.completion_read_ptr ^ 1'b1]) begin
                    completion_tail_error_total = completion_tail_error_total + 1;
                end else if (dut.completion_count != 0 && dut.completion_head_error) begin
                    completion_head_error_total = completion_head_error_total + 1;
                end
                if (dut.parser.active_reg && dut.parser.state_reg == 0 &&
                    dut.parser.count_reg != 0 && dut.parser.count_reg < 24 &&
                    !dut.parser.end_reg) begin
                    cov_abort_header_partial = cov_abort_header_partial + 1;
                end
                if (dut.parser.state_reg == 1 && !dut.parser_done) begin
                    if (dut.payload_fifo_count == 0) begin
                        cov_abort_payload_empty_before = cov_abort_payload_empty_before + 1;
                    end else begin
                        cov_abort_payload_fifo_before = cov_abort_payload_fifo_before + 1;
                    end
                end
                if (dut.parser_done && !dut.parser_error &&
                    dut.payload_fifo_count == 0) begin
                    cov_abort_after_done_empty = cov_abort_after_done_empty + 1;
                end
                if (!dut.parser.active_reg && dut.completion_count == 1 &&
                    !dut.completion_head_error && dut.payload_fifo_count != 0) begin
                    cov_abort_after_done_fifo = cov_abort_after_done_fifo + 1;
                end
            end
            if (dut.reorder.ack_transfer && dut.reorder.state_reg == 3) begin
                cov_ack_eval_order = cov_ack_eval_order + 1;
            end
            if (dut.dispatch_packet_commit && dut.payload_fifo_count != 0) begin
                fail("dispatch committed with an undelivered payload FIFO entry");
            end
            if (dut.dispatch.completion_pending && dut.dispatch_push_valid) begin
                fail("pending completion allowed PUSH valid into resource arbitration");
            end
            if (dut.dispatch.completion_pending && dut.dispatch.header_valid_reg &&
                dut.dispatch.header_cmd_reg == 81) begin
                cov_completion_gate = cov_completion_gate + 1;
            end
            if ((dut.parser_done || dut.payload_fifo_count != 0 ||
                 dut.completion_count != 0) && (!busy || reconnect_ready)) begin
                fail("busy/reconnect_ready omitted FIFO or pending completion state");
            end

            if (app_hold_active) begin
                if (!m_axis_tvalid || m_axis_tdata !== app_hold_data ||
                    m_axis_tkeep !== app_hold_keep || m_axis_tlast !== app_hold_last) begin
                    fail("application AXI-Stream changed while backpressured");
                end
            end
            app_hold_active = m_axis_tvalid && !m_axis_tready;
            if (m_axis_tvalid && !m_axis_tready) begin
                app_hold_data = m_axis_tdata;
                app_hold_keep = m_axis_tkeep;
                app_hold_last = m_axis_tlast;
            end

            if (m_input_valid && m_input_ready) begin
                if (actual_event_count >= expected_event_count) begin
                    fail($sformatf("unexpected control event cmd=%0d sn=%0d una=%h wnd=%0d",
                         m_input_cmd, m_input_sn, m_input_una, m_input_wnd));
                end
                if (m_input_cmd !== expected_event_cmd[actual_event_count] ||
                    m_input_ts !== expected_event_ts[actual_event_count] ||
                    m_input_sn !== expected_event_sn[actual_event_count] ||
                    m_input_una !== expected_event_una[actual_event_count] ||
                    m_input_wnd !== expected_event_wnd[actual_event_count]) begin
                    fail($sformatf("control mismatch index=%0d got cmd=%0d ts=%h sn=%0d una=%h wnd=%0d",
                         actual_event_count, m_input_cmd, m_input_ts, m_input_sn,
                         m_input_una, m_input_wnd));
                end
                actual_event_count = actual_event_count + 1;
            end

            if (m_ack_valid && m_ack_ready) begin
                if (actual_ack_count >= expected_ack_count) begin
                    fail($sformatf("unexpected ACK sn=%0d ts=%h", m_ack_sn, m_ack_ts));
                end
                if (m_ack_sn !== expected_ack_sn[actual_ack_count] ||
                    m_ack_ts !== expected_ack_ts[actual_ack_count]) begin
                    fail($sformatf("ACK mismatch index=%0d got sn=%0d ts=%h expected sn=%0d ts=%h",
                         actual_ack_count, m_ack_sn, m_ack_ts,
                         expected_ack_sn[actual_ack_count], expected_ack_ts[actual_ack_count]));
                end
                actual_ack_count = actual_ack_count + 1;
            end

            if (m_axis_tvalid && m_axis_tready) begin
                if (active_msg_index < 0) begin
                    fail("application payload arrived without a descriptor");
                end
                beat_bytes = keep_count(m_axis_tkeep);
                if (beat_bytes == 0 || m_axis_tkeep != (9'h001 << beat_bytes) - 1'b1) begin
                    fail("application payload has zero or non-contiguous tkeep");
                end
                if (active_msg_byte_count + beat_bytes > expected_msg_len[active_msg_index]) begin
                    fail("application payload exceeds expected message length");
                end
                for (lane = 0; lane < beat_bytes; lane = lane + 1) begin
                    if (m_axis_tdata[lane*8 +: 8] !==
                        expected_msg_data[active_msg_index][active_msg_byte_count + lane]) begin
                        fail($sformatf("payload mismatch msg=%0d byte=%0d got=%h expected=%h",
                             active_msg_index, active_msg_byte_count + lane,
                             m_axis_tdata[lane*8 +: 8],
                             expected_msg_data[active_msg_index][active_msg_byte_count + lane]));
                    end
                end
                active_msg_byte_count = active_msg_byte_count + beat_bytes;
                if (m_axis_tlast !==
                    (active_msg_byte_count == expected_msg_len[active_msg_index])) begin
                    fail($sformatf("application tlast mismatch msg=%0d bytes=%0d",
                         active_msg_index, active_msg_byte_count));
                end
                if (m_axis_tlast) begin
                    active_msg_last_seen = 1;
                end
            end

            if (m_msg_valid && m_msg_ready && !msg_done && active_msg_index >= 0) begin
                fail("message descriptor arrived before previous msg_done");
            end
            if (msg_done) begin
                if (active_msg_index < 0) begin
                    fail("msg_done without an active message");
                end
                if (active_msg_byte_count != expected_msg_len[active_msg_index] ||
                    active_msg_last_seen != (expected_msg_len[active_msg_index] != 0)) begin
                    fail($sformatf("message completion mismatch index=%0d bytes=%0d expected=%0d last=%0b",
                         active_msg_index, active_msg_byte_count,
                         expected_msg_len[active_msg_index], active_msg_last_seen));
                end
                actual_msg_done_count = actual_msg_done_count + 1;
                active_msg_index = -1;
                active_msg_byte_count = 0;
                active_msg_last_seen = 0;
            end

            if (m_msg_valid && m_msg_ready) begin
                if (active_msg_index < 0 && actual_msg_start_count >= expected_msg_count) begin
                    fail($sformatf("unexpected message descriptor len=%0d frags=%0d",
                         m_msg_length, m_msg_fragments));
                end
                active_msg_index = actual_msg_start_count;
                active_msg_byte_count = 0;
                active_msg_last_seen = 0;
                if (m_msg_length !== expected_msg_len[active_msg_index] ||
                    m_msg_fragments !== expected_msg_frags[active_msg_index]) begin
                    fail($sformatf("message descriptor mismatch index=%0d got len=%0d frags=%0d expected len=%0d frags=%0d",
                         active_msg_index, m_msg_length, m_msg_fragments,
                         expected_msg_len[active_msg_index], expected_msg_frags[active_msg_index]));
                end
                actual_msg_start_count = actual_msg_start_count + 1;
            end

            if (m_packet_done && m_packet_ready) begin
                actual_packet_done_count = actual_packet_done_count + 1;
                if (actual_packet_done_count > expected_packet_done_count) begin
                    fail("bad datagram produced a TX packet_done side effect");
                end
            end
            if (m_payload_write && m_payload_write_ready) begin
                payload_write_total = payload_write_total + 1;
            end
            if (error_valid) begin
                core_error_total = core_error_total + 1;
                core_code_hist[error_code] = core_code_hist[error_code] + 1;
            end
            if (dut.parser_done) begin
                parser_done_total = parser_done_total + 1;
                if (dut.parser_error) begin
                    parser_code_hist[dut.parser_error_code] =
                        parser_code_hist[dut.parser_error_code] + 1;
                end
            end
            if (dut.dispatch_packet_discard) begin
                parser_discard_total = parser_discard_total + 1;
            end
            if (dut.dispatch_packet_commit) begin
                dispatch_commit_total = dispatch_commit_total + 1;
                if (dut.dispatch_packet_commit_error) begin
                    rollback_total = rollback_total + 1;
                    if (dut.reorder.pending_count != 0) begin
                        rollback_with_slots_total = rollback_with_slots_total + 1;
                    end
                    if (dut.reorder.ack_alloc_ptr != dut.reorder.ack_commit_ptr) begin
                        rollback_with_acks_total = rollback_with_acks_total + 1;
                    end
                    if (dut.dispatch.event_count_reg != 0) begin
                        rollback_with_events_total = rollback_with_events_total + 1;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin
        if ($test$plusargs("RX_TRACE") &&
            current_case == "pending_resource_rollback_good_recovery") begin
            $display("RX_TRACE t=%0t abort=%b/%b reported=%b finish=%b/%b done=%b/%b commit=%b/%b parser=%0d active/end=%b/%b dispatch=%0d done/hdr=%b/%b reorder=%0d pending=%0d discard=%b/%b dispatch_done/count/pending=%b/%0d/%b",
                     $time, dut.parser_abort_req, dut.parser_abort,
                     dut.parser.abort_reported_reg, dut.parser.finish_request,
                     dut.parser.finish_pending_reg, dut.parser_done, dut.parser_error,
                     dut.dispatch_packet_commit, dut.dispatch_packet_commit_error,
                     dut.parser.state_reg, dut.parser.active_reg, dut.parser.end_reg,
                     dut.dispatch.state_reg, dut.dispatch.done_valid_reg,
                     dut.dispatch.header_valid_reg, dut.reorder.state_reg,
                     dut.reorder.pending_count, dut.dispatch.discard_done_reg,
                     dut.dispatch_packet_discard, dut.dispatch_done, dut.completion_count,
                     dut.dispatch.completion_pending);
        end
    end

    task automatic test_fragment_limit;
        integer timeout;
        integer before_error;
        integer before_fragment_error;
        begin
            reset_dut();
            begin_case("invalid_128th_fragment_sticky");
            expect_single_push(32'h080, 0, 0, 100, 0, 0);
            expect_good_packet();
            expect_event(8'd81, 32'h081, 1, 0, 101);
            expect_ack(1, 32'h081);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'h080, 0, 0, 100, 0, 0);
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 127, 32'h081, 1, 0, 101, 0, 0);
            send_current_packet();
            before_error = core_error_total;
            before_fragment_error = core_code_hist[10];
            wait_all_commits();
            for (timeout = 0; timeout < 1000 && !error_sticky; timeout = timeout + 1) begin
                @(posedge clk);
            end
            repeat (4) @(posedge clk);
            if (!error_sticky || core_error_total != before_error + 1 ||
                core_code_hist[10] != before_fragment_error + 1) begin
                fail("invalid first frg=127 did not report application fragment error");
            end
            if (!expected_observations_done() || actual_msg_done_count != 1 ||
                actual_msg_start_count != 1 || m_msg_valid || rcv_nxt != 2) begin
                fail("invalid first frg=127 produced an extra message or bad RX state");
            end
            $display("CASE_SUMMARY name=%s packets=%0d bad=1 anomalies=1 rollbacks=0 events=%0d acks=%0d messages=0 payload_writes=%0d rcv_nxt=%0d",
                     current_case, case_sent_packets, actual_event_count, actual_ack_count,
                     payload_write_total - case_payload_start, rcv_nxt);
            reset_dut();
            if (error_sticky || busy || slot_count != 0 || queued_count != 0 ||
                rx_slot_allocated != 0) begin
                fail("fragment error reset did not restore an empty RX session");
            end
            begin_case("fragment_error_reset_recovery");
            expect_single_push(32'h090, 0, 0, 110, 0, 0);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'h090, 0, 0, 110, 0, 0);
            send_current_packet();
            finish_case(0, 1);
        end
    endtask

    task automatic test_multi_segment;
        begin
            reset_dut();
            begin_case("multi_segment_unaligned_zero_out_of_order");
            expect_event(8'd82, 32'h100, 32'h55, 32'ha0000001, 16'd201);
            expect_event(8'd81, 32'h101, 32'd1, 32'ha0000002, 16'd202);
            expect_ack(1, 32'h101);
            expect_event(8'd81, 32'h102, 32'd0, 32'ha0000003, 16'd203);
            expect_ack(0, 32'h102);
            expect_event(8'd81, 32'h103, 32'd2, 32'ha0000004, 16'd204);
            expect_ack(2, 32'h103);
            expect_event(8'd84, 32'h104, 32'h56, 32'ha0000005, 16'd205);
            expect_message(5, 8'h20, 0, 0, 1);
            expect_message(3, 8'h31, 0, 0, 1);
            expect_message(0, 0, 0, 0, 1);
            expect_good_packet();

            tx_packet.delete();
            append_segment(8'd82, 0, 32'h100, 32'h55, 32'ha0000001, 201, 0, 0);
            append_segment(8'd81, 0, 32'h101, 1, 32'ha0000002, 202, 3, 8'h31);
            append_segment(8'd81, 0, 32'h102, 0, 32'ha0000003, 203, 5, 8'h20);
            append_segment(8'd81, 0, 32'h103, 2, 32'ha0000004, 204, 0, 0);
            append_segment(8'd84, 0, 32'h104, 32'h56, 32'ha0000005, 205, 0, 0);
            send_current_packet();
            finish_case(0, 3);
            cov_multi_segment = cov_multi_segment + 1;
            cov_unaligned_header = cov_unaligned_header + 1;
            cov_zero_length = cov_zero_length + 1;
            cov_out_of_order = cov_out_of_order + 1;
        end
    endtask

    task automatic test_short_tails;
        integer index;
        integer tail_len;
        begin
            reset_dut();
            begin_case("complete_segment_followed_by_short_tail");
            for (index = 0; index < 3; index = index + 1) begin
                tail_len = index == 0 ? 1 : (index == 1 ? 8 : 23);
                expect_single_push(32'h200 + index, index, 32'hb0000000 + index,
                                   16'd100 + index, 9 + index, 8'h40 + index);
                expect_good_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h200 + index, index,
                               32'hb0000000 + index, 100 + index, 9 + index, 8'h40 + index);
                append_tail(tail_len, 8'he0 + index);
                send_current_packet();
            end
            finish_case(0, 3);
            cov_short_tail = cov_short_tail + 3;
        end
    endtask

    task automatic test_parser_anomalies;
        integer kind;
        integer before_parser_code;
        integer before_core_code;
        integer expected_code;
        begin
            for (kind = 0; kind < 6; kind = kind + 1) begin
                reset_dut();
                begin_case($sformatf("good_bad_good_%s", anomaly_name(kind)));
                expect_single_push(32'h300, 0, 32'hc0000000, 101, 6, 8'h10);
                expect_good_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h300, 0, 32'hc0000000, 101, 6, 8'h10);
                send_current_packet();

                expect_single_push(32'h900, 1, 32'hc0000001, 102, 11, 8'he1);
                expect_good_packet();
                before_parser_code = parser_code_hist[kind == 0 || kind == 1 ? 5 :
                                                      kind == 2 ? 4 : kind == 3 ? 2 :
                                                      kind == 4 ? 3 : 0];
                before_core_code = core_code_hist[1];
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h500, 1, 32'hdeadbeef, 177, 7, 8'h51);
                case (kind)
                    0: begin
                        append_segment(8'd82, 0, 32'h600, 90, 32'hbad00000, 178, 0, 0);
                        inject_user_last = 1;
                    end
                    1: begin
                        append_segment(8'd82, 0, 32'h600, 90, 32'hbad00000, 178, 0, 0);
                        inject_bad_keep_last = 1;
                    end
                    2: begin
                        append_segment_full(CONV, 8'd81, 0, 32'h600, 2,
                                            32'hbad00001, 178, 20, 3, 8'h61);
                    end
                    3: begin
                        append_segment_full(CONV ^ 32'h00000001, 8'd81, 0,
                                            32'h600, 2, 32'hbad00001, 178, 4, 4, 8'h61);
                    end
                    4: begin
                        append_segment(8'hff, 0, 32'h600, 2,
                                       32'hbad00001, 178, 0, 0);
                    end
                    default: begin
                        append_segment(8'd81, 0, 32'h600, 2, 32'hbad00001,
                                       178, MAX_PAYLOAD_BYTES + 1, 8'h61);
                    end
                endcase
                send_current_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h900, 1, 32'hc0000001, 102, 11, 8'he1);
                send_current_packet();
                finish_case(1, 2);
                cov_good_bad_good = cov_good_bad_good + 1;
                case (kind)
                    0: cov_tuser = cov_tuser + 1;
                    1: cov_bad_tkeep = cov_bad_tkeep + 1;
                    2: cov_truncated = cov_truncated + 1;
                    3: cov_bad_conv = cov_bad_conv + 1;
                    4: cov_bad_cmd = cov_bad_cmd + 1;
                    default: cov_bad_len = cov_bad_len + 1;
                endcase
                if (kind < 5) begin
                    expected_code = kind == 0 || kind == 1 ? 5 :
                                    kind == 2 ? 4 : kind == 3 ? 2 : 3;
                    if (parser_code_hist[expected_code] != before_parser_code + 1) begin
                        fail($sformatf("parser anomaly code %0d was not observed exactly once",
                             expected_code));
                    end
                end else if (core_code_hist[1] != before_core_code + 1) begin
                    fail("oversize len did not produce reorder anomaly code 1");
                end
            end
        end
    endtask

    task automatic test_short_datagram;
        integer before_count;
        begin
            reset_dut();
            begin_case("good_short_datagram_good");
            expect_single_push(32'ha00, 0, 0, 100, 4, 8'h11);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'ha00, 0, 0, 100, 4, 8'h11);
            send_current_packet();
            expect_single_push(32'ha02, 1, 2, 102, 8, 8'h22);
            expect_good_packet();
            before_count = parser_code_hist[1];
            tx_packet.delete();
            append_tail(23, 8'hff);
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'ha02, 1, 2, 102, 8, 8'h22);
            send_current_packet();
            finish_case(1, 2);
            if (parser_code_hist[1] != before_count + 1) begin
                fail("short datagram did not produce parser code 1");
            end
            cov_short_datagram = cov_short_datagram + 1;
            cov_good_bad_good = cov_good_bad_good + 1;
        end
    endtask

    task automatic test_duplicate_reorder;
        begin
            reset_dut();
            begin_case("out_of_order_duplicate_then_gap_fill");
            expect_event(8'd81, 32'hb00, 1, 32'h10, 100);
            expect_ack(1, 32'hb00);
            expect_good_packet();
            expect_event(8'd81, 32'hb01, 1, 32'h11, 101);
            expect_ack(1, 32'hb01);
            expect_good_packet();
            expect_event(8'd81, 32'hb02, 0, 32'h12, 102);
            expect_ack(0, 32'hb02);
            expect_good_packet();
            expect_message(3, 8'h30, 0, 0, 1);
            expect_message(5, 8'h51, 0, 0, 1);

            tx_packet.delete();
            append_segment(8'd81, 0, 32'hb00, 1, 32'h10, 100, 5, 8'h51);
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hb01, 1, 32'h11, 101, 7, 8'h71);
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hb02, 0, 32'h12, 102, 3, 8'h30);
            send_current_packet();
            finish_case(0, 2);
            if (dut.reorder.stat_duplicate_count != 1) begin
                fail($sformatf("in-window duplicate count=%0d",
                     dut.reorder.stat_duplicate_count));
            end
            cov_duplicate = cov_duplicate + 1;
            cov_out_of_order = cov_out_of_order + 1;
            cov_duplicate_ack = cov_duplicate_ack + 1;
        end
    endtask

    task automatic test_old_duplicate;
        begin
            reset_dut();
            begin_case("old_duplicate_ack_without_delivery");
            expect_single_push(32'hc00, 0, 0, 100, 4, 8'h42);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hc00, 0, 0, 100, 4, 8'h42);
            send_current_packet();
            expect_event(8'd81, 32'hc01, 0, 32'hff, 101);
            expect_ack(0, 32'hc01);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hc01, 0, 32'hff, 101, 9, 8'h99);
            send_current_packet();
            finish_case(0, 1);
            if (dut.reorder.stat_old_count != 1 || dut.reorder.stat_duplicate_count != 1) begin
                fail("old segment statistics do not show one old duplicate");
            end
            cov_old = cov_old + 1;
            cov_duplicate = cov_duplicate + 1;
            cov_duplicate_ack = cov_duplicate_ack + 1;
        end
    endtask

    task automatic test_outside_window;
        begin
            reset_dut();
            begin_case("outside_window_then_good");
            expect_event(8'd81, 32'hd00, RCV_WND, 32'h55, 100);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hd00, RCV_WND, 32'h55, 100, 6, 8'h66);
            send_current_packet();
            expect_single_push(32'hd01, 0, 1, 101, 5, 8'h67);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hd01, 0, 1, 101, 5, 8'h67);
            send_current_packet();
            finish_case(0, 1);
            if (dut.reorder.stat_outside_count != 1) begin
                fail("outside-window segment was not counted");
            end
            cov_outside = cov_outside + 1;
        end
    endtask

    task automatic test_event_overflow;
        integer index;
        integer before_count;
        begin
            reset_dut();
            begin_case("event_resource_rollback_good_recovery");
            expect_single_push(32'he00, 0, 0, 100, 3, 8'h12);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'he00, 0, 0, 100, 3, 8'h12);
            send_current_packet();
            expect_single_push(32'he02, 1, 2, 102, 9, 8'h13);
            expect_good_packet();
            before_count = parser_code_hist[6];
            tx_packet.delete();
            append_segment(8'd81, 0, 32'he01, 1, 32'hdead0001, 101, 4, 8'h14);
            for (index = 0; index < EVENT_DEPTH; index = index + 1) begin
                append_segment(8'd82, 0, 32'he100 + index, 100 + index,
                               32'hdead1000 + index, 110 + index, 0, 0);
            end
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'he02, 1, 2, 102, 9, 8'h13);
            send_current_packet();
            finish_case(1, 2);
            if (parser_code_hist[6] != before_count + 1) begin
                fail("EVENT overflow did not produce parser resource code 6");
            end
            cov_event_overflow = cov_event_overflow + 1;
            cov_good_bad_good = cov_good_bad_good + 1;
        end
    endtask

    task automatic test_pending_overflow;
        integer index;
        integer before_count;
        integer timeout;
        begin
            reset_dut();
            begin_case("pending_resource_rollback_good_recovery");
            expected_parser_corrections = 2;
            expected_packet_discards = 1;
            expect_single_push(32'hf00, 0, 0, 100, 3, 8'h22);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hf00, 0, 0, 100, 3, 8'h22);
            send_current_packet();
            expect_single_push(32'hf02, 1, 2, 102, 7, 8'h23);
            expect_good_packet();
            before_count = parser_code_hist[6];
            tx_packet.delete();
            for (index = 0; index < PENDING_DEPTH + 1; index = index + 1) begin
                append_segment(8'd81, 0, 32'hf10 + index, 1 + index,
                               32'hdead2000 + index, 110 + index, 0, 0);
            end
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hf02, 1, 2, 102, 7, 8'h23);
            send_current_packet();

            tx_packet.delete();
            append_segment(8'd81, 0, 32'hf20, 2, 32'hdead3000, 120, 0, 0);
            append_segment(8'd81, 0, 32'hf21, 3, 32'hdead3001, 121, 0, 0);
            send_current_packet();
            for (timeout = 0; timeout < 1000 &&
                 !(dut.dispatch.header_valid_reg && dut.dispatch.header_sn_reg == 3);
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (!(dut.dispatch.header_valid_reg && dut.dispatch.header_sn_reg == 3)) begin
                fail("timed out waiting to hold the final header for abort injection");
            end
            @(negedge clk);
            force dut.push_ready = 1'b0;
            for (timeout = 0; timeout < 1000 &&
                 !(dut.dispatch.done_valid_reg && dut.dispatch.header_valid_reg);
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (!(dut.dispatch.done_valid_reg && dut.dispatch.header_valid_reg)) begin
                fail("timed out waiting to inject the early shared abort");
            end
            @(negedge clk);
            force dut.parser_abort = 1'b1;
            @(negedge clk);
            release dut.parser_abort;
            release dut.push_ready;

            expect_single_push(32'hf30, 2, 3, 130, 6, 8'h24);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'hf30, 2, 3, 130, 6, 8'h24);
            send_current_packet();
            finish_case(2, 3);
            if (parser_code_hist[6] != before_count + 2) begin
                fail("PENDING and injected abort did not each produce resource code 6");
            end
            cov_pending_overflow = cov_pending_overflow + 1;
            cov_good_bad_good = cov_good_bad_good + 1;
        end
    endtask

    task automatic test_ack_overflow;
        integer index;
        integer before_count;
        begin
            reset_dut();
            begin_case("ack_resource_rollback_good_recovery");
            expected_parser_corrections = 1;
            manual_ack_ready = 0;
            for (index = 0; index < ACK_DEPTH - 1; index = index + 1) begin
                expect_single_push(32'h1000 + index, index, index, 100 + index, 0, 0);
                expect_good_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h1000 + index, index,
                               index, 100 + index, 0, 0);
                send_current_packet();
            end
            before_count = parser_code_hist[6];
            tx_packet.delete();
            append_segment(8'd82, 0, 32'h1100, 90, 32'hdead3000, 120, 0, 0);
            append_segment(8'd81, 0, 32'h1101, ACK_DEPTH - 1,
                           32'hdead3001, 121, 3, 8'h31);
            append_segment(8'd81, 0, 32'h1102, ACK_DEPTH,
                           32'hdead3002, 122, 4, 8'h32);
            send_current_packet();
            wait_all_commits();
            repeat (12) @(posedge clk);
            if (actual_msg_done_count != ACK_DEPTH - 1 ||
                actual_event_count != expected_event_count ||
                actual_packet_done_count != expected_packet_done_count ||
                actual_ack_count != 0) begin
                fail("ACK-overflow setup did not drain only the pre-overflow good packets");
            end
            if (core_error_total - case_error_start != 1 ||
                rollback_total - case_rollback_start != 1 ||
                slot_count != 0 || rx_slot_allocated != 0 ||
                dut.reorder.ack_count != ACK_DEPTH - 1 ||
                m_ack_pending != ACK_DEPTH - 1 || rcv_nxt != ACK_DEPTH - 1) begin
                fail($sformatf("ACK rollback state slots=%0d acks=%0d pending_ack=%0d rcv_nxt=%0d",
                     slot_count, dut.reorder.ack_count, m_ack_pending, rcv_nxt));
            end
            if (parser_code_hist[6] != before_count + 1) begin
                fail("ACK overflow did not produce parser resource code 6");
            end
            @(negedge clk);
            manual_ack_ready = 1;
            wait_ack_count(ACK_DEPTH - 1);
            expect_single_push(32'h1200, ACK_DEPTH - 1, 7, 130, 8, 8'h33);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'h1200, ACK_DEPTH - 1, 7, 130, 8, 8'h33);
            send_current_packet();
            finish_case(1, ACK_DEPTH);
            cov_ack_overflow = cov_ack_overflow + 1;
            cov_good_bad_good = cov_good_bad_good + 1;
        end
    endtask

    task automatic test_ack_eval_order;
        integer index;
        integer timeout;
        integer before_coverage;
        begin
            reset_dut();
            begin_case("ack_transfer_classify_occupancy");
            before_coverage = cov_ack_eval_order;
            manual_ack_ready = 0;
            for (index = 0; index < 5; index = index + 1) begin
                expect_single_push(index, index, index, 100, 0, 0);
                expect_good_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, index, index, index, 100, 0, 0);
                if (index == 1) begin
                    fork
                        send_current_packet();
                        begin
                            for (timeout = 0; timeout < 1000 &&
                                 !(dut.reorder.ack_output_valid_reg &&
                                   dut.reorder.state_reg == 3);
                                 timeout = timeout + 1) begin
                                @(negedge clk);
                            end
                            if (!(dut.reorder.ack_output_valid_reg &&
                                  dut.reorder.state_reg == 3)) begin
                                fail("timed out aligning ACK transfer with reorder CLASSIFY");
                            end
                            manual_ack_ready = 1;
                        end
                    join
                end else begin
                    send_current_packet();
                end
            end
            finish_case(0, 5);
            if (cov_ack_eval_order <= before_coverage) begin
                fail("ACK transfer did not coincide with reorder CLASSIFY occupancy evaluation");
            end
        end
    endtask

    task automatic test_parser_error_visible;
        integer timeout;
        begin
            reset_dut();
            begin_case("parser_error_visible_on_completion");
            tx_packet.delete();
            tx_packet.push_back(8'h00);
            send_current_packet();
            for (timeout = 0; timeout < 1000 && !dut.parser_done; timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (!dut.parser_done) begin
                fail("parser completion timeout for short datagram");
            end
            if (!dut.packet_error) begin
                fail("parser error was not visible with its completion and error code");
            end
            finish_case(1, 0);
        end
    endtask

    task automatic test_application_backpressure;
        integer timeout;
        begin
            reset_dut();
            begin_case("application_backpressure_with_bad_between_good");
            manual_msg_ready = 0;
            manual_axis_ready = 0;
            expect_event(8'd81, 32'h1300, 0, 0, 100);
            expect_ack(0, 32'h1300);
            expect_event(8'd81, 32'h1301, 1, 1, 101);
            expect_ack(1, 32'h1301);
            expect_good_packet();
            expect_message(13, 8'h41, 7, 8'h52, 2);
            tx_packet.delete();
            append_segment(8'd81, 1, 32'h1300, 0, 0, 100, 13, 8'h41);
            append_segment(8'd81, 0, 32'h1301, 1, 1, 101, 7, 8'h52);
            send_current_packet();

            expect_single_push(32'h1400, 2, 2, 102, 9, 8'h63);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'h1302, 2, 32'hdead4000, 110, 5, 8'h73);
            append_segment_full(CONV + 1, 8'd82, 0, 32'h1303, 90,
                                32'hdead4001, 111, 0, 0, 0);
            send_current_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'h1400, 2, 2, 102, 9, 8'h63);
            send_current_packet();
            wait_all_commits();
            repeat (12) @(posedge clk);
            if (actual_event_count != expected_event_count ||
                actual_ack_count != expected_ack_count ||
                actual_packet_done_count != expected_packet_done_count ||
                actual_msg_done_count != 0 || actual_msg_start_count != 0) begin
                fail("application backpressure allowed unexpected delivery or control side effect");
            end
            if (slot_count != 3 || queued_count != 3 || rcv_nxt != 3 ||
                rollback_total - case_rollback_start != 1 ||
                core_error_total - case_error_start != 1) begin
                fail($sformatf("backpressure rollback state slots=%0d queued=%0d rcv_nxt=%0d",
                     slot_count, queued_count, rcv_nxt));
            end

            manual_msg_ready = 1;
            for (timeout = 0; timeout < 1000 && !m_axis_tvalid; timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (!m_axis_tvalid || actual_msg_start_count != 1) begin
                fail("descriptor release did not lead to a held payload beat");
            end
            repeat (12) @(posedge clk);
            if (actual_msg_done_count != 0 || slot_count != 3) begin
                fail("payload backpressure released a slot or completed a message early");
            end
            manual_axis_ready = 1;
            finish_case(1, 3);
            cov_app_backpressure = cov_app_backpressure + 1;
            cov_good_bad_good = cov_good_bad_good + 1;
            cov_multi_segment = cov_multi_segment + 1;
            cov_unaligned_header = cov_unaligned_header + 1;
        end
    endtask

    task automatic test_random_bad_stress;
        integer iteration;
        integer kind;
        integer good0_len;
        integer bad_len;
        integer good1_len;
        integer base_sn;
        integer before_parser_code;
        integer before_core_code;
        integer expected_code;
        begin
            reset_dut();
            for (iteration = 0; iteration < STRESS_ITERATIONS; iteration = iteration + 1) begin
                begin_case($sformatf("random_bad_stress_%0d", iteration));
                stress_backpressure_enable = 1;
                kind = iteration % 6;
                good0_len = (iteration * 7) % 33;
                bad_len = (iteration * 5) % 17 + 1;
                good1_len = (iteration * 11) % 29;
                base_sn = iteration * 2;

                expect_single_push(32'h2000 + iteration * 16, base_sn,
                                   32'h50000000 + iteration, 100, good0_len,
                                   8'h10 + iteration);
                expect_good_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h2000 + iteration * 16, base_sn,
                               32'h50000000 + iteration, 100, good0_len, 8'h10 + iteration);
                send_current_packet();

                expect_single_push(32'h2009 + iteration * 16, base_sn + 1,
                                   32'h50000100 + iteration, 101, good1_len,
                                   8'h80 + iteration);
                expect_good_packet();
                before_parser_code = parser_code_hist[kind == 0 || kind == 1 ? 5 :
                                                      kind == 2 ? 4 : kind == 3 ? 2 :
                                                      kind == 4 ? 3 : 0];
                before_core_code = core_code_hist[1];
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h2001 + iteration * 16, base_sn + 1,
                               32'hdeadc000 + iteration, 120, bad_len, 8'h20 + iteration);
                case (kind)
                    0: begin
                        append_segment(8'd82, 0, 32'h2002 + iteration * 16, 90,
                                       32'hdeadd000 + iteration, 121, 0, 0);
                        inject_user_last = 1;
                    end
                    1: begin
                        append_segment(8'd82, 0, 32'h2002 + iteration * 16, 90,
                                       32'hdeadd000 + iteration, 121, 0, 0);
                        inject_bad_keep_last = 1;
                    end
                    2: begin
                        append_segment_full(CONV, 8'd81, 0, 32'h2002 + iteration * 16,
                                            base_sn + 2, 32'hdeadd000 + iteration,
                                            121, 20, 3, 8'h30 + iteration);
                    end
                    3: begin
                        append_segment_full(CONV ^ 32'h80000000, 8'd81, 0,
                                            32'h2002 + iteration * 16, base_sn + 2,
                                            32'hdeadd000 + iteration, 121, 4, 4,
                                            8'h30 + iteration);
                    end
                    4: begin
                        append_segment(8'hfe, 0, 32'h2002 + iteration * 16,
                                       base_sn + 2, 32'hdeadd000 + iteration, 121, 0, 0);
                    end
                    default: begin
                        append_segment(8'd81, 0, 32'h2002 + iteration * 16,
                                       base_sn + 2, 32'hdeadd000 + iteration, 121,
                                       MAX_PAYLOAD_BYTES + 1, 8'h30 + iteration);
                    end
                endcase
                send_current_packet();
                tx_packet.delete();
                append_segment(8'd81, 0, 32'h2009 + iteration * 16, base_sn + 1,
                               32'h50000100 + iteration, 101, good1_len, 8'h80 + iteration);
                send_current_packet();
                finish_case(1, base_sn + 2);
                if (kind < 5) begin
                    expected_code = kind == 0 || kind == 1 ? 5 :
                                    kind == 2 ? 4 : kind == 3 ? 2 : 3;
                    if (parser_code_hist[expected_code] != before_parser_code + 1) begin
                        fail("stress parser anomaly histogram did not advance exactly once");
                    end
                end else if (core_code_hist[1] != before_core_code + 1) begin
                    fail("stress oversize anomaly histogram did not advance exactly once");
                end
                stress_good_datagrams = stress_good_datagrams + 2;
                stress_bad_datagrams = stress_bad_datagrams + 1;
                cov_good_bad_good = cov_good_bad_good + 1;
                case (kind)
                    0: cov_tuser = cov_tuser + 1;
                    1: cov_bad_tkeep = cov_bad_tkeep + 1;
                    2: cov_truncated = cov_truncated + 1;
                    3: cov_bad_conv = cov_bad_conv + 1;
                    4: cov_bad_cmd = cov_bad_cmd + 1;
                    default: cov_bad_len = cov_bad_len + 1;
                endcase
            end
            stress_backpressure_enable = 0;
            @(negedge clk);
            manual_msg_ready = 1;
            manual_axis_ready = 1;
            manual_input_ready = 1;
            manual_packet_ready = 1;
            manual_payload_write_ready = 1;
            cov_app_backpressure = cov_app_backpressure + STRESS_ITERATIONS;
        end
    endtask

    task automatic test_payload_write_backpressure;
        integer timeout;
        begin
            reset_dut();
            begin_case("payload_write_backpressure_delays_commit");
            expect_single_push(32'h700, 0, 0, 128, 8, 8'h72);
            expect_good_packet();
            append_segment(8'd81, 0, 32'h700, 0, 0, 128, 8, 8'h72);
            manual_payload_write_ready = 0;
            send_current_packet();
            repeat (20) begin
                @(posedge clk);
                if (m_msg_valid || m_axis_tvalid || m_mem_read_valid) begin
                    fail("RX delivery started before the final payload write was accepted");
                end
            end
            if (!m_payload_write) begin
                fail("payload write was not held under backpressure");
            end
            @(negedge clk);
            manual_payload_write_ready = 1;
            finish_case(0, 1);
            if (payload_write_total != case_payload_start + 1) begin
                fail("accepted payload write count mismatch after COMMIT backpressure");
            end

            begin_case("payload_write_backpressure_delays_abort");
            append_segment(8'd81, 0, 32'h701, 1, 0, 128, 8, 8'h73);
            inject_user_last = 1;
            manual_payload_write_ready = 0;
            send_current_packet();
            for (timeout = 0; timeout < 100 && dut.reorder.state_reg != 2;
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (dut.reorder.state_reg != 2) begin
                fail("RX abort did not remain pending behind the blocked payload write");
            end
            repeat (20) begin
                @(posedge clk);
                if (slot_count == 0 || dut.reorder.pending_count == 0) begin
                    fail("RX rollback released a slot before its payload write was accepted");
                end
            end
            if (!m_payload_write) begin
                fail("aborted payload write was not held under backpressure");
            end
            @(negedge clk);
            manual_payload_write_ready = 1;
            finish_case(1, 1);
            if (payload_write_total != case_payload_start + 1) begin
                fail("accepted payload write count mismatch after ABORT backpressure");
            end
        end
    endtask

    task automatic inject_resource_abort(
        input integer stage,
        input integer fifo_state,
        input logic hold_for_correction,
        input logic release_payload_backpressure
    );
        integer timeout;
        integer direct_start;
        integer head_start;
        logic found;
        begin
            found = 0;
            for (timeout = 0; timeout < 3000 && !found; timeout = timeout + 1) begin
                @(negedge clk);
                case (stage)
                    0: found = dut.parser.active_reg && dut.parser.state_reg == 0 &&
                               dut.parser.count_reg != 0 && dut.parser.count_reg < 24 &&
                               !dut.parser.end_reg && !dut.parser_done;
                    1: found = dut.parser.state_reg == 1 && !dut.parser_done &&
                               ((dut.payload_fifo_count != 0) == (fifo_state != 0));
                    2: found = dut.parser_done && !dut.parser_error &&
                               dut.completion_count == 0 && dut.payload_fifo_count == 0;
                    default: found = !dut.parser.active_reg && !dut.parser_done &&
                                     dut.completion_count == 1 &&
                                     !dut.completion_head_error &&
                                     !dut.dispatch.done_valid_reg &&
                                     dut.payload_fifo_count != 0;
                endcase
            end
            if (!found) begin
                fail($sformatf("abort injection window timeout stage=%0d fifo=%0d",
                     stage, fifo_state));
            end
            direct_start = completion_direct_error_total;
            head_start = completion_head_error_total;
            force dut.parser_abort = 1'b1;
            if (hold_for_correction) begin
                for (timeout = 0; timeout < 1000 &&
                     completion_direct_error_total == direct_start;
                     timeout = timeout + 1) begin
                    @(posedge clk);
                end
                if (completion_direct_error_total == direct_start) begin
                    fail("late abort did not retain its direct resource-error completion");
                end
                for (timeout = 0; timeout < 1000 &&
                     completion_head_error_total == head_start;
                     timeout = timeout + 1) begin
                    @(posedge clk);
                end
                if (completion_head_error_total == head_start) begin
                    fail("queued resource-error completion was not retained on repeated abort");
                end
            end
            @(negedge clk);
            release dut.parser_abort;
            if (release_payload_backpressure) begin
                manual_payload_write_ready = 1;
            end
        end
    endtask

    task automatic run_abort_recovery(
        input string name,
        input integer stage,
        input integer fifo_state,
        input logic hold_for_correction,
        input logic block_payload,
        input logic [31:0] ts,
        input byte unsigned seed
    );
        integer before_resource;
        integer before_coverage;
        integer before_fifo_flush;
        integer payload_len;
        begin
            reset_dut();
            begin_case(name);
            expected_parser_corrections = hold_for_correction ? 1 : 0;
            before_resource = parser_code_hist[6];
            before_fifo_flush = fifo_abort_flush_total;
            case (stage)
                0: before_coverage = cov_abort_header_partial;
                1: before_coverage = fifo_state == 0 ? cov_abort_payload_empty_before :
                                                       cov_abort_payload_fifo_before;
                2: before_coverage = cov_abort_after_done_empty;
                default: before_coverage = cov_abort_after_done_fifo;
            endcase
            payload_len = stage == 3 ? 16 : 64;
            tx_packet.delete();
            append_segment(8'd81, 0, ts, 0, 0, 100, payload_len, seed);
            if (block_payload) begin
                manual_payload_write_ready = 0;
            end
            fork
                send_current_packet();
                inject_resource_abort(stage, fifo_state, hold_for_correction,
                                      block_payload);
            join

            expect_single_push(ts + 1, 0, 0, 101, 13, seed + 1);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, ts + 1, 0, 0, 101, 13, seed + 1);
            send_current_packet();
            finish_case(1, 1);
            if (parser_code_hist[6] != before_resource + 1) begin
                fail("directed abort did not produce exactly one resource-error completion");
            end
            case (stage)
                0: if (cov_abort_header_partial <= before_coverage) begin
                       fail("incomplete HEADER active abort was not observed");
                   end
                1: if (fifo_state == 0) begin
                       if (cov_abort_payload_empty_before <= before_coverage) begin
                           fail("empty-FIFO payload abort before done was not observed");
                       end
                   end else if (cov_abort_payload_fifo_before <= before_coverage) begin
                       fail("nonempty-FIFO payload abort before done was not observed");
                   end
                2: if (cov_abort_after_done_empty <= before_coverage) begin
                       fail("empty-FIFO abort at normal parser done was not observed");
                   end
                default: if (cov_abort_after_done_fifo <= before_coverage) begin
                       fail("nonempty-FIFO abort after normal completion was not observed");
                   end
            endcase
            if (fifo_state != 0 && fifo_abort_flush_total <= before_fifo_flush) begin
                fail("nonempty payload FIFO was not flushed by the directed abort");
            end
        end
    endtask

    task automatic test_early_abort_completion;
        begin
            run_abort_recovery("abort_header_partial_drop_good",
                               0, 0, 0, 0, 32'h3000, 8'h40);
            run_abort_recovery("abort_payload_empty_before_done_good",
                               1, 0, 0, 0, 32'h3100, 8'h50);
            run_abort_recovery("abort_payload_fifo_before_done_good",
                               1, 1, 0, 1, 32'h3200, 8'h60);
            run_abort_recovery("abort_after_done_empty_q0_good",
                               2, 0, 1, 0, 32'h3300, 8'h70);
            run_abort_recovery("abort_after_done_fifo_q1_good",
                               3, 1, 1, 1, 32'h3400, 8'h80);
        end
    endtask

    task automatic test_dispatch_replay_reset;
        integer timeout;
        integer before_coverage;
        begin
            reset_dut();
            begin_case("dispatch_replay_sync_reset_recovery");
            before_coverage = cov_dispatch_replay_reset;
            manual_input_ready = 0;
            expect_event(8'd82, 32'h3500, 32'h55, 32'h6600, 100);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd82, 0, 32'h3500, 32'h55, 32'h6600, 100, 0, 0);
            send_current_packet();
            for (timeout = 0; timeout < 1000 &&
                 !(dut.dispatch.state_reg == 1 &&
                   dut.dispatch.replay_data_valid_reg && m_input_valid);
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            if (!(dut.dispatch.state_reg == 1 &&
                  dut.dispatch.replay_data_valid_reg && m_input_valid)) begin
                fail("timed out waiting for a blocked dispatch REPLAY beat");
            end
            if (m_input_ready || dut.dispatch.event_count_reg != 1 ||
                dut.dispatch.read_ptr != 0 || dut.dispatch.write_ptr != 1) begin
                fail("REPLAY setup did not retain exactly one blocked event");
            end
            repeat (4) begin
                @(negedge clk);
                if (dut.dispatch.state_reg != 1 ||
                    !dut.dispatch.replay_data_valid_reg || !m_input_valid ||
                    actual_event_count != 0 || actual_packet_done_count != 0) begin
                    fail("blocked REPLAY advanced or leaked a TX completion");
                end
            end

            rst = 1;
            @(negedge clk);
            if (cov_dispatch_replay_reset <= before_coverage) begin
                fail("synchronous reset did not sample dispatch STATE_REPLAY");
            end
            if (dut.dispatch.state_reg != 0 || dut.dispatch.read_ptr != 0 ||
                dut.dispatch.write_ptr != 0 || dut.dispatch.event_count_reg != 0 ||
                dut.dispatch.replay_data_valid_reg ||
                dut.dispatch.header_valid_reg || dut.dispatch.done_valid_reg ||
                dut.dispatch.done_error_reg || dut.dispatch.discard_done_reg ||
                m_input_valid || m_packet_done || dut.completion_read_ptr != 0 ||
                dut.completion_write_ptr != 0 || dut.completion_count != 0 ||
                dut.completion_pending_reg || dut.parser_done ||
                dut.payload_fifo_count != 0 || busy || !reconnect_ready) begin
                fail("REPLAY synchronous reset did not clear dispatch/completion state");
            end
            if (actual_event_count != 0 || actual_ack_count != 0 ||
                actual_msg_start_count != 0 || actual_msg_done_count != 0 ||
                actual_packet_done_count != 0) begin
                fail("reset REPLAY packet produced an external side effect");
            end
            repeat (2) @(posedge clk);
            @(negedge clk);
            rst = 0;
            manual_input_ready = 1;
            repeat (3) @(posedge clk);
            @(negedge clk);

            expected_event_count = 0;
            expected_ack_count = 0;
            expected_msg_count = 0;
            expected_packet_done_count = 0;
            expect_single_push(32'h3600, 0, 0, 101, 9, 8'h90);
            expect_good_packet();
            tx_packet.delete();
            append_segment(8'd81, 0, 32'h3600, 0, 0, 101, 9, 8'h90);
            send_current_packet();
            finish_case(0, 1);
        end
    endtask

    task automatic require_coverage(input integer value, input string name);
        begin
            if (value <= 0) begin
                fail($sformatf("coverage hole: %s", name));
            end
        end
    endtask

    integer hist_index;
    initial begin
        for (hist_index = 0; hist_index < 16; hist_index = hist_index + 1) begin
            parser_code_hist[hist_index] = 0;
            core_code_hist[hist_index] = 0;
        end
        test_multi_segment();
        test_fragment_limit();
        test_short_tails();
        test_parser_anomalies();
        test_short_datagram();
        test_duplicate_reorder();
        test_old_duplicate();
        test_outside_window();
        test_event_overflow();
        test_pending_overflow();
        test_early_abort_completion();
        test_dispatch_replay_reset();
        test_ack_overflow();
        test_ack_eval_order();
        test_parser_error_visible();
        test_application_backpressure();
        test_payload_write_backpressure();
        test_random_bad_stress();

        require_coverage(cov_multi_segment, "one datagram with multiple segments");
        require_coverage(cov_unaligned_header, "non-8-aligned segment header");
        require_coverage(cov_zero_length, "zero-length segment");
        require_coverage(cov_duplicate, "duplicate segment");
        require_coverage(cov_old, "old segment");
        require_coverage(cov_out_of_order, "out-of-order segment");
        require_coverage(cov_outside, "outside-window segment");
        require_coverage(cov_short_tail, "short tail after complete segment");
        require_coverage(cov_tuser, "tuser");
        require_coverage(cov_bad_tkeep, "illegal tkeep");
        require_coverage(cov_truncated, "truncation");
        require_coverage(cov_bad_conv, "illegal conv");
        require_coverage(cov_bad_cmd, "unknown command");
        require_coverage(cov_bad_len, "illegal len");
        require_coverage(cov_short_datagram, "short datagram");
        require_coverage(cov_good_bad_good, "good/bad/good atomic recovery");
        require_coverage(cov_event_overflow, "EVENT resource exhaustion");
        require_coverage(cov_ack_overflow, "ACK resource exhaustion");
        require_coverage(cov_pending_overflow, "PENDING resource exhaustion");
        require_coverage(cov_app_backpressure, "application backpressure");
        require_coverage(cov_duplicate_ack, "duplicate ACK without duplicate delivery");
        require_coverage(cov_ack_eval_order, "ACK transfer during reorder CLASSIFY evaluation");
        require_coverage(cov_abort_header_partial, "active abort with an incomplete HEADER");
        require_coverage(cov_abort_payload_empty_before, "empty-FIFO payload abort before done");
        require_coverage(cov_abort_payload_fifo_before, "nonempty-FIFO payload abort before done");
        require_coverage(cov_abort_after_done_empty, "q0 abort at normal parser completion");
        require_coverage(cov_abort_after_done_fifo, "q1 normal completion abort with FIFO data");
        require_coverage(completion_abort_q0_total, "abort with zero queued completions");
        require_coverage(completion_abort_q1_total, "abort with one queued completion");
        require_coverage(completion_direct_error_total, "direct resource-error completion retention");
        require_coverage(completion_head_error_total, "queued head resource-error retention");
        require_coverage(fifo_abort_flush_total, "abort flush of a nonempty payload FIFO");
        require_coverage(cov_dispatch_replay_reset, "synchronous reset from dispatch REPLAY");
        require_coverage(rollback_with_slots_total, "rollback of temporary slots");
        require_coverage(rollback_with_acks_total, "rollback of temporary ACKs");
        require_coverage(rollback_with_events_total, "rollback of temporary control events");
        require_coverage(fifo_sustained_total, "full-rate simultaneous FIFO push/pop");
        require_coverage(fifo_full_total, "two-entry FIFO full");
        require_coverage(fifo_stall_total, "FIFO output backpressure");
        require_coverage(fifo_completion_wait_total, "completion waiting for payload drain");
        require_coverage(cov_completion_gate, "registered completion drains before PUSH valid");

        $display("ANOMALY_COUNTS short=%0d conv=%0d cmd=%0d length=%0d input=%0d resource=%0d core_len=%0d",
                 parser_code_hist[1], parser_code_hist[2], parser_code_hist[3],
                 parser_code_hist[4], parser_code_hist[5], parser_code_hist[6],
                 core_code_hist[1]);
        $display("ROLLBACK_COUNTS total=%0d with_slots=%0d with_acks=%0d with_events=%0d payload_writes=%0d",
                 rollback_total, rollback_with_slots_total, rollback_with_acks_total,
                 rollback_with_events_total, payload_write_total);
        $display("FIFO_COUNTS pushes=%0d pops=%0d sustained=%0d full=%0d stalled=%0d completion_wait=%0d abort_flush=%0d",
                 fifo_push_total, fifo_pop_total, fifo_sustained_total, fifo_full_total,
                 fifo_stall_total, fifo_completion_wait_total, fifo_abort_flush_total);
        $display("ABORT_COUNTS header_partial=%0d payload_empty_before=%0d payload_fifo_before=%0d after_done_empty=%0d after_done_fifo=%0d ack_eval_order=%0d",
                 cov_abort_header_partial, cov_abort_payload_empty_before,
                 cov_abort_payload_fifo_before, cov_abort_after_done_empty,
                 cov_abort_after_done_fifo, cov_ack_eval_order);
        $display("COMPLETION_COUNTS abort_q0=%0d abort_q1=%0d abort_q2=%0d direct_error=%0d tail_error=%0d head_error=%0d",
                 completion_abort_q0_total, completion_abort_q1_total,
                 completion_abort_q2_total, completion_direct_error_total,
                 completion_tail_error_total, completion_head_error_total);
        $display("RESET_COUNTS dispatch_replay_sync=%0d", cov_dispatch_replay_reset);
        $display("COVERAGE_COUNTS multi=%0d unaligned=%0d zero=%0d duplicate=%0d old=%0d out_of_order=%0d outside=%0d short_tail=%0d",
                 cov_multi_segment, cov_unaligned_header, cov_zero_length, cov_duplicate,
                 cov_old, cov_out_of_order, cov_outside, cov_short_tail);
        $display("COVERAGE_COUNTS tuser=%0d bad_tkeep=%0d truncated=%0d bad_conv=%0d bad_cmd=%0d bad_len=%0d short_datagram=%0d good_bad_good=%0d",
                 cov_tuser, cov_bad_tkeep, cov_truncated, cov_bad_conv, cov_bad_cmd,
                 cov_bad_len, cov_short_datagram, cov_good_bad_good);
        $display("COVERAGE_COUNTS event_overflow=%0d ack_overflow=%0d pending_overflow=%0d completion_gate=%0d app_backpressure=%0d duplicate_ack=%0d stress_good=%0d stress_bad=%0d",
                 cov_event_overflow, cov_ack_overflow, cov_pending_overflow, cov_completion_gate,
                 cov_app_backpressure, cov_duplicate_ack,
                 stress_good_datagrams, stress_bad_datagrams);
        if (recorded_failure_count != 0) begin
            $fatal(1, "%0d RX atomic cases failed", recorded_failure_count);
        end
        $display("KCP_RX_ATOMIC_XSIM_PASS");
        $finish;
    end

    initial begin
        #100000000;
        $fatal(1, "global RX atomic test timeout");
    end
endmodule

`default_nettype wire
