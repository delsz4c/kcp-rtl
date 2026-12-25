`timescale 1ns / 1ps
`default_nettype none

module kcp_tx_window_xsim_tb;
    import kcp_pkg::*;

    localparam int unsigned SND_SLOTS = 4;
    localparam int unsigned SLOT_W = $clog2(SND_SLOTS);
    localparam int unsigned MSS = 16;
    localparam int unsigned MAX_SN = 256;
    localparam int unsigned RANDOM_CYCLES = 1600;
    localparam int unsigned FIXED_SEED = 32'h4b435054;

    logic clk;
    logic rst;
    logic [31:0] current_ms;
    logic [31:0] rx_rto;
    logic [15:0] cfg_snd_wnd;
    logic cfg_nocwnd;
    logic [1:0] cfg_nodelay;
    logic [31:0] cfg_fastresend;
    logic [31:0] cfg_fastlimit;
    logic [31:0] cfg_dead_link;
    logic session_resume;
    logic [31:0] rx_nxt;
    logic [15:0] rx_wnd;
    logic s_seg_valid;
    logic s_seg_ready;
    logic [7:0] s_seg_frg;
    logic [31:0] s_seg_len;
    logic [63:0] s_payload_axis_tdata;
    logic [7:0] s_payload_axis_tkeep;
    logic s_payload_axis_tvalid;
    logic s_payload_axis_tready;
    logic s_payload_axis_tlast;
    logic payload_abort;
    logic m_payload_write;
    logic [SLOT_W-1:0] m_payload_slot;
    logic [15:0] m_payload_offset;
    logic [63:0] m_payload_data;
    logic [7:0] m_payload_keep;
    logic m_payload_last;
    logic m_payload_write_ready;
    logic input_valid;
    logic [7:0] input_cmd;
    logic [31:0] input_sn;
    logic [31:0] input_ts;
    logic [31:0] input_una;
    logic [15:0] input_wnd;
    logic input_ready;
    logic packet_done;
    logic packet_ready;
    logic m_req_valid;
    logic m_req_ready;
    logic [31:0] m_req_sn;
    logic [7:0] m_req_frg;
    logic [31:0] m_req_len;
    logic [SLOT_W-1:0] m_req_slot;
    logic [31:0] m_req_ts;
    logic [31:0] m_req_una;
    logic [15:0] m_req_wnd;
    logic [1:0] m_req_reason;
    logic m_req_cancel;
    logic request_done;
    logic [31:0] request_done_sn;
    logic request_start;
    logic [31:0] active_req_sn;
    logic [31:0] active_req_len;
    logic [31:0] snd_una;
    logic [31:0] snd_nxt;
    logic [15:0] rmt_wnd;
    logic [31:0] cwnd;
    logic [31:0] ssthresh;
    logic [31:0] inflight_count;
    logic [SND_SLOTS-1:0] slot_valid_vector;
    logic dead_link;
    logic error_sticky;
    logic busy;
    logic reconnect_ready;
    logic [31:0] stat_ack_count;
    logic [31:0] stat_timeout_count;
    logic [31:0] stat_fast_count;

    integer check_count;
    integer failure_count;
    integer random_seed;
    integer cov_payload_backpressure;
    integer cov_active_plus_queued;
    integer cov_long_output_backpressure;
    integer cov_ack_active;
    integer cov_ack_una_same;
    integer cov_ack_una_adjacent;
    integer cov_ack_done_race;
    integer cov_una_busy_retained;
    integer cov_deferred_ack_state;
    integer cov_deferred_ack_slot_reuse;
    integer cov_payload_abort_pending_request;
    integer cov_payload_abort_active;
    integer cov_payload_abort_ready_slot;
    integer cov_dead_link_wire_start;
    integer cov_dead_link_ack_sticky;
    integer cov_dead_link_reset;
    integer cov_slot_reuse_blocked;
    integer cov_slot_released_on_done;
    integer cov_out_of_order_ack;
    integer cov_duplicate_ack;
    integer cov_invalid_ack;
    integer cov_stale_decision_drop;
    integer cov_fast_input_race;
    integer cov_rto_input_race;
    integer cov_fast_backoff;
    integer cov_timeout_backoff;
    integer cov_slow_start;
    integer cov_congestion_avoidance;
    integer cov_ca_div_ceil_reset;
    integer cov_ca_evaluate_reset;
    integer cov_window_credit;
    integer cov_random_cycles;
    integer cov_random_ack;
    integer cov_random_una;
    integer cov_random_rto_start;
    integer cov_random_fast_start;
    integer cov_random_req_stall;
    integer cov_checked_retrans_start;
    integer cov_active_ack_retrans;

    logic monitor_enable;
    logic random_mode;
    logic req_stall_d;
    logic [31:0] req_sn_d;
    logic [7:0] req_frg_d;
    logic [31:0] req_len_d;
    logic [SLOT_W-1:0] req_slot_d;
    logic [31:0] req_ts_d;
    logic [31:0] req_una_d;
    logic [15:0] req_wnd_d;
    logic [1:0] req_reason_d;
    logic [31:0] previous_ack_count;
    logic [31:0] previous_timeout_count;
    logic [31:0] previous_fast_count;
    logic [SND_SLOTS-1:0] physical_failure_reported;
    logic [SND_SLOTS-1:0] release_nonbusy_d;

    logic ref_allocated [0:MAX_SN-1];
    logic ref_sent_once [0:MAX_SN-1];
    integer ref_expected_acks;
    integer ref_una_busy;
    integer ref_una_cursor;
    integer ref_una_target;
    integer ref_ack_pending;
    integer ref_ack_sn;

    kcp_tx_window #(
        .SND_SLOTS(SND_SLOTS),
        .MAX_PAYLOAD_BYTES(MSS)
    ) dut (
        .clk(clk), .rst(rst), .current_ms(current_ms), .rx_rto(rx_rto),
        .cfg_snd_wnd(cfg_snd_wnd), .cfg_nocwnd(cfg_nocwnd),
        .cfg_nodelay(cfg_nodelay), .cfg_fastresend(cfg_fastresend),
        .cfg_fastlimit(cfg_fastlimit), .cfg_dead_link(cfg_dead_link),
        .session_resume(session_resume), .rx_nxt(rx_nxt), .rx_wnd(rx_wnd),
        .s_seg_valid(s_seg_valid), .s_seg_ready(s_seg_ready),
        .s_seg_frg(s_seg_frg), .s_seg_len(s_seg_len),
        .s_payload_axis_tdata(s_payload_axis_tdata),
        .s_payload_axis_tkeep(s_payload_axis_tkeep),
        .s_payload_axis_tvalid(s_payload_axis_tvalid),
        .s_payload_axis_tready(s_payload_axis_tready),
        .s_payload_axis_tlast(s_payload_axis_tlast), .payload_abort(payload_abort),
        .m_payload_write(m_payload_write), .m_payload_slot(m_payload_slot),
        .m_payload_offset(m_payload_offset), .m_payload_data(m_payload_data),
        .m_payload_keep(m_payload_keep), .m_payload_last(m_payload_last),
        .m_payload_write_ready(m_payload_write_ready),
        .input_valid(input_valid), .input_cmd(input_cmd), .input_sn(input_sn),
        .input_ts(input_ts), .input_una(input_una), .input_wnd(input_wnd),
        .input_ready(input_ready), .packet_done(packet_done), .packet_ready(packet_ready),
        .m_req_valid(m_req_valid), .m_req_ready(m_req_ready), .m_req_sn(m_req_sn),
        .m_req_frg(m_req_frg), .m_req_len(m_req_len), .m_req_slot(m_req_slot),
        .m_req_ts(m_req_ts), .m_req_una(m_req_una), .m_req_wnd(m_req_wnd),
        .m_req_reason(m_req_reason), .m_req_cancel(m_req_cancel), .request_done(request_done),
        .request_done_sn(request_done_sn), .request_start(request_start),
        .active_req_sn(active_req_sn), .active_req_len(active_req_len),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rmt_wnd(rmt_wnd), .cwnd(cwnd),
        .ssthresh(ssthresh), .inflight_count(inflight_count),
        .slot_valid_vector(slot_valid_vector), .dead_link(dead_link),
        .error_sticky(error_sticky), .busy(busy), .reconnect_ready(reconnect_ready),
        .stat_ack_count(stat_ack_count), .stat_timeout_count(stat_timeout_count),
        .stat_fast_count(stat_fast_count)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk) begin
        if ($test$plusargs("TX_FIFO_TRACE") && dut.ack_pending_reg) begin
            $display("TX_ACK_STATE t=%0t state=%0d una=%0d pending=%b/%0d head_valid=%b head_sn=%0d stat=%0d",
                     $time, dut.state_reg, snd_una, dut.ack_pending_reg,
                     dut.ack_pending_sn_reg, dut.slot_valid[snd_una[1:0]],
                     dut.slot_sn[snd_una[1:0]], dut.stat_ack_count);
        end
        if ($test$plusargs("TX_FIFO_TRACE") && $time < 1400000 && input_valid) begin
            $display("TX_ACK_STAT t=%0t state=%0d una=%0d input=%b/%0d/%0d ack_event=%b pending=%b stat=%0d valid0=%b valid1=%b",
                     $time, dut.state_reg, snd_una, input_cmd, input_sn, input_una,
                     dut.input_ack_event, dut.ack_pending_reg, dut.stat_ack_count,
                     dut.slot_valid[0], dut.slot_valid[1]);
        end
        if ($test$plusargs("TX_FIFO_TRACE") && $time < 900000) begin
            $display("TX_CANCEL_DETAIL t=%0t req=%b/%b cancel=%b ackflag=%b slotvalid=%b acked=%b busy=%b",
                     $time, m_req_valid, m_req_ready, m_req_cancel,
                     dut.ack_flag_valid_reg, dut.slot_valid[1], dut.slot_acked[1], dut.slot_busy[1]);
        end
    end

    always @(negedge clk) begin
        if ($test$plusargs("TX_FIFO_TRACE") && m_req_cancel) begin
            $display("TX_CANCEL_TRACE t=%0t req=%b/%b slot=%0d sn=%0d valid=%b acked=%b",
                     $time, m_req_valid, m_req_ready, m_req_slot,
                     m_req_sn, dut.slot_valid[m_req_slot], dut.slot_acked[m_req_slot]);
        end
        if ($test$plusargs("TX_FIFO_TRACE") && $time < 220000) begin
            $display("TX_INPUT_TRACE t=%0t valid=%b ready=%b active=%b last=%b offset=%0d count=%0d",
                     $time, s_payload_axis_tvalid, s_payload_axis_tready,
                     dut.payload_active_reg, s_payload_axis_tlast,
                     m_payload_offset, dut.payload_fifo_count);
        end
        if ($test$plusargs("TX_FIFO_TRACE") && m_payload_write) begin
            $display("TX_FIFO_TRACE t=%0t offset=%0d data=%h last=%b ready=%b count=%0d push=%b pop=%b svalid=%b sready=%b rp=%0d wp=%0d d0=%h d1=%h d2=%h",
                     $time, m_payload_offset, m_payload_data, m_payload_last,
                     m_payload_write_ready, dut.payload_fifo_count,
                     dut.payload_fifo_push, dut.payload_fifo_pop,
                     s_payload_axis_tvalid, s_payload_axis_tready,
                     dut.payload_fifo_read_ptr, dut.payload_fifo_write_ptr,
                     dut.payload_fifo_data[0], dut.payload_fifo_data[1], dut.payload_fifo_data[2]);
        end
    end

    task automatic check(input logic condition, input string message);
        begin
            check_count = check_count + 1;
            if (condition !== 1'b1) begin
                $display("ASSERTION_FAILURE t=%0t %s", $time, message);
                $display("STATE una=%0d nxt=%0d ack=%0d fast=%0d rto=%0d cwnd=%0d ssthresh=%0d req_v=%0b req_sn=%0d req_reason=%0d active=%0b active_sn=%0d",
                         snd_una, snd_nxt, stat_ack_count, stat_fast_count,
                         stat_timeout_count, cwnd, ssthresh, m_req_valid, m_req_sn,
                         m_req_reason, dut.request_active_reg, active_req_sn);
                $fatal(1, "%s", message);
            end
        end
    endtask

    task automatic record_failure(input string message);
        begin
            failure_count = failure_count + 1;
            $display("ASSERTION_FAILURE t=%0t %s", $time, message);
            $display("STATE una=%0d nxt=%0d ack=%0d fast=%0d rto=%0d cwnd=%0d ssthresh=%0d req_v=%0b req_sn=%0d req_reason=%0d active=%0b active_sn=%0d expected_ack=%0d",
                     snd_una, snd_nxt, stat_ack_count, stat_fast_count,
                     stat_timeout_count, cwnd, ssthresh, m_req_valid, m_req_sn,
                     m_req_reason, dut.request_active_reg, active_req_sn,
                     ref_expected_acks);
        end
    endtask

    task automatic clear_drivers;
        begin
            current_ms = 100;
            rx_rto = 100;
            cfg_snd_wnd = SND_SLOTS;
            cfg_nocwnd = 1'b1;
            cfg_nodelay = 0;
            cfg_fastresend = 0;
            cfg_fastlimit = 0;
            cfg_dead_link = 100;
            session_resume = 0;
            rx_nxt = 0;
            rx_wnd = 8;
            s_seg_valid = 0;
            s_seg_frg = 0;
            s_seg_len = 0;
            s_payload_axis_tdata = 0;
            s_payload_axis_tkeep = 0;
            s_payload_axis_tvalid = 0;
            s_payload_axis_tlast = 0;
            payload_abort = 0;
            m_payload_write_ready = 1;
            input_valid = 0;
            input_cmd = KCP_CMD_ACK;
            input_sn = 0;
            input_ts = 0;
            input_una = 0;
            input_wnd = SND_SLOTS;
            packet_done = 0;
            m_req_ready = 0;
            request_done = 0;
            request_done_sn = 0;
            request_start = 0;
        end
    endtask

    task automatic reset_dut;
        integer index;
        begin
            random_mode = 1'b0;
            @(negedge clk);
            clear_drivers();
            rst = 1'b1;
            ref_expected_acks = 0;
            physical_failure_reported = 0;
            ref_una_busy = 0;
            ref_una_cursor = 0;
            ref_una_target = 0;
            ref_ack_pending = 0;
            ref_ack_sn = 0;
            for (index = 0; index < MAX_SN; index = index + 1) begin
                ref_allocated[index] = 1'b0;
                ref_sent_once[index] = 1'b0;
            end
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst = 1'b0;
            repeat (6) @(posedge clk);
            #1;
            check(snd_una == 0 && snd_nxt == 0, "reset SN state");
            check(stat_ack_count == 0 && stat_timeout_count == 0 && stat_fast_count == 0,
                  "reset statistics");
            check(slot_valid_vector == 0, "reset physical slots");
        end
    endtask

    task automatic deposit_congestion(
        input logic [31:0] new_cwnd,
        input logic [31:0] new_ssthresh,
        input logic [31:0] new_incr
    );
        begin
            @(negedge clk);
            dut.cwnd = new_cwnd;
            dut.ssthresh = new_ssthresh;
            dut.incr = new_incr;
            repeat (6) @(posedge clk);
            #1;
            check(cwnd == new_cwnd && ssthresh == new_ssthresh && dut.incr == new_incr,
                  "congestion state initialization");
        end
    endtask

    task automatic send_segment(input integer length, input logic [7:0] frg);
        integer expected_sn;
        integer offset;
        integer beat_bytes;
        logic [63:0] beat_data;
        begin
            expected_sn = snd_nxt;
            if ($test$plusargs("TX_FIFO_TRACE")) begin
                $display("TASK_SEND_ENTER sn=%0d len=%0d", expected_sn, length);
            end
            @(negedge clk);
            s_seg_frg = frg;
            s_seg_len = length;
            s_seg_valid = 1'b1;
            begin : wait_seg_desc
                while (1) begin
                    @(posedge clk);
                    if (s_seg_ready) disable wait_seg_desc;
                end
            end
            check(snd_nxt == expected_sn, "descriptor acceptance uses current SN");
            #1;
            check(snd_nxt == expected_sn + 1, "descriptor advances snd_nxt once");
            if ($test$plusargs("TX_FIFO_TRACE")) begin
                $display("TASK_DESC_DONE sn=%0d len=%0d", expected_sn, length);
            end
            @(negedge clk);
            s_seg_valid = 1'b0;
            offset = 0;
            while (offset < length) begin
                beat_bytes = (length - offset > 8) ? 8 : length - offset;
                beat_data = {8{8'h40 + expected_sn[7:0]}} ^
                            (64'h0101010101010101 * (offset / 8));
                s_payload_axis_tvalid = 1'b1;
                if ($test$plusargs("TX_FIFO_TRACE")) begin
                    $display("TX_TASK_EXPECT t=%0t sn=%0d offset=%0d data=%h",
                             $time, expected_sn, offset, beat_data);
                end
                s_payload_axis_tdata = beat_data;
                s_payload_axis_tkeep = (8'h01 << beat_bytes) - 1'b1;
                s_payload_axis_tlast = (offset + beat_bytes == length);
                s_payload_axis_tvalid = 1'b1;
                begin : wait_payload_ready
                    while (1) begin
                        @(posedge clk);
                        if (s_payload_axis_tready) begin
                            @(negedge clk);
                            s_payload_axis_tvalid = 1'b0;
                            disable wait_payload_ready;
                        end
                    end
                end
                begin : wait_payload_beat
                    while (1) begin
                        @(posedge clk);
                        if (m_payload_write && m_payload_write_ready && m_payload_data == beat_data) begin
                            check(m_payload_slot == expected_sn[SLOT_W-1:0], "payload slot tag");
                            check(m_payload_offset == offset,
                                  $sformatf("payload offset got=%0d expected=%0d", m_payload_offset, offset));
                            check(m_payload_keep == ((8'h01 << beat_bytes) - 1'b1),
                                  "payload data and keep");
                            check(m_payload_last == (offset + beat_bytes == length), "payload last");
                            disable wait_payload_beat;
                        end
                    end
                end
                @(negedge clk);
                offset = offset + beat_bytes;
            end
            s_payload_axis_tvalid = 1'b0;
            s_payload_axis_tlast = 1'b0;
            s_payload_axis_tkeep = 0;
            while (dut.admit_pending_reg) begin
                @(negedge clk);
            end
        end
    endtask

    task automatic wait_request(input integer sn, input integer reason);
        integer timeout;
        begin
            if ($test$plusargs("TX_FIFO_TRACE")) begin
                $display("TASK_WAIT_REQUEST sn=%0d reason=%0d", sn, reason);
            end
            timeout = 0;
            while (!(m_req_valid && m_req_sn == sn && m_req_reason == reason)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 500) begin
                    check(1'b0, $sformatf("request SN%0d reason%0d timeout", sn, reason));
                end
            end
        end
    endtask

    task automatic accept_request(input integer sn, input integer reason);
        begin
            wait_request(sn, reason);
            check(m_req_slot == sn[SLOT_W-1:0], "request slot matches SN low bits");
            m_req_ready = 1'b1;
            @(posedge clk);
            check(m_req_valid && m_req_ready && m_req_sn == sn, "request handshake");
            #1;
            check(dut.request_active_reg && active_req_sn == sn, "active request loaded");
            check(dut.active_req_reason_reg == reason, "active request reason");
            @(negedge clk);
            m_req_ready = 1'b0;
        end
    endtask

    task automatic accept_cancel(input integer sn, input integer reason);
        begin
            wait_request(sn, reason);
            check(m_req_cancel, "ACKed queued request is marked for cancellation");
            m_req_ready = 1'b1;
            @(posedge clk);
            check(m_req_valid && m_req_ready && m_req_cancel && m_req_sn == sn,
                  "cancel request handshake");
            #1;
            check(!dut.request_active_reg, "cancelled queued request never becomes active");
            @(negedge clk);
            m_req_ready = 1'b0;
            @(posedge clk);
            #1;
            check(!dut.slot_valid[sn[SLOT_W-1:0]],
                  "cancelled queued request releases its physical slot");
        end
    endtask

    task automatic start_active(input integer sn, input integer reason);
        begin
            check(dut.request_active_reg && active_req_sn == sn, "start requires matching active SN");
            request_start = 1'b1;
            @(posedge clk);
            #1;
            if (reason == 1) begin
                cov_checked_retrans_start = cov_checked_retrans_start + 1;
            end else if (reason == 2) begin
                cov_checked_retrans_start = cov_checked_retrans_start + 1;
            end
            @(negedge clk);
            request_start = 1'b0;
        end
    endtask

    task automatic finish_active(input integer sn);
        begin
            check(dut.request_active_reg && active_req_sn == sn, "done requires matching active SN");
            request_done_sn = sn;
            request_done = 1'b1;
            @(posedge clk);
            #1;
            @(negedge clk);
            request_done = 1'b0;
        end
    endtask

    task automatic transmit_one(input integer sn, input integer reason);
        begin
            accept_request(sn, reason);
            start_active(sn, reason);
            repeat (2) @(negedge clk);
            finish_active(sn);
        end
    endtask

    task automatic send_input_event(
        input logic [7:0] cmd,
        input logic [31:0] sn,
        input logic [31:0] ts,
        input logic [31:0] una,
        input logic [15:0] wnd
    );
        integer timeout;
        begin
            if ($test$plusargs("TX_FIFO_TRACE")) begin
                $display("TASK_INPUT_EVENT cmd=%0d sn=%0d una=%0d", cmd, sn, una);
            end
            @(negedge clk);
            input_cmd = cmd;
            input_sn = sn;
            input_ts = ts;
            input_una = una;
            input_wnd = wnd;
            input_valid = 1'b1;
            timeout = 0;
            begin : wait_input_ready
                while (1) begin
                    @(posedge clk);
                    if (input_ready) disable wait_input_ready;
                    timeout = timeout + 1;
                    if (timeout > 1000) check(1'b0, "input event timeout");
                end
            end
            @(negedge clk);
            input_valid = 1'b0;
        end
    endtask

    task automatic complete_packet;
        integer timeout;
        begin
            @(negedge clk);
            packet_done = 1'b1;
            timeout = 0;
            begin : wait_packet_ready
                while (1) begin
                    @(posedge clk);
                    if (packet_ready) disable wait_packet_ready;
                    timeout = timeout + 1;
                    if (timeout > 1000) check(1'b0, "packet completion timeout");
                end
            end
            @(negedge clk);
            packet_done = 1'b0;
        end
    endtask

    task automatic wait_una(input integer target);
        integer timeout;
        begin
            timeout = 0;
            while (snd_una != target) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 500) check(1'b0, $sformatf("UNA target %0d timeout", target));
            end
        end
    endtask

    task automatic wait_slot_free(input integer slot);
        integer timeout;
        begin
            timeout = 0;
            while (dut.slot_valid[slot[SLOT_W-1:0]] || dut.slot_busy[slot[SLOT_W-1:0]]) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 20) begin
                    check(1'b0, $sformatf("physical slot %0d release timeout", slot));
                end
            end
        end
    endtask

    task automatic wait_slot_acked(input integer slot);
        integer timeout;
        begin
            timeout = 0;
            while (!dut.slot_acked[slot[SLOT_W-1:0]]) begin
                @(negedge clk);
                check(dut.slot_valid[slot[SLOT_W-1:0]],
                      "active slot is retained until its release commits");
                timeout = timeout + 1;
                if (timeout > 20) begin
                    check(1'b0, $sformatf("physical slot %0d ACK commit timeout", slot));
                end
            end
        end
    endtask

    task automatic wait_all_slots_free;
        integer timeout;
        begin
            timeout = 0;
            while (slot_valid_vector != 0) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 50) check(1'b0, "physical slot drain timeout");
            end
        end
    endtask

    task automatic wait_round_commit;
        integer timeout;
        begin
            timeout = 0;
            while (!dut.retrans_round_commit) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 2000) check(1'b0, "retransmission round commit timeout");
            end
            @(posedge clk);
            #1;
            @(negedge clk);
        end
    endtask

    task automatic wait_ca_idle;
        integer timeout;
        begin
            timeout = 0;
            while (dut.ca_state_reg != 0) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 500) check(1'b0, "CA divider timeout");
            end
        end
    endtask

    task automatic test_active_una_and_slot_reuse;
        integer before_nxt;
        integer stall;
        begin
            $display("DIRECTED active UNA, queued requests, stale snapshot and physical reuse");
            reset_dut();
            rx_rto = 1000;
            m_payload_write_ready = 1'b0;
            fork
                begin
                    repeat (3) @(negedge clk);
                    m_payload_write_ready = 1'b1;
                end
                send_segment(16, 0);
            join
            cov_payload_backpressure = cov_payload_backpressure + 1;
            accept_request(0, 0);
            start_active(0, 0);
            send_segment(0, 0);
            send_segment(8, 0);
            wait_request(1, 0);
            check(dut.request_active_reg && active_req_sn == 0 && m_req_valid && m_req_sn == 1,
                  "one active plus one queued request");
            cov_active_plus_queued = cov_active_plus_queued + 1;

            send_input_event(KCP_CMD_ACK, 0, 100, 1, SND_SLOTS);
            wait_una(1);
            #1;
            check(stat_ack_count == 1, "active ACK counted once");
            check(dut.slot_valid[0] && dut.slot_busy[0] && dut.slot_acked[0],
                  "ACKed active physical slot retained");
            check(dut.slot_sn[0] == 0, "ACKed active full SN tag retained");
            cov_ack_active = cov_ack_active + 1;
            cov_ack_una_same = cov_ack_una_same + 1;
            cov_una_busy_retained = cov_una_busy_retained + 1;

            for (stall = 0; stall < 24; stall = stall + 1) begin
                @(negedge clk);
                check(m_req_valid && m_req_sn == 1, "queued request stable during long backpressure");
                check(stat_ack_count == 1 && stat_timeout_count == 0 && stat_fast_count == 0,
                      "backpressure does not alter statistics");
            end
            cov_long_output_backpressure = cov_long_output_backpressure + 1;

            send_segment(0, 0);
            before_nxt = snd_nxt;
            @(negedge clk);
            s_seg_len = 0;
            s_seg_valid = 1'b1;
            repeat (8) begin
                @(posedge clk);
                #1;
                check(snd_nxt == before_nxt, "busy physical slot blocks reuse despite window credit");
                check(!s_seg_ready, "occupied alloc slot backpressures descriptor");
                check(inflight_count < 4, "logical window credit is available while slot is blocked");
            end
            @(negedge clk);
            s_seg_valid = 1'b0;
            cov_slot_reuse_blocked = cov_slot_reuse_blocked + 1;
            cov_window_credit = cov_window_credit + 1;

            send_input_event(KCP_CMD_ACK, 2, 100, 1, SND_SLOTS);
            wait_slot_free(2);
            #1;
            check(stat_ack_count == 2 && !dut.slot_valid[2], "out-of-order ACK retires pending snapshot slot");
            check(snd_una == 1, "out-of-order ACK does not skip head");
            cov_out_of_order_ack = cov_out_of_order_ack + 1;
            cov_stale_decision_drop = cov_stale_decision_drop + 1;

            send_input_event(KCP_CMD_ACK, 1, 100, 2, SND_SLOTS);
            wait_una(3);
            #1;
            check(stat_ack_count == 3, "UNA plus preceding ACKs has no duplicate accounting");
            check(dut.slot_valid[1] && dut.slot_busy[1] && dut.slot_acked[1],
                  "queued ACKed slot remains physical");
            cov_ack_una_adjacent = cov_ack_una_adjacent + 1;

            before_nxt = snd_nxt;
            finish_active(0);
            @(posedge clk);
            #1;
            check(!dut.slot_valid[0] && !dut.slot_acked[0], "request_done releases ACKed active slot");
            cov_slot_released_on_done = cov_slot_released_on_done + 1;
            send_segment(4, 0);
            check(snd_nxt == before_nxt + 1, "released slot accepts new full SN");

            send_input_event(KCP_CMD_ACK, 1, 100, 3, SND_SLOTS);
            send_input_event(KCP_CMD_ACK, 99, 100, 3, SND_SLOTS);
            #1;
            check(stat_ack_count == 3, "duplicate and future ACK do not change statistics");
            cov_duplicate_ack = cov_duplicate_ack + 1;
            cov_invalid_ack = cov_invalid_ack + 1;

            accept_cancel(1, 0);
            transmit_one(3, 0);
            transmit_one(4, 0);
            repeat (8) @(negedge clk);
            check(!m_req_valid || m_req_sn != 2, "ACKed scan snapshot is never dispatched");
            check(dut.slot_xmit[2] == 0, "stale ACKed snapshot never starts on wire");

            send_input_event(KCP_CMD_WINS, 0, 100, 5, SND_SLOTS);
            complete_packet();
            wait_una(5);
            wait_all_slots_free();
            #1;
            check(stat_ack_count == 5, "five unique segments produce five ACK retirements");
            check(slot_valid_vector == 0, "all physical slots eventually released");
        end
    endtask

    task automatic test_ack_done_and_una_races;
        begin
            $display("DIRECTED ACK/request_done and combined ACK/UNA races");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            start_active(0, 0);
            send_segment(0, 0);
            wait_request(1, 0);

            @(negedge clk);
            input_cmd = KCP_CMD_ACK;
            input_sn = 0;
            input_ts = 100;
            input_una = 0;
            input_wnd = SND_SLOTS;
            input_valid = 1'b1;
            request_done_sn = 0;
            request_done = 1'b1;
            @(posedge clk);
            check(input_ready, "ACK and request_done race accepted");
            #1;
            check(stat_ack_count == 1, "ACK/done race counted once");
            @(negedge clk);
            input_valid = 1'b0;
            request_done = 1'b0;
            check(dut.done_pending_reg && dut.slot_busy[0],
                  "ACK/done snapshot holds the slot until writeback");
            @(posedge clk);
            #1;
            wait_slot_free(0);
            check(!dut.slot_valid[0] && !dut.slot_busy[0], "ACK/done race releases slot after snapshot commit");
            cov_ack_done_race = cov_ack_done_race + 1;
            wait_una(1);

            @(negedge clk);
            input_cmd = KCP_CMD_ACK;
            input_sn = 1;
            input_ts = 100;
            input_una = 2;
            input_wnd = SND_SLOTS;
            input_valid = 1'b1;
            m_req_ready = 1'b1;
            @(posedge clk);
            check(input_ready && m_req_valid && m_req_ready && m_req_cancel,
                  "combined UNA/ACK with queued handoff");
            #1;
            @(posedge clk);
            #1;
            check(!dut.request_active_reg && !dut.slot_valid[1],
                  "combined UNA/ACK cancels queued request and releases its slot");
            @(negedge clk);
            input_valid = 1'b0;
            m_req_ready = 1'b0;
            wait_una(2);
            #1;
            check(stat_ack_count == 2, "UNA subsumes same-event ACK without double count");
            check(!dut.slot_valid[1], "cancelled combined UNA/ACK slot stays released");
            cov_ack_una_same = cov_ack_una_same + 1;
        end
    endtask

    task automatic test_deferred_una_done;
        begin
            $display("DIRECTED deferred UNA retirement plus request_done race");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            start_active(0, 0);
            send_input_event(KCP_CMD_WINS, 0, 100, 1, SND_SLOTS);
            finish_active(0);
            #1;
            check(snd_una == 1 && stat_ack_count == 1,
                  "deferred UNA advances and accounts exactly once");
            cov_ack_done_race = cov_ack_done_race + 1;
        end
    endtask

    task automatic test_deferred_ack_state_and_reuse;
        integer state_timeout;
        begin
            $display("DIRECTED deferred ACK STATE_ACK hit, busy slot release and reuse");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            send_segment(8, 0);
            transmit_one(0, 0);
            accept_request(1, 0);
            start_active(1, 0);

            send_input_event(KCP_CMD_ACK, 1, 100, 1, SND_SLOTS);
            state_timeout = 0;
            while (dut.state_reg != 2) begin
                @(negedge clk);
                state_timeout = state_timeout + 1;
                if (state_timeout > 10) begin
                    check(1'b0, "deferred ACK did not reach STATE_ACK");
                end
            end
            check(snd_una == 1 && stat_ack_count == 1 &&
                  dut.ack_pending_reg && dut.ack_pending_sn_reg == 1,
                  "STATE_ACK follows the UNA sweep with only its head retired");
            cov_deferred_ack_state = cov_deferred_ack_state + 1;

            @(posedge clk);
            #1;
            check(stat_ack_count == 2 && !dut.ack_pending_reg,
                  "deferred ACK is counted exactly once on STATE_ACK commit");
            wait_slot_acked(1);
            wait_una(2);
            repeat (2) @(negedge clk);
            #1;
            check(stat_ack_count == 2 && dut.slot_valid[1] && dut.slot_busy[1] &&
                  dut.slot_acked[1] && dut.slot_sn[1] == 1,
                  "deferred ACK retains the active physical slot until request_done");

            finish_active(1);
            wait_slot_free(1);
            #1;
            check(!dut.slot_valid[1] && !dut.slot_acked[1] && snd_una == 2,
                  "request_done releases the deferred-ACKed active slot");
            send_segment(0, 0);
            send_segment(8, 0);
            send_segment(0, 0);
            send_segment(0, 0);
            #1;
            check(snd_nxt == 6 && inflight_count == 4 &&
                  dut.slot_valid[1] && dut.slot_sn[1] == 5 && !dut.slot_acked[1],
                  "released deferred-ACK slot is reused by full SN5");
            cov_deferred_ack_slot_reuse = cov_deferred_ack_slot_reuse + 1;
        end
    endtask

    task automatic test_payload_abort_with_request_decision;
        integer timeout;
        logic [SLOT_W-1:0] aborted_slot;
        begin
            $display("DIRECTED payload abort with completion pending, request and scan decision");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            send_segment(0, 0);
            timeout = 0;
            while (!(m_req_valid && dut.scan_decision_valid_reg &&
                     dut.scan_decision_sn_reg == 1 && !dut.scan_decision_cancel_reg)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 20) begin
                    check(1'b0, "queued request and scan decision did not form for abort");
                end
            end
            check(m_req_sn == 0 && m_req_reason == 0 &&
                  dut.scan_decision_sn_reg == 1 && dut.scan_decision_reason_reg == 0,
                  "abort setup has SN0 queued and SN1 scan metadata");
            send_segment(8, 0);
            #1;
            check(dut.payload_complete_pending_reg && !dut.payload_active_reg &&
                  !dut.slot_ready[2] && m_req_valid && dut.scan_decision_valid_reg,
                  "payload completion pending overlaps request and scan decision");
            aborted_slot = m_req_slot;
            payload_abort = 1'b1;
            @(posedge clk);
            #1;
            check(!dut.payload_complete_pending_reg && !dut.payload_active_reg &&
                  !dut.slot_ready[2] && !m_req_valid && !dut.scan_decision_valid_reg &&
                  dut.fatal_reg && error_sticky,
                  "abort clears completion/request/decision state and sets fatal");
            check(!dut.slot_encoder_busy_reg[aborted_slot] && !dut.request_active_reg,
                  "abort releases the queued encoder slot without creating an active request");
            cov_payload_abort_pending_request = cov_payload_abort_pending_request + 1;
        end
    endtask

    task automatic test_payload_abort_ready_slot;
        integer timeout;
        begin
            $display("DIRECTED payload abort after payload-ready commit");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            send_segment(0, 0);
            timeout = 0;
            while (!(m_req_valid && dut.scan_decision_valid_reg &&
                     dut.scan_decision_sn_reg == 1 && !dut.scan_decision_cancel_reg)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 20) begin
                    check(1'b0, "ready-slot abort setup did not form request/decision");
                end
            end
            send_segment(8, 0);
            @(posedge clk);
            #1;
            check(!dut.payload_complete_pending_reg && dut.slot_ready[2] &&
                  m_req_valid && dut.scan_decision_valid_reg,
                  "payload completion commits slot_ready before abort");
            @(negedge clk);
            payload_abort = 1'b1;
            @(posedge clk);
            #1;
            check(!dut.slot_ready[2] && !m_req_valid && !dut.scan_decision_valid_reg &&
                  dut.fatal_reg && error_sticky,
                  "abort clears a previously ready payload slot and queued decisions");
            cov_payload_abort_ready_slot = cov_payload_abort_ready_slot + 1;
        end
    endtask

    task automatic test_payload_abort_active_payload;
        integer timeout;
        begin : abort_active_body
            $display("DIRECTED payload abort during active payload with request and scan decision");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            send_segment(0, 0);
            timeout = 0;
            while (!(m_req_valid && dut.scan_decision_valid_reg &&
                     dut.scan_decision_sn_reg == 1 && !dut.scan_decision_cancel_reg)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 20) begin
                    check(1'b0, "active-payload abort setup did not form request/decision");
                end
            end
            @(negedge clk);
            s_seg_frg = 0;
            s_seg_len = 16;
            s_seg_valid = 1'b1;
            begin : wait_abort_descriptor
                while (1) begin
                    @(posedge clk);
                    if (s_seg_ready) disable wait_abort_descriptor;
                end
            end
            #1;
            check(snd_nxt == 3 && dut.payload_active_reg,
                  "abort scenario accepts a two-beat payload descriptor");
            @(negedge clk);
            s_seg_valid = 1'b0;
            s_payload_axis_tdata = 64'h4241_4445_4c4f_4844;
            s_payload_axis_tkeep = 8'hff;
            s_payload_axis_tlast = 1'b0;
            s_payload_axis_tvalid = 1'b1;
            @(posedge clk);
            check(s_payload_axis_tready, "abort scenario accepts its first payload beat");
            #1;
            check(dut.payload_active_reg && dut.payload_remaining_reg == 8 &&
                  !dut.slot_ready[2] && m_req_valid && dut.scan_decision_valid_reg,
                  "payload remains active with queued request and scan decision");
            @(negedge clk);
            payload_abort = 1'b1;
            @(posedge clk);
            #1;
            check(!dut.payload_complete_pending_reg && !dut.payload_active_reg &&
                  !dut.slot_ready[2] && !m_req_valid && !dut.scan_decision_valid_reg &&
                  dut.fatal_reg && error_sticky,
                  "active-payload abort clears datapath/request state and sets fatal");
            check(!s_seg_ready && !dut.request_active_reg,
                  "fatal abort blocks new descriptors without activating the queued request");
            cov_payload_abort_active = cov_payload_abort_active + 1;
        end
    endtask

    task automatic test_dead_link_start_ack_reset;
        begin
            $display("DIRECTED dead-link wire start, ACK persistence and RESET recovery");
            reset_dut();
            cfg_dead_link = 1;
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            check(!dead_link && dut.slot_xmit[0] == 0,
                  "queued first send does not declare dead-link before wire start");
            start_active(0, 0);
            #1;
            check(dead_link && dut.start_pending_reg && dut.start_xmit_reg == 1 &&
                  dut.slot_xmit[0] == 0,
                  "real first wire start reaches the dead-link transmission threshold");
            @(posedge clk);
            #1;
            check(dut.slot_xmit[0] == 1,
                  "wire-start transmission count commits on the following cycle");
            cov_dead_link_wire_start = cov_dead_link_wire_start + 1;

            finish_active(0);
            send_input_event(KCP_CMD_ACK, 0, 100, 1, SND_SLOTS);
            wait_una(1);
            wait_all_slots_free();
            #1;
            check(stat_ack_count == 1 && dead_link,
                  "ACK retirement does not automatically clear dead-link");
            cov_dead_link_ack_sticky = cov_dead_link_ack_sticky + 1;

            reset_dut();
            #1;
            check(!dead_link && stat_ack_count == 0 && slot_valid_vector == 0,
                  "RESET clears dead-link and restores clean TX state");
            cov_dead_link_reset = cov_dead_link_reset + 1;
        end
    endtask

    task automatic test_ack_una_done_three_way;
        begin
            $display("DIRECTED ACK plus advancing UNA plus request_done three-way race");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            start_active(0, 0);
            @(negedge clk);
            input_cmd = KCP_CMD_ACK;
            input_sn = 0;
            input_ts = 100;
            input_una = 1;
            input_wnd = SND_SLOTS;
            input_valid = 1'b1;
            request_done_sn = 0;
            request_done = 1'b1;
            @(posedge clk);
            check(input_ready, "three-way ACK/UNA/done input accepted");
            @(negedge clk);
            input_valid = 1'b0;
            request_done = 1'b0;
            wait_una(1);
            repeat (2) @(negedge clk);
            #1;
            if (stat_ack_count != 1) begin
                record_failure($sformatf(
                    "ACK/UNA/request_done three-way race expected one ACK, actual=%0d",
                    stat_ack_count));
            end
            check(!dut.slot_valid[0] && snd_una == 1 && snd_nxt == 1,
                  "three-way race preserves logical and physical retirement");
            cov_ack_done_race = cov_ack_done_race + 1;
            cov_ack_una_same = cov_ack_una_same + 1;
        end
    endtask

    task automatic test_start_and_allocate_same_cycle;
        begin
            $display("DIRECTED first wire beat and independent allocation share a cycle");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            current_ms = 200;
            s_seg_frg = 0;
            s_seg_len = 0;
            s_seg_valid = 1'b1;
            request_start = 1'b1;
            #1;
            check(s_seg_ready && dut.request_active_reg && active_req_sn == 0,
                  "first wire beat permits an independent slot allocation");
            @(posedge clk);
            #1;
            check(snd_nxt == 2 && dut.start_pending_reg && dut.admit_pending_reg &&
                  !dut.slot_valid[1] && dut.slot_xmit[0] == 0,
                  "descriptor commit is queued behind independent allocation");
            @(negedge clk);
            request_start = 1'b0;
            s_seg_valid = 1'b0;
            current_ms = 201;
            @(posedge clk);
            #1;
            @(posedge clk);
            #1;
            check(dut.slot_valid[1] && dut.slot_sn[1] == 1 &&
                  dut.slot_xmit[0] == 1 && dut.slot_ts[0] == 200 &&
                  dut.slot_ts[1] == 200 && dut.slot_xmit[1] == 0,
                  "commit pipeline and active writeback remain distinct");
            finish_active(0);
            transmit_one(1, 0);
            send_input_event(KCP_CMD_WINS, 0, 202, 2, SND_SLOTS);
            complete_packet();
            wait_una(2);
            wait_all_slots_free();
            #1;
            check(stat_ack_count == 2 && slot_valid_vector == 0,
                  "same-cycle start and allocation retire cleanly");
        end
    endtask

    task automatic test_active_duplicate_ack;
        begin
            $display("DIRECTED duplicate ACK of an active slot remains unique");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            start_active(0, 0);
            send_input_event(KCP_CMD_ACK, 0, 100, 0, SND_SLOTS);
            @(posedge clk);
            #1;
            wait_slot_acked(0);
            check(stat_ack_count == 1 && dut.slot_valid[0] && dut.slot_acked[0],
                  "active direct ACK is counted and retained once");
            send_input_event(KCP_CMD_ACK, 0, 100, 0, SND_SLOTS);
            repeat (3) @(negedge clk);
            #1;
            check(stat_ack_count == 1 && dut.slot_valid[0] && dut.slot_acked[0],
                  "duplicate active ACK does not repeat statistics or release");
            finish_active(0);
            @(posedge clk);
            #1;
            wait_una(1);
            wait_all_slots_free();
            #1;
            check(stat_ack_count == 1 && slot_valid_vector == 0,
                  "active duplicate ACK drains without another retirement");
        end
    endtask

    task automatic test_sn_wraparound;
        begin
            $display("DIRECTED full-SN wraparound with four outstanding segments");
            reset_dut();
            rx_rto = 1000;
            @(negedge clk);
            dut.snd_una = 32'hffff_fffc;
            dut.snd_nxt = 32'hffff_fffc;
            dut.scan_sn_reg = 32'hffff_fffc;
            dut.packet_prev_una_reg = 32'hffff_fffc;
            send_segment(0, 0);
            send_segment(0, 0);
            send_segment(0, 0);
            send_segment(0, 0);
            check(snd_nxt == 0 && inflight_count == 4,
                  "allocation crosses 32-bit SN wrap with four in flight");
            transmit_one(-4, 0);
            transmit_one(-3, 0);
            transmit_one(-2, 0);
            transmit_one(-1, 0);
            send_input_event(KCP_CMD_ACK, 32'hffff_ffff, 100, 0, SND_SLOTS);
            complete_packet();
            wait_una(0);
            repeat (4) @(negedge clk);
            #1;
            check(snd_una == 0 && inflight_count == 0 && stat_ack_count == 4,
                  "UNA and ACK comparisons retire exactly once across wrap");
            check(slot_valid_vector == 0,
                  "physical slots drain after wrapped SN sequence");
            send_segment(0, 0);
            send_segment(0, 0);
            transmit_one(0, 0);
            transmit_one(1, 0);
            send_input_event(KCP_CMD_ACK, 1, 101, 2, SND_SLOTS);
            complete_packet();
            wait_una(2);
            repeat (4) @(negedge clk);
            #1;
            check(snd_una == 2 && inflight_count == 0 && stat_ack_count == 6 &&
                  slot_valid_vector == 0,
                  "post-wrap allocation and retirement use the new full-SN tags");
        end
    endtask

    task automatic test_una_cancelled_queue_accounting;
        begin
            $display("DIRECTED UNA cancellation retains queued logical retirement");
            reset_dut();
            rx_rto = 1000;
            send_segment(0, 0);
            accept_request(0, 0);
            start_active(0, 0);
            send_segment(0, 0);
            wait_request(1, 0);
            @(negedge clk);
            input_cmd = KCP_CMD_WINS;
            input_sn = 0;
            input_ts = 100;
            input_una = 2;
            input_wnd = SND_SLOTS;
            input_valid = 1'b1;
            m_req_ready = 1'b1;
            @(posedge clk);
            check(input_ready && m_req_valid && m_req_cancel,
                  "UNA and queued cancellation share a handshake");
            #1;
            check(dut.request_active_reg && active_req_sn == 0,
                  "queued cancellation preserves unrelated active request");
            check(dut.slot_valid[1] && !dut.slot_acked[1],
                  "UNA cancellation retains logical slot until scanned");
            @(negedge clk);
            input_valid = 1'b0;
            m_req_ready = 1'b0;
            complete_packet();
            wait_una(2);
            finish_active(0);
            repeat (4) @(negedge clk);
            #1;
            check(stat_ack_count == 2,
                  "UNA counts cancelled queued segment exactly once");
            check(snd_una == 2 && inflight_count == 0 && slot_valid_vector == 0,
                  "UNA cancelled queue drains logical and physical slots");
        end
    endtask

    task automatic prepare_first_sends(input integer count);
        integer sn;
        begin
            for (sn = 0; sn < count; sn = sn + 1) begin
                send_segment((sn & 1) ? 8 : 0, 0);
            end
            for (sn = 0; sn < count; sn = sn + 1) begin
                transmit_one(sn, 0);
            end
        end
    endtask

    task automatic test_fast_round_competition;
        integer acks_before;
        begin
            $display("DIRECTED FAST round with active/queued ACK and continued input");
            reset_dut();
            cfg_nocwnd = 1'b0;
            cfg_fastresend = 1;
            rx_rto = 100;
            deposit_congestion(4, 2, 64);
            prepare_first_sends(4);
            check(stat_fast_count == 0 && stat_timeout_count == 0, "FAST setup statistics");

            current_ms = 110;
            send_input_event(KCP_CMD_ACK, 3, 110, 0, SND_SLOTS);
            complete_packet();
            acks_before = stat_ack_count;
            wait_request(1, 2);
            accept_request(1, 2);
            start_active(1, 2);
            wait_request(2, 2);
            check(stat_fast_count == 1, "FAST statistic counts actual first wire beat only");
            check(dut.retrans_round_active_reg, "FAST aggregation round active");
            check(cwnd == 4 && ssthresh == 2, "FAST backoff waits for drained round");

            send_input_event(KCP_CMD_ACK, 0, 110, 0, SND_SLOTS);
            @(posedge clk);
            #1;
            check(stat_ack_count == acks_before + 1, "input ACK accepted during FAST round");
            wait_slot_free(0);
            check(!dut.slot_valid[0], "ACK during FAST retires pending retransmission snapshot");
            cov_fast_input_race = cov_fast_input_race + 1;
            cov_stale_decision_drop = cov_stale_decision_drop + 1;

            send_input_event(KCP_CMD_ACK, 1, 110, 2, SND_SLOTS);
            wait_una(2);
            #1;
            check(dut.slot_valid[1] && dut.slot_busy[1] && dut.slot_acked[1],
                  "active FAST request ACK retains physical slot");
            cov_ack_active = cov_ack_active + 1;
            cov_ack_una_same = cov_ack_una_same + 1;

            complete_packet();
            check(packet_ready || dut.ca_state_reg != 0, "packet completion not blocked by FAST output queue");
            repeat (8) begin
                @(negedge clk);
                check(m_req_valid && m_req_sn == 2, "FAST queued request remains stable under backpressure");
                check(stat_fast_count == 1, "queued FAST request does not count before start");
            end
            finish_active(1);
            accept_request(2, 2);
            start_active(2, 2);
            finish_active(2);
            wait_round_commit();
            #1;
            check(stat_fast_count == 2, "ACKed FAST snapshot is not retransmitted");
            check(cwnd == 3 && ssthresh == 2 && dut.incr == 48,
                  "official FAST backoff cwnd=ssthresh+resent");
            cov_fast_backoff = cov_fast_backoff + 1;

            send_input_event(KCP_CMD_WINS, 0, 110, 4, SND_SLOTS);
            complete_packet();
            wait_una(4);
            #1;
            check(stat_ack_count == 4, "FAST scenario unique ACK total");
        end
    endtask

    task automatic test_timeout_round_competition;
        begin
            $display("DIRECTED RTO round with continued input and official backoff");
            reset_dut();
            cfg_nocwnd = 1'b0;
            cfg_fastresend = 1;
            cfg_nodelay = 0;
            rx_rto = 20;
            deposit_congestion(6, 2, 96);
            prepare_first_sends(3);
            current_ms = 1000;
            wait_request(1, 1);
            accept_request(1, 1);
            start_active(1, 1);
            @(posedge clk);
            #1;
            check(dut.slot_rto[1] == 40 && dut.slot_resendts[1] == 1040,
                  "nodelay=0 RTO doubles and re-arms at actual start");
            check(dut.slot_xmit[1] == 2, "RTO increments xmit at actual start");
            wait_request(2, 1);
            check(stat_timeout_count == 1 && cwnd == 6,
                  "queued RTO has no early statistic or backoff");

            send_input_event(KCP_CMD_ACK, 0, 1000, 0, SND_SLOTS);
            @(posedge clk);
            #1;
            check(stat_ack_count == 1, "RTO-round input ACK is counted once");
            wait_slot_free(0);
            check(!dut.slot_valid[0], "RTO-round input ACK retires stale snapshot");
            cov_rto_input_race = cov_rto_input_race + 1;
            cov_stale_decision_drop = cov_stale_decision_drop + 1;
            send_input_event(KCP_CMD_WINS, 0, 1000, 0, SND_SLOTS);
            complete_packet();
            repeat (6) begin
                @(negedge clk);
                check(cwnd == 6 && ssthresh == 2, "RTO backoff waits for actual retransmissions");
            end
            finish_active(1);
            accept_request(2, 1);
            start_active(2, 1);
            finish_active(2);
            wait_round_commit();
            #1;
            check(stat_timeout_count == 2, "two RTO starts share one round");
            check(cwnd == 1 && ssthresh == 3 && dut.incr == 16,
                  "official timeout backoff uses one prior cwnd");
            cov_timeout_backoff = cov_timeout_backoff + 1;

            send_input_event(KCP_CMD_WINS, 0, 1000, 3, SND_SLOTS);
            complete_packet();
            wait_una(3);
            #1;
            check(stat_ack_count == 3, "RTO scenario unique ACK total");
        end
    endtask

    task automatic test_slow_start_and_ca;
        begin
            $display("DIRECTED normal-mode credit, slow start and integer CA");
            reset_dut();
            cfg_nocwnd = 1'b0;
            cfg_snd_wnd = 4;
            rx_rto = 1000;
            repeat (6) @(posedge clk);
            #1;
            check(cwnd == 1 && ssthresh == 2 && dut.incr == MSS, "initial normal congestion state");
            send_segment(0, 0);
            transmit_one(0, 0);
            @(negedge clk);
            s_seg_valid = 1'b1;
            s_seg_len = 0;
            repeat (5) begin
                @(posedge clk);
                #1;
                check(snd_nxt == 1 && !s_seg_ready, "cwnd=1 supplies only one credit");
            end
            @(negedge clk);
            s_seg_valid = 1'b0;
            cov_window_credit = cov_window_credit + 1;

            send_input_event(KCP_CMD_ACK, 0, 100, 1, 4);
            complete_packet();
            wait_ca_idle();
            #1;
            check(cwnd == 2 && ssthresh == 2 && dut.incr == 32,
                  "official slow start increments cwnd and incr by one MSS");
            cov_slow_start = cov_slow_start + 1;

            send_segment(0, 0);
            send_segment(0, 0);
            transmit_one(1, 0);
            transmit_one(2, 0);
            send_input_event(KCP_CMD_ACK, 1, 100, 2, 4);
            send_input_event(KCP_CMD_ACK, 2, 100, 3, 4);
            complete_packet();
            wait_ca_idle();
            #1;
            check(cwnd == 2 && ssthresh == 2 && dut.incr == 41,
                  "official CA incr=32+256/32+16/16 without cwnd increment");
            cov_congestion_avoidance = cov_congestion_avoidance + 1;

            send_segment(0, 0);
            transmit_one(3, 0);
            send_input_event(KCP_CMD_ACK, 3, 100, 4, 4);
            complete_packet();
            wait_ca_idle();
            #1;
            check(cwnd == 3 && ssthresh == 2 && dut.incr == 48,
                  "official CA ceil(incr/MSS) boundary increments cwnd");
            cov_congestion_avoidance = cov_congestion_avoidance + 1;
            check(stat_ack_count == 4, "normal-mode ACK accounting");
        end
    endtask

    task automatic drive_slow_start_sample;
        begin
            send_segment(0, 0);
            transmit_one(0, 0);
            send_input_event(KCP_CMD_ACK, 0, 100, 1, 4);
            complete_packet();
            wait_ca_idle();
            #1;
            check(cwnd == 2 && ssthresh == 2 && dut.incr == 32,
                  "post-reset slow-start sample restores cwnd/incr");
        end
    endtask

    task automatic drive_first_ca_sample;
        begin
            send_segment(0, 0);
            send_segment(0, 0);
            transmit_one(1, 0);
            transmit_one(2, 0);
            send_input_event(KCP_CMD_ACK, 1, 100, 2, 4);
            send_input_event(KCP_CMD_ACK, 2, 100, 3, 4);
            complete_packet();
        end
    endtask

    task automatic finish_first_ca_sample;
        begin
            wait_ca_idle();
            #1;
            check(cwnd == 2 && ssthresh == 2 && dut.incr == 41,
                  "post-reset CA sample produces the expected integer result");
        end
    endtask

    task automatic start_normal_ca_reset_sample;
        begin
            reset_dut();
            cfg_nocwnd = 1'b0;
            cfg_snd_wnd = 4;
            rx_rto = 1000;
            repeat (6) @(posedge clk);
            #1;
            check(cwnd == 1 && ssthresh == 2 && dut.incr == MSS,
                  "CA reset scenario starts from normal congestion state");
            drive_slow_start_sample();
        end
    endtask

    task automatic synchronous_ca_reset;
        begin
            rst = 1'b1;
            repeat (4) begin
                @(posedge clk);
                #1;
                check(dut.ca_state_reg == 0 && dut.ca_count_reg == 0 &&
                      cwnd == 1 && ssthresh == 2 && dut.incr == MSS &&
                      stat_ack_count == 0,
                      "synchronous reset immediately clears CA and congestion state");
            end
            @(negedge clk);
            rst = 1'b0;
            repeat (40) begin
                @(posedge clk);
                #1;
                check(dut.ca_state_reg == 0 && dut.ca_count_reg == 0 &&
                      cwnd == 1 && ssthresh == 2 && dut.incr == MSS &&
                      stat_ack_count == 0,
                      "reset CA iteration has no delayed cwnd/incr writeback");
            end
        end
    endtask

    task automatic recover_normal_after_ca_reset;
        begin
            drive_slow_start_sample();
            drive_first_ca_sample();
            finish_first_ca_sample();
            check(stat_ack_count == 3 && dut.ca_state_reg == 0,
                  "normal ACK samples recover after CA reset");
        end
    endtask

    task automatic test_ca_div_ceil_sync_reset;
        integer timeout;
        begin
            $display("DIRECTED synchronous reset during CA_DIV_CEIL iteration");
            start_normal_ca_reset_sample();
            drive_first_ca_sample();
            finish_first_ca_sample();
            send_segment(0, 0);
            transmit_one(3, 0);
            send_input_event(KCP_CMD_ACK, 3, 100, 4, 4);
            complete_packet();
            timeout = 0;
            while (!(dut.ca_state_reg == 3 && dut.ca_count_reg == 6)) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 100) begin
                    check(1'b0, "CA_DIV_CEIL iteration was not reached for reset");
                end
            end
            check(cwnd == 2 && dut.incr == 41 && dut.ca_incr_result_reg == 48 &&
                  dut.ca_divisor_reg == MSS,
                  "reset targets a real CA_DIV_CEIL iteration at the cwnd boundary");
            synchronous_ca_reset();
            recover_normal_after_ca_reset();
            cov_ca_div_ceil_reset = cov_ca_div_ceil_reset + 1;
        end
    endtask

    task automatic test_ca_evaluate_sync_reset;
        integer timeout;
        begin
            $display("DIRECTED synchronous reset during CA_EVALUATE");
            start_normal_ca_reset_sample();
            drive_first_ca_sample();
            timeout = 0;
            while (dut.ca_state_reg != 2) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 100) begin
                    check(1'b0, "CA_EVALUATE was not reached for reset");
                end
            end
            check(cwnd == 2 && dut.incr == 32 && dut.ca_incr_result_reg == 41,
                  "reset targets real CA_EVALUATE before its pending commit");
            synchronous_ca_reset();
            recover_normal_after_ca_reset();
            cov_ca_evaluate_reset = cov_ca_evaluate_reset + 1;
        end
    endtask

    function automatic integer keep_bytes(input logic [7:0] keep);
        integer lane;
        begin
            keep_bytes = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_bytes = keep_bytes + keep[lane];
            end
        end
    endfunction

    logic request_done_d;
    logic [31:0] request_done_sn_d;

    always @(posedge clk) begin
        if (rst) begin
            request_done_d <= 1'b0;
            request_done_sn_d <= 0;
            req_stall_d <= 1'b0;
            previous_ack_count <= 0;
            previous_timeout_count <= 0;
            previous_fast_count <= 0;
        end else begin
            if (req_stall_d) begin
                check(m_req_valid, "m_req_valid held until ready");
                check(m_req_sn == req_sn_d && m_req_frg == req_frg_d &&
                      m_req_len == req_len_d && m_req_slot == req_slot_d &&
                      m_req_ts == req_ts_d && m_req_una == req_una_d &&
                      m_req_wnd == req_wnd_d && m_req_reason == req_reason_d,
                      "complete request payload stable under backpressure");
            end
            req_stall_d <= m_req_valid && !m_req_ready;
            if (m_req_valid && !m_req_ready) begin
                req_sn_d <= m_req_sn;
                req_frg_d <= m_req_frg;
                req_len_d <= m_req_len;
                req_slot_d <= m_req_slot;
                req_ts_d <= m_req_ts;
                req_una_d <= m_req_una;
                req_wnd_d <= m_req_wnd;
                req_reason_d <= m_req_reason;
            end
            if (request_start) begin
                check(dut.request_active_reg, "request_start only with active request");
            end
            request_done_d <= request_done;
            request_done_sn_d <= request_done_sn;
            if (request_done && (!request_done_d || request_done_sn != request_done_sn_d)) begin
                if ($test$plusargs("TX_FIFO_TRACE")) begin
                    $display("TX_DONE_TRACE t=%0t active=%b done_sn=%0d active_sn=%0d cancel=%b",
                             $time, dut.request_active_reg, request_done_sn,
                             active_req_sn, m_req_cancel);
                end
                check(dut.request_active_reg && request_done_sn == active_req_sn,
                      "request_done tag matches active request");
            end
            if (stat_ack_count < previous_ack_count ||
                stat_timeout_count < previous_timeout_count ||
                stat_fast_count < previous_fast_count) begin
                check(1'b0, "statistics are monotonic outside reset");
            end
            previous_ack_count <= stat_ack_count;
            previous_timeout_count <= stat_timeout_count;
            previous_fast_count <= stat_fast_count;

            if ($test$plusargs("TX_TRACE") && random_mode &&
                ((m_req_valid && m_req_ready && m_req_cancel) || request_done ||
                 (input_valid && input_ready && input_una > snd_una))) begin
                $display("TX_TRACE t=%0t state=%0d una=%0d ack=%0d/%0d cancel=%0d req_sn=%0d input=%0d/%0d done=%0d/%0d state_una=%0d",
                         $time, dut.state_reg, snd_una, stat_ack_count, ref_expected_acks,
                         m_req_valid && m_req_ready && m_req_cancel, m_req_sn,
                         input_sn, input_una, request_done, request_done_sn,
                         dut.una_target_reg);
            end
            if (random_mode) begin
                if (ref_una_busy) begin
                    if (ref_una_cursor == ref_una_target) begin
                        ref_una_busy = 0;
                        if (ref_ack_pending) begin
                            if (ref_ack_sn >= ref_una_cursor && ref_ack_sn < snd_nxt &&
                                ref_allocated[ref_ack_sn]) begin
                                ref_allocated[ref_ack_sn] = 1'b0;
                                ref_expected_acks = ref_expected_acks + 1;
                            end
                            ref_ack_pending = 0;
                        end
                    end else begin
                        if (ref_allocated[ref_una_cursor]) begin
                            ref_allocated[ref_una_cursor] = 1'b0;
                            ref_expected_acks = ref_expected_acks + 1;
                        end
                        ref_una_cursor = ref_una_cursor + 1;
                    end
                end
                if (s_seg_valid && s_seg_ready) begin
                    check(snd_nxt < MAX_SN, "random SN remains in model range");
                    check(!ref_allocated[snd_nxt], "random allocation is logically new");
                    check(!dut.slot_valid[snd_nxt[SLOT_W-1:0]],
                          "random allocation never overwrites physical slot");
                    check(inflight_count < (cfg_nocwnd ?
                          ((cfg_snd_wnd < rmt_wnd) ? cfg_snd_wnd : rmt_wnd) :
                          ((cwnd < ((cfg_snd_wnd < rmt_wnd) ? cfg_snd_wnd : rmt_wnd)) ?
                           cwnd : ((cfg_snd_wnd < rmt_wnd) ? cfg_snd_wnd : rmt_wnd))),
                          "random descriptor admitted with positive effective-window credit");
                    ref_allocated[snd_nxt] = 1'b1;
                    ref_sent_once[snd_nxt] = 1'b0;
                end
                if (m_req_valid && m_req_ready && m_req_reason != 0) begin
                    check(m_req_sn < MAX_SN, "random retransmission SN model range");
                end
                if (request_start) begin
                    check(active_req_sn < MAX_SN, "random start SN model range");
                    if (dut.active_req_reason_reg != 0) begin
                        if (!ref_allocated[active_req_sn]) begin
                            cov_active_ack_retrans = cov_active_ack_retrans + 1;
                        end else begin
                            cov_checked_retrans_start = cov_checked_retrans_start + 1;
                        end
                    end
                    ref_sent_once[active_req_sn] = 1'b1;
                    if (dut.active_req_reason_reg == 1) begin
                        cov_random_rto_start = cov_random_rto_start + 1;
                    end else if (dut.active_req_reason_reg == 2) begin
                        cov_random_fast_start = cov_random_fast_start + 1;
                    end
                end
                if (input_valid && input_ready) begin
                    if (snd_una < input_una) begin
                        ref_una_busy = 1;
                        ref_una_cursor = snd_una;
                        ref_una_target = (input_una < snd_nxt) ? input_una : snd_nxt;
                        ref_ack_pending = input_cmd == KCP_CMD_ACK && input_sn < MAX_SN &&
                                          input_sn >= snd_una && input_sn < snd_nxt &&
                                          ref_allocated[input_sn];
                        ref_ack_sn = input_sn;
                        cov_random_una = cov_random_una + 1;
                    end else if (input_cmd == KCP_CMD_ACK && input_sn < MAX_SN &&
                                 input_sn >= snd_una && input_sn < snd_nxt &&
                                 ref_allocated[input_sn]) begin
                        ref_allocated[input_sn] = 1'b0;
                        ref_expected_acks = ref_expected_acks + 1;
                    end
                    if (input_cmd == KCP_CMD_ACK) begin
                        cov_random_ack = cov_random_ack + 1;
                    end
                end
            end
        end
    end

    integer monitor_slot;
    always @(posedge clk) begin
                   #1;
        if (rst) begin
            release_nonbusy_d <= 0;
        end else begin
            for (int release_slot = 0; release_slot < SND_SLOTS; release_slot = release_slot + 1) begin
                release_nonbusy_d[release_slot] <=
                    (dut.direct_release_mask_reg[release_slot] &&
                     !dut.direct_release_busy_group_reg[release_slot/8][release_slot%8]) ||
                    (dut.protocol_release_mask_reg[release_slot] &&
                     !dut.protocol_release_busy_group_reg[release_slot/8][release_slot%8]);
            end
        end
        if (!rst && monitor_enable) begin
            check(inflight_count == snd_nxt - snd_una, "inflight equals logical [UNA,NXT) span");
            if ((^{s_seg_ready, input_ready, packet_ready, m_req_valid,
                   slot_valid_vector, stat_ack_count, stat_timeout_count,
                   stat_fast_count}) === 1'bx) begin
                $display("CONTROL_X ready=%b/%b/%b req=%b slots=%b stats=%0d/%0d/%0d",
                         s_seg_ready, input_ready, packet_ready, m_req_valid,
                         slot_valid_vector, stat_ack_count, stat_timeout_count, stat_fast_count);
            end
            check((^{s_seg_ready, input_ready, packet_ready, m_req_valid,
                    slot_valid_vector, stat_ack_count, stat_timeout_count,
                    stat_fast_count}) !== 1'bx, "control outputs never contain X");
            if (dut.request_active_reg && m_req_valid) begin
                check(active_req_sn != m_req_sn, "active and queued requests name different slots");
            end
            for (monitor_slot = 0; monitor_slot < SND_SLOTS; monitor_slot = monitor_slot + 1) begin
                check(slot_valid_vector[monitor_slot] == dut.slot_valid[monitor_slot],
                      "slot_valid_vector matches physical allocation");
                if (!dut.slot_valid[monitor_slot] && !dut.slot_acked[monitor_slot]) begin
                    physical_failure_reported[monitor_slot] = 1'b0;
                end
                if (release_nonbusy_d[monitor_slot]) begin
                    check(!dut.slot_valid[monitor_slot],
                          "registered non-busy release completes in one cycle");
                end
                if (((dut.slot_acked[monitor_slot] &&
                      (!dut.slot_valid[monitor_slot] || !dut.slot_busy[monitor_slot])) ||
                     (dut.slot_valid[monitor_slot] && dut.slot_sn[monitor_slot] < snd_una &&
                      !dut.slot_busy[monitor_slot])) &&
                    !(dut.ack_flag_valid_reg && dut.ack_flag_slot_reg == monitor_slot) &&
                    !physical_failure_reported[monitor_slot]) begin
                    physical_failure_reported[monitor_slot] = 1'b1;
                    record_failure($sformatf(
                        "physical slot%0d SN%0d leaked at UNA%0d: valid=%0b busy=%0b acked=%0b",
                        monitor_slot, dut.slot_sn[monitor_slot], snd_una,
                        dut.slot_valid[monitor_slot], dut.slot_busy[monitor_slot],
                        dut.slot_acked[monitor_slot]));
                end
            end
            if (random_mode) begin
                if (stat_ack_count != ref_expected_acks) begin
                    $display("MODEL_DIFF expected=%0d actual=%0d state=%0d ref_cursor=%0d ref_target=%0d ref_busy=%0d ref_ack_pending=%0d input_sn=%0d input_una=%0d input_cmd=%0d una_target=%0d ack_pending=%0d",
                             ref_expected_acks, stat_ack_count, dut.state_reg,
                             ref_una_cursor, ref_una_target, ref_una_busy,
                             ref_ack_pending, input_sn, input_una, input_cmd,
                             dut.una_target_reg, dut.ack_pending_reg);
                end
                check(stat_ack_count == ref_expected_acks,
                      "hardware ACK statistics track the cycle-accurate unique logical model");
            end
        end
    end

    task automatic random_stress;
        integer cycle;
        integer fast_start_before;
        integer choice;
        integer index;
        integer candidate;
        integer scan_start;
        integer payload_remaining;
        integer payload_sent;
        integer payload_sn;
        integer enc_active;
        integer enc_started;
        integer enc_sn;
        integer enc_age;
        integer req_fire;
        integer seg_fire;
        integer input_fire;
        integer packet_fire;
        integer payload_fire;
        integer done_fire;
        integer start_fire;
        integer beat;
        integer drain;
        integer throwaway;
        begin
            $display("RANDOM fixed-seed ACK/UNA/retransmission competition seed=0x%08x cycles=%0d",
                     FIXED_SEED, RANDOM_CYCLES);
            reset_dut();
            random_seed = FIXED_SEED;
            throwaway = $urandom(random_seed);
            cfg_nocwnd = 1'b0;
            cfg_fastresend = 1;
            cfg_fastlimit = 0;
            cfg_nodelay = 0;
            cfg_snd_wnd = 4;
            rx_rto = 30;
            deposit_congestion(4, 2, 64);
            random_mode = 1'b1;

            $display("DIRECTED deterministic FAST start for random-model coverage");
            prepare_first_sends(4);
            current_ms = 110;
            send_input_event(KCP_CMD_ACK, 3, 110, 0, SND_SLOTS);
            complete_packet();
            accept_request(1, 2);
            fast_start_before = cov_random_fast_start;
            start_active(1, 2);
            check(cov_random_fast_start == fast_start_before + 1,
                  "deterministic FAST request increments random-start coverage once");
            check(stat_fast_count == 1,
                  "deterministic FAST request reaches a real wire start");
            finish_active(1);

            reset_dut();
            random_seed = FIXED_SEED;
            throwaway = $urandom(random_seed);
            cfg_nocwnd = 1'b0;
            cfg_fastresend = 1;
            cfg_fastlimit = 0;
            cfg_nodelay = 0;
            cfg_snd_wnd = 4;
            rx_rto = 30;
            deposit_congestion(4, 2, 64);
            random_mode = 1'b1;
            payload_remaining = 0;
            payload_sent = 0;
            payload_sn = 0;
            enc_active = 0;
            enc_started = 0;
            enc_sn = 0;
            enc_age = 0;

            for (cycle = 0; cycle < RANDOM_CYCLES; cycle = cycle + 1) begin
                @(negedge clk);
                if (cycle < RANDOM_CYCLES / 2) begin
                    rx_rto = 30;
                    if ((cycle & 3) == 3) current_ms = current_ms + 1'b1;
                end else begin
                    rx_rto = 4;
                    current_ms = current_ms + 1'b1;
                end
                request_start = 1'b0;
                request_done = 1'b0;
                m_payload_write_ready = ($urandom_range(0, 3) != 0);

                if (enc_active) begin
                    enc_age = enc_age + 1;
                    if (!enc_started && $urandom_range(0, 2) != 0) begin
                        request_start = 1'b1;
                    end else if (enc_started && enc_age > 2 && $urandom_range(0, 2) != 0 &&
                                 !(input_valid && input_ready && input_cmd == KCP_CMD_ACK &&
                                   input_sn == enc_sn && input_una > snd_una)) begin
                        request_done = 1'b1;
                        request_done_sn = enc_sn;
                    end
                end
                if (enc_active && !request_done) begin
                    m_req_ready = 1'b0;
                end else begin
                    m_req_ready = ($urandom_range(0, 3) != 0);
                end

                if (!s_seg_valid && payload_remaining == 0 && snd_nxt < 180 &&
                    $urandom_range(0, 3) == 0) begin
                    choice = $urandom_range(0, 3);
                    s_seg_len = (choice == 0) ? 0 : ((choice == 1) ? 8 : 16);
                    s_seg_frg = $urandom_range(0, 3);
                    s_seg_valid = 1'b1;
                end
                if (payload_remaining != 0) begin
                    beat = (payload_remaining > 8) ? 8 : payload_remaining;
                    s_payload_axis_tvalid = 1'b1;
                    s_payload_axis_tkeep = (8'h01 << beat) - 1'b1;
                    s_payload_axis_tlast = (payload_remaining <= 8);
                    s_payload_axis_tdata = {8{8'h80 ^ payload_sn[7:0]}} ^ payload_sent;
                end else begin
                    s_payload_axis_tvalid = 1'b0;
                    s_payload_axis_tlast = 1'b0;
                    s_payload_axis_tkeep = 0;
                end

                if (!input_valid && $urandom_range(0, 4) == 0) begin
                    choice = $urandom_range(0, 9);
                    candidate = -1;
                    scan_start = $urandom_range(0, MAX_SN-1);
                    if (choice < 6) begin
                        for (index = 0; index < MAX_SN; index = index + 1) begin
                            if (candidate < 0 && ref_allocated[(scan_start + index) % MAX_SN] &&
                                ref_sent_once[(scan_start + index) % MAX_SN]) begin
                                candidate = (scan_start + index) % MAX_SN;
                            end
                        end
                    end else if (choice < 8) begin
                        for (index = 0; index < MAX_SN; index = index + 1) begin
                            if (candidate < 0 && (scan_start + index) % MAX_SN < snd_nxt &&
                                !ref_allocated[(scan_start + index) % MAX_SN]) begin
                                candidate = (scan_start + index) % MAX_SN;
                            end
                        end
                    end
                    if (choice == 9) begin
                        input_cmd = KCP_CMD_WINS;
                        input_sn = 0;
                        input_una = ($urandom_range(0, 2) == 0) ? snd_nxt : snd_una;
                    end else if (choice == 8 || candidate < 0) begin
                        input_cmd = KCP_CMD_ACK;
                        input_sn = snd_nxt + $urandom_range(1, 3);
                        input_una = snd_una;
                    end else begin
                        input_cmd = KCP_CMD_ACK;
                        input_sn = candidate;
                        if (ref_allocated[candidate] && $urandom_range(0, 2) == 0) begin
                            input_una = candidate + 1;
                        end else begin
                            input_una = snd_una;
                        end
                    end
                    input_ts = current_ms;
                    input_wnd = SND_SLOTS;
                    input_valid = 1'b1;
                    packet_done = 1'b0;
                end else if (!input_valid && !packet_done && $urandom_range(0, 7) == 0) begin
                    packet_done = 1'b1;
                end
                if (request_done && input_valid && input_ready &&
                    input_cmd == KCP_CMD_ACK && input_sn == enc_sn && input_una > snd_una) begin
                    request_done = 1'b0;
                    m_req_ready = 1'b0;
                end

                @(posedge clk);
                req_fire = m_req_valid && m_req_ready;
                seg_fire = s_seg_valid && s_seg_ready;
                input_fire = input_valid && input_ready;
                packet_fire = packet_done && packet_ready;
                payload_fire = s_payload_axis_tvalid && s_payload_axis_tready;
                done_fire = request_done;
                start_fire = request_start;
                if (start_fire) begin
                    check(enc_active && active_req_sn == enc_sn, "random encoder start bookkeeping");
                    enc_started = 1;
                end
                if (done_fire) begin
                    check(enc_active && request_done_sn == enc_sn, "random encoder done bookkeeping");
                    enc_active = 0;
                    enc_started = 0;
                    enc_age = 0;
                end
                if (req_fire) begin
                    check(!enc_active || done_fire, "random encoder accepts only one active request");
                    if (m_req_cancel) begin
                        enc_active = 0;
                        enc_started = 0;
                        enc_age = 0;
                    end else begin
                        enc_active = 1;
                        enc_started = 0;
                        enc_sn = m_req_sn;
                        enc_age = 0;
                    end
                end
                if (seg_fire) begin
                    payload_remaining = s_seg_len;
                    payload_sent = 0;
                    payload_sn = snd_nxt;
                end
                if (payload_fire) begin
                    beat = keep_bytes(s_payload_axis_tkeep);
                    payload_remaining = payload_remaining - beat;
                    payload_sent = payload_sent + beat;
                    check(payload_remaining >= 0, "random payload does not overrun descriptor");
                end
                #1;
                if (seg_fire) s_seg_valid = 1'b0;
                if (input_fire) input_valid = 1'b0;
                if (packet_fire) packet_done = 1'b0;
                cov_random_cycles = cov_random_cycles + 1;
                if (m_req_valid && !m_req_ready) begin
                    cov_random_req_stall = cov_random_req_stall + 1;
                end
            end

            @(negedge clk);
            cfg_fastresend = 0;
            rx_rto = 60000;
            input_valid = 1'b0;
            packet_done = 1'b0;
            s_seg_valid = 1'b0;
            request_start = 1'b0;
            request_done = 1'b0;
            m_payload_write_ready = 1'b1;

            drain = 0;
            while (drain < 2000) begin
                @(negedge clk);
                request_start = 1'b0;
                request_done = 1'b0;
                if (enc_active && !enc_started) begin
                    request_start = 1'b1;
                end else if (enc_active && enc_started && enc_age > 1) begin
                    request_done = 1'b1;
                    request_done_sn = enc_sn;
                end
                m_req_ready = !enc_active || request_done;
                if (payload_remaining != 0) begin
                    beat = (payload_remaining > 8) ? 8 : payload_remaining;
                    s_payload_axis_tvalid = 1'b1;
                    s_payload_axis_tkeep = (8'h01 << beat) - 1'b1;
                    s_payload_axis_tlast = (payload_remaining <= 8);
                    s_payload_axis_tdata = {8{8'h80 ^ payload_sn[7:0]}} ^ payload_sent;
                end else begin
                    s_payload_axis_tvalid = 1'b0;
                    s_payload_axis_tlast = 1'b0;
                end
                @(posedge clk);
                req_fire = m_req_valid && m_req_ready;
                payload_fire = s_payload_axis_tvalid && s_payload_axis_tready;
                done_fire = request_done;
                start_fire = request_start;
                if (start_fire) enc_started = 1;
                if (done_fire) begin
                    enc_active = 0;
                    enc_started = 0;
                    enc_age = 0;
                end else if (enc_active) begin
                    enc_age = enc_age + 1;
                end
                if (req_fire) begin
                    check(!enc_active || done_fire, "drain active request replacement");
                    if (m_req_cancel) begin
                        enc_active = 0;
                        enc_started = 0;
                        enc_age = 0;
                    end else begin
                        enc_active = 1;
                        enc_started = 0;
                        enc_sn = m_req_sn;
                        enc_age = 0;
                    end
                end
                if (payload_fire) begin
                    beat = keep_bytes(s_payload_axis_tkeep);
                    payload_remaining = payload_remaining - beat;
                    payload_sent = payload_sent + beat;
                end
                #1;
                drain = drain + 1;
                if (!enc_active && !m_req_valid && payload_remaining == 0 &&
                    !dut.scan_decision_valid_reg && dut.state_reg == 0 &&
                    dut.ca_state_reg == 0 && !dut.retrans_round_active_reg) begin
                    drain = 2000;
                end
            end
            check(!enc_active && !m_req_valid && payload_remaining == 0,
                  "random drain completes encoder and payload");

            send_input_event(KCP_CMD_WINS, 0, current_ms, snd_nxt, SND_SLOTS);
            complete_packet();
            wait_una(snd_nxt);
            repeat (8) @(negedge clk);
            #1;
            $display("RANDOM_FINAL expected_ack=%0d hardware_ack=%0d ref_una_busy=%0d ref_ack_pending=%0d",
                     ref_expected_acks, stat_ack_count, ref_una_busy, ref_ack_pending);
            check(stat_ack_count == ref_expected_acks,
                  "random final ACK statistics equal unique logical retirements");
            check(inflight_count == 0 && snd_una == snd_nxt, "random final logical drain");
            if ((slot_valid_vector & ~physical_failure_reported) != 0) begin
                $display("STUCK_DEBUG encoder_busy=%b req_valid=%b req_slot=%0d active=%b active_sn=%0d done_pending=%b cancel_pending=%b scan_valid=%b scan_sn=%0d scan_slot=%0d",
                         dut.slot_encoder_busy_reg, dut.m_req_valid,
                         dut.m_req_slot, dut.request_active_reg, dut.active_req_sn,
                         dut.done_pending_reg, dut.cancel_pending_reg,
                         dut.scan_decision_valid_reg, dut.scan_sn_reg,
                         dut.scan_decision_slot_reg);
                for (int debug_slot = 0; debug_slot < SND_SLOTS; debug_slot = debug_slot + 1) begin
                    if (dut.slot_valid[debug_slot]) begin
                        $display("STUCK_SLOT index=%0d acked=%b encoder_busy=%b sn=%0d frg=%0d len=%0d xmit=%0d",
                                 debug_slot, dut.slot_acked[debug_slot], dut.slot_encoder_busy_reg[debug_slot],
                                 dut.slot_sn[debug_slot],
                                 dut.slot_frg[debug_slot], dut.slot_len[debug_slot], dut.slot_xmit[debug_slot]);
                    end
                end
                record_failure($sformatf("random final physical slots stuck: vector=%0b",
                                         slot_valid_vector));
            end
            random_mode = 1'b0;
        end
    endtask

    task automatic check_coverage;
        begin
            check(cov_payload_backpressure != 0, "coverage payload backpressure");
            check(cov_active_plus_queued != 0, "coverage active plus queued");
            check(cov_long_output_backpressure != 0, "coverage long output backpressure");
            check(cov_ack_active != 0, "coverage active ACK");
            check(cov_ack_una_same != 0, "coverage ACK plus UNA same event");
            check(cov_ack_una_adjacent != 0, "coverage adjacent ACK/UNA");
            check(cov_ack_done_race != 0, "coverage ACK/done race");
            check(cov_una_busy_retained != 0, "coverage busy UNA retention");
            check(cov_deferred_ack_state != 0, "coverage deferred ACK STATE_ACK");
            check(cov_deferred_ack_slot_reuse != 0, "coverage deferred ACK slot reuse");
            check(cov_payload_abort_pending_request != 0,
                  "coverage abort with completion pending and request/decision");
            check(cov_payload_abort_active != 0, "coverage active payload abort");
            check(cov_payload_abort_ready_slot != 0, "coverage ready-slot payload abort");
            check(cov_dead_link_wire_start != 0, "coverage dead-link real wire start");
            check(cov_dead_link_ack_sticky != 0, "coverage dead-link ACK persistence");
            check(cov_dead_link_reset != 0, "coverage dead-link RESET recovery");
            check(cov_slot_reuse_blocked != 0, "coverage physical reuse block");
            check(cov_slot_released_on_done != 0, "coverage done release");
            check(cov_out_of_order_ack != 0, "coverage out-of-order ACK");
            check(cov_duplicate_ack != 0, "coverage duplicate ACK");
            check(cov_invalid_ack != 0, "coverage invalid ACK");
            check(cov_stale_decision_drop != 0, "coverage stale decision drop");
            check(cov_fast_input_race != 0, "coverage FAST input race");
            check(cov_rto_input_race != 0, "coverage RTO input race");
            check(cov_fast_backoff != 0, "coverage FAST backoff");
            check(cov_timeout_backoff != 0, "coverage timeout backoff");
            check(cov_slow_start != 0, "coverage slow start");
            check(cov_congestion_avoidance > 1, "coverage CA boundaries");
            check(cov_ca_div_ceil_reset != 0, "coverage synchronous reset during CA_DIV_CEIL");
            check(cov_ca_evaluate_reset != 0, "coverage synchronous reset during CA_EVALUATE");
            check(cov_window_credit != 0, "coverage window credit");
            check(cov_random_cycles == RANDOM_CYCLES, "coverage random cycle count");
            check(cov_random_ack != 0, "coverage random ACK");
            check(cov_random_una != 0, "coverage random UNA");
            check(cov_random_rto_start != 0, "coverage random RTO start");
            check(cov_random_fast_start != 0, "coverage deterministic random-model FAST start");
            check(cov_fast_backoff != 0, "coverage directed FAST start and backoff");
            check(cov_random_req_stall != 0, "coverage random request stalls");
            check(cov_checked_retrans_start != 0, "coverage checked retransmission starts");
        end
    endtask

    initial begin
        rst = 1'b1;
        monitor_enable = 1'b0;
        random_mode = 1'b0;
        req_stall_d = 1'b0;
        check_count = 0;
        failure_count = 0;
        cov_payload_backpressure = 0;
        cov_active_plus_queued = 0;
        cov_long_output_backpressure = 0;
        cov_ack_active = 0;
        cov_ack_una_same = 0;
        cov_ack_una_adjacent = 0;
        cov_ack_done_race = 0;
        cov_una_busy_retained = 0;
        cov_deferred_ack_state = 0;
        cov_deferred_ack_slot_reuse = 0;
        cov_payload_abort_pending_request = 0;
        cov_payload_abort_active = 0;
        cov_payload_abort_ready_slot = 0;
        cov_dead_link_wire_start = 0;
        cov_dead_link_ack_sticky = 0;
        cov_dead_link_reset = 0;
        cov_slot_reuse_blocked = 0;
        cov_slot_released_on_done = 0;
        cov_out_of_order_ack = 0;
        cov_duplicate_ack = 0;
        cov_invalid_ack = 0;
        cov_stale_decision_drop = 0;
        cov_fast_input_race = 0;
        cov_rto_input_race = 0;
        cov_fast_backoff = 0;
        cov_timeout_backoff = 0;
        cov_slow_start = 0;
        cov_congestion_avoidance = 0;
        cov_ca_div_ceil_reset = 0;
        cov_ca_evaluate_reset = 0;
        cov_window_credit = 0;
        cov_random_cycles = 0;
        cov_random_ack = 0;
        cov_random_una = 0;
        cov_random_rto_start = 0;
        cov_random_fast_start = 0;
        cov_random_req_stall = 0;
        cov_checked_retrans_start = 0;
        cov_active_ack_retrans = 0;
        clear_drivers();
        #1;
        monitor_enable = 1'b1;

        test_una_cancelled_queue_accounting();
        test_active_una_and_slot_reuse();
        test_ack_done_and_una_races();
        test_fast_round_competition();
        test_timeout_round_competition();
        test_slow_start_and_ca();
        test_ca_div_ceil_sync_reset();
        test_ca_evaluate_sync_reset();
        test_deferred_ack_state_and_reuse();
        test_payload_abort_with_request_decision();
        test_payload_abort_active_payload();
        test_payload_abort_ready_slot();
        test_dead_link_start_ack_reset();
        random_stress();
        check_coverage();
        test_deferred_una_done();
        test_ack_una_done_three_way();
        test_start_and_allocate_same_cycle();
        test_active_duplicate_ack();
        test_sn_wraparound();

        $display("COVER payload_backpressure=%0d active_plus_queued=%0d long_backpressure=%0d",
                 cov_payload_backpressure, cov_active_plus_queued, cov_long_output_backpressure);
        $display("COVER ack_active=%0d ack_una_same=%0d ack_una_adjacent=%0d ack_done_race=%0d una_busy=%0d",
                 cov_ack_active, cov_ack_una_same, cov_ack_una_adjacent,
                 cov_ack_done_race, cov_una_busy_retained);
        $display("COVER deferred_ack_state=%0d deferred_ack_slot_reuse=%0d",
                 cov_deferred_ack_state, cov_deferred_ack_slot_reuse);
        $display("COVER abort_pending_request=%0d abort_active=%0d abort_ready_slot=%0d dead_link_start=%0d dead_link_ack_sticky=%0d dead_link_reset=%0d",
                 cov_payload_abort_pending_request, cov_payload_abort_active,
                 cov_payload_abort_ready_slot, cov_dead_link_wire_start,
                 cov_dead_link_ack_sticky, cov_dead_link_reset);
        $display("COVER reuse_blocked=%0d done_release=%0d out_of_order=%0d duplicate=%0d invalid=%0d stale_drop=%0d",
                 cov_slot_reuse_blocked, cov_slot_released_on_done, cov_out_of_order_ack,
                 cov_duplicate_ack, cov_invalid_ack, cov_stale_decision_drop);
        $display("COVER fast_input=%0d rto_input=%0d fast_backoff=%0d timeout_backoff=%0d slow_start=%0d ca=%0d credit=%0d",
                 cov_fast_input_race, cov_rto_input_race, cov_fast_backoff,
                 cov_timeout_backoff, cov_slow_start, cov_congestion_avoidance,
                 cov_window_credit);
        $display("COVER ca_div_ceil_reset=%0d ca_evaluate_reset=%0d",
                 cov_ca_div_ceil_reset, cov_ca_evaluate_reset);
        $display("COVER random_cycles=%0d random_ack=%0d random_una=%0d random_rto=%0d random_fast=%0d random_req_stall=%0d checked_retrans=%0d active_ack_retrans=%0d",
                 cov_random_cycles, cov_random_ack, cov_random_una,
                 cov_random_rto_start, cov_random_fast_start, cov_random_req_stall,
                 cov_checked_retrans_start, cov_active_ack_retrans);
        $display("ASSERTION_SUMMARY checks=%0d failures=%0d", check_count, failure_count);
        check(failure_count == 0, $sformatf("%0d stress assertions failed", failure_count));
        $display("KCP_TX_WINDOW_XSIM_PASS checks=%0d seed=0x%08x", check_count, FIXED_SEED);
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "global testbench watchdog");
    end
endmodule

`default_nettype wire
