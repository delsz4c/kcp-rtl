`timescale 1ns / 1ps
`default_nettype none

module kcp_misc_coverage_tb;
    localparam integer SRC_NONE = 0;
    localparam integer SRC_ACK = 1;
    localparam integer SRC_DATA = 2;
    localparam integer SRC_PROBE = 3;
    localparam integer MAX_EXPECT = 256;
    localparam integer RAM_SLOTS = 4;
    localparam integer RAM_SLOT_BYTES = 32;
    localparam integer RAM_WORDS = RAM_SLOT_BYTES / 8;

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [63:0] s_ack_axis_tdata = 0;
    logic [7:0] s_ack_axis_tkeep = 0;
    logic s_ack_axis_tvalid = 0;
    wire logic s_ack_axis_tready;
    logic s_ack_axis_tlast = 0;
    logic s_ack_axis_tuser = 0;
    logic [15:0] s_ack_axis_frame_len = 0;
    logic [63:0] s_data_axis_tdata = 0;
    logic [7:0] s_data_axis_tkeep = 0;
    logic s_data_axis_tvalid = 0;
    wire logic s_data_axis_tready;
    logic s_data_axis_tlast = 0;
    logic s_data_axis_tuser = 0;
    logic [15:0] s_data_axis_frame_len = 0;
    logic [63:0] s_probe_axis_tdata = 0;
    logic [7:0] s_probe_axis_tkeep = 0;
    logic s_probe_axis_tvalid = 0;
    wire logic s_probe_axis_tready;
    logic s_probe_axis_tlast = 0;
    logic [15:0] s_probe_axis_frame_len = 0;
    wire logic [63:0] m_axis_tdata;
    wire logic [7:0] m_axis_tkeep;
    wire logic m_axis_tvalid;
    logic m_axis_tready = 0;
    wire logic m_axis_tlast;
    wire logic m_axis_tuser;
    wire logic [15:0] m_axis_frame_len;
    wire logic busy;

    kcp_tx_arbiter arbiter_dut (
        .clk(clk), .rst(rst),
        .s_ack_axis_tdata(s_ack_axis_tdata), .s_ack_axis_tkeep(s_ack_axis_tkeep),
        .s_ack_axis_tvalid(s_ack_axis_tvalid), .s_ack_axis_tready(s_ack_axis_tready),
        .s_ack_axis_tlast(s_ack_axis_tlast), .s_ack_axis_tuser(s_ack_axis_tuser),
        .s_ack_axis_frame_len(s_ack_axis_frame_len),
        .s_data_axis_tdata(s_data_axis_tdata), .s_data_axis_tkeep(s_data_axis_tkeep),
        .s_data_axis_tvalid(s_data_axis_tvalid), .s_data_axis_tready(s_data_axis_tready),
        .s_data_axis_tlast(s_data_axis_tlast), .s_data_axis_tuser(s_data_axis_tuser),
        .s_data_axis_frame_len(s_data_axis_frame_len),
        .s_probe_axis_tdata(s_probe_axis_tdata), .s_probe_axis_tkeep(s_probe_axis_tkeep),
        .s_probe_axis_tvalid(s_probe_axis_tvalid), .s_probe_axis_tready(s_probe_axis_tready),
        .s_probe_axis_tlast(s_probe_axis_tlast),
        .s_probe_axis_frame_len(s_probe_axis_frame_len),
        .m_axis_tdata(m_axis_tdata), .m_axis_tkeep(m_axis_tkeep),
        .m_axis_tvalid(m_axis_tvalid), .m_axis_tready(m_axis_tready),
        .m_axis_tlast(m_axis_tlast), .m_axis_tuser(m_axis_tuser),
        .m_axis_frame_len(m_axis_frame_len), .busy(busy)
    );

    logic ram_payload_write = 0;
    logic [1:0] ram_payload_slot = 0;
    logic [15:0] ram_payload_offset = 0;
    logic [63:0] ram_payload_data = 0;
    logic [7:0] ram_payload_keep = 0;
    logic ram_payload_last = 0;
    logic ram_mem_read_valid = 0;
    logic [1:0] ram_mem_read_slot = 0;
    logic [15:0] ram_mem_read_offset = 0;
    logic [3:0] ram_mem_read_bytes = 0;
    wire logic [63:0] ram_masked_read_data;
    wire logic [63:0] ram_raw_read_data;

    kcp_payload_ram #(
        .SLOTS(RAM_SLOTS), .SLOT_BYTES(RAM_SLOT_BYTES), .RAW_READ_DATA(1'b0)
    ) ram_masked (
        .clk(clk), .payload_write(ram_payload_write),
        .payload_slot(ram_payload_slot), .payload_offset(ram_payload_offset),
        .payload_data(ram_payload_data), .payload_keep(ram_payload_keep),
        .payload_last(ram_payload_last), .mem_read_valid(ram_mem_read_valid),
        .mem_read_slot(ram_mem_read_slot), .mem_read_offset(ram_mem_read_offset),
        .mem_read_bytes(ram_mem_read_bytes), .mem_read_data(ram_masked_read_data)
    );

    kcp_payload_ram #(
        .SLOTS(RAM_SLOTS), .SLOT_BYTES(RAM_SLOT_BYTES), .RAW_READ_DATA(1'b1)
    ) ram_raw (
        .clk(clk), .payload_write(ram_payload_write),
        .payload_slot(ram_payload_slot), .payload_offset(ram_payload_offset),
        .payload_data(ram_payload_data), .payload_keep(ram_payload_keep),
        .payload_last(ram_payload_last), .mem_read_valid(ram_mem_read_valid),
        .mem_read_slot(ram_mem_read_slot), .mem_read_offset(ram_mem_read_offset),
        .mem_read_bytes(ram_mem_read_bytes), .mem_read_data(ram_raw_read_data)
    );

    string current_case = "initialization";
    integer expected_count = 0;
    integer actual_count = 0;
    integer expected_source [0:MAX_EXPECT-1];
    logic [63:0] expected_data [0:MAX_EXPECT-1];
    logic [7:0] expected_keep [0:MAX_EXPECT-1];
    logic expected_last [0:MAX_EXPECT-1];
    logic expected_user [0:MAX_EXPECT-1];
    logic [15:0] expected_frame_len [0:MAX_EXPECT-1];

    logic stall_hold_active = 0;
    logic [63:0] held_data = 0;
    logic [7:0] held_keep = 0;
    logic held_last = 0;
    logic held_user = 0;
    logic [15:0] held_frame_len = 0;
    integer frame_beat_index = 0;
    logic fairness_active = 0;
    integer fairness_previous_source = SRC_NONE;

    integer cov_pair_ack_data = 0;
    integer cov_pair_ack_probe = 0;
    integer cov_pair_data_probe = 0;
    integer cov_triple_valid = 0;
    integer cov_probe_wait_ack = 0;
    integer cov_probe_wait_data = 0;
    integer cov_direct_ack = 0;
    integer cov_direct_data = 0;
    integer cov_direct_probe = 0;
    integer cov_probe_to_ack = 0;
    integer cov_fair_ack = 0;
    integer cov_fair_data = 0;
    integer cov_fair_alternation = 0;
    integer cov_valid_withdraw = 0;
    integer cov_stall_first = 0;
    integer cov_stall_middle = 0;
    integer cov_stall_last = 0;
    integer cov_stall_ack = 0;
    integer cov_stall_data = 0;
    integer cov_stall_probe = 0;
    integer cov_stable_cycles = 0;
    integer cov_ready_checks = 0;
    integer cov_output_transfers = 0;

    logic [63:0] ram_model [0:RAM_SLOTS-1][0:RAM_WORDS-1];
    integer ram_read_counts [0:8];
    integer cov_ram_full_writes = 0;
    integer cov_ram_partial_writes = 0;
    integer cov_ram_zero_masked = 0;
    integer cov_ram_zero_raw = 0;
    integer cov_ram_raw_short = 0;
    integer cov_ram_raw_full = 0;
    integer cov_ram_same_cycle = 0;
    integer cov_ram_same_cycle_commit = 0;
    integer cov_ram_different_slot = 0;
    integer cov_ram_different_slot_commit = 0;
    integer cov_ram_slot_isolation = 0;

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE case=%s time=%0t %s", current_case, $time, text);
            $fatal(1, "kcp_misc_coverage_tb failed");
        end
    endtask

    task automatic check_that(input logic condition, input string text);
        begin
            if (condition !== 1'b1) begin
                fail(text);
            end
        end
    endtask

    function automatic logic [63:0] make_data(
        input logic [63:0] base,
        input integer beat
    );
        begin
            make_data = base + beat;
        end
    endfunction

    function automatic logic [7:0] make_keep(
        input logic [7:0] base,
        input integer beat
    );
        begin
            make_keep = base ^ beat[7:0];
        end
    endfunction

    function automatic logic [63:0] read_mask(input integer byte_count);
        begin
            case (byte_count)
                0: read_mask = 64'h0000000000000000;
                1: read_mask = 64'h00000000000000ff;
                2: read_mask = 64'h000000000000ffff;
                3: read_mask = 64'h0000000000ffffff;
                4: read_mask = 64'h00000000ffffffff;
                5: read_mask = 64'h000000ffffffffff;
                6: read_mask = 64'h0000ffffffffffff;
                7: read_mask = 64'h00ffffffffffffff;
                default: read_mask = 64'hffffffffffffffff;
            endcase
        end
    endfunction

    function automatic logic [63:0] merge_keep(
        input logic [63:0] old_data,
        input logic [63:0] new_data,
        input logic [7:0] keep
    );
        integer lane;
        begin
            merge_keep = old_data;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                if (keep[lane]) begin
                    merge_keep[lane*8 +: 8] = new_data[lane*8 +: 8];
                end
            end
        end
    endfunction

    function automatic logic [63:0] initial_ram_data(
        input integer slot,
        input integer word
    );
        begin
            initial_ram_data = 64'h8877665544332211 ^
                               (slot * 64'h0101010101010101) ^
                               (word * 64'h0001000100010001);
        end
    endfunction

    task automatic queue_frame(
        input integer source,
        input logic [63:0] base_data,
        input logic [7:0] base_keep,
        input integer beats,
        input logic [15:0] frame_len,
        input logic user
    );
        integer beat;
        begin
            check_that(beats > 0 && expected_count + beats <= MAX_EXPECT,
                       "frame expectation storage overflow");
            for (beat = 0; beat < beats; beat = beat + 1) begin
                expected_source[expected_count] = source;
                expected_data[expected_count] = make_data(base_data, beat);
                expected_keep[expected_count] = make_keep(base_keep, beat);
                expected_last[expected_count] = beat == beats - 1;
                expected_user[expected_count] = source == SRC_PROBE ? 1'b0 : user;
                expected_frame_len[expected_count] = frame_len;
                expected_count = expected_count + 1;
            end
        end
    endtask

    task automatic drive_beat(
        input integer source,
        input logic [63:0] base_data,
        input logic [7:0] base_keep,
        input integer beat,
        input integer beats,
        input logic [15:0] frame_len,
        input logic user
    );
        begin
            case (source)
                SRC_ACK: begin
                    s_ack_axis_tdata = make_data(base_data, beat);
                    s_ack_axis_tkeep = make_keep(base_keep, beat);
                    s_ack_axis_tvalid = 1;
                    s_ack_axis_tlast = beat == beats - 1;
                    s_ack_axis_tuser = user;
                    s_ack_axis_frame_len = frame_len;
                end
                SRC_DATA: begin
                    s_data_axis_tdata = make_data(base_data, beat);
                    s_data_axis_tkeep = make_keep(base_keep, beat);
                    s_data_axis_tvalid = 1;
                    s_data_axis_tlast = beat == beats - 1;
                    s_data_axis_tuser = user;
                    s_data_axis_frame_len = frame_len;
                end
                SRC_PROBE: begin
                    s_probe_axis_tdata = make_data(base_data, beat);
                    s_probe_axis_tkeep = make_keep(base_keep, beat);
                    s_probe_axis_tvalid = 1;
                    s_probe_axis_tlast = beat == beats - 1;
                    s_probe_axis_frame_len = frame_len;
                end
                default: fail("drive_beat received an invalid source");
            endcase
        end
    endtask

    task automatic clear_source(input integer source);
        begin
            case (source)
                SRC_ACK: s_ack_axis_tvalid = 0;
                SRC_DATA: s_data_axis_tvalid = 0;
                SRC_PROBE: s_probe_axis_tvalid = 0;
                default: fail("clear_source received an invalid source");
            endcase
        end
    endtask

    task automatic clear_sources;
        begin
            s_ack_axis_tvalid = 0;
            s_data_axis_tvalid = 0;
            s_probe_axis_tvalid = 0;
        end
    endtask

    task automatic check_ready(input integer selected);
        begin
            case (selected)
                SRC_NONE: begin
                    check_that(!s_ack_axis_tready && !s_data_axis_tready &&
                               !s_probe_axis_tready, "idle output asserted source ready");
                end
                SRC_ACK: begin
                    check_that(s_ack_axis_tready == m_axis_tready &&
                               !s_data_axis_tready && !s_probe_axis_tready,
                               "ready was not restricted to selected ACK");
                end
                SRC_DATA: begin
                    check_that(s_data_axis_tready == m_axis_tready &&
                               !s_ack_axis_tready && !s_probe_axis_tready,
                               "ready was not restricted to selected DATA");
                end
                SRC_PROBE: begin
                    check_that(s_probe_axis_tready == m_axis_tready &&
                               !s_ack_axis_tready && !s_data_axis_tready,
                               "ready was not restricted to selected PROBE");
                end
                default: fail("monitor selected an invalid source");
            endcase
        end
    endtask

    always @(posedge clk) begin : monitor_arbiter
        integer selected;
        if (rst) begin
            stall_hold_active = 0;
            frame_beat_index = 0;
        end else begin
            cov_ready_checks = cov_ready_checks + 1;
            check_that(!(s_ack_axis_tready && s_data_axis_tready) &&
                       !(s_ack_axis_tready && s_probe_axis_tready) &&
                       !(s_data_axis_tready && s_probe_axis_tready),
                       "more than one source ready was asserted");
            selected = SRC_NONE;
            if (busy) begin
                case (arbiter_dut.grant_reg)
                    SRC_ACK: selected = SRC_ACK;
                    SRC_DATA: selected = SRC_DATA;
                    SRC_PROBE: selected = SRC_PROBE;
                    default: fail("busy asserted with an invalid grant");
                endcase
            end
            if (m_axis_tvalid) begin
                check_that(actual_count < expected_count, "unexpected output beat");
                selected = expected_source[actual_count];
                if (busy) begin
                    check_that(arbiter_dut.grant_reg == selected,
                               "active grant changed before accepted TLAST");
                end
                check_that(m_axis_tdata === expected_data[actual_count] &&
                           m_axis_tkeep === expected_keep[actual_count] &&
                           m_axis_tlast === expected_last[actual_count] &&
                           m_axis_tuser === expected_user[actual_count] &&
                           m_axis_frame_len === expected_frame_len[actual_count],
                           $sformatf("output mismatch beat=%0d source=%0d data=%h/%h keep=%h/%h last=%b/%b user=%b/%b len=%0d/%0d",
                                     actual_count, selected,
                                     m_axis_tdata, expected_data[actual_count],
                                     m_axis_tkeep, expected_keep[actual_count],
                                     m_axis_tlast, expected_last[actual_count],
                                     m_axis_tuser, expected_user[actual_count],
                                     m_axis_frame_len, expected_frame_len[actual_count]));
            end
            check_ready(selected);

            if (m_axis_tvalid && !m_axis_tready) begin
                if (stall_hold_active) begin
                    check_that(m_axis_tdata === held_data && m_axis_tkeep === held_keep &&
                               m_axis_tlast === held_last && m_axis_tuser === held_user &&
                               m_axis_frame_len === held_frame_len,
                               "output fields changed across backpressure cycles");
                    cov_stable_cycles = cov_stable_cycles + 1;
                end
                held_data = m_axis_tdata;
                held_keep = m_axis_tkeep;
                held_last = m_axis_tlast;
                held_user = m_axis_tuser;
                held_frame_len = m_axis_frame_len;
                stall_hold_active = 1;
                if (m_axis_tlast) begin
                    cov_stall_last = cov_stall_last + 1;
                end else if (frame_beat_index == 0) begin
                    cov_stall_first = cov_stall_first + 1;
                end else begin
                    cov_stall_middle = cov_stall_middle + 1;
                end
                case (expected_source[actual_count])
                    SRC_ACK: cov_stall_ack = cov_stall_ack + 1;
                    SRC_DATA: cov_stall_data = cov_stall_data + 1;
                    SRC_PROBE: cov_stall_probe = cov_stall_probe + 1;
                    default: fail("stalled beat had an invalid expected source");
                endcase
            end else begin
                stall_hold_active = 0;
            end

            if (!busy) begin
                case ({s_probe_axis_tvalid, s_ack_axis_tvalid, s_data_axis_tvalid})
                    3'b011: cov_pair_ack_data = cov_pair_ack_data + 1;
                    3'b101: cov_pair_ack_probe = cov_pair_ack_probe + 1;
                    3'b110: cov_pair_data_probe = cov_pair_data_probe + 1;
                    3'b111: cov_triple_valid = cov_triple_valid + 1;
                    default: begin end
                endcase
            end
            if (busy && s_probe_axis_tvalid) begin
                if (arbiter_dut.grant_reg == SRC_ACK) begin
                    cov_probe_wait_ack = cov_probe_wait_ack + 1;
                end else if (arbiter_dut.grant_reg == SRC_DATA) begin
                    cov_probe_wait_data = cov_probe_wait_data + 1;
                end
            end
            if (busy && !m_axis_tvalid) begin
                cov_valid_withdraw = cov_valid_withdraw + 1;
            end

            if (m_axis_tvalid && m_axis_tready) begin
                cov_output_transfers = cov_output_transfers + 1;
                if (!busy && m_axis_tlast) begin
                    case (expected_source[actual_count])
                        SRC_ACK: cov_direct_ack = cov_direct_ack + 1;
                        SRC_DATA: cov_direct_data = cov_direct_data + 1;
                        SRC_PROBE: cov_direct_probe = cov_direct_probe + 1;
                        default: fail("direct frame had an invalid source");
                    endcase
                    if (expected_source[actual_count] == SRC_ACK &&
                        arbiter_dut.last_grant_reg == SRC_PROBE &&
                        !s_data_axis_tvalid) begin
                        cov_probe_to_ack = cov_probe_to_ack + 1;
                    end
                end
                if (fairness_active) begin
                    check_that(!busy && s_ack_axis_tvalid && s_data_axis_tvalid &&
                               !s_probe_axis_tvalid,
                               "fairness sample was not an idle ACK/DATA competition");
                    if (expected_source[actual_count] == SRC_ACK) begin
                        cov_fair_ack = cov_fair_ack + 1;
                    end else begin
                        check_that(expected_source[actual_count] == SRC_DATA,
                                   "fairness frame was not ACK or DATA");
                        cov_fair_data = cov_fair_data + 1;
                    end
                    if (fairness_previous_source != SRC_NONE) begin
                        check_that(fairness_previous_source != expected_source[actual_count],
                                   "continuous ACK/DATA competition did not alternate");
                        cov_fair_alternation = cov_fair_alternation + 1;
                    end
                    fairness_previous_source = expected_source[actual_count];
                end
                actual_count = actual_count + 1;
                if (m_axis_tlast) begin
                    frame_beat_index = 0;
                end else begin
                    frame_beat_index = frame_beat_index + 1;
                end
            end
        end
    end

    task automatic reset_arbiter;
        begin
            @(negedge clk);
            #1ps;
            rst = 1;
            clear_sources();
            m_axis_tready = 0;
            fairness_active = 0;
            fairness_previous_source = SRC_NONE;
            repeat (3) @(posedge clk);
            @(negedge clk);
            #1ps;
            rst = 0;
            m_axis_tready = 1;
            check_that(!busy, "reset left the arbiter busy");
        end
    endtask

    task automatic wait_expected;
        integer timeout;
        begin
            for (timeout = 0; timeout < 64 && actual_count != expected_count;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            #1ps;
            check_that(actual_count == expected_count,
                       $sformatf("output expectation timeout actual=%0d expected=%0d",
                                 actual_count, expected_count));
        end
    endtask

    task automatic send_single(
        input integer source,
        input logic [63:0] base_data,
        input logic [7:0] base_keep,
        input logic user
    );
        begin
            queue_frame(source, base_data, base_keep, 1, 16'd8, user);
            @(negedge clk);
            #1ps;
            drive_beat(source, base_data, base_keep, 0, 1, 16'd8, user);
            m_axis_tready = 1;
            @(posedge clk);
            #1ps;
            check_that(!busy, "single-beat frame did not complete directly");
            @(negedge clk);
            #1ps;
            clear_source(source);
            wait_expected();
        end
    endtask

    task automatic send_stalled_frame(
        input integer source,
        input logic [63:0] base_data,
        input logic [7:0] base_keep,
        input logic user
    );
        integer beat;
        begin
            queue_frame(source, base_data, base_keep, 3, 16'd24, user);
            for (beat = 0; beat < 3; beat = beat + 1) begin
                @(negedge clk);
                #1ps;
                drive_beat(source, base_data, base_keep, beat, 3, 16'd24, user);
                m_axis_tready = 0;
                repeat (2) begin
                    @(posedge clk);
                    #1ps;
                    check_that(m_axis_tvalid, "valid was not present in directed backpressure");
                end
                @(negedge clk);
                #1ps;
                m_axis_tready = 1;
                @(posedge clk);
                #1ps;
            end
            check_that(!busy, "three-beat stalled frame did not release on TLAST");
            @(negedge clk);
            #1ps;
            clear_source(source);
            m_axis_tready = 1;
            wait_expected();
        end
    endtask

    task automatic test_pairs_and_direct_frames;
        begin
            current_case = "pair_ack_data";
            reset_arbiter();
            queue_frame(SRC_ACK, 64'h1000, 8'hf0, 1, 16'd8, 1);
            queue_frame(SRC_DATA, 64'h2000, 8'h0f, 1, 16'd8, 0);
            @(negedge clk);
            #1ps;
            drive_beat(SRC_ACK, 64'h1000, 8'hf0, 0, 1, 16'd8, 1);
            drive_beat(SRC_DATA, 64'h2000, 8'h0f, 0, 1, 16'd8, 0);
            m_axis_tready = 1;
            @(posedge clk);
            #1ps;
            check_that(arbiter_dut.last_grant_reg == SRC_ACK,
                       "initial ACK/DATA pair did not select ACK");
            @(negedge clk);
            #1ps;
            clear_source(SRC_ACK);
            @(posedge clk);
            #1ps;
            check_that(arbiter_dut.last_grant_reg == SRC_DATA,
                       "pending DATA did not complete after ACK");
            @(negedge clk);
            #1ps;
            clear_source(SRC_DATA);

            current_case = "pair_ack_probe";
            queue_frame(SRC_PROBE, 64'h3000, 8'hff, 1, 16'd8, 0);
            @(negedge clk);
            #1ps;
            drive_beat(SRC_ACK, 64'h3100, 8'hff, 0, 1, 16'd8, 1);
            drive_beat(SRC_PROBE, 64'h3000, 8'hff, 0, 1, 16'd8, 0);
            @(posedge clk);
            #1ps;
            check_that(arbiter_dut.last_grant_reg == SRC_PROBE,
                       "ACK/PROBE pair did not select PROBE");
            @(negedge clk);
            #1ps;
            clear_source(SRC_ACK);
            clear_source(SRC_PROBE);

            current_case = "pair_data_probe";
            queue_frame(SRC_PROBE, 64'h4000, 8'hff, 1, 16'd8, 0);
            @(negedge clk);
            #1ps;
            drive_beat(SRC_DATA, 64'h4200, 8'hff, 0, 1, 16'd8, 0);
            drive_beat(SRC_PROBE, 64'h4000, 8'hff, 0, 1, 16'd8, 0);
            @(posedge clk);
            #1ps;
            check_that(arbiter_dut.last_grant_reg == SRC_PROBE,
                       "DATA/PROBE pair did not select PROBE");
            @(negedge clk);
            #1ps;
            clear_source(SRC_DATA);
            clear_source(SRC_PROBE);

            current_case = "triple_valid";
            queue_frame(SRC_PROBE, 64'h5000, 8'hff, 1, 16'd8, 0);
            @(negedge clk);
            #1ps;
            drive_beat(SRC_ACK, 64'h5100, 8'hff, 0, 1, 16'd8, 1);
            drive_beat(SRC_DATA, 64'h5200, 8'hff, 0, 1, 16'd8, 0);
            drive_beat(SRC_PROBE, 64'h5000, 8'hff, 0, 1, 16'd8, 0);
            @(posedge clk);
            #1ps;
            check_that(arbiter_dut.last_grant_reg == SRC_PROBE,
                       "three-way competition did not select PROBE");
            @(negedge clk);
            #1ps;
            clear_sources();

            current_case = "direct_single_beat_sources";
            send_single(SRC_ACK, 64'h6100, 8'hff, 1);
            send_single(SRC_DATA, 64'h6200, 8'hff, 0);
            send_single(SRC_PROBE, 64'h6300, 8'hff, 0);
            current_case = "direct_last_grant_probe_to_ack";
            send_single(SRC_ACK, 64'h6400, 8'hff, 1);
            check_that(cov_probe_to_ack == 2,
                       "PROBE-to-ACK direct last_grant transitions were not sampled twice");
            wait_expected();
        end
    endtask

    task automatic test_backpressure;
        begin
            current_case = "ack_first_middle_last_backpressure";
            send_stalled_frame(SRC_ACK, 64'h7100, 8'hf8, 1);
            current_case = "data_first_middle_last_backpressure";
            send_stalled_frame(SRC_DATA, 64'h7200, 8'h1f, 0);
            current_case = "probe_first_middle_last_backpressure";
            send_stalled_frame(SRC_PROBE, 64'h7300, 8'hff, 0);
        end
    endtask

    task automatic test_probe_wait(input integer active_source);
        logic [63:0] active_base;
        logic active_user;
        begin
            current_case = active_source == SRC_ACK ?
                           "probe_arrives_during_ack" : "probe_arrives_during_data";
            active_base = active_source == SRC_ACK ? 64'h8100 : 64'h8200;
            active_user = active_source == SRC_ACK;
            queue_frame(active_source, active_base, 8'hff, 3, 16'd24, active_user);
            queue_frame(SRC_PROBE, 64'h8300 + active_source, 8'hff, 1, 16'd8, 0);
            @(negedge clk);
            #1ps;
            drive_beat(active_source, active_base, 8'hff, 0, 3, 16'd24, active_user);
            m_axis_tready = 1;
            @(posedge clk);
            #1ps;
            check_that(busy && arbiter_dut.grant_reg == active_source,
                       "active frame did not hold its grant after first beat");

            @(negedge clk);
            #1ps;
            drive_beat(active_source, active_base, 8'hff, 1, 3, 16'd24, active_user);
            drive_beat(SRC_PROBE, 64'h8300 + active_source, 8'hff, 0, 1, 16'd8, 0);
            m_axis_tready = 0;
            @(posedge clk);
            #1ps;
            check_that(m_axis_tvalid && !s_probe_axis_tready,
                       "probe preempted or became ready during active-frame stall");
            @(negedge clk);
            #1ps;
            m_axis_tready = 1;
            @(posedge clk);
            #1ps;
            check_that(busy && arbiter_dut.grant_reg == active_source &&
                       !s_probe_axis_tready,
                       "probe did not wait for active TLAST on middle beat");

            @(negedge clk);
            #1ps;
            drive_beat(active_source, active_base, 8'hff, 2, 3, 16'd24, active_user);
            @(posedge clk);
            #1ps;
            check_that(!busy && arbiter_dut.last_grant_reg == active_source,
                       "active frame did not finish on accepted TLAST");
            @(negedge clk);
            #1ps;
            clear_source(active_source);
            @(posedge clk);
            #1ps;
            check_that(arbiter_dut.last_grant_reg == SRC_PROBE,
                       "waiting probe did not complete after active TLAST");
            @(negedge clk);
            #1ps;
            clear_source(SRC_PROBE);
            wait_expected();
        end
    endtask

    task automatic test_fairness;
        integer frame;
        begin
            current_case = "continuous_ack_data_fairness";
            reset_arbiter();
            for (frame = 0; frame < 6; frame = frame + 1) begin
                if ((frame & 1) == 0) begin
                    queue_frame(SRC_ACK, 64'h9100, 8'hff, 1, 16'd8, 1);
                end else begin
                    queue_frame(SRC_DATA, 64'h9200, 8'hff, 1, 16'd8, 0);
                end
            end
            @(negedge clk);
            #1ps;
            drive_beat(SRC_ACK, 64'h9100, 8'hff, 0, 1, 16'd8, 1);
            drive_beat(SRC_DATA, 64'h9200, 8'hff, 0, 1, 16'd8, 0);
            m_axis_tready = 1;
            fairness_previous_source = SRC_NONE;
            fairness_active = 1;
            repeat (6) @(posedge clk);
            #1ps;
            fairness_active = 0;
            check_that(cov_fair_ack == 3 && cov_fair_data == 3 &&
                       cov_fair_alternation == 5,
                       "continuous ACK/DATA fairness counts are not 3/3 with 5 alternations");
            @(negedge clk);
            #1ps;
            clear_sources();
            wait_expected();
        end
    endtask

    task automatic test_valid_withdrawal;
        begin
            current_case = "selected_source_valid_withdrawal";
            queue_frame(SRC_DATA, 64'ha100, 8'hff, 3, 16'd24, 0);
            @(negedge clk);
            #1ps;
            drive_beat(SRC_DATA, 64'ha100, 8'hff, 0, 3, 16'd24, 0);
            m_axis_tready = 1;
            @(posedge clk);
            #1ps;
            check_that(busy && arbiter_dut.grant_reg == SRC_DATA,
                       "DATA did not own the frame before withdrawal");
            @(negedge clk);
            #1ps;
            s_data_axis_tvalid = 0;
            drive_beat(SRC_ACK, 64'ha200, 8'hff, 0, 1, 16'd8, 1);
            @(posedge clk);
            #1ps;
            check_that(busy && arbiter_dut.grant_reg == SRC_DATA &&
                       !m_axis_tvalid && s_data_axis_tready &&
                       !s_ack_axis_tready && !s_probe_axis_tready,
                       "valid withdrawal released or corrupted the active DATA grant");
            @(negedge clk);
            #1ps;
            clear_source(SRC_ACK);
            drive_beat(SRC_DATA, 64'ha100, 8'hff, 1, 3, 16'd24, 0);
            @(posedge clk);
            #1ps;
            check_that(busy && arbiter_dut.grant_reg == SRC_DATA,
                       "DATA did not resume the withdrawn frame");
            @(negedge clk);
            #1ps;
            drive_beat(SRC_DATA, 64'ha100, 8'hff, 2, 3, 16'd24, 0);
            @(posedge clk);
            #1ps;
            check_that(!busy, "resumed DATA frame did not complete");
            @(negedge clk);
            #1ps;
            clear_source(SRC_DATA);
            wait_expected();
        end
    endtask

    task automatic ram_write_word(
        input integer slot,
        input integer word,
        input logic [63:0] data,
        input logic [7:0] keep
    );
        begin
            @(negedge clk);
            #1ps;
            ram_payload_write = 1;
            ram_payload_slot = slot[1:0];
            ram_payload_offset = word * 8;
            ram_payload_data = data;
            ram_payload_keep = keep;
            ram_payload_last = ((slot + word) & 1) == 0;
            ram_mem_read_valid = 0;
            @(posedge clk);
            #1ps;
            ram_model[slot][word] = merge_keep(ram_model[slot][word], data, keep);
            if (keep == 8'hff) begin
                cov_ram_full_writes = cov_ram_full_writes + 1;
            end else begin
                cov_ram_partial_writes = cov_ram_partial_writes + 1;
            end
            @(negedge clk);
            #1ps;
            ram_payload_write = 0;
        end
    endtask

    task automatic count_checked_ram_read(input integer byte_count);
        begin
            ram_read_counts[byte_count] = ram_read_counts[byte_count] + 1;
            if (byte_count == 0) begin
                cov_ram_zero_masked = cov_ram_zero_masked + 1;
                cov_ram_zero_raw = cov_ram_zero_raw + 1;
            end else if (byte_count < 8) begin
                cov_ram_raw_short = cov_ram_raw_short + 1;
            end else begin
                cov_ram_raw_full = cov_ram_raw_full + 1;
            end
        end
    endtask

    task automatic ram_read_word(
        input integer slot,
        input integer word,
        input integer byte_count
    );
        logic [63:0] expected_raw;
        begin
            expected_raw = ram_model[slot][word];
            @(negedge clk);
            #1ps;
            ram_payload_write = 0;
            ram_mem_read_valid = 1;
            ram_mem_read_slot = slot[1:0];
            ram_mem_read_offset = word * 8;
            ram_mem_read_bytes = byte_count[3:0];
            @(posedge clk);
            #1ps;
            check_that(ram_masked_read_data === (expected_raw & read_mask(byte_count)),
                       $sformatf("masked RAM read mismatch slot=%0d word=%0d bytes=%0d got=%h expected=%h",
                                 slot, word, byte_count, ram_masked_read_data,
                                 expected_raw & read_mask(byte_count)));
            check_that(ram_raw_read_data === expected_raw,
                       $sformatf("raw RAM read mismatch slot=%0d word=%0d bytes=%0d got=%h expected=%h",
                                 slot, word, byte_count, ram_raw_read_data, expected_raw));
            if (byte_count == 0) begin
                check_that(ram_masked_read_data === 64'd0,
                           "zero-byte masked read did not return all zero");
            end
            count_checked_ram_read(byte_count);
            @(negedge clk);
            #1ps;
            ram_mem_read_valid = 0;
        end
    endtask

    task automatic test_ram_same_cycle;
        logic [63:0] old_data;
        logic [63:0] new_data;
        begin
            current_case = "ram_same_cycle_same_address";
            old_data = ram_model[2][0];
            new_data = 64'h0123456789abcdef;
            @(negedge clk);
            #1ps;
            ram_payload_write = 1;
            ram_payload_slot = 2;
            ram_payload_offset = 0;
            ram_payload_data = new_data;
            ram_payload_keep = 8'hff;
            ram_payload_last = 1;
            ram_mem_read_valid = 1;
            ram_mem_read_slot = 2;
            ram_mem_read_offset = 0;
            ram_mem_read_bytes = 8;
            @(posedge clk);
            #1ps;
            check_that(ram_masked_read_data === old_data &&
                       ram_raw_read_data === old_data,
                       "same-address read/write did not return pre-write RAM data");
            count_checked_ram_read(8);
            cov_ram_same_cycle = cov_ram_same_cycle + 1;
            ram_model[2][0] = merge_keep(ram_model[2][0], new_data, 8'hff);
            cov_ram_full_writes = cov_ram_full_writes + 1;
            @(negedge clk);
            #1ps;
            ram_payload_write = 0;
            ram_mem_read_valid = 0;
            ram_read_word(2, 0, 8);
            check_that(ram_model[2][0] == new_data,
                       "same-cycle write model did not commit new data");
            cov_ram_same_cycle_commit = cov_ram_same_cycle_commit + 1;
        end
    endtask

    task automatic test_ram_different_slot_cycle;
        logic [63:0] read_expected;
        logic [63:0] write_data;
        begin
            current_case = "ram_same_cycle_different_slots";
            read_expected = ram_model[0][1];
            write_data = 64'hfedcba9876543210;
            @(negedge clk);
            #1ps;
            ram_payload_write = 1;
            ram_payload_slot = 3;
            ram_payload_offset = 8;
            ram_payload_data = write_data;
            ram_payload_keep = 8'hff;
            ram_payload_last = 0;
            ram_mem_read_valid = 1;
            ram_mem_read_slot = 0;
            ram_mem_read_offset = 8;
            ram_mem_read_bytes = 8;
            @(posedge clk);
            #1ps;
            check_that(ram_masked_read_data === read_expected &&
                       ram_raw_read_data === read_expected,
                       "different-slot simultaneous write contaminated read data");
            count_checked_ram_read(8);
            cov_ram_different_slot = cov_ram_different_slot + 1;
            ram_model[3][1] = merge_keep(ram_model[3][1], write_data, 8'hff);
            cov_ram_full_writes = cov_ram_full_writes + 1;
            @(negedge clk);
            #1ps;
            ram_payload_write = 0;
            ram_mem_read_valid = 0;
            ram_read_word(3, 1, 8);
            cov_ram_different_slot_commit = cov_ram_different_slot_commit + 1;
            ram_read_word(0, 1, 8);
            cov_ram_slot_isolation = cov_ram_slot_isolation + 1;
        end
    endtask

    task automatic test_payload_ram;
        integer slot;
        integer word;
        integer byte_count;
        logic [63:0] old_partial;
        begin
            current_case = "ram_initialize_slots";
            for (slot = 0; slot < RAM_SLOTS; slot = slot + 1) begin
                for (word = 0; word < RAM_WORDS; word = word + 1) begin
                    ram_write_word(slot, word, initial_ram_data(slot, word), 8'hff);
                end
            end

            current_case = "ram_read_zero_through_eight";
            for (byte_count = 0; byte_count <= 8; byte_count = byte_count + 1) begin
                ram_read_word(0, 0, byte_count);
            end

            current_case = "ram_partial_keep";
            old_partial = ram_model[1][0];
            ram_write_word(1, 0, 64'hffeeddccbbaa9988, 8'ha5);
            check_that(ram_model[1][0] !== old_partial,
                       "partial keep did not change the modeled RAM word");
            ram_read_word(1, 0, 8);
            ram_write_word(1, 0, 64'h0011223344556677, 8'h3c);
            ram_read_word(1, 0, 5);

            current_case = "ram_full_write_and_slot_isolation";
            ram_write_word(0, 1, 64'h1112131415161718, 8'hff);
            ram_write_word(1, 1, 64'h2122232425262728, 8'hff);
            ram_read_word(0, 1, 8);
            cov_ram_slot_isolation = cov_ram_slot_isolation + 1;
            ram_read_word(1, 1, 8);
            cov_ram_slot_isolation = cov_ram_slot_isolation + 1;

            test_ram_same_cycle();
            test_ram_different_slot_cycle();
        end
    endtask

    task automatic final_checks;
        integer byte_count;
        begin
            current_case = "final_coverage_checks";
            wait_expected();
            check_that(cov_pair_ack_data > 0 && cov_pair_ack_probe > 0 &&
                       cov_pair_data_probe > 0 && cov_triple_valid > 0,
                       "pairwise/triple valid coverage hole");
            check_that(cov_probe_wait_ack > 0 && cov_probe_wait_data > 0,
                       "probe active-frame wait coverage hole");
            check_that(cov_direct_ack > 0 && cov_direct_data > 0 &&
                       cov_direct_probe > 0 && cov_probe_to_ack > 0,
                       "single-beat direct completion coverage hole");
            check_that(cov_fair_ack > 0 && cov_fair_data > 0 &&
                       cov_fair_alternation > 0, "ACK/DATA fairness coverage hole");
            check_that(cov_valid_withdraw > 0, "valid withdrawal coverage hole");
            check_that(cov_stall_first > 0 && cov_stall_middle > 0 &&
                       cov_stall_last > 0 && cov_stable_cycles > 0,
                       "first/middle/last backpressure stability coverage hole");
            check_that(cov_stall_ack > 0 && cov_stall_data > 0 &&
                       cov_stall_probe > 0 && cov_ready_checks > 0 &&
                       cov_output_transfers > 0, "source ready/output coverage hole");
            check_that(cov_ram_full_writes > 0 && cov_ram_partial_writes > 0,
                       "RAM full/partial write coverage hole");
            for (byte_count = 0; byte_count <= 8; byte_count = byte_count + 1) begin
                check_that(ram_read_counts[byte_count] > 0,
                           $sformatf("RAM read length %0d coverage hole", byte_count));
            end
            check_that(cov_ram_zero_masked > 0 && cov_ram_zero_raw > 0 &&
                       cov_ram_raw_short > 0 && cov_ram_raw_full > 0,
                       "RAM masked/RAW parameter coverage hole");
            check_that(cov_ram_same_cycle > 0 && cov_ram_same_cycle_commit > 0 &&
                       cov_ram_different_slot > 0 &&
                       cov_ram_different_slot_commit > 0 &&
                       cov_ram_slot_isolation > 0,
                       "RAM simultaneous access/slot isolation coverage hole");

            $display("ARB_PAIR_COUNTS ack_data=%0d ack_probe=%0d data_probe=%0d triple=%0d probe_wait_ack=%0d probe_wait_data=%0d",
                     cov_pair_ack_data, cov_pair_ack_probe, cov_pair_data_probe,
                     cov_triple_valid, cov_probe_wait_ack, cov_probe_wait_data);
            $display("ARB_DIRECT_COUNTS ack=%0d data=%0d probe=%0d probe_to_ack=%0d fair_ack=%0d fair_data=%0d fair_alternation=%0d valid_withdraw=%0d",
                     cov_direct_ack, cov_direct_data, cov_direct_probe, cov_probe_to_ack,
                     cov_fair_ack, cov_fair_data, cov_fair_alternation, cov_valid_withdraw);
            $display("ARB_STALL_COUNTS first=%0d middle=%0d last=%0d ack=%0d data=%0d probe=%0d stable_cycles=%0d ready_checks=%0d transfers=%0d",
                     cov_stall_first, cov_stall_middle, cov_stall_last,
                     cov_stall_ack, cov_stall_data, cov_stall_probe,
                     cov_stable_cycles, cov_ready_checks, cov_output_transfers);
            $display("RAM_WRITE_COUNTS full=%0d partial=%0d", cov_ram_full_writes,
                     cov_ram_partial_writes);
            $display("RAM_READ_COUNTS bytes0=%0d bytes1=%0d bytes2=%0d bytes3=%0d bytes4=%0d bytes5=%0d bytes6=%0d bytes7=%0d bytes8=%0d zero_masked=%0d zero_raw=%0d raw_short=%0d raw_full=%0d",
                     ram_read_counts[0], ram_read_counts[1], ram_read_counts[2],
                     ram_read_counts[3], ram_read_counts[4], ram_read_counts[5],
                     ram_read_counts[6], ram_read_counts[7], ram_read_counts[8],
                     cov_ram_zero_masked, cov_ram_zero_raw,
                     cov_ram_raw_short, cov_ram_raw_full);
            $display("RAM_CONCURRENCY_COUNTS same_cycle=%0d same_cycle_commit=%0d different_slot=%0d different_slot_commit=%0d slot_isolation=%0d",
                     cov_ram_same_cycle, cov_ram_same_cycle_commit,
                     cov_ram_different_slot, cov_ram_different_slot_commit,
                     cov_ram_slot_isolation);
            $display("KCP_MISC_COVERAGE_PASS");
            $finish;
        end
    endtask

    initial begin : run_test
        integer index;
        for (index = 0; index <= 8; index = index + 1) begin
            ram_read_counts[index] = 0;
        end
        test_pairs_and_direct_frames();
        test_backpressure();
        test_probe_wait(SRC_ACK);
        test_probe_wait(SRC_DATA);
        test_fairness();
        test_valid_withdrawal();
        test_payload_ram();
        final_checks();
    end

    initial begin
        #200000;
        $fatal(1, "global kcp_misc_coverage_tb timeout");
    end
endmodule

`default_nettype wire
