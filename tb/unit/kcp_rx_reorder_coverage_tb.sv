`timescale 1ns / 1ps
`default_nettype none

module kcp_rx_reorder_coverage_tb;
    localparam int unsigned RCV_SLOTS = 16;
    localparam int unsigned ACK_DEPTH = 16;
    localparam int unsigned PENDING_DEPTH = 8;
    localparam int unsigned MAX_PAYLOAD_BYTES = 64;
    localparam int unsigned SLOT_W = $clog2(RCV_SLOTS);
    localparam int unsigned MAX_EXPECT = 128;
    localparam logic [2:0] STATE_COMMIT = 3'd1;
    localparam logic [2:0] STATE_ABORT = 3'd2;
    localparam logic [2:0] STATE_CLASSIFY = 3'd3;
    localparam logic [2:0] STATE_EXECUTE = 3'd4;
    localparam logic [1:0] SLOT_PENDING = 2'd1;
    localparam logic [1:0] SLOT_READY = 2'd2;
    localparam logic [1:0] SLOT_APP = 2'd3;

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [15:0] cfg_rcv_wnd;
    logic cfg_rcv_nxt_valid;
    logic [31:0] cfg_rcv_nxt;
    wire logic config_ready;
    logic s_seg_valid;
    wire logic s_seg_ready;
    wire logic s_seg_overflow;
    logic [7:0] s_seg_frg;
    logic [31:0] s_seg_ts;
    logic [31:0] s_seg_sn;
    logic [31:0] s_seg_len;
    logic [63:0] s_payload_axis_tdata;
    logic [7:0] s_payload_axis_tkeep;
    logic s_payload_axis_tvalid;
    wire logic s_payload_axis_tready;
    logic s_payload_axis_tlast;
    wire logic m_payload_write;
    wire logic [SLOT_W-1:0] m_payload_slot;
    wire logic [15:0] m_payload_offset;
    wire logic [63:0] m_payload_data;
    wire logic [7:0] m_payload_keep;
    wire logic m_payload_last;
    logic m_payload_write_ready;
    logic packet_done;
    logic packet_error;
    wire logic packet_ready;
    wire logic packet_fault;
    wire logic m_ack_valid;
    logic m_ack_ready;
    wire logic [31:0] m_ack_sn;
    wire logic [31:0] m_ack_ts;
    wire logic m_seg_valid;
    logic m_seg_ready;
    wire logic [SLOT_W-1:0] m_seg_slot;
    wire logic [31:0] m_seg_sn;
    wire logic [7:0] m_seg_frg;
    wire logic [15:0] m_seg_len;
    logic release_valid;
    logic [SLOT_W-1:0] release_slot;
    wire logic [31:0] rcv_nxt;
    wire logic [15:0] rcv_wnd;
    wire logic [15:0] queued_count;
    wire logic [15:0] slot_count;
    wire logic [RCV_SLOTS-1:0] slot_allocated;
    wire logic [15:0] pending_count;
    wire logic [15:0] ack_count;
    wire logic [15:0] ack_committed_count;
    wire logic busy;
    wire logic error_valid;
    wire logic [2:0] error_code;
    wire logic [31:0] stat_duplicate_count;
    wire logic [31:0] stat_old_count;
    wire logic [31:0] stat_outside_count;
    wire logic [31:0] stat_commit_count;
    wire logic [31:0] stat_abort_count;
    wire logic [31:0] stat_error_count;

    kcp_rx_reorder #(
        .RCV_SLOTS(RCV_SLOTS),
        .ACK_DEPTH(ACK_DEPTH),
        .PENDING_DEPTH(PENDING_DEPTH),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES)
    ) dut (
        .clk(clk), .rst(rst),
        .cfg_rcv_wnd(cfg_rcv_wnd),
        .cfg_rcv_nxt_valid(cfg_rcv_nxt_valid),
        .cfg_rcv_nxt(cfg_rcv_nxt), .config_ready(config_ready),
        .s_seg_valid(s_seg_valid), .s_seg_ready(s_seg_ready),
        .s_seg_overflow(s_seg_overflow), .s_seg_frg(s_seg_frg),
        .s_seg_ts(s_seg_ts), .s_seg_sn(s_seg_sn), .s_seg_len(s_seg_len),
        .s_payload_axis_tdata(s_payload_axis_tdata),
        .s_payload_axis_tkeep(s_payload_axis_tkeep),
        .s_payload_axis_tvalid(s_payload_axis_tvalid),
        .s_payload_axis_tready(s_payload_axis_tready),
        .s_payload_axis_tlast(s_payload_axis_tlast),
        .m_payload_write(m_payload_write), .m_payload_slot(m_payload_slot),
        .m_payload_offset(m_payload_offset), .m_payload_data(m_payload_data),
        .m_payload_keep(m_payload_keep), .m_payload_last(m_payload_last),
        .m_payload_write_ready(m_payload_write_ready),
        .packet_done(packet_done), .packet_error(packet_error),
        .packet_ready(packet_ready), .packet_fault(packet_fault),
        .m_ack_valid(m_ack_valid), .m_ack_ready(m_ack_ready),
        .m_ack_sn(m_ack_sn), .m_ack_ts(m_ack_ts),
        .m_seg_valid(m_seg_valid), .m_seg_ready(m_seg_ready),
        .m_seg_slot(m_seg_slot), .m_seg_sn(m_seg_sn),
        .m_seg_frg(m_seg_frg), .m_seg_len(m_seg_len),
        .release_valid(release_valid), .release_slot(release_slot),
        .rcv_nxt(rcv_nxt), .rcv_wnd(rcv_wnd), .queued_count(queued_count),
        .slot_count(slot_count), .slot_allocated(slot_allocated),
        .pending_count(pending_count), .ack_count(ack_count),
        .ack_committed_count(ack_committed_count), .busy(busy),
        .error_valid(error_valid), .error_code(error_code),
        .stat_duplicate_count(stat_duplicate_count),
        .stat_old_count(stat_old_count), .stat_outside_count(stat_outside_count),
        .stat_commit_count(stat_commit_count),
        .stat_abort_count(stat_abort_count),
        .stat_error_count(stat_error_count)
    );

    string current_case = "initialization";
    integer error_hist [0:7];
    integer expected_ack_count = 0;
    integer actual_ack_count = 0;
    logic [31:0] expected_ack_sn [0:MAX_EXPECT-1];
    logic [31:0] expected_ack_ts [0:MAX_EXPECT-1];
    integer expected_write_count = 0;
    integer actual_write_count = 0;
    logic [SLOT_W-1:0] expected_write_slot [0:MAX_EXPECT-1];
    logic [15:0] expected_write_offset [0:MAX_EXPECT-1];
    logic [63:0] expected_write_data [0:MAX_EXPECT-1];
    logic [7:0] expected_write_keep [0:MAX_EXPECT-1];
    logic expected_write_last [0:MAX_EXPECT-1];
    integer expected_seg_count = 0;
    integer actual_seg_count = 0;
    logic [31:0] expected_seg_sn [0:MAX_EXPECT-1];
    logic [7:0] expected_seg_frg [0:MAX_EXPECT-1];
    logic [SLOT_W-1:0] expected_seg_slot [0:MAX_EXPECT-1];
    logic [15:0] expected_seg_len [0:MAX_EXPECT-1];
    logic [SLOT_W-1:0] actual_seg_slot [0:MAX_EXPECT-1];

    logic seg_hold_active = 0;
    logic [2:0] monitor_prev_state = 0;
    logic [SLOT_W-1:0] held_seg_slot;
    logic [31:0] held_seg_sn;
    logic [7:0] held_seg_frg;
    logic [15:0] held_seg_len;
    integer current_payload_bad_kind = 0;

    integer cov_slot_conflict = 0;
    integer cov_slot_conflict_recovery = 0;
    integer cov_payload_bad = 0;
    integer cov_payload_sparse = 0;
    integer cov_payload_zero = 0;
    integer cov_payload_length = 0;
    integer cov_payload_tlast = 0;
    integer cov_payload_recovery = 0;
    integer cov_seg_stall_cycles = 0;
    integer cov_backpressure_delivery = 0;
    integer cov_wrap_delivery = 0;
    integer cov_illegal_free_release = 0;
    integer cov_release_allocate = 0;
    integer cov_release_commit = 0;
    integer cov_release_abort = 0;
    integer cov_release_delivery = 0;
    integer cov_release_release = 0;
    integer cov_release_complete = 0;
    integer cov_slot_app_bypass = 0;
    integer cov_error_release = 0;
    integer cov_keep_2 = 0;
    integer cov_keep_4 = 0;
    integer cov_keep_6 = 0;
    integer cov_keep_7 = 0;
    integer cov_window_zero = 0;
    integer cov_classify_preempt = 0;
    integer cov_classify_rollback = 0;
    integer cov_execute_release = 0;
    integer cov_blocked_exit = 0;
    integer cov_old_segment = 0;
    integer cov_outside_segment = 0;
    integer cov_inwindow_duplicate = 0;
    integer cov_oversize = 0;
    integer cov_multi_abort_advance = 0;
    integer cov_dual_segment_release = 0;
    integer cov_dual_payload_release = 0;
    integer cov_rollback_release = 0;
    integer cov_execute_abort_request = 0;
    integer cov_execute_abort_transition = 0;
    integer cov_execute_abort_recovery = 0;

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE case=%s time=%0t %s", current_case, $time, text);
            $fatal(1, "kcp_rx_reorder coverage test failed");
        end
    endtask

    task automatic check_that(input logic condition, input string text);
        begin
            if (condition !== 1'b1) begin
                fail(text);
            end
        end
    endtask

    function automatic [63:0] pattern_data(
        input logic [7:0] seed,
        input integer offset
    );
        integer lane;
        begin
            for (lane = 0; lane < 8; lane = lane + 1) begin
                pattern_data[lane*8 +: 8] = seed + offset + lane;
            end
        end
    endfunction

    function automatic [7:0] contiguous_keep(input integer byte_count);
        begin
            contiguous_keep = (9'h001 << byte_count) - 1'b1;
        end
    endfunction

    function automatic logic observations_done;
        begin
            observations_done = actual_ack_count == expected_ack_count &&
                                actual_write_count == expected_write_count &&
                                actual_seg_count == expected_seg_count;
        end
    endfunction

    task automatic expect_ack(input logic [31:0] sn, input logic [31:0] ts);
        begin
            check_that(expected_ack_count < MAX_EXPECT, "ACK expectation storage full");
            expected_ack_sn[expected_ack_count] = sn;
            expected_ack_ts[expected_ack_count] = ts;
            expected_ack_count = expected_ack_count + 1;
        end
    endtask

    task automatic expect_segment(
        input logic [31:0] sn,
        input logic [7:0] frg,
        input integer length
    );
        begin
            check_that(expected_seg_count < MAX_EXPECT, "segment expectation storage full");
            expected_seg_sn[expected_seg_count] = sn;
            expected_seg_frg[expected_seg_count] = frg;
            expected_seg_slot[expected_seg_count] = sn[SLOT_W-1:0];
            expected_seg_len[expected_seg_count] = length[15:0];
            expected_seg_count = expected_seg_count + 1;
        end
    endtask

    task automatic expect_write(
        input logic [31:0] sn,
        input integer offset,
        input integer byte_count,
        input logic [7:0] seed,
        input logic last
    );
        begin
            check_that(expected_write_count < MAX_EXPECT, "payload expectation storage full");
            expected_write_slot[expected_write_count] = sn[SLOT_W-1:0];
            expected_write_offset[expected_write_count] = offset[15:0];
            expected_write_data[expected_write_count] = pattern_data(seed, offset);
            expected_write_keep[expected_write_count] = contiguous_keep(byte_count);
            expected_write_last[expected_write_count] = last;
            expected_write_count = expected_write_count + 1;
        end
    endtask

    task automatic expect_injected_write(
        input logic [31:0] sn,
        input logic [7:0] seed,
        input logic [7:0] keep,
        input logic last
    );
        begin
            check_that(expected_write_count < MAX_EXPECT, "payload expectation storage full");
            expected_write_slot[expected_write_count] = sn[SLOT_W-1:0];
            expected_write_offset[expected_write_count] = 0;
            expected_write_data[expected_write_count] = pattern_data(seed, 0);
            expected_write_keep[expected_write_count] = keep;
            expected_write_last[expected_write_count] = last;
            expected_write_count = expected_write_count + 1;
        end
    endtask

    always @(posedge clk) begin : monitor_outputs
        if (rst) begin
            seg_hold_active = 0;
            monitor_prev_state = 0;
        end else begin
            if (seg_hold_active) begin
                if (!m_seg_valid || m_seg_slot !== held_seg_slot ||
                    m_seg_sn !== held_seg_sn || m_seg_frg !== held_seg_frg ||
                    m_seg_len !== held_seg_len) begin
                    fail("m_seg metadata changed while backpressured");
                end
            end
            seg_hold_active = m_seg_valid && !m_seg_ready;
            if (seg_hold_active) begin
                held_seg_slot = m_seg_slot;
                held_seg_sn = m_seg_sn;
                held_seg_frg = m_seg_frg;
                held_seg_len = m_seg_len;
                cov_seg_stall_cycles = cov_seg_stall_cycles + 1;
            end

            if (m_ack_valid && m_ack_ready) begin
                if (actual_ack_count >= expected_ack_count) begin
                    fail($sformatf("unexpected ACK sn=%h ts=%h", m_ack_sn, m_ack_ts));
                end
                if (m_ack_sn !== expected_ack_sn[actual_ack_count] ||
                    m_ack_ts !== expected_ack_ts[actual_ack_count]) begin
                    fail($sformatf("ACK mismatch index=%0d got=%h/%h expected=%h/%h",
                         actual_ack_count, m_ack_sn, m_ack_ts,
                         expected_ack_sn[actual_ack_count], expected_ack_ts[actual_ack_count]));
                end
                actual_ack_count = actual_ack_count + 1;
            end

            if (m_payload_write && m_payload_write_ready) begin
                if (actual_write_count >= expected_write_count) begin
                    fail($sformatf("unexpected payload write slot=%0d offset=%0d actual=%0d expected=%0d kind=%0d active/store/bad=%b/%b/%b input_valid=%b",
                         m_payload_slot, m_payload_offset, actual_write_count,
                         expected_write_count, current_payload_bad_kind,
                         dut.payload_active_reg, dut.payload_store_reg, dut.payload_bad,
                         s_payload_axis_tvalid));
                end
                if (m_payload_slot !== expected_write_slot[actual_write_count] ||
                    m_payload_offset !== expected_write_offset[actual_write_count] ||
                    m_payload_data !== expected_write_data[actual_write_count] ||
                    m_payload_keep !== expected_write_keep[actual_write_count] ||
                    m_payload_last !== expected_write_last[actual_write_count]) begin
                    fail($sformatf("payload write mismatch index=%0d slot=%0d/%0d offset=%0d/%0d data=%h/%h keep=%h/%h last=%b/%b",
                         actual_write_count, m_payload_slot, expected_write_slot[actual_write_count],
                         m_payload_offset, expected_write_offset[actual_write_count],
                         m_payload_data, expected_write_data[actual_write_count],
                         m_payload_keep, expected_write_keep[actual_write_count],
                         m_payload_last, expected_write_last[actual_write_count]));
                end
                actual_write_count = actual_write_count + 1;
            end

            if (m_seg_valid && m_seg_ready) begin
                if (actual_seg_count >= expected_seg_count) begin
                    fail($sformatf("unexpected delivery sn=%h slot=%0d", m_seg_sn, m_seg_slot));
                end
                if (m_seg_sn !== expected_seg_sn[actual_seg_count] ||
                    m_seg_frg !== expected_seg_frg[actual_seg_count] ||
                    m_seg_slot !== expected_seg_slot[actual_seg_count] ||
                    m_seg_len !== expected_seg_len[actual_seg_count]) begin
                    fail($sformatf("delivery mismatch index=%0d sn=%h/%h frg=%0d/%0d slot=%0d/%0d len=%0d/%0d",
                         actual_seg_count, m_seg_sn, expected_seg_sn[actual_seg_count],
                         m_seg_frg, expected_seg_frg[actual_seg_count],
                         m_seg_slot, expected_seg_slot[actual_seg_count],
                         m_seg_len, expected_seg_len[actual_seg_count]));
                end
                actual_seg_slot[actual_seg_count] = m_seg_slot;
                actual_seg_count = actual_seg_count + 1;
            end

            if (error_valid) begin
                error_hist[error_code] = error_hist[error_code] + 1;
            end

            if (dut.seg_transfer && dut.input_conflict) begin
                if (dut.allocate_slot) begin
                    fail("slot conflict unexpectedly allocated a slot");
                end
                cov_slot_conflict = cov_slot_conflict + 1;
            end
            if (dut.payload_transfer && dut.payload_bad) begin
                if (!dut.payload_store_reg || current_payload_bad_kind == 0) begin
                    fail("payload_bad was not on the independent allocated-slot path");
                end
                cov_payload_bad = cov_payload_bad + 1;
                case (current_payload_bad_kind)
                    1: cov_payload_sparse = cov_payload_sparse + 1;
                    2: cov_payload_zero = cov_payload_zero + 1;
                    3: cov_payload_length = cov_payload_length + 1;
                    4: cov_payload_tlast = cov_payload_tlast + 1;
                    5: begin
                        if (!(dut.release_valid_reg && !dut.release_ok)) begin
                            fail("payload_bad/release dual-error event lost its release error");
                        end
                    end
                    default: fail("unknown payload_bad coverage kind");
                endcase
            end

            if (m_payload_write && m_payload_write_ready) begin
                case (m_payload_keep)
                    8'h03: cov_keep_2 = cov_keep_2 + 1;
                    8'h0f: cov_keep_4 = cov_keep_4 + 1;
                    8'h3f: cov_keep_6 = cov_keep_6 + 1;
                    8'h7f: cov_keep_7 = cov_keep_7 + 1;
                    default: begin end
                endcase
            end
            if (cfg_rcv_wnd != 0 && queued_count >= cfg_rcv_wnd && rcv_wnd == 0) begin
                cov_window_zero = cov_window_zero + 1;
            end
            if (dut.state_reg == STATE_CLASSIFY && cfg_rcv_nxt_valid) begin
                cov_classify_preempt = cov_classify_preempt + 1;
            end
            if (dut.state_reg == STATE_CLASSIFY && dut.packet_rollback) begin
                cov_classify_rollback = cov_classify_rollback + 1;
            end
            if (dut.state_reg == STATE_EXECUTE && dut.release_ok &&
                dut.release_slot_reg == dut.input_slot) begin
                cov_execute_release = cov_execute_release + 1;
            end
            if (dut.state_reg == STATE_EXECUTE && !s_seg_valid &&
                (dut.input_ack_blocked ||
                 (dut.input_in_window && pending_count == PENDING_DEPTH))) begin
                cov_blocked_exit = cov_blocked_exit + 1;
            end
            if (dut.seg_transfer && dut.input_old) begin
                cov_old_segment = cov_old_segment + 1;
            end
            if (dut.seg_transfer && dut.input_outside) begin
                cov_outside_segment = cov_outside_segment + 1;
            end
            if (dut.seg_transfer && dut.input_in_window && dut.input_duplicate) begin
                cov_inwindow_duplicate = cov_inwindow_duplicate + 1;
            end
            if (dut.seg_transfer && !dut.input_conflict && dut.input_oversize) begin
                cov_oversize = cov_oversize + 1;
            end
            if (dut.state_reg == STATE_ABORT && dut.rollback_slot &&
                dut.cleanup_index + 1'b1 != pending_count) begin
                cov_multi_abort_advance = cov_multi_abort_advance + 1;
            end
            if (dut.state_reg == STATE_EXECUTE && s_seg_valid && !dut.seg_transfer &&
                packet_done && packet_error && dut.packet_active_reg && pending_count != 0) begin
                cov_execute_abort_request = cov_execute_abort_request + 1;
            end
            if (monitor_prev_state == STATE_EXECUTE && dut.state_reg == STATE_ABORT) begin
                cov_execute_abort_transition = cov_execute_abort_transition + 1;
            end
            if (dut.seg_transfer && (dut.input_conflict || dut.input_oversize) &&
                dut.release_valid_reg && !dut.release_ok &&
                !(dut.payload_transfer && dut.payload_bad)) begin
                cov_dual_segment_release = cov_dual_segment_release + 1;
            end
            if (dut.payload_transfer && dut.payload_bad &&
                dut.release_valid_reg && !dut.release_ok &&
                !(dut.seg_transfer && (dut.input_conflict || dut.input_oversize))) begin
                cov_dual_payload_release = cov_dual_payload_release + 1;
            end
            if (dut.rollback_slot && dut.release_ok && !dut.allocate_slot) begin
                cov_rollback_release = cov_rollback_release + 1;
            end
            if (dut.seg_transfer && dut.payload_transfer) begin
                fail("EXECUTE segment transfer and IDLE payload transfer overlapped");
            end

            if (release_valid && dut.allocate_slot && release_slot == dut.input_slot) begin
                cov_release_allocate = cov_release_allocate + 1;
            end
            if (release_valid && dut.state_reg == STATE_COMMIT && dut.cleanup_advance &&
                release_slot == dut.cleanup_slot) begin
                cov_release_commit = cov_release_commit + 1;
            end
            if (release_valid && dut.state_reg == STATE_ABORT && dut.rollback_slot &&
                release_slot == dut.cleanup_slot) begin
                cov_release_abort = cov_release_abort + 1;
            end
            if (release_valid && m_seg_valid && m_seg_ready && release_slot == m_seg_slot) begin
                cov_release_delivery = cov_release_delivery + 1;
            end
            if (release_valid && dut.release_ok && release_slot == dut.release_slot_reg) begin
                cov_release_release = cov_release_release + 1;
            end
            if (dut.release_ok) begin
                cov_release_complete = cov_release_complete + 1;
            end
            if (dut.release_valid_reg && !dut.release_ok) begin
                cov_error_release = cov_error_release + 1;
            end
            monitor_prev_state = dut.state_reg;
        end
    end

    task automatic reset_dut;
        begin
            @(negedge clk);
            rst = 1;
            cfg_rcv_wnd = 16'd32;
            cfg_rcv_nxt_valid = 0;
            cfg_rcv_nxt = 0;
            s_seg_valid = 0;
            s_seg_frg = 0;
            s_seg_ts = 0;
            s_seg_sn = 0;
            s_seg_len = 0;
            s_payload_axis_tdata = 0;
            s_payload_axis_tkeep = 0;
            s_payload_axis_tvalid = 0;
            s_payload_axis_tlast = 0;
            m_payload_write_ready = 1;
            packet_done = 0;
            packet_error = 0;
            m_ack_ready = 1;
            m_seg_ready = 1;
            release_valid = 0;
            release_slot = 0;
            current_payload_bad_kind = 0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst = 0;
            expected_ack_count = 0;
            actual_ack_count = 0;
            expected_write_count = 0;
            actual_write_count = 0;
            expected_seg_count = 0;
            actual_seg_count = 0;
            check_that(rcv_nxt == 0, "reset did not clear rcv_nxt");
            check_that(slot_count == 0 && queued_count == 0 && pending_count == 0,
                       "reset did not clear slot/queue/pending counts");
        end
    endtask

    task automatic wait_not_busy;
        integer timeout;
        begin
            for (timeout = 0; timeout < 300 && busy; timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(!busy, "timeout waiting for busy to clear");
        end
    endtask

    task automatic wait_observations;
        integer timeout;
        begin
            for (timeout = 0; timeout < 300 && !observations_done(); timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(observations_done(), $sformatf(
                "observation timeout ack=%0d/%0d write=%0d/%0d seg=%0d/%0d",
                actual_ack_count, expected_ack_count, actual_write_count,
                expected_write_count, actual_seg_count, expected_seg_count));
            repeat (2) @(negedge clk);
            check_that(observations_done(), "extra output arrived after expected observations");
        end
    endtask

    task automatic wait_error_total(input integer code, input integer target);
        integer timeout;
        begin
            for (timeout = 0; timeout < 100 && error_hist[code] < target;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(error_hist[code] == target, $sformatf(
                "error code %0d count expected=%0d actual=%0d",
                code, target, error_hist[code]));
        end
    endtask

    task automatic check_empty;
        begin
            wait_not_busy();
            check_that(slot_count == 0 && queued_count == 0 && pending_count == 0,
                       "resource count leak after scenario");
            check_that(slot_allocated == {RCV_SLOTS{1'b0}}, "allocated slot leaked");
            check_that(ack_count == 0 && !m_ack_valid, "ACK leaked after scenario");
        end
    endtask

    task automatic finish_packet(input logic abort_packet);
        begin
            @(negedge clk);
            check_that(packet_ready, "packet_done asserted while packet_ready was low");
            packet_done = 1;
            packet_error = abort_packet;
            @(posedge clk);
            @(negedge clk);
            packet_done = 0;
            packet_error = 0;
            wait_not_busy();
        end
    endtask

    task automatic send_segment(
        input logic [31:0] sn,
        input logic [7:0] frg,
        input logic [31:0] ts,
        input logic [31:0] length,
        input logic [7:0] seed,
        input integer mode
    );
        integer accepted;
        integer timeout;
        integer offset;
        integer beat;
        integer byte_count;
        logic [7:0] keep;
        logic last;
        begin
            @(negedge clk);
            s_seg_sn = sn;
            s_seg_frg = frg;
            s_seg_ts = ts;
            s_seg_len = length;
            s_seg_valid = 1;
            accepted = 0;
            for (timeout = 0; timeout < 200 && !accepted; timeout = timeout + 1) begin
                @(posedge clk);
                if (s_seg_ready === 1'b1) begin
                    accepted = 1;
                end
                check_that(!s_seg_overflow, "unexpected segment resource overflow");
            end
            check_that(accepted, "segment header handshake timeout");
            @(negedge clk);
            s_seg_valid = 0;

            offset = 0;
            for (beat = 0; beat < 16 && offset < length; beat = beat + 1) begin
                if (mode == 0 || mode == 5) begin
                    byte_count = length - offset;
                    if (byte_count > 8) begin
                        byte_count = 8;
                    end
                    keep = contiguous_keep(byte_count);
                    last = offset + byte_count == length;
                end else begin
                    byte_count = length;
                    last = 1;
                    case (mode)
                        1: keep = 8'h05;
                        2: keep = 8'h00;
                        3: keep = 8'h0f;
                        4: keep = 8'hff;
                        default: fail("invalid payload injection mode");
                    endcase
                end
                if (mode == 0) begin
                    expect_write(sn, offset, byte_count, seed, last);
                end else if (mode >= 1 && mode <= 4) begin
                    expect_injected_write(sn, seed, keep, last);
                end
                s_payload_axis_tdata = pattern_data(seed, offset);
                s_payload_axis_tkeep = keep;
                s_payload_axis_tlast = last;
                s_payload_axis_tvalid = 1;
                accepted = 0;
                for (timeout = 0; timeout < 200 && !accepted; timeout = timeout + 1) begin
                    @(posedge clk);
                    if (s_payload_axis_tready === 1'b1) begin
                        accepted = 1;
                    end
                end
                check_that(accepted, "payload beat handshake timeout");
                @(negedge clk);
                offset = offset + byte_count;
            end
            check_that(offset >= length, "payload beat loop exceeded its bound");
            s_payload_axis_tvalid = 0;
            s_payload_axis_tlast = 0;
            s_payload_axis_tkeep = 0;
            s_payload_axis_tdata = 0;
        end
    endtask

    task automatic release_app_slot(input logic [SLOT_W-1:0] slot);
        begin
            @(negedge clk);
            release_slot = slot;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            @(posedge clk);
            @(negedge clk);
        end
    endtask

    task automatic load_rcv_nxt(input logic [31:0] value);
        integer timeout;
        begin
            for (timeout = 0; timeout < 100 && !config_ready; timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(config_ready, "config_ready timeout");
            @(negedge clk);
            cfg_rcv_nxt = value;
            cfg_rcv_nxt_valid = 1;
            @(posedge clk);
            @(negedge clk);
            cfg_rcv_nxt_valid = 0;
            check_that(rcv_nxt === value, "cfg_rcv_nxt load mismatch");
        end
    endtask

    task automatic test_slot_conflict;
        integer old_acks;
        integer old_writes;
        integer old_segments;
        begin
            current_case = "occupied_slot_conflict_abort_recovery";
            reset_dut();
            expect_ack(32'd1, 32'h101);
            send_segment(32'd1, 0, 32'h101, 4, 8'h10, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 0 && rcv_nxt == 0, "out-of-order setup delivered early");
            check_that(slot_count == 1 && slot_allocated == 16'h0002,
                       "setup did not leave exactly slot 1 allocated");
            check_that(dut.slot_state[1] == SLOT_READY && dut.slot_sn[1] == 1,
                       "setup slot is not READY with SN 1");

            old_acks = actual_ack_count;
            old_writes = actual_write_count;
            old_segments = actual_seg_count;
            send_segment(32'd17, 0, 32'hdead0011, 4, 8'he1, 5);
            check_that(cov_slot_conflict == 1, "same-slot different-SN conflict was not reached");
            finish_packet(0);
            wait_error_total(2, 1);
            repeat (4) @(negedge clk);
            check_that(actual_ack_count == old_acks && ack_count == 0,
                       "conflicted segment leaked an ACK");
            check_that(actual_write_count == old_writes,
                       "conflicted payload reached the payload RAM");
            check_that(actual_seg_count == old_segments && !m_seg_valid,
                       "conflicted segment produced a delivery");
            check_that(slot_count == 1 && slot_allocated == 16'h0002 &&
                       dut.slot_state[1] == SLOT_READY && dut.slot_sn[1] == 1,
                       "conflict damaged or duplicated the occupied slot");
            check_that(pending_count == 0 && rcv_nxt == 0,
                       "conflict left pending state or advanced rcv_nxt");
            check_that(stat_abort_count == 1 && stat_error_count == 1 &&
                       stat_commit_count == 1, "conflict abort statistics are incorrect");

            expect_ack(32'd0, 32'h100);
            expect_segment(32'd0, 0, 5);
            expect_segment(32'd1, 0, 4);
            send_segment(32'd0, 0, 32'h100, 5, 8'h20, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 2 && rcv_nxt == 2 && queued_count == 2,
                       "good packet did not recover in-order delivery");
            check_that(stat_commit_count == 2 && stat_abort_count == 1,
                       "recovery commit/abort statistics are incorrect");
            release_app_slot(actual_seg_slot[0]);
            release_app_slot(actual_seg_slot[1]);
            check_empty();
            check_that(error_hist[2] == 1 && error_hist[3] == 0 && error_hist[4] == 0,
                       "conflict scenario emitted an unexpected error code");
            cov_slot_conflict_recovery = cov_slot_conflict_recovery + 1;
        end
    endtask

    task automatic test_payload_faults;
        integer index;
        integer mode;
        logic [31:0] sn;
        logic [31:0] length;
        begin
            current_case = "independent_payload_bad_abort_recovery";
            reset_dut();
            for (index = 0; index < 4; index = index + 1) begin
                sn = index;
                mode = index + 1;
                length = mode == 4 ? 9 : 3;
                current_payload_bad_kind = mode;
                send_segment(sn, 0, 32'hdead0200 + index, length, 8'h40 + index, mode);
                current_payload_bad_kind = 0;
                finish_packet(0);
                wait_error_total(3, index + 1);
                repeat (3) @(negedge clk);
                check_that(actual_ack_count == index && actual_seg_count == index &&
                           actual_write_count == 2 * index + 1,
                           "payload_bad packet leaked ACK/delivery or missed its checked RAM write");
                check_that(slot_count == 0 && pending_count == 0 && ack_count == 0 &&
                           !m_seg_valid && rcv_nxt == index,
                           "payload_bad abort did not restore the pre-packet state");
                check_that(stat_abort_count == index + 1 && stat_commit_count == index &&
                           stat_error_count == index + 1,
                           "payload_bad abort statistics are incorrect");

                expect_ack(sn, 32'h200 + index);
                expect_segment(sn, 0, 3);
                send_segment(sn, 0, 32'h200 + index, 3, 8'h60 + index, 0);
                finish_packet(0);
                wait_observations();
                check_that(actual_seg_count == index + 1 && rcv_nxt == index + 1 &&
                           queued_count == 1 && slot_count == 1,
                           "good packet did not recover after payload_bad");
                release_app_slot(actual_seg_slot[index]);
                check_empty();
                cov_payload_recovery = cov_payload_recovery + 1;
            end
            check_that(cov_payload_bad == 4 && cov_payload_sparse == 1 &&
                       cov_payload_zero == 1 && cov_payload_length == 1 &&
                       cov_payload_tlast == 1,
                       "payload_bad subevent coverage is incomplete");
            check_that(error_hist[3] == 4 && error_hist[2] == 1 && error_hist[4] == 0,
                       "payload scenario emitted an unexpected error code");
        end
    endtask

    task automatic test_backpressure;
        integer timeout;
        integer stall_snapshot;
        begin
            current_case = "ready_segment_backpressure_then_delivery";
            reset_dut();
            m_seg_ready = 0;
            expect_ack(0, 32'h300);
            expect_segment(0, 8'h2a, 9);
            send_segment(0, 8'h2a, 32'h300, 9, 8'h70, 0);
            finish_packet(0);
            for (timeout = 0; timeout < 100 && !m_seg_valid; timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(m_seg_valid && m_seg_sn == 0 && m_seg_slot == 0 &&
                       m_seg_frg == 8'h2a && m_seg_len == 9,
                       "committed segment was not presented under backpressure");
            stall_snapshot = cov_seg_stall_cycles;
            repeat (5) begin
                @(negedge clk);
                check_that(m_seg_valid && !m_seg_ready && actual_seg_count == 0,
                           "backpressured segment transferred or disappeared");
                check_that(rcv_nxt == 0 && queued_count == 0 && slot_count == 1 &&
                           dut.slot_state[0] == SLOT_READY,
                           "backpressure advanced delivery or changed READY state");
            end
            check_that(cov_seg_stall_cycles >= stall_snapshot + 4,
                       "m_seg backpressure event coverage did not advance");
            check_that(actual_ack_count == 1 && actual_write_count == 2,
                       "commit side effects were incorrect before delivery");
            @(negedge clk);
            m_seg_ready = 1;
            wait_observations();
            check_that(actual_seg_count == 1 && rcv_nxt == 1 && queued_count == 1 &&
                       slot_count == 1 && dut.slot_state[0] == SLOT_APP,
                       "released backpressure did not deliver exactly one APP slot");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
            cov_backpressure_delivery = cov_backpressure_delivery + 1;
        end
    endtask

    task automatic test_release_allocate_bypass;
        integer before_errors;
        integer before_coverage;
        integer timeout;
        begin
            current_case = "release_valid_allocate_same_cycle";
            reset_dut();
            before_errors = error_hist[4];
            before_coverage = cov_release_allocate;
            expect_ack(0, 32'h400);
            expect_segment(0, 0, 0);
            @(negedge clk);
            s_seg_sn = 0;
            s_seg_frg = 0;
            s_seg_ts = 32'h400;
            s_seg_len = 0;
            s_seg_valid = 1;
            for (timeout = 0; timeout < 100 && dut.state_reg != STATE_EXECUTE;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(dut.state_reg == STATE_EXECUTE && s_seg_ready,
                       "allocate bypass target did not reach EXECUTE ready");
            release_slot = 0;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            s_seg_valid = 0;
            release_valid = 0;
            check_that(cov_release_allocate == before_coverage + 1,
                       "release_valid did not coincide with allocate_slot");
            check_that(dut.release_valid_reg && dut.release_state_reg == SLOT_PENDING,
                       "allocate bypass did not snapshot SLOT_PENDING");
            finish_packet(0);
            wait_error_total(4, before_errors + 1);
            wait_observations();
            check_that(stat_error_count == 1 && stat_abort_count == 0,
                       "PENDING release did not produce only ERROR_RELEASE");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
        end
    endtask

    task automatic test_release_commit_bypass;
        integer before_errors;
        integer before_coverage;
        begin
            current_case = "release_valid_commit_same_cycle";
            reset_dut();
            before_errors = error_hist[4];
            before_coverage = cov_release_commit;
            expect_ack(0, 32'h410);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h410, 0, 0, 0);
            @(negedge clk);
            check_that(packet_ready, "commit setup packet was not ready");
            packet_done = 1;
            @(posedge clk);
            @(negedge clk);
            packet_done = 0;
            check_that(dut.state_reg == STATE_COMMIT && dut.cleanup_advance &&
                       dut.cleanup_slot == 0, "commit bypass target was not reached");
            release_slot = 0;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(cov_release_commit == before_coverage + 1,
                       "release_valid did not coincide with commit cleanup");
            check_that(dut.release_valid_reg && dut.release_state_reg == SLOT_READY,
                       "commit bypass did not snapshot SLOT_READY");
            wait_error_total(4, before_errors + 1);
            wait_not_busy();
            wait_observations();
            check_that(stat_commit_count == 1 && stat_abort_count == 0 &&
                       stat_error_count == 1, "commit bypass changed packet statistics");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
        end
    endtask

    task automatic test_release_abort_bypass;
        integer before_errors;
        integer before_coverage;
        begin
            current_case = "release_valid_abort_same_cycle";
            reset_dut();
            before_errors = error_hist[4];
            before_coverage = cov_release_abort;
            send_segment(0, 0, 32'h420, 3, 8'h81, 0);
            @(negedge clk);
            check_that(packet_ready, "abort setup packet was not ready");
            packet_done = 1;
            packet_error = 1;
            @(posedge clk);
            @(negedge clk);
            packet_done = 0;
            packet_error = 0;
            check_that(dut.state_reg == STATE_ABORT && dut.rollback_slot &&
                       dut.cleanup_slot == 0, "abort bypass target was not reached");
            release_slot = 0;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(cov_release_abort == before_coverage + 1,
                       "release_valid did not coincide with abort rollback");
            check_that(dut.release_valid_reg && dut.release_state_reg == 0,
                       "abort bypass did not snapshot SLOT_FREE");
            wait_error_total(4, before_errors + 1);
            wait_not_busy();
            repeat (3) @(negedge clk);
            check_that(actual_ack_count == 0 && actual_seg_count == 0 &&
                       actual_write_count == 1, "abort bypass leaked packet side effects");
            check_that(stat_abort_count == 1 && stat_commit_count == 0 &&
                       stat_error_count == 1, "abort bypass statistics are incorrect");
            check_empty();
        end
    endtask

    task automatic test_release_delivery_bypass;
        integer timeout;
        integer before_errors;
        integer before_coverage;
        begin
            current_case = "release_valid_delivery_slot_app_same_cycle";
            reset_dut();
            before_errors = error_hist[4];
            before_coverage = cov_release_delivery;
            m_seg_ready = 0;
            expect_ack(0, 32'h430);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h430, 0, 0, 0);
            finish_packet(0);
            for (timeout = 0; timeout < 100 && !m_seg_valid; timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(m_seg_valid && m_seg_slot == 0, "delivery bypass target was not presented");
            @(negedge clk);
            m_seg_ready = 1;
            release_slot = m_seg_slot;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(cov_release_delivery == before_coverage + 1,
                       "release_valid did not coincide with delivery");
            check_that(dut.release_valid_reg && dut.release_state_reg == SLOT_APP,
                       "delivery bypass did not snapshot SLOT_APP");
            check_that(dut.slot_state[0] == SLOT_APP && rcv_nxt == 1 && queued_count == 1,
                       "delivery did not create the expected APP slot");
            cov_slot_app_bypass = cov_slot_app_bypass + 1;
            @(posedge clk);
            @(negedge clk);
            check_that(slot_count == 0 && queued_count == 0 && slot_allocated == 0,
                       "SLOT_APP release did not complete on the following cycle");
            wait_observations();
            check_that(error_hist[4] == before_errors && stat_error_count == 0,
                       "legal delivery/SLOT_APP bypass raised ERROR_RELEASE");
            check_empty();
        end
    endtask

    task automatic test_release_completion_bypass;
        integer before_errors;
        integer before_coverage;
        begin
            current_case = "release_valid_release_complete_same_cycle";
            reset_dut();
            before_errors = error_hist[4];
            before_coverage = cov_release_release;
            expect_ack(0, 32'h440);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h440, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(dut.slot_state[0] == SLOT_APP && queued_count == 1,
                       "release-completion setup did not create an APP slot");
            @(negedge clk);
            release_slot = 0;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.release_valid_reg && dut.release_state_reg == SLOT_APP,
                       "first release did not snapshot APP");
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(cov_release_release == before_coverage + 1,
                       "release_valid did not coincide with release completion");
            check_that(dut.release_valid_reg && dut.release_state_reg == 0,
                       "release-completion bypass did not snapshot FREE");
            wait_error_total(4, before_errors + 1);
            check_that(stat_error_count == 1 && queued_count == 0 && slot_count == 0,
                       "back-to-back release did not produce exactly one error and one free");
            check_empty();
        end
    endtask

    task automatic test_wraparound;
        begin
            current_case = "rcv_nxt_load_and_wraparound_delivery";
            reset_dut();
            load_rcv_nxt(32'hfffffffe);
            expect_ack(32'hfffffffe, 32'h500);
            expect_segment(32'hfffffffe, 0, 5);
            expect_ack(32'hffffffff, 32'h501);
            expect_segment(32'hffffffff, 0, 3);
            expect_ack(0, 32'h502);
            expect_segment(0, 0, 0);
            send_segment(32'hfffffffe, 0, 32'h500, 5, 8'h90, 0);
            send_segment(32'hffffffff, 0, 32'h501, 3, 8'ha0, 0);
            send_segment(0, 0, 32'h502, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 3 && rcv_nxt == 1 && queued_count == 3,
                       "wraparound delivery order or final rcv_nxt is incorrect");
            check_that(actual_seg_slot[0] == 14 && actual_seg_slot[1] == 15 &&
                       actual_seg_slot[2] == 0, "wraparound slot mapping is incorrect");
            release_app_slot(actual_seg_slot[0]);
            release_app_slot(actual_seg_slot[1]);
            release_app_slot(actual_seg_slot[2]);
            check_empty();
            check_that(stat_commit_count == 1 && stat_abort_count == 0 &&
                       stat_error_count == 0, "wraparound packet statistics are incorrect");
            cov_wrap_delivery = cov_wrap_delivery + 1;
        end
    endtask

    task automatic test_illegal_release;
        integer before_errors;
        begin
            current_case = "illegal_free_slot_release_error4";
            reset_dut();
            before_errors = error_hist[4];
            @(negedge clk);
            release_slot = 7;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            wait_error_total(4, before_errors + 1);
            repeat (3) @(negedge clk);
            check_that(stat_error_count == 1 && stat_abort_count == 0 &&
                       stat_commit_count == 0, "illegal FREE release statistics are incorrect");
            check_that(actual_ack_count == 0 && actual_write_count == 0 &&
                       actual_seg_count == 0 && slot_count == 0 && queued_count == 0,
                       "illegal FREE release caused a protocol side effect");
            cov_illegal_free_release = cov_illegal_free_release + 1;

            expect_ack(0, 32'h600);
            expect_segment(0, 0, 3);
            send_segment(0, 0, 32'h600, 3, 8'hb0, 0);
            finish_packet(0);
            wait_observations();
            check_that(rcv_nxt == 1 && actual_seg_count == 1,
                       "good packet did not recover after illegal release");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
        end
    endtask

    task automatic test_short_payload_lengths;
        integer index;
        integer length;
        integer before_keep_2;
        integer before_keep_4;
        integer before_keep_6;
        integer before_keep_7;
        begin
            current_case = "short_payload_keep_lengths_2_4_6_7";
            reset_dut();
            before_keep_2 = cov_keep_2;
            before_keep_4 = cov_keep_4;
            before_keep_6 = cov_keep_6;
            before_keep_7 = cov_keep_7;
            for (index = 0; index < 4; index = index + 1) begin
                case (index)
                    0: length = 2;
                    1: length = 4;
                    2: length = 6;
                    default: length = 7;
                endcase
                expect_ack(index, 32'h700 + index);
                expect_segment(index, 0, length);
                send_segment(index, 0, 32'h700 + index, length,
                             8'hc0 + index * 8, 0);
            end
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 4 && rcv_nxt == 4 && queued_count == 4,
                       "short payload packet did not deliver all four segments");
            check_that(cov_keep_2 == before_keep_2 + 1 &&
                       cov_keep_4 == before_keep_4 + 1 &&
                       cov_keep_6 == before_keep_6 + 1 &&
                       cov_keep_7 == before_keep_7 + 1,
                       "short contiguous tkeep coverage did not advance exactly once each");
            for (index = 0; index < 4; index = index + 1) begin
                release_app_slot(actual_seg_slot[index]);
            end
            check_empty();
            check_that(stat_commit_count == 1 && stat_abort_count == 0 &&
                       stat_error_count == 0, "short payload packet statistics are incorrect");
        end
    endtask

    task automatic test_window_credit_zero;
        integer before_coverage;
        begin
            current_case = "queued_count_equals_window_rcv_wnd_zero";
            reset_dut();
            before_coverage = cov_window_zero;
            cfg_rcv_wnd = 2;
            expect_ack(0, 32'h710);
            expect_segment(0, 0, 0);
            expect_ack(1, 32'h711);
            expect_segment(1, 0, 0);
            send_segment(0, 0, 32'h710, 0, 0, 0);
            send_segment(1, 0, 32'h711, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 2 && queued_count == 2 &&
                       slot_count == 2 && rcv_nxt == 2 && rcv_wnd == 0,
                       "two delivered APP slots did not exhaust advertised window credit");
            check_that(cov_window_zero > before_coverage,
                       "rcv_wnd=0 coverage event was not observed");

            expect_ack(2, 32'h712);
            expect_segment(2, 0, 0);
            send_segment(2, 0, 32'h712, 0, 0, 0);
            finish_packet(0);
            check_that(actual_ack_count == 3 && actual_seg_count == 2 &&
                       queued_count == 2 && slot_count == 3 && rcv_nxt == 2 &&
                       rcv_wnd == 0 && !m_seg_valid,
                       "READY segment bypassed full application window credit");
            release_app_slot(actual_seg_slot[0]);
            wait_observations();
            check_that(actual_seg_count == 3 && queued_count == 2 &&
                       slot_count == 2 && rcv_nxt == 3 && rcv_wnd == 0,
                       "one release did not admit exactly one blocked delivery");
            release_app_slot(actual_seg_slot[1]);
            release_app_slot(actual_seg_slot[2]);
            check_empty();
            check_that(stat_commit_count == 2 && stat_abort_count == 0 &&
                       stat_error_count == 0, "window-credit scenario statistics are incorrect");
        end
    endtask

    task automatic test_classify_preemption;
        integer before_coverage;
        begin
            current_case = "classify_cfg_rcv_nxt_preemption_then_retry";
            reset_dut();
            before_coverage = cov_classify_preempt;
            @(negedge clk);
            s_seg_sn = 0;
            s_seg_frg = 0;
            s_seg_ts = 32'h720;
            s_seg_len = 0;
            s_seg_valid = 1;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_CLASSIFY,
                       "header did not reach CLASSIFY before preemption");
            cfg_rcv_nxt = 32'h55;
            cfg_rcv_nxt_valid = 1;
            @(posedge clk);
            @(negedge clk);
            cfg_rcv_nxt_valid = 0;
            s_seg_valid = 0;
            check_that(dut.state_reg == 0 && cov_classify_preempt == before_coverage + 1,
                       "cfg_rcv_nxt did not preempt CLASSIFY");
            check_that(rcv_nxt == 0 && actual_ack_count == 0 &&
                       actual_seg_count == 0 && slot_count == 0 && pending_count == 0,
                       "preempted header loaded config or caused a side effect");

            expect_ack(0, 32'h721);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h721, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(rcv_nxt == 1 && actual_seg_count == 1,
                       "good header did not recover after CLASSIFY preemption");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
        end
    endtask

    task automatic test_execute_release_reuse;
        integer before_coverage;
        integer before_errors;
        integer old_acks;
        integer old_segments;
        begin
            current_case = "execute_release_ok_clears_taken_then_reuse";
            reset_dut();
            before_coverage = cov_execute_release;
            before_errors = error_hist[4];
            expect_ack(0, 32'h730);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h730, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(dut.slot_state[0] == SLOT_APP && queued_count == 1,
                       "EXECUTE release setup did not create an APP slot");
            old_acks = actual_ack_count;
            old_segments = actual_seg_count;

            @(negedge clk);
            s_seg_sn = 16;
            s_seg_frg = 0;
            s_seg_ts = 32'h731;
            s_seg_len = 0;
            s_seg_valid = 1;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_CLASSIFY,
                       "reuse header did not reach CLASSIFY");
            release_slot = 0;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(dut.state_reg == STATE_EXECUTE && dut.release_ok &&
                       !s_seg_ready && dut.input_taken_reg,
                       "release_ok did not block EXECUTE on the taken slot");
            @(posedge clk);
            @(negedge clk);
            check_that(cov_execute_release == before_coverage + 1,
                       "EXECUTE release bypass coverage did not advance");
            check_that(!dut.input_duplicate_reg && !dut.input_taken_reg && s_seg_ready &&
                       slot_count == 0 && queued_count == 0,
                       "EXECUTE release did not free and clear the old slot snapshot");
            @(posedge clk);
            @(negedge clk);
            s_seg_valid = 0;
            check_that(pending_count == 1 && slot_count == 1 && dut.slot_sn[0] == 16,
                       "released slot was not reallocated to the new SN");
            finish_packet(1);
            repeat (3) @(negedge clk);
            check_that(actual_ack_count == old_acks && actual_seg_count == old_segments &&
                       pending_count == 0 && slot_count == 0,
                       "aborted reused slot leaked ACK, delivery, or allocation");
            check_that(error_hist[4] == before_errors && stat_error_count == 0,
                       "legal EXECUTE release raised ERROR_RELEASE");

            expect_ack(1, 32'h732);
            expect_segment(1, 0, 0);
            send_segment(1, 0, 32'h732, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(rcv_nxt == 2 && actual_seg_count == old_segments + 1,
                       "good packet did not recover after EXECUTE slot reuse");
            release_app_slot(actual_seg_slot[old_segments]);
            check_empty();
        end
    endtask

    task automatic test_blocked_no_valid_exit;
        integer index;
        integer before_coverage;
        begin
            current_case = "execute_pending_full_no_valid_exit";
            reset_dut();
            before_coverage = cov_blocked_exit;
            for (index = 0; index < PENDING_DEPTH; index = index + 1) begin
                expect_ack(index, 32'h740 + index);
                expect_segment(index, 0, 0);
                send_segment(index, 0, 32'h740 + index, 0, 0, 0);
            end
            check_that(pending_count == PENDING_DEPTH && actual_ack_count == 0 &&
                       actual_seg_count == 0, "pending-full setup did not fill the datagram");
            @(negedge clk);
            s_seg_sn = PENDING_DEPTH;
            s_seg_frg = 0;
            s_seg_ts = 32'h7f0;
            s_seg_len = 0;
            s_seg_valid = 1;
            @(posedge clk);
            @(negedge clk);
            s_seg_valid = 0;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_EXECUTE && dut.input_pending_blocked &&
                       !s_seg_ready && !s_seg_overflow,
                       "blocked no-valid header did not reach EXECUTE cleanly");
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == 0 && cov_blocked_exit == before_coverage + 1 &&
                       pending_count == PENDING_DEPTH,
                       "blocked EXECUTE did not return to IDLE without a transfer");
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == PENDING_DEPTH && rcv_nxt == PENDING_DEPTH,
                       "pending-full good packet did not commit its original segments");
            for (index = 0; index < PENDING_DEPTH; index = index + 1) begin
                release_app_slot(actual_seg_slot[index]);
            end
            check_empty();
            check_that(stat_commit_count == 1 && stat_abort_count == 0 &&
                       stat_error_count == 0, "blocked no-valid scenario statistics are incorrect");
        end
    endtask

    task automatic test_special_statistics;
        begin
            current_case = "old_outside_duplicate_statistics_and_recovery";
            reset_dut();
            expect_ack(1, 32'h750);
            send_segment(1, 0, 32'h750, 2, 8'hd0, 0);
            finish_packet(0);
            wait_observations();
            check_that(slot_count == 1 && actual_seg_count == 0,
                       "out-of-order statistics setup did not retain SN 1");

            expect_ack(1, 32'h751);
            send_segment(1, 0, 32'h751, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(stat_duplicate_count == 1 && stat_old_count == 0 &&
                       stat_outside_count == 0 && slot_count == 1,
                       "in-window duplicate statistics are incorrect");

            send_segment(32, 0, 32'h752, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(stat_outside_count == 1 && actual_ack_count == 2 &&
                       slot_count == 1, "outside-window segment caused an ACK or wrong statistic");

            expect_ack(0, 32'h753);
            expect_segment(0, 0, 2);
            expect_segment(1, 0, 2);
            send_segment(0, 0, 32'h753, 2, 8'he0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 2 && rcv_nxt == 2,
                       "gap fill did not deliver the duplicate-test setup");
            release_app_slot(actual_seg_slot[0]);
            release_app_slot(actual_seg_slot[1]);

            expect_ack(0, 32'h754);
            send_segment(0, 0, 32'h754, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(stat_old_count == 1 && stat_duplicate_count == 2 &&
                       actual_seg_count == 2 && slot_count == 0,
                       "old duplicate did not increment old and duplicate statistics");
            check_that(cov_old_segment == 1 && cov_outside_segment == 1 &&
                       cov_inwindow_duplicate == 1,
                       "old/outside/in-window duplicate event coverage is incomplete");

            expect_ack(2, 32'h755);
            expect_segment(2, 0, 0);
            send_segment(2, 0, 32'h755, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 3 && rcv_nxt == 3,
                       "good packet did not recover after special statistics");
            release_app_slot(actual_seg_slot[2]);
            check_empty();
            check_that(stat_commit_count == 6 && stat_abort_count == 0 &&
                       stat_error_count == 0, "special statistics scenario changed error counts");
        end
    endtask

    task automatic test_oversize_recovery;
        integer before_errors;
        integer before_coverage;
        begin
            current_case = "oversize_error_length_abort_and_recovery";
            reset_dut();
            before_errors = error_hist[1];
            before_coverage = cov_oversize;
            send_segment(0, 0, 32'h760, MAX_PAYLOAD_BYTES + 1, 8'he1, 5);
            check_that(cov_oversize == before_coverage + 1,
                       "oversize segment did not reach ERROR_LENGTH");
            finish_packet(0);
            wait_error_total(1, before_errors + 1);
            repeat (3) @(negedge clk);
            check_that(actual_ack_count == 0 && actual_write_count == 0 &&
                       actual_seg_count == 0 && slot_count == 0 && pending_count == 0,
                       "oversize packet leaked ACK, RAM write, delivery, or slot");
            check_that(stat_abort_count == 1 && stat_commit_count == 0 &&
                       stat_error_count == 1, "oversize abort statistics are incorrect");

            expect_ack(0, 32'h761);
            expect_segment(0, 0, 3);
            send_segment(0, 0, 32'h761, 3, 8'he2, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 1 && rcv_nxt == 1,
                       "good packet did not recover after oversize abort");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
        end
    endtask

    task automatic test_classify_rollback_multi_abort;
        integer before_rollback;
        integer before_abort_advance;
        begin
            current_case = "classify_rollback_and_multi_pending_abort_cleanup";
            reset_dut();
            before_rollback = cov_classify_rollback;
            before_abort_advance = cov_multi_abort_advance;
            send_segment(0, 0, 32'h770, 0, 0, 0);
            send_segment(1, 0, 32'h771, 0, 0, 0);
            check_that(pending_count == 2 && slot_count == 2,
                       "multi-abort setup did not allocate two pending slots");
            @(negedge clk);
            s_seg_sn = 2;
            s_seg_frg = 0;
            s_seg_ts = 32'h772;
            s_seg_len = 0;
            s_seg_valid = 1;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_CLASSIFY && dut.packet_active_reg,
                       "third header did not reach active-packet CLASSIFY");
            s_seg_valid = 0;
            packet_done = 1;
            packet_error = 1;
            @(posedge clk);
            @(negedge clk);
            packet_done = 0;
            packet_error = 0;
            check_that(cov_classify_rollback == before_rollback + 1,
                       "CLASSIFY rollback branch was not reached");
            wait_not_busy();
            repeat (3) @(negedge clk);
            check_that(cov_multi_abort_advance == before_abort_advance + 1,
                       "multi-pending abort did not advance its non-final cleanup index");
            check_that(actual_ack_count == 0 && actual_write_count == 0 &&
                       actual_seg_count == 0 && slot_count == 0 && pending_count == 0,
                       "CLASSIFY rollback leaked ACK, delivery, or pending slots");
            check_that(stat_abort_count == 1 && stat_commit_count == 0 &&
                       stat_error_count == 0, "CLASSIFY rollback statistics are incorrect");

            expect_ack(0, 32'h773);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h773, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 1 && rcv_nxt == 1,
                       "good packet did not recover after CLASSIFY rollback");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
        end
    endtask

    task automatic test_execute_to_abort;
        integer before_request;
        integer before_transition;
        integer before_errors;
        begin
            current_case = "execute_push_error_commit_to_abort";
            reset_dut();
            before_request = cov_execute_abort_request;
            before_transition = cov_execute_abort_transition;
            before_errors = error_hist[0] + error_hist[1] + error_hist[2] +
                            error_hist[3] + error_hist[4] + error_hist[5] +
                            error_hist[6] + error_hist[7];

            send_segment(0, 0, 32'h775, 0, 0, 0);
            check_that(dut.state_reg == 0 && dut.packet_active_reg &&
                       pending_count == 1 && slot_count == 1 &&
                       dut.slot_state[0] == SLOT_PENDING,
                       "first PUSH did not leave one PENDING slot in the active packet");
            check_that(actual_ack_count == 0 && actual_write_count == 0 &&
                       actual_seg_count == 0 && m_ack_valid == 0,
                       "temporary first-PUSH side effects escaped before packet completion");

            @(negedge clk);
            s_seg_sn = 1;
            s_seg_frg = 0;
            s_seg_ts = 32'h776;
            s_seg_len = 4;
            s_seg_valid = 1;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_CLASSIFY && dut.packet_active_reg,
                       "second PUSH did not reach CLASSIFY in the active packet");
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_EXECUTE && s_seg_valid && s_seg_ready &&
                       dut.seg_transfer && !dut.payload_active_reg,
                       "second PUSH did not reach ready EXECUTE before error commit");
            check_that(actual_ack_count == 0 && actual_write_count == 0 &&
                       actual_seg_count == 0 && pending_count == 1,
                       "second PUSH started payload or side effects before error commit");

            packet_done = 1;
            packet_error = 1;
            #1;
            check_that(dut.state_reg == STATE_EXECUTE && !s_seg_ready &&
                       !dut.seg_transfer && dut.packet_rollback,
                       "dispatch error commit did not gate EXECUTE transfer and request rollback");
            @(posedge clk);
            @(negedge clk);
            packet_done = 0;
            packet_error = 0;
            s_seg_valid = 0;
            check_that(dut.state_reg == STATE_ABORT && dut.rollback_slot &&
                       pending_count == 1 && slot_count == 1 &&
                       cov_execute_abort_request == before_request + 1,
                       "EXECUTE error commit did not enter real ABORT cleanup");
            check_that(!dut.packet_active_reg && !dut.payload_active_reg &&
                       !dut.payload_store_reg && ack_count == 0 && !m_ack_valid,
                       "EXECUTE abort did not rewind packet/payload/ACK state");
            @(posedge clk);
            @(negedge clk);
            check_that(cov_execute_abort_transition == before_transition + 1,
                       "EXECUTE-to-ABORT transition was not observed by the state monitor");
            check_that(dut.state_reg == 0 && pending_count == 0 && slot_count == 0 &&
                       slot_allocated == 0 && queued_count == 0,
                       "ABORT cleanup left slot or queue resources allocated");
            repeat (3) @(negedge clk);
            check_that(actual_ack_count == 0 && actual_write_count == 0 &&
                       actual_seg_count == 0 && !m_ack_valid && !m_seg_valid &&
                       !m_payload_write && ack_count == 0,
                       "aborted EXECUTE PUSH leaked ACK, payload write, or delivery events");
            check_that(stat_abort_count == 1 && stat_commit_count == 0 &&
                       stat_error_count == 0 &&
                       error_hist[0] + error_hist[1] + error_hist[2] +
                       error_hist[3] + error_hist[4] + error_hist[5] +
                       error_hist[6] + error_hist[7] == before_errors,
                       "dispatch packet_error abort produced an unexpected error event");

            expect_ack(0, 32'h777);
            expect_segment(0, 0, 4);
            send_segment(0, 0, 32'h777, 4, 8'he3, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_ack_count == 1 && actual_write_count == 1 &&
                       actual_seg_count == 1 && rcv_nxt == 1,
                       "good packet did not recover after EXECUTE-to-ABORT");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
            cov_execute_abort_recovery = cov_execute_abort_recovery + 1;
        end
    endtask

    task automatic test_abort_release_slot_count;
        integer before_coverage;
        integer before_abort_advance;
        integer before_errors;
        begin
            current_case = "abort_rollback_and_app_release_slot_count_minus_two";
            reset_dut();
            before_coverage = cov_rollback_release;
            before_abort_advance = cov_multi_abort_advance;
            before_errors = error_hist[4];
            expect_ack(0, 32'h780);
            expect_segment(0, 0, 0);
            send_segment(0, 0, 32'h780, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(dut.slot_state[0] == SLOT_APP && queued_count == 1 &&
                       slot_count == 1, "rollback/release setup did not create one APP slot");
            send_segment(1, 0, 32'h781, 0, 0, 0);
            send_segment(2, 0, 32'h782, 0, 0, 0);
            check_that(pending_count == 2 && slot_count == 3,
                       "rollback/release setup did not add two pending slots");
            @(negedge clk);
            packet_done = 1;
            packet_error = 1;
            @(posedge clk);
            @(negedge clk);
            packet_done = 0;
            packet_error = 0;
            release_slot = 0;
            release_valid = 1;
            check_that(dut.state_reg == STATE_ABORT && dut.rollback_slot &&
                       dut.cleanup_slot == 1 && !dut.release_ok,
                       "first rollback cycle was not ready to register APP release");
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(dut.state_reg == STATE_ABORT && dut.cleanup_index == 1 &&
                       dut.release_valid_reg && dut.release_state_reg == SLOT_APP &&
                       slot_count == 2, "first rollback/release pipeline state is incorrect");
            @(posedge clk);
            @(negedge clk);
            check_that(cov_rollback_release == before_coverage + 1 &&
                       cov_multi_abort_advance == before_abort_advance + 1,
                       "rollback+release same-cycle coverage did not advance");
            check_that(slot_count == 0 && queued_count == 0 && pending_count == 0 &&
                       slot_allocated == 0, "rollback+release did not subtract two slots");
            check_that(error_hist[4] == before_errors && stat_error_count == 0 &&
                       stat_abort_count == 1, "legal rollback/release raised an error");
            check_that(actual_ack_count == 1 && actual_seg_count == 1 &&
                       actual_write_count == 0, "aborted pending packet leaked side effects");

            expect_ack(1, 32'h783);
            expect_segment(1, 0, 0);
            send_segment(1, 0, 32'h783, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 2 && rcv_nxt == 2,
                       "good packet did not recover after rollback+release");
            release_app_slot(actual_seg_slot[1]);
            check_empty();
        end
    endtask

    task automatic test_dual_segment_release;
        integer before_errors_2;
        integer before_errors_4;
        integer before_coverage;
        integer old_acks;
        integer old_writes;
        integer old_segments;
        begin
            current_case = "same_cycle_segment_and_release_errors";
            reset_dut();
            before_errors_2 = error_hist[2];
            before_errors_4 = error_hist[4];
            before_coverage = cov_dual_segment_release;
            expect_ack(1, 32'h790);
            send_segment(1, 0, 32'h790, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            old_acks = actual_ack_count;
            old_writes = actual_write_count;
            old_segments = actual_seg_count;
            @(negedge clk);
            s_seg_sn = 17;
            s_seg_frg = 0;
            s_seg_ts = 32'h791;
            s_seg_len = 4;
            s_seg_valid = 1;
            @(posedge clk);
            @(negedge clk);
            check_that(dut.state_reg == STATE_CLASSIFY,
                       "dual-error conflict header did not reach CLASSIFY");
            release_slot = 7;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            release_valid = 0;
            check_that(dut.state_reg == STATE_EXECUTE && dut.release_valid_reg &&
                       !dut.release_ok && s_seg_ready,
                       "dual-error header did not reach EXECUTE with an illegal release");
            @(posedge clk);
            @(negedge clk);
            s_seg_valid = 0;
            check_that(cov_dual_segment_release == before_coverage + 1,
                       "segment/release dual-error event was not counted");
            s_payload_axis_tdata = pattern_data(8'hf0, 0);
            s_payload_axis_tkeep = 8'h0f;
            s_payload_axis_tlast = 1;
            s_payload_axis_tvalid = 1;
            @(posedge clk);
            @(negedge clk);
            s_payload_axis_tvalid = 0;
            s_payload_axis_tlast = 0;
            s_payload_axis_tkeep = 0;
            s_payload_axis_tdata = 0;
            finish_packet(0);
            wait_error_total(4, before_errors_4 + 1);
            repeat (3) @(negedge clk);
            check_that(error_hist[2] == before_errors_2,
                       "release error did not take output-code priority in dual-error cycle");
            check_that(stat_error_count == 2 && stat_abort_count == 1,
                       "segment/release dual error did not increment statistics by two");
            check_that(actual_ack_count == old_acks && actual_write_count == old_writes &&
                       actual_seg_count == old_segments && slot_count == 1 &&
                       slot_allocated == 16'h0002 && pending_count == 0,
                       "dual segment/release error leaked or damaged protocol state");

            expect_ack(0, 32'h792);
            expect_segment(0, 0, 0);
            expect_segment(1, 0, 0);
            send_segment(0, 0, 32'h792, 0, 0, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == old_segments + 2 && rcv_nxt == 2,
                       "good packet did not recover after dual segment/release error");
            release_app_slot(actual_seg_slot[old_segments]);
            release_app_slot(actual_seg_slot[old_segments + 1]);
            check_empty();
            cov_slot_conflict_recovery = cov_slot_conflict_recovery + 1;
        end
    endtask

    task automatic test_dual_payload_release;
        integer before_errors_3;
        integer before_errors_4;
        integer before_coverage;
        integer timeout;
        begin
            current_case = "same_cycle_payload_and_release_errors";
            reset_dut();
            before_errors_3 = error_hist[3];
            before_errors_4 = error_hist[4];
            before_coverage = cov_dual_payload_release;
            @(negedge clk);
            s_seg_sn = 0;
            s_seg_frg = 0;
            s_seg_ts = 32'h7a0;
            s_seg_len = 3;
            s_seg_valid = 1;
            for (timeout = 0; timeout < 100 && dut.state_reg != STATE_EXECUTE;
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            check_that(dut.state_reg == STATE_EXECUTE && s_seg_ready,
                       "dual payload/release header did not reach EXECUTE");
            release_slot = 7;
            release_valid = 1;
            @(posedge clk);
            @(negedge clk);
            s_seg_valid = 0;
            release_valid = 0;
            current_payload_bad_kind = 5;
            expect_injected_write(0, 8'hf1, 8'h05, 1);
            s_payload_axis_tdata = pattern_data(8'hf1, 0);
            s_payload_axis_tkeep = 8'h05;
            s_payload_axis_tlast = 1;
            s_payload_axis_tvalid = 1;
            @(posedge clk);
            @(negedge clk);
            s_payload_axis_tvalid = 0;
            s_payload_axis_tlast = 0;
            s_payload_axis_tkeep = 0;
            s_payload_axis_tdata = 0;
            current_payload_bad_kind = 0;
            check_that(cov_dual_payload_release == before_coverage + 1,
                       "payload/release dual-error event was not counted");
            finish_packet(0);
            wait_error_total(4, before_errors_4 + 1);
            repeat (3) @(negedge clk);
            check_that(error_hist[3] == before_errors_3,
                       "release error did not take output-code priority over payload error");
            check_that(stat_error_count == 2 && stat_abort_count == 1 &&
                       actual_ack_count == 0 && actual_write_count == 1 &&
                       actual_seg_count == 0 && slot_count == 0 && pending_count == 0,
                       "payload/release dual error did not roll back protocol state");

            expect_ack(0, 32'h7a1);
            expect_segment(0, 0, 3);
            send_segment(0, 0, 32'h7a1, 3, 8'hf2, 0);
            finish_packet(0);
            wait_observations();
            check_that(actual_seg_count == 1 && rcv_nxt == 1,
                       "good packet did not recover after dual payload/release error");
            release_app_slot(actual_seg_slot[0]);
            check_empty();
            cov_payload_recovery = cov_payload_recovery + 1;
        end
    endtask

    integer hist_index;
    initial begin
        for (hist_index = 0; hist_index < 8; hist_index = hist_index + 1) begin
            error_hist[hist_index] = 0;
        end
        test_slot_conflict();
        test_payload_faults();
        test_backpressure();
        test_release_allocate_bypass();
        test_release_commit_bypass();
        test_release_abort_bypass();
        test_release_delivery_bypass();
        test_release_completion_bypass();
        test_wraparound();
        test_illegal_release();
        test_short_payload_lengths();
        test_window_credit_zero();
        test_classify_preemption();
        test_execute_release_reuse();
        test_blocked_no_valid_exit();
        test_special_statistics();
        test_oversize_recovery();
        test_classify_rollback_multi_abort();
        test_execute_to_abort();
        test_abort_release_slot_count();
        test_dual_segment_release();
        test_dual_payload_release();

        check_that(cov_slot_conflict == 2 && cov_slot_conflict_recovery == 2,
                   "slot conflict/recovery coverage hole");
        check_that(cov_payload_bad == 5 && cov_payload_recovery == 5,
                   "payload error/recovery coverage hole");
        check_that(cov_backpressure_delivery == 1 && cov_seg_stall_cycles >= 5,
                   "backpressure coverage hole");
        check_that(cov_release_allocate == 1 && cov_release_commit == 1 &&
                   cov_release_abort == 1 && cov_release_delivery == 1 &&
                   cov_release_release == 1 && cov_slot_app_bypass == 1,
                   "same-cycle release bypass coverage hole");
        check_that(cov_wrap_delivery == 1, "wraparound coverage hole");
        check_that(cov_illegal_free_release == 1 && cov_error_release == 7,
                   "illegal release coverage/count hole");
        check_that(cov_release_complete >= 12, "release completion coverage hole");
        check_that(cov_keep_2 > 0 && cov_keep_4 > 0 && cov_keep_6 > 0 && cov_keep_7 > 0,
                   "short payload tkeep coverage hole");
        check_that(cov_window_zero > 0 && cov_classify_preempt == 1 &&
                   cov_classify_rollback == 1 && cov_execute_release == 1 &&
                   cov_blocked_exit == 1, "control-path coverage hole");
        check_that(cov_old_segment == 1 && cov_outside_segment == 1 &&
                   cov_inwindow_duplicate == 1 && cov_oversize == 1,
                   "special segment statistics coverage hole");
        check_that(cov_multi_abort_advance == 2 && cov_dual_segment_release == 1 &&
                   cov_dual_payload_release == 1 && cov_rollback_release == 1,
                   "multi-abort or dual-error coverage hole");
        check_that(cov_execute_abort_request == 1 && cov_execute_abort_transition == 1 &&
                   cov_execute_abort_recovery == 1,
                   "EXECUTE-to-ABORT request, transition, or recovery coverage hole");
        check_that(error_hist[0] == 0 && error_hist[1] == 1 && error_hist[2] == 1 &&
                   error_hist[3] == 4 && error_hist[4] == 7 && error_hist[5] == 0 &&
                   error_hist[6] == 0 && error_hist[7] == 0,
                   "final error histogram mismatch");

        $display("EVENT_COUNTS conflict=%0d conflict_recovery=%0d payload_bad=%0d sparse=%0d zero_keep=%0d length=%0d tlast=%0d payload_recovery=%0d backpressure_stalls=%0d wrap=%0d illegal_free_release=%0d",
                 cov_slot_conflict, cov_slot_conflict_recovery, cov_payload_bad,
                 cov_payload_sparse, cov_payload_zero, cov_payload_length,
                 cov_payload_tlast, cov_payload_recovery, cov_seg_stall_cycles,
                 cov_wrap_delivery, cov_illegal_free_release);
        $display("BYPASS_COUNTS allocate=%0d commit=%0d abort=%0d delivery=%0d release_complete_same_cycle=%0d slot_app=%0d release_complete_total=%0d",
                 cov_release_allocate, cov_release_commit, cov_release_abort,
                 cov_release_delivery, cov_release_release, cov_slot_app_bypass,
                 cov_release_complete);
        $display("PAYLOAD_COUNTS keep2=%0d keep4=%0d keep6=%0d keep7=%0d window_zero=%0d",
                 cov_keep_2, cov_keep_4, cov_keep_6, cov_keep_7, cov_window_zero);
        $display("CONTROL_COUNTS classify_preempt=%0d classify_rollback=%0d execute_release=%0d blocked_exit=%0d",
                 cov_classify_preempt, cov_classify_rollback, cov_execute_release,
                 cov_blocked_exit);
        $display("SPECIAL_COUNTS old=%0d outside=%0d duplicate=%0d oversize=%0d multi_abort_advance=%0d",
                 cov_old_segment, cov_outside_segment, cov_inwindow_duplicate,
                 cov_oversize, cov_multi_abort_advance);
        $display("ERROR_COMBO_COUNTS segment_release=%0d payload_release=%0d rollback_release=%0d",
                 cov_dual_segment_release, cov_dual_payload_release, cov_rollback_release);
        $display("EXECUTE_ABORT_COUNTS request=%0d transition=%0d recovery=%0d",
                 cov_execute_abort_request, cov_execute_abort_transition,
                 cov_execute_abort_recovery);
        $display("ERROR_COUNTS code1=%0d code2=%0d code3=%0d code4=%0d",
                 error_hist[1], error_hist[2], error_hist[3], error_hist[4]);
        $display("KCP_RX_REORDER_COVERAGE_PASS");
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "global kcp_rx_reorder coverage test timeout");
    end
endmodule

`default_nettype wire
