`timescale 1ns / 1ps
`default_nettype none

module kcp_rx_stream_coverage_unit #(
    parameter int unsigned MEM_READ_LATENCY = 0,
    parameter int unsigned INSTANCE_ID = 0
) (
    input  wire logic clk,
    output logic done
);
    localparam int unsigned RCV_SLOTS = 16;
    localparam int unsigned SEG_DEPTH = 8;
    localparam int unsigned MAX_PAYLOAD_BYTES = 256;
    localparam int unsigned READ_FIFO_DEPTH = MEM_READ_LATENCY == 0 ? 16 :
                                               (MEM_READ_LATENCY > 1 ? MEM_READ_LATENCY + 1 : 3);
    localparam int unsigned MAX_EXPECT = 256;
    localparam int unsigned SLOT_W = $clog2(RCV_SLOTS);

    logic rst = 1;
    logic s_seg_valid = 0;
    wire logic s_seg_ready;
    logic [SLOT_W-1:0] s_seg_slot = 0;
    logic [15:0] s_seg_len = 0;
    wire logic m_mem_read_valid;
    logic m_mem_read_ready = 1;
    wire logic [SLOT_W-1:0] m_mem_read_slot;
    wire logic [15:0] m_mem_read_offset;
    wire logic [3:0] m_mem_read_bytes;
    wire logic [63:0] s_mem_read_data;
    wire logic s_mem_read_response_valid;
    wire logic [63:0] m_axis_tdata;
    wire logic [7:0] m_axis_tkeep;
    wire logic m_axis_tvalid;
    logic m_axis_tready = 1;
    wire logic m_axis_tlast;
    wire logic release_valid;
    wire logic [SLOT_W-1:0] release_slot;
    wire logic busy;
    wire logic [15:0] segment_count;
    wire logic error_valid;
    wire logic [2:0] error_code;
    wire logic error_sticky;
    wire logic [31:0] stat_segment_count;
    wire logic [31:0] stat_error_count;

    kcp_rx_stream #(
        .RCV_SLOTS(RCV_SLOTS),
        .SEG_DEPTH(SEG_DEPTH),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES),
        .MEM_READ_LATENCY(MEM_READ_LATENCY)
    ) dut (
        .clk(clk), .rst(rst),
        .s_seg_valid(s_seg_valid), .s_seg_ready(s_seg_ready),
        .s_seg_slot(s_seg_slot), .s_seg_len(s_seg_len),
        .m_mem_read_valid(m_mem_read_valid), .m_mem_read_ready(m_mem_read_ready),
        .m_mem_read_slot(m_mem_read_slot), .m_mem_read_offset(m_mem_read_offset),
        .m_mem_read_bytes(m_mem_read_bytes), .s_mem_read_data(s_mem_read_data),
        .s_mem_read_response_valid(s_mem_read_response_valid),
        .m_axis_tdata(m_axis_tdata), .m_axis_tkeep(m_axis_tkeep),
        .m_axis_tvalid(m_axis_tvalid), .m_axis_tready(m_axis_tready),
        .m_axis_tlast(m_axis_tlast), .release_valid(release_valid),
        .release_slot(release_slot), .busy(busy), .segment_count(segment_count),
        .error_valid(error_valid), .error_code(error_code),
        .error_sticky(error_sticky), .stat_segment_count(stat_segment_count),
        .stat_error_count(stat_error_count)
    );

    string current_case = "initialization";
    integer cov_len0 = 0;
    integer cov_len1 = 0;
    integer cov_len7 = 0;
    integer cov_len8 = 0;
    integer cov_len9 = 0;
    integer cov_zero_release = 0;
    integer cov_read_commands = 0;
    integer cov_explicit_responses = 0;
    integer cov_fixed_responses = 0;
    integer cov_pipeline_overlap = 0;
    integer cov_output_beats = 0;
    integer cov_release_events = 0;
    integer cov_read_stalls = 0;
    integer cov_read_resumes = 0;
    integer cov_output_stalls = 0;
    integer cov_output_resumes = 0;
    integer cov_cmd_full_entries = 0;
    integer cov_cmd_full_cycles = 0;
    integer cov_cmd_recoveries = 0;
    integer cov_credit_full_entries = 0;
    integer cov_credit_full_cycles = 0;
    integer cov_credit_recoveries = 0;
    integer cov_direct_events = 0;
    integer cov_direct_bypass_zero_cycles = 0;
    integer cov_length_errors = 0;
    integer cov_reset_recoveries = 0;

    integer expected_beat_count = 0;
    integer actual_beat_count = 0;
    logic [63:0] expected_data [0:MAX_EXPECT-1];
    logic [7:0] expected_keep [0:MAX_EXPECT-1];
    logic expected_last [0:MAX_EXPECT-1];
    logic [SLOT_W-1:0] expected_data_slot [0:MAX_EXPECT-1];
    logic [15:0] expected_data_offset [0:MAX_EXPECT-1];
    integer expected_release_count = 0;
    integer actual_release_count = 0;
    logic [SLOT_W-1:0] expected_release_slot [0:MAX_EXPECT-1];
    logic expected_release_zero [0:MAX_EXPECT-1];

    logic read_stall_active = 0;
    logic [SLOT_W-1:0] held_read_slot = 0;
    logic [15:0] held_read_offset = 0;
    logic [3:0] held_read_bytes = 0;
    logic output_stall_active = 0;
    logic [63:0] held_output_data = 0;
    logic [7:0] held_output_keep = 0;
    logic held_output_last = 0;
    logic cmd_full_seen = 0;
    logic credit_full_seen = 0;
    logic response_valid0 = 0;
    logic response_valid1 = 0;
    logic fixed_event0 = 0;
    logic fixed_event1 = 0;
    logic [63:0] response_data0 = 0;
    logic [63:0] response_data1 = 0;
    wire logic read_fire = m_mem_read_valid && m_mem_read_ready;

    assign s_mem_read_response_valid = MEM_READ_LATENCY == 0 ? response_valid1 : 1'b0;
    assign s_mem_read_data = response_data1;

    function automatic [63:0] pattern_data(
        input logic [SLOT_W-1:0] slot,
        input integer offset
    );
        integer lane;
        begin
            for (lane = 0; lane < 8; lane = lane + 1) begin
                pattern_data[lane*8 +: 8] = {4'(INSTANCE_ID), slot} + offset + lane;
            end
        end
    endfunction

    function automatic [7:0] contiguous_keep(input integer byte_count);
        begin
            contiguous_keep = (9'h001 << byte_count) - 1'b1;
        end
    endfunction

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE instance=RX%0d case=%s time=%0t %s",
                     MEM_READ_LATENCY, current_case, $time, text);
            $fatal(1, "RX stream coverage failed");
        end
    endtask

    task automatic check_that(input logic condition, input string text);
        begin
            if (condition !== 1'b1) begin
                fail(text);
            end
        end
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            response_valid0 <= 0;
            response_valid1 <= 0;
            fixed_event0 <= 0;
            fixed_event1 <= 0;
            response_data0 <= 0;
            response_data1 <= 0;
        end else begin
            response_valid0 <= read_fire;
            response_valid1 <= response_valid0;
            fixed_event0 <= read_fire || dut.zero_event;
            fixed_event1 <= fixed_event0;
            if (read_fire) begin
                response_data0 <= pattern_data(m_mem_read_slot, m_mem_read_offset);
            end
            response_data1 <= response_data0;
        end
    end

    always @(posedge clk) begin : monitor_rx
        if (rst) begin
            read_stall_active = 0;
            output_stall_active = 0;
            cmd_full_seen = 0;
            credit_full_seen = 0;
        end else begin
            if (dut.direct_bypass !== 1'b0) begin
                fail("direct_bypass changed from its tied-zero value");
            end
            cov_direct_bypass_zero_cycles = cov_direct_bypass_zero_cycles + 1;
            if (dut.direct_event) begin
                cov_direct_events = cov_direct_events + 1;
            end
            if (dut.read_pending_count >= 2) begin
                cov_pipeline_overlap = cov_pipeline_overlap + 1;
            end
            if (MEM_READ_LATENCY == 0) begin
                if (s_mem_read_response_valid) begin
                    cov_explicit_responses = cov_explicit_responses + 1;
                    check_that(dut.read_pending_count != 0,
                               "explicit memory response arrived without an in-flight read");
                end
            end else begin
                check_that(dut.read_pending_pipe == {fixed_event1, fixed_event0},
                           "fixed-latency event pipeline differs from accepted read events");
                if (dut.read_pending_reg) begin
                    cov_fixed_responses = cov_fixed_responses + 1;
                end
            end

            if (read_stall_active) begin
                check_that(m_mem_read_valid && m_mem_read_slot === held_read_slot &&
                           m_mem_read_offset === held_read_offset &&
                           m_mem_read_bytes === held_read_bytes,
                           "read command changed or was withdrawn under backpressure");
                if (read_fire) begin
                    cov_read_resumes = cov_read_resumes + 1;
                end
            end
            read_stall_active = m_mem_read_valid && !m_mem_read_ready;
            if (read_stall_active) begin
                held_read_slot = m_mem_read_slot;
                held_read_offset = m_mem_read_offset;
                held_read_bytes = m_mem_read_bytes;
                cov_read_stalls = cov_read_stalls + 1;
            end
            if (read_fire) begin
                cov_read_commands = cov_read_commands + 1;
                check_that(m_mem_read_bytes >= 1 && m_mem_read_bytes <= 8,
                           "read command byte count is outside 1..8");
            end
            check_that(!(m_mem_read_valid && !dut.read_credit_reg),
                       "read valid asserted without an in-flight credit");

            if (output_stall_active) begin
                check_that(m_axis_tvalid && m_axis_tdata === held_output_data &&
                           m_axis_tkeep === held_output_keep &&
                           m_axis_tlast === held_output_last,
                           "RX output changed or was withdrawn under backpressure");
                if (m_axis_tready) begin
                    cov_output_resumes = cov_output_resumes + 1;
                end
            end
            output_stall_active = m_axis_tvalid && !m_axis_tready;
            if (output_stall_active) begin
                held_output_data = m_axis_tdata;
                held_output_keep = m_axis_tkeep;
                held_output_last = m_axis_tlast;
                cov_output_stalls = cov_output_stalls + 1;
            end
            if (m_axis_tvalid && m_axis_tready) begin
                check_that(actual_beat_count < expected_beat_count,
                           "unexpected RX output beat");
                check_that(m_axis_tdata === expected_data[actual_beat_count] &&
                           m_axis_tkeep === expected_keep[actual_beat_count] &&
                           m_axis_tlast === expected_last[actual_beat_count],
                           $sformatf("RX data mismatch index=%0d got=%h/%h/%b expected=%h/%h/%b",
                                     actual_beat_count, m_axis_tdata, m_axis_tkeep,
                                     m_axis_tlast, expected_data[actual_beat_count],
                                     expected_keep[actual_beat_count],
                                     expected_last[actual_beat_count]));
                check_that(m_axis_tdata === pattern_data(
                               expected_data_slot[actual_beat_count],
                               expected_data_offset[actual_beat_count]),
                           "RX expectation data function is inconsistent");
                actual_beat_count = actual_beat_count + 1;
                cov_output_beats = cov_output_beats + 1;
            end

            if (release_valid) begin
                check_that(actual_release_count < expected_release_count,
                           "unexpected RX slot release");
                check_that(release_slot === expected_release_slot[actual_release_count],
                           $sformatf("RX release slot mismatch index=%0d got=%0d expected=%0d",
                                     actual_release_count, release_slot,
                                     expected_release_slot[actual_release_count]));
                if (expected_release_zero[actual_release_count]) begin
                    cov_zero_release = cov_zero_release + 1;
                    check_that(!m_axis_tvalid, "zero-length segment emitted an AXI beat");
                end
                actual_release_count = actual_release_count + 1;
                cov_release_events = cov_release_events + 1;
            end

            if (dut.cmd_count == 2 && !m_mem_read_ready) begin
                cov_cmd_full_cycles = cov_cmd_full_cycles + 1;
                if (!cmd_full_seen) begin
                    cmd_full_seen = 1;
                    cov_cmd_full_entries = cov_cmd_full_entries + 1;
                end
            end
            if (cmd_full_seen && dut.cmd_pop) begin
                cmd_full_seen = 0;
                cov_cmd_recoveries = cov_cmd_recoveries + 1;
            end
            if (dut.fifo_occupancy >= READ_FIFO_DEPTH && !dut.read_credit_reg) begin
                cov_credit_full_cycles = cov_credit_full_cycles + 1;
                if (!credit_full_seen) begin
                    credit_full_seen = 1;
                    cov_credit_full_entries = cov_credit_full_entries + 1;
                end
            end
            if (credit_full_seen && dut.read_credit_reg && dut.cmd_pop) begin
                credit_full_seen = 0;
                cov_credit_recoveries = cov_credit_recoveries + 1;
            end

            if (s_seg_valid && s_seg_ready) begin
                case (s_seg_len)
                    0: cov_len0 = cov_len0 + 1;
                    1: cov_len1 = cov_len1 + 1;
                    7: cov_len7 = cov_len7 + 1;
                    8: cov_len8 = cov_len8 + 1;
                    9: cov_len9 = cov_len9 + 1;
                    default: begin end
                endcase
            end
            if (error_valid) begin
                check_that(error_code == 1 && error_sticky,
                           "RX length error pulse/code/sticky mismatch");
                cov_length_errors = cov_length_errors + 1;
            end
        end
    end

    task automatic reset_rx;
        begin
            @(negedge clk);
            rst = 1;
            s_seg_valid = 0;
            s_seg_slot = 0;
            s_seg_len = 0;
            m_mem_read_ready = 1;
            m_axis_tready = 1;
            expected_beat_count = 0;
            actual_beat_count = 0;
            expected_release_count = 0;
            actual_release_count = 0;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 0;
            check_that(!error_valid && error_code == 0 && !error_sticky &&
                       stat_segment_count == 0 && stat_error_count == 0 &&
                       segment_count == 0 && !busy,
                       "RX reset did not restore empty/error-free state");
        end
    endtask

    task automatic expect_segment(
        input logic [SLOT_W-1:0] slot,
        input integer length
    );
        integer offset;
        integer byte_count;
        begin
            offset = 0;
            while (offset < length) begin
                byte_count = length - offset;
                if (byte_count > 8) begin
                    byte_count = 8;
                end
                check_that(expected_beat_count < MAX_EXPECT,
                           "RX beat expectation storage is full");
                expected_data[expected_beat_count] = pattern_data(slot, offset);
                expected_keep[expected_beat_count] = contiguous_keep(byte_count);
                expected_last[expected_beat_count] = offset + byte_count == length;
                expected_data_slot[expected_beat_count] = slot;
                expected_data_offset[expected_beat_count] = offset;
                expected_beat_count = expected_beat_count + 1;
                offset = offset + byte_count;
            end
            check_that(expected_release_count < MAX_EXPECT,
                       "RX release expectation storage is full");
            expected_release_slot[expected_release_count] = slot;
            expected_release_zero[expected_release_count] = length == 0;
            expected_release_count = expected_release_count + 1;
        end
    endtask

    task automatic send_segment(
        input logic [SLOT_W-1:0] slot,
        input integer length,
        input logic expect_good
    );
        integer accepted;
        integer timeout;
        begin
            if (expect_good) begin
                expect_segment(slot, length);
            end
            @(negedge clk);
            s_seg_slot = slot;
            s_seg_len = length;
            s_seg_valid = 1;
            accepted = 0;
            for (timeout = 0; timeout < 200 && accepted == 0; timeout = timeout + 1) begin
                @(posedge clk);
                if (s_seg_ready === 1'b1) begin
                    accepted = 1;
                end
            end
            check_that(accepted, "RX segment descriptor handshake timeout");
            @(negedge clk);
            s_seg_valid = 0;
            s_seg_len = 0;
            s_seg_slot = 0;
        end
    endtask

    task automatic wait_observations;
        integer timeout;
        logic complete;
        begin
            complete = 0;
            for (timeout = 0; timeout < 1000 && complete == 0; timeout = timeout + 1) begin
                @(negedge clk);
                complete = actual_beat_count == expected_beat_count &&
                           actual_release_count == expected_release_count && !busy;
            end
            check_that(complete, $sformatf(
                       "RX observation timeout beats=%0d/%0d releases=%0d/%0d busy=%b",
                       actual_beat_count, expected_beat_count,
                       actual_release_count, expected_release_count, busy));
            repeat (2) @(negedge clk);
            check_that(actual_beat_count == expected_beat_count &&
                       actual_release_count == expected_release_count,
                       "extra RX output/release arrived after scenario completion");
        end
    endtask

    task automatic wait_cmd_saturation;
        integer timeout;
        begin
            for (timeout = 0; timeout < 100 && cov_cmd_full_entries == 0;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(cov_cmd_full_entries != 0 && dut.cmd_count == 2,
                       "RX two-entry command FIFO did not saturate");
        end
    endtask

    task automatic wait_credit_saturation;
        integer timeout;
        logic full;
        begin
            full = 0;
            for (timeout = 0; timeout < 500 && full == 0; timeout = timeout + 1) begin
                @(negedge clk);
                full = dut.fifo_occupancy >= READ_FIFO_DEPTH && !dut.read_credit_reg;
            end
            check_that(full,
                       $sformatf("RX credit saturation timeout occupancy=%0d depth=%0d credit=%b pending=%0d fifo=%0d cmd=%0d busy=%b reads=%0d outputs=%0d",
                                 dut.fifo_occupancy, READ_FIFO_DEPTH, dut.read_credit_reg,
                                 dut.read_pending_count, dut.fifo_count, dut.cmd_count,
                                 busy, cov_read_commands, cov_output_beats));
        end
    endtask

    task automatic wait_error(input integer target);
        integer timeout;
        begin
            for (timeout = 0; timeout < 100 && cov_length_errors < target;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(cov_length_errors == target,
                       "RX oversized length did not emit exactly one error pulse");
        end
    endtask

    task automatic test_basic_lengths;
        begin
            current_case = "zero_length_release";
            send_segment(1, 0, 1);
            wait_observations();
            check_that(cov_zero_release == 1 && cov_output_beats == 0,
                       "zero-length segment did not produce only one release");

            current_case = "length_1_7_8";
            send_segment(2, 1, 1);
            send_segment(3, 7, 1);
            send_segment(4, 8, 1);
            wait_observations();
            check_that(cov_len0 == 1 && cov_len1 == 1 && cov_len7 == 1 &&
                       cov_len8 == 1 && cov_output_beats == 3,
                       "RX 0/1/7/8-byte coverage counts are wrong");
        end
    endtask

    task automatic test_ready_backpressure_and_length9;
        integer stalls_before;
        integer output_stalls_before;
        begin
            current_case = "length9_read_and_output_backpressure";
            m_mem_read_ready = 0;
            m_axis_tready = 0;
            send_segment(5, 9, 1);
            wait_cmd_saturation();
            stalls_before = cov_read_stalls;
            repeat (3) @(negedge clk);
            check_that(cov_read_stalls >= stalls_before + 3 && actual_beat_count == 3,
                       "RX read-ready backpressure did not stall the length-9 reads");
            @(negedge clk);
            m_mem_read_ready = 1;
            output_stalls_before = cov_output_stalls;
            for (integer timeout = 0; timeout < 100 && !m_axis_tvalid;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(m_axis_tvalid, "RX length-9 output did not arrive");
            repeat (4) @(negedge clk);
            check_that(cov_output_stalls >= output_stalls_before + 4,
                       "RX output backpressure event count did not advance");
            @(negedge clk);
            m_axis_tready = 1;
            wait_observations();
            check_that(cov_len9 == 1 && cov_cmd_recoveries >= 1 &&
                       cov_read_resumes >= 1 && cov_output_resumes >= 1,
                       "RX ready/backpressure recovery coverage is incomplete");
        end
    endtask

    task automatic test_credit_saturation;
        integer recoveries_before;
        begin
            current_case = "inflight_credit_saturation_and_recovery";
            m_axis_tready = 0;
            recoveries_before = cov_credit_recoveries;
            send_segment(6, 160, 1);
            wait_credit_saturation();
            repeat (3) @(negedge clk);
            check_that(cov_credit_full_cycles >= 3 && !m_mem_read_valid,
                       "RX credit saturation did not stop further memory commands");
            @(negedge clk);
            m_axis_tready = 1;
            wait_observations();
            check_that(cov_credit_recoveries > recoveries_before && dut.read_credit_reg,
                       "RX in-flight credit did not recover after output drained");
        end
    endtask

    task automatic test_error_and_reset;
        integer beats_before;
        integer releases_before;
        begin
            current_case = "oversize_error_sticky_and_reset";
            beats_before = cov_output_beats;
            releases_before = cov_release_events;
            send_segment(7, MAX_PAYLOAD_BYTES + 1, 0);
            wait_error(1);
            repeat (3) @(negedge clk);
            check_that(error_sticky && !error_valid && !s_seg_ready &&
                       stat_segment_count == 7 && stat_error_count == 1,
                       "RX oversized length error/sticky/statistics are wrong");
            check_that(cov_output_beats == beats_before &&
                       cov_release_events == releases_before && !m_axis_tvalid,
                       "RX oversized segment produced output or release");
            reset_rx();
            send_segment(8, 1, 1);
            wait_observations();
            cov_reset_recoveries = cov_reset_recoveries + 1;
            check_that(stat_segment_count == 1 && stat_error_count == 0 &&
                       !error_sticky && s_seg_ready,
                       "RX reset recovery did not accept a fresh good segment");
        end
    endtask

    initial begin
        done = 0;
        reset_rx();
        test_basic_lengths();
        test_ready_backpressure_and_length9();
        test_credit_saturation();
        test_error_and_reset();

        current_case = "final_coverage_checks";
        check_that(cov_len0 == 1 && cov_len1 == 2 && cov_len7 == 1 &&
                   cov_len8 == 1 && cov_len9 == 1,
                   "RX length event coverage is incomplete");
        check_that(cov_zero_release == 1 && cov_release_events == 7 &&
                   cov_output_beats == 26 && cov_read_commands == 26,
                   "RX transfer accounting is not 26 beats/reads and 7 releases");
        check_that(cov_read_stalls >= 3 && cov_read_resumes >= 1 &&
                   cov_output_stalls >= 7 && cov_output_resumes >= 2,
                   "RX ready/output backpressure coverage is incomplete");
        check_that(cov_cmd_full_entries == 1 && cov_cmd_full_cycles >= 3 &&
                   cov_cmd_recoveries >= 1,
                   "RX command FIFO saturation/recovery coverage is incomplete");
        check_that(cov_credit_full_entries >= 1 && cov_credit_full_cycles >= 3 &&
                   cov_credit_recoveries >= 1,
                   "RX credit saturation/recovery coverage is incomplete");
        check_that(cov_direct_events == 0 && cov_direct_bypass_zero_cycles > 50,
                   "RX direct_bypass tied-zero observation is inconsistent");
        check_that(cov_length_errors == 1 && cov_reset_recoveries == 1,
                   "RX error/reset recovery coverage is incomplete");
        if (MEM_READ_LATENCY == 0) begin
            check_that(cov_explicit_responses == 26 && cov_fixed_responses == 0,
                       "RX explicit-response coverage count is wrong");
        end else begin
            check_that(cov_explicit_responses == 0 && cov_fixed_responses == 27 &&
                       cov_pipeline_overlap >= 4,
                       "RX fixed-latency multi-beat pipeline coverage is wrong");
        end

        $display("RX%0d_COUNTS len0=%0d len1=%0d len7=%0d len8=%0d len9=%0d zero_release=%0d reads=%0d outputs=%0d releases=%0d",
                 MEM_READ_LATENCY, cov_len0, cov_len1, cov_len7, cov_len8,
                 cov_len9, cov_zero_release, cov_read_commands,
                 cov_output_beats, cov_release_events);
        $display("RX%0d_STALL_COUNTS read_stalls=%0d read_resumes=%0d output_stalls=%0d output_resumes=%0d cmd_full=%0d cmd_full_cycles=%0d cmd_recovery=%0d credit_full=%0d credit_full_cycles=%0d credit_recovery=%0d",
                 MEM_READ_LATENCY, cov_read_stalls, cov_read_resumes,
                 cov_output_stalls, cov_output_resumes, cov_cmd_full_entries,
                 cov_cmd_full_cycles, cov_cmd_recoveries, cov_credit_full_entries,
                 cov_credit_full_cycles, cov_credit_recoveries);
        $display("RX%0d_PIPELINE_COUNTS explicit_responses=%0d fixed_responses=%0d overlap_cycles=%0d direct_event=%0d direct_bypass_zero_cycles=%0d",
                 MEM_READ_LATENCY, cov_explicit_responses, cov_fixed_responses,
                 cov_pipeline_overlap, cov_direct_events, cov_direct_bypass_zero_cycles);
        $display("RX%0d_ERROR_COUNTS length_error=%0d reset_recovery=%0d stat_final=%0d",
                 MEM_READ_LATENCY, cov_length_errors, cov_reset_recoveries,
                 stat_segment_count);
        $display("RX%0d_DIRECT_NOTE direct_event unreachable because RTL direct_bypass is constant zero; no force used",
                 MEM_READ_LATENCY);
        done = 1;
    end

    initial begin
        #100000;
        if (!done) begin
            $fatal(1, "RX%0d coverage unit timeout", MEM_READ_LATENCY);
        end
    end
endmodule

module kcp_tx_stream_coverage_unit (
    input  wire logic clk,
    output logic done
);
    localparam int unsigned MSS = 16;
    localparam int unsigned SEGMENT_BYTES = 16;
    localparam int unsigned MAX_EXPECT = 256;

    logic rst = 1;
    logic flush = 0;
    logic [63:0] s_axis_tdata = 0;
    logic [7:0] s_axis_tkeep = 0;
    logic s_axis_tvalid = 0;
    wire logic s_axis_tready;
    logic s_axis_tlast = 0;
    wire logic m_seg_valid;
    logic m_seg_ready = 1;
    wire logic [7:0] m_seg_frg;
    wire logic [31:0] m_seg_len;
    wire logic [63:0] m_payload_axis_tdata;
    wire logic [7:0] m_payload_axis_tkeep;
    wire logic m_payload_axis_tvalid;
    logic m_payload_axis_tready = 1;
    wire logic m_payload_axis_tlast;
    wire logic busy;
    wire logic error_valid;
    wire logic [1:0] error_code;
    wire logic error_sticky;

    kcp_tx_stream #(.MSS(MSS)) dut (
        .clk(clk), .rst(rst), .flush(flush),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready),
        .s_axis_tlast(s_axis_tlast), .m_seg_valid(m_seg_valid),
        .m_seg_ready(m_seg_ready), .m_seg_frg(m_seg_frg), .m_seg_len(m_seg_len),
        .m_payload_axis_tdata(m_payload_axis_tdata),
        .m_payload_axis_tkeep(m_payload_axis_tkeep),
        .m_payload_axis_tvalid(m_payload_axis_tvalid),
        .m_payload_axis_tready(m_payload_axis_tready),
        .m_payload_axis_tlast(m_payload_axis_tlast), .busy(busy),
        .error_valid(error_valid), .error_code(error_code),
        .error_sticky(error_sticky)
    );

    string current_case = "initialization";
    integer cov_good_inputs = 0;
    integer cov_bad_inputs = 0;
    integer cov_normal_segments = 0;
    integer cov_output_segments = 0;
    integer cov_output_beats = 0;
    integer cov_auto_closes = 0;
    integer cov_tlast_closes = 0;
    integer cov_flush_closes = 0;
    integer cov_dual_bank_cycles = 0;
    integer cov_seg_stalls = 0;
    integer cov_seg_resumes = 0;
    integer cov_payload_stalls = 0;
    integer cov_payload_resumes = 0;
    integer cov_input_stalls = 0;
    integer cov_input_resumes = 0;
    integer cov_zero_keep_errors = 0;
    integer cov_sparse_keep_errors = 0;
    integer cov_short_nonfinal_errors = 0;
    integer cov_over_segment_errors = 0;
    integer cov_over_segment_conditions = 0;
    integer cov_stream_errors = 0;
    integer cov_error_reset_recoveries = 0;
    integer cov_overflow_fault_injections = 0;

    integer expected_segment_count = 0;
    integer actual_segment_count = 0;
    logic [31:0] expected_segment_len [0:63];
    integer expected_payload_count = 0;
    integer actual_payload_count = 0;
    logic [63:0] expected_payload_data [0:MAX_EXPECT-1];
    logic [7:0] expected_payload_keep [0:MAX_EXPECT-1];
    logic expected_payload_last [0:MAX_EXPECT-1];
    integer current_error_kind = 0;
    logic seg_stall_active = 0;
    logic [7:0] held_seg_frg = 0;
    logic [31:0] held_seg_len = 0;
    logic payload_stall_active = 0;
    logic [63:0] held_payload_data = 0;
    logic [7:0] held_payload_keep = 0;
    logic held_payload_last = 0;
    logic input_stall_active = 0;

    function automatic [63:0] pattern_data(input integer index);
        integer lane;
        begin
            for (lane = 0; lane < 8; lane = lane + 1) begin
                pattern_data[lane*8 +: 8] = 8'h31 + index * 11 + lane;
            end
        end
    endfunction

    function automatic integer keep_bytes(input logic [7:0] keep);
        begin
            case (keep)
                8'h01: keep_bytes = 1;
                8'h03: keep_bytes = 2;
                8'h07: keep_bytes = 3;
                8'h0f: keep_bytes = 4;
                8'h1f: keep_bytes = 5;
                8'h3f: keep_bytes = 6;
                8'h7f: keep_bytes = 7;
                8'hff: keep_bytes = 8;
                default: keep_bytes = 0;
            endcase
        end
    endfunction

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE instance=TX16 case=%s time=%0t %s",
                     current_case, $time, text);
            $fatal(1, "TX16 stream coverage failed");
        end
    endtask

    task automatic check_that(input logic condition, input string text);
        begin
            if (condition !== 1'b1) begin
                fail(text);
            end
        end
    endtask

    always @(posedge clk) begin : monitor_tx16
        if (rst) begin
            seg_stall_active = 0;
            payload_stall_active = 0;
            input_stall_active = 0;
        end else begin
            if (dut.bank_valid == 2'b11) begin
                cov_dual_bank_cycles = cov_dual_bank_cycles + 1;
            end
            if (dut.input_closes && dut.write_total == SEGMENT_BYTES && !s_axis_tlast) begin
                cov_auto_closes = cov_auto_closes + 1;
            end
            if (dut.input_closes && s_axis_tlast) begin
                cov_tlast_closes = cov_tlast_closes + 1;
            end
            if (dut.flush_closes) begin
                cov_flush_closes = cov_flush_closes + 1;
            end

            if (seg_stall_active) begin
                check_that(m_seg_valid && m_seg_frg === held_seg_frg &&
                           m_seg_len === held_seg_len,
                           "TX segment descriptor changed under backpressure");
                if (m_seg_ready) begin
                    cov_seg_resumes = cov_seg_resumes + 1;
                end
            end
            seg_stall_active = m_seg_valid && !m_seg_ready;
            if (seg_stall_active) begin
                held_seg_frg = m_seg_frg;
                held_seg_len = m_seg_len;
                cov_seg_stalls = cov_seg_stalls + 1;
            end
            if (m_seg_valid && m_seg_ready) begin
                check_that(actual_segment_count < expected_segment_count,
                           "unexpected TX segment descriptor");
                check_that(m_seg_frg == 0 &&
                           m_seg_len === expected_segment_len[actual_segment_count],
                           $sformatf("TX segment mismatch index=%0d got=%0d expected=%0d",
                                     actual_segment_count, m_seg_len,
                                     expected_segment_len[actual_segment_count]));
                actual_segment_count = actual_segment_count + 1;
                cov_output_segments = cov_output_segments + 1;
            end

            if (payload_stall_active) begin
                check_that(m_payload_axis_tvalid &&
                           m_payload_axis_tdata === held_payload_data &&
                           m_payload_axis_tkeep === held_payload_keep &&
                           m_payload_axis_tlast === held_payload_last,
                           "TX payload changed under backpressure");
                if (m_payload_axis_tready) begin
                    cov_payload_resumes = cov_payload_resumes + 1;
                end
            end
            payload_stall_active = m_payload_axis_tvalid && !m_payload_axis_tready;
            if (payload_stall_active) begin
                held_payload_data = m_payload_axis_tdata;
                held_payload_keep = m_payload_axis_tkeep;
                held_payload_last = m_payload_axis_tlast;
                cov_payload_stalls = cov_payload_stalls + 1;
            end
            if (m_payload_axis_tvalid && m_payload_axis_tready) begin
                check_that(actual_payload_count < expected_payload_count,
                           "unexpected TX payload beat");
                check_that(m_payload_axis_tdata === expected_payload_data[actual_payload_count] &&
                           m_payload_axis_tkeep === expected_payload_keep[actual_payload_count] &&
                           m_payload_axis_tlast === expected_payload_last[actual_payload_count],
                           $sformatf("TX payload mismatch index=%0d got=%h/%h/%b expected=%h/%h/%b",
                                     actual_payload_count, m_payload_axis_tdata,
                                     m_payload_axis_tkeep, m_payload_axis_tlast,
                                     expected_payload_data[actual_payload_count],
                                     expected_payload_keep[actual_payload_count],
                                     expected_payload_last[actual_payload_count]));
                actual_payload_count = actual_payload_count + 1;
                cov_output_beats = cov_output_beats + 1;
            end

            if (s_axis_tvalid && !s_axis_tready) begin
                cov_input_stalls = cov_input_stalls + 1;
            end
            if (input_stall_active && s_axis_tvalid && s_axis_tready) begin
                cov_input_resumes = cov_input_resumes + 1;
            end
            input_stall_active = s_axis_tvalid && !s_axis_tready;
            if (s_axis_tvalid && s_axis_tready) begin
                if (dut.input_bad) begin
                    cov_bad_inputs = cov_bad_inputs + 1;
                end else begin
                    cov_good_inputs = cov_good_inputs + 1;
                end
                if (dut.write_total > SEGMENT_BYTES) begin
                    cov_over_segment_conditions = cov_over_segment_conditions + 1;
                end
            end

            if (error_valid) begin
                check_that(error_code == 2 && error_sticky,
                           "TX16 stream error did not report code 2 with sticky state");
                cov_stream_errors = cov_stream_errors + 1;
                case (current_error_kind)
                    1: cov_zero_keep_errors = cov_zero_keep_errors + 1;
                    2: cov_sparse_keep_errors = cov_sparse_keep_errors + 1;
                    3: cov_short_nonfinal_errors = cov_short_nonfinal_errors + 1;
                    4: begin
                        check_that(cov_over_segment_conditions == 1,
                           "overflow fault injection did not reach the length comparison");
                        cov_over_segment_errors = cov_over_segment_errors + 1;
                    end
                    default: fail("unexpected TX16 stream error outside an injection scenario");
                endcase
            end
        end
    end

    task automatic reset_tx;
        begin
            @(negedge clk);
            rst = 1;
            flush = 0;
            s_axis_tdata = 0;
            s_axis_tkeep = 0;
            s_axis_tvalid = 0;
            s_axis_tlast = 0;
            m_seg_ready = 1;
            m_payload_axis_tready = 1;
            expected_segment_count = 0;
            actual_segment_count = 0;
            expected_payload_count = 0;
            actual_payload_count = 0;
            current_error_kind = 0;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 0;
            check_that(!error_valid && error_code == 0 && !error_sticky &&
                       !busy && dut.bank_valid == 0 && dut.write_len == 0 &&
                       !m_seg_valid && !m_payload_axis_tvalid,
                       "TX reset did not restore empty/error-free state");
        end
    endtask

    task automatic expect_segment(input integer length);
        begin
            check_that(expected_segment_count < 64,
                       "TX segment expectation storage is full");
            expected_segment_len[expected_segment_count] = length;
            expected_segment_count = expected_segment_count + 1;
        end
    endtask

    task automatic expect_payload(
        input logic [63:0] data,
        input logic [7:0] keep,
        input logic last
    );
        begin
            check_that(expected_payload_count < MAX_EXPECT,
                       "TX payload expectation storage is full");
            expected_payload_data[expected_payload_count] = data;
            expected_payload_keep[expected_payload_count] = keep;
            expected_payload_last[expected_payload_count] = last;
            expected_payload_count = expected_payload_count + 1;
        end
    endtask

    task automatic drive_input_handshake(
        input logic [63:0] data,
        input logic [7:0] keep,
        input logic last
    );
        integer accepted;
        integer timeout;
        begin
            @(negedge clk);
            s_axis_tdata = data;
            s_axis_tkeep = keep;
            s_axis_tlast = last;
            s_axis_tvalid = 1;
            accepted = 0;
            for (timeout = 0; timeout < 500 && accepted == 0; timeout = timeout + 1) begin
                @(posedge clk);
                if (s_axis_tready === 1'b1) begin
                    accepted = 1;
                end
            end
            check_that(accepted, "TX input beat handshake timeout");
            @(negedge clk);
            s_axis_tvalid = 0;
            s_axis_tdata = 0;
            s_axis_tkeep = 0;
            s_axis_tlast = 0;
        end
    endtask

    task automatic send_good_beat(
        input logic [63:0] data,
        input logic [7:0] keep,
        input logic last
    );
        integer total;
        logic closes;
        begin
            total = dut.write_len + keep_bytes(keep);
            closes = last || total == SEGMENT_BYTES;
            check_that(total <= SEGMENT_BYTES,
                       "good TX input unexpectedly exceeds the segment bound");
            expect_payload(data, keep, closes);
            if (closes) begin
                expect_segment(total);
            end
            drive_input_handshake(data, keep, last);
        end
    endtask

    task automatic wait_observations;
        integer timeout;
        logic complete;
        begin
            complete = 0;
            for (timeout = 0; timeout < 1000 && complete == 0; timeout = timeout + 1) begin
                @(negedge clk);
                complete = actual_segment_count == expected_segment_count &&
                           actual_payload_count == expected_payload_count && !busy;
            end
            check_that(complete, $sformatf(
                       "TX observation timeout segments=%0d/%0d payload=%0d/%0d busy=%b",
                       actual_segment_count, expected_segment_count,
                       actual_payload_count, expected_payload_count, busy));
            repeat (2) @(negedge clk);
            check_that(actual_segment_count == expected_segment_count &&
                       actual_payload_count == expected_payload_count,
                       "extra TX output arrived after scenario completion");
        end
    endtask

    task automatic wait_error(input integer target);
        integer timeout;
        begin
            for (timeout = 0; timeout < 100 && cov_stream_errors < target;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(cov_stream_errors == target,
                       "TX stream error pulse count did not reach the expected value");
        end
    endtask

    task automatic test_normal_dual_bank_backpressure;
        integer index;
        integer input_stalls_before;
        integer payload_stalls_before;
        begin
            current_case = "normal_chunking_dual_bank_backpressure";
            reset_tx();
            m_seg_ready = 0;
            m_payload_axis_tready = 0;
            for (index = 0; index < 4; index = index + 1) begin
                send_good_beat(pattern_data(index), 8'hff, 0);
            end
            for (integer timeout = 0; timeout < 100 && dut.bank_valid != 2'b11;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(dut.bank_valid == 2'b11 &&
                       dut.bank0_len == 16 && dut.bank1_len == 16,
                       "TX two full banks were not reached");
            check_that(actual_segment_count == 0 && !s_axis_tready,
                       "TX full banks did not backpressure application input");

            input_stalls_before = cov_input_stalls;
            fork
                send_good_beat(pattern_data(4), 8'hff, 1);
                begin
                    repeat (4) @(negedge clk);
                    check_that(cov_input_stalls >= input_stalls_before + 3,
                               "TX dual-bank input stall count did not advance");
                    m_seg_ready = 1;
                    for (integer timeout = 0;
                         timeout < 100 && !m_payload_axis_tvalid;
                         timeout = timeout + 1) begin
                        @(negedge clk);
                    end
                    check_that(m_payload_axis_tvalid,
                               "TX payload was not presented after segment acceptance");
                    payload_stalls_before = cov_payload_stalls;
                    repeat (4) @(negedge clk);
                    check_that(cov_payload_stalls >= payload_stalls_before + 4,
                               "TX payload backpressure count did not advance");
                    m_payload_axis_tready = 1;
                end
            join
            wait_observations();
            cov_normal_segments = cov_normal_segments + 3;
            check_that(cov_auto_closes == 2 && cov_tlast_closes == 1 &&
                       cov_seg_resumes >= 1 && cov_payload_resumes >= 1 &&
                       cov_input_resumes >= 1,
                       "TX normal/dual-bank recovery coverage is incomplete");
        end
    endtask

    task automatic test_flush;
        logic [63:0] data;
        integer timeout;
        begin
            current_case = "flush_full_beat_segment";
            reset_tx();
            data = pattern_data(5);
            expect_segment(8);
            expect_payload(data, 8'hff, 1);
            drive_input_handshake(data, 8'hff, 0);
            check_that(dut.write_len == 8 && !m_seg_valid,
                       "TX nonclosing full beat did not remain local");
            @(negedge clk);
            flush = 1;
            @(posedge clk);
            @(negedge clk);
            flush = 0;
            for (timeout = 0; timeout < 100 && actual_segment_count == 0;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(actual_segment_count == 1,
                       "TX flush did not emit a short segment descriptor");
            wait_observations();
            check_that(cov_flush_closes == 1,
                       "TX flush close event was not counted");
        end
    endtask

    task automatic test_short_final_keeps;
        integer length;
        logic [7:0] keep;
        begin
            current_case = "normal_short_final_keep_lengths";
            reset_tx();
            for (length = 1; length <= 7; length = length + 1) begin
                keep = (9'h001 << length) - 1'b1;
                send_good_beat(pattern_data(30 + length), keep, 1);
            end
            wait_observations();
            check_that(actual_segment_count == 7 && actual_payload_count == 7,
                       "TX short final keep sequence did not emit seven segments");
        end
    endtask

    task automatic test_stream_error(input integer kind, input integer target);
        logic [7:0] keep;
        logic last;
        begin
            current_case = $sformatf("stream_error_kind_%0d", kind);
            reset_tx();
            current_error_kind = kind;
            case (kind)
                1: begin keep = 8'h00; last = 1; end
                2: begin keep = 8'h05; last = 1; end
                3: begin keep = 8'h07; last = 0; end
                4: begin
                    keep = 8'hff;
                    last = 0;
                    @(negedge clk);
                    force dut.write_len = 16'd16;
                    cov_overflow_fault_injections = cov_overflow_fault_injections + 1;
                end
                default: fail("invalid TX stream error injection kind");
            endcase
            drive_input_handshake(pattern_data(10 + kind), keep, last);
            wait_error(target);
            repeat (2) @(negedge clk);
            check_that(error_sticky && !error_valid && !s_axis_tready &&
                       actual_segment_count == 0 && actual_payload_count == 0,
                       "TX injected stream error did not quiesce outputs");
            current_error_kind = 0;
            if (kind == 4) begin
                release dut.write_len;
            end

            reset_tx();
            send_good_beat(pattern_data(20 + kind), 8'h07, 1);
            wait_observations();
            cov_error_reset_recoveries = cov_error_reset_recoveries + 1;
        end
    endtask

    initial begin
        done = 0;
        test_normal_dual_bank_backpressure();
        test_flush();
        test_short_final_keeps();
        test_stream_error(1, 1);
        test_stream_error(2, 2);
        test_stream_error(3, 3);
        test_stream_error(4, 4);

        current_case = "final_coverage_checks";
        check_that(cov_good_inputs == 17 && cov_bad_inputs == 4 &&
                   cov_output_segments == 15 && cov_output_beats == 17,
                   "TX total input/output accounting mismatch");
        check_that(cov_normal_segments == 3 && cov_auto_closes == 2 &&
                   cov_tlast_closes == 12 && cov_flush_closes == 1,
                   "TX normal/tlast/flush close coverage is incomplete");
        check_that(cov_dual_bank_cycles >= 3 && cov_seg_stalls >= 3 &&
                   cov_seg_resumes >= 1 && cov_payload_stalls >= 4 &&
                   cov_payload_resumes >= 1 && cov_input_stalls >= 3 &&
                   cov_input_resumes >= 1,
                   "TX dual-bank/backpressure coverage is incomplete");
        check_that(cov_zero_keep_errors == 1 && cov_sparse_keep_errors == 1 &&
                   cov_short_nonfinal_errors == 1 && cov_over_segment_errors == 1 &&
                   cov_over_segment_conditions == 1 &&
                   cov_stream_errors == 4 && cov_error_reset_recoveries == 4 &&
                   cov_overflow_fault_injections == 1,
                   "TX stream error/reset coverage is incomplete");

        $display("TX16_NORMAL_COUNTS good_inputs=%0d segments=%0d payload_beats=%0d auto_closes=%0d tlast_closes=%0d flush=%0d dual_bank_cycles=%0d",
                 cov_good_inputs, cov_output_segments, cov_output_beats,
                 cov_auto_closes, cov_tlast_closes, cov_flush_closes,
                 cov_dual_bank_cycles);
        $display("TX16_STALL_COUNTS seg_stalls=%0d seg_resumes=%0d payload_stalls=%0d payload_resumes=%0d input_stalls=%0d input_resumes=%0d",
                 cov_seg_stalls, cov_seg_resumes, cov_payload_stalls,
                 cov_payload_resumes, cov_input_stalls, cov_input_resumes);
        $display("TX16_ERROR_COUNTS zero_keep=%0d sparse_keep=%0d nonfinal_short=%0d over_segment=%0d total_code2=%0d reset_recovery=%0d",
                 cov_zero_keep_errors, cov_sparse_keep_errors,
                 cov_short_nonfinal_errors, cov_over_segment_errors,
                 cov_stream_errors, cov_error_reset_recoveries);
        $display("TX16_OVERFLOW_NOTE interface full-chunk auto-close prevents natural overflow; over_segment error used hierarchical fault injection=%0d and no interface-reachability claim",
                 cov_overflow_fault_injections);
        done = 1;
    end

    initial begin
        #100000;
        if (!done) begin
            $fatal(1, "TX16 coverage unit timeout");
        end
    end
endmodule

module kcp_tx_mss4_coverage_unit (
    input  wire logic clk,
    output logic done
);
    logic rst = 1;
    logic [63:0] s_axis_tdata = 0;
    logic [7:0] s_axis_tkeep = 0;
    logic s_axis_tvalid = 0;
    wire logic s_axis_tready;
    logic s_axis_tlast = 0;
    wire logic m_seg_valid;
    wire logic m_payload_axis_tvalid;
    wire logic busy;
    wire logic error_valid;
    wire logic [1:0] error_code;
    wire logic error_sticky;
    integer cov_valid_requests = 0;
    integer cov_code1_errors = 0;
    integer cov_reset_recoveries = 0;
    integer cov_unexpected_errors = 0;

    kcp_tx_stream #(.MSS(4)) dut (
        .clk(clk), .rst(rst), .flush(1'b0),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready),
        .s_axis_tlast(s_axis_tlast), .m_seg_valid(m_seg_valid),
        .m_seg_ready(1'b1), .m_seg_frg(), .m_seg_len(),
        .m_payload_axis_tdata(), .m_payload_axis_tkeep(),
        .m_payload_axis_tvalid(m_payload_axis_tvalid),
        .m_payload_axis_tready(1'b1), .m_payload_axis_tlast(), .busy(busy),
        .error_valid(error_valid), .error_code(error_code),
        .error_sticky(error_sticky)
    );

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE instance=TX4 time=%0t %s", $time, text);
            $fatal(1, "TX4 stream coverage failed");
        end
    endtask

    task automatic check_that(input logic condition, input string text);
        begin
            if (condition !== 1'b1) begin
                fail(text);
            end
        end
    endtask

    always @(posedge clk) begin
        if (!rst) begin
            if (s_axis_tvalid) begin
                cov_valid_requests = cov_valid_requests + 1;
                check_that(!s_axis_tready, "MSS=4 unexpectedly asserted input ready");
            end
            if (error_valid) begin
                if (error_code == 1 && error_sticky) begin
                    cov_code1_errors = cov_code1_errors + 1;
                end else begin
                    cov_unexpected_errors = cov_unexpected_errors + 1;
                    fail("MSS=4 emitted an error other than code 1");
                end
            end
            check_that(!m_seg_valid && !m_payload_axis_tvalid,
                       "MSS=4 produced payload output");
        end
    end

    task automatic reset_tx4;
        begin
            @(negedge clk);
            rst = 1;
            s_axis_tvalid = 0;
            s_axis_tkeep = 0;
            s_axis_tlast = 0;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 0;
            check_that(!error_valid && error_code == 0 && !error_sticky &&
                       !s_axis_tready && !busy,
                       "MSS=4 reset did not clear error state");
        end
    endtask

    task automatic inject_mss_error(input integer target);
        integer timeout;
        begin
            @(negedge clk);
            s_axis_tdata = 64'h0123456789abcdef;
            s_axis_tkeep = 8'hff;
            s_axis_tlast = 1;
            s_axis_tvalid = 1;
            for (timeout = 0; timeout < 100 && cov_code1_errors < target;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(cov_code1_errors == target && error_sticky,
                       "MSS=4 valid request did not produce code 1");
            s_axis_tvalid = 0;
            s_axis_tkeep = 0;
            s_axis_tlast = 0;
            repeat (2) @(negedge clk);
            check_that(cov_code1_errors == target && !error_valid && error_sticky,
                       "MSS=4 error was not a single pulse with sticky state");
        end
    endtask

    initial begin
        done = 0;
        reset_tx4();
        inject_mss_error(1);
        reset_tx4();
        cov_reset_recoveries = cov_reset_recoveries + 1;
        inject_mss_error(2);
        check_that(cov_valid_requests >= 3 && cov_valid_requests <= 5 &&
                   cov_code1_errors == 2 && cov_reset_recoveries == 1 &&
                   cov_unexpected_errors == 0,
                   "MSS=4 event/reset coverage counts are wrong");
        $display("TX4_ERROR_COUNTS valid_cycles=%0d code1=%0d reset_recovery=%0d unexpected=%0d",
                 cov_valid_requests, cov_code1_errors,
                 cov_reset_recoveries, cov_unexpected_errors);
        done = 1;
    end

    initial begin
        #50000;
        if (!done) begin
            $fatal(1, "TX4 coverage unit timeout");
        end
    end
endmodule

module kcp_stream_coverage_tb;
    logic clk = 0;
    wire logic rx0_done;
    wire logic rx2_done;
    wire logic tx16_done;
    wire logic tx4_done;
    integer timeout;
    logic all_done;

    always #5 clk = ~clk;

    kcp_rx_stream_coverage_unit #(
        .MEM_READ_LATENCY(0), .INSTANCE_ID(0)
    ) rx0 (.clk(clk), .done(rx0_done));
    kcp_rx_stream_coverage_unit #(
        .MEM_READ_LATENCY(2), .INSTANCE_ID(2)
    ) rx2 (.clk(clk), .done(rx2_done));
    kcp_tx_stream_coverage_unit tx16 (.clk(clk), .done(tx16_done));
    kcp_tx_mss4_coverage_unit tx4 (.clk(clk), .done(tx4_done));

    initial begin
        all_done = 0;
        for (timeout = 0; timeout < 5000 && all_done == 0; timeout = timeout + 1) begin
            @(negedge clk);
            all_done = rx0_done && rx2_done && tx16_done && tx4_done;
        end
        if (!all_done) begin
            $fatal(1, "stream coverage aggregate timeout rx0=%b rx2=%b tx16=%b tx4=%b",
                   rx0_done, rx2_done, tx16_done, tx4_done);
        end
        if (rx0.cov_output_beats != 26 || rx2.cov_output_beats != 26 ||
            rx0.cov_length_errors != 1 || rx2.cov_length_errors != 1 ||
            tx16.cov_stream_errors != 4 || tx4.cov_code1_errors != 2) begin
            $fatal(1, "stream coverage aggregate event totals changed");
        end
        $display("STREAM_COVERAGE_TOTAL rx_outputs=%0d rx_releases=%0d tx16_segments=%0d tx16_code2=%0d tx4_code1=%0d",
                 rx0.cov_output_beats + rx2.cov_output_beats,
                 rx0.cov_release_events + rx2.cov_release_events,
                 tx16.cov_output_segments, tx16.cov_stream_errors,
                 tx4.cov_code1_errors);
        $display("KCP_STREAM_COVERAGE_PASS");
        $finish;
    end
endmodule

`default_nettype wire
