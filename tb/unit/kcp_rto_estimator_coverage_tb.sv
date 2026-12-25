`timescale 1ns / 1ps
`default_nettype none

module kcp_rto_estimator_coverage_tb;
    localparam logic [1:0] STATE_IDLE = 2'd0;
    localparam logic [1:0] STATE_FILTER = 2'd1;
    localparam logic [1:0] STATE_COMMIT = 2'd2;

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic ack_valid = 0;
    wire logic ack_ready;
    logic [31:0] current_ms = 0;
    logic [31:0] ack_ts = 0;
    logic [31:0] interval_ms = 10;
    logic [31:0] min_rto_ms = 100;
    wire logic signed [31:0] srtt_ms;
    wire logic signed [31:0] rttval_ms;
    wire logic signed [31:0] rto_ms;
    wire logic sample_valid;
    wire logic update_valid;

    kcp_rto_estimator dut (
        .clk(clk), .rst(rst),
        .ack_valid(ack_valid), .ack_ready(ack_ready),
        .current_ms(current_ms), .ack_ts(ack_ts),
        .interval_ms(interval_ms), .min_rto_ms(min_rto_ms),
        .srtt_ms(srtt_ms), .rttval_ms(rttval_ms), .rto_ms(rto_ms),
        .sample_valid(sample_valid), .update_valid(update_valid)
    );

    string current_case = "initialization";
    integer accepted_count = 0;
    integer sample_pulse_count = 0;
    integer update_pulse_count = 0;
    integer cancelled_sample_count = 0;
    integer inflight_count = 0;

    integer cov_first_sample = 0;
    integer cov_subsequent_sample = 0;
    integer cov_min_clamp = 0;
    integer cov_max_clamp = 0;
    integer cov_interval_cases = 0;
    integer cov_future_filter = 0;
    integer cov_ack_valid_filter = 0;
    integer cov_wrap_samples = 0;
    integer cov_filter_backpressure = 0;
    integer cov_commit_backpressure = 0;
    integer cov_filter_reset = 0;
    integer cov_commit_reset = 0;

    integer cov_idle_idle = 0;
    integer cov_idle_filter = 0;
    integer cov_filter_commit = 0;
    integer cov_commit_idle = 0;
    logic fsm_previous_valid = 0;
    logic [1:0] fsm_previous_state = STATE_IDLE;

    logic input_stall_active = 0;
    logic [31:0] held_current_ms = 0;
    logic [31:0] held_ack_ts = 0;
    logic [31:0] held_interval_ms = 0;
    logic [31:0] held_min_rto_ms = 0;

    task automatic fail(input string text);
        begin
            $display("CHECK_FAILURE case=%s time=%0t %s", current_case, $time, text);
            $fatal(1, "kcp_rto_estimator coverage test failed");
        end
    endtask

    task automatic check_that(input logic condition, input string text);
        begin
            if (condition !== 1'b1) begin
                fail(text);
            end
        end
    endtask

    task automatic check_reset_state;
        begin
            check_that(rst || dut.state_reg == STATE_IDLE, "reset did not return FSM to IDLE");
            check_that(srtt_ms == 0 && rttval_ms == 0 && rto_ms == 200,
                       "reset estimator outputs are not 0/0/200");
            check_that(dut.rtt_sample_reg == 0 && dut.srtt_pending_reg == 0 &&
                       dut.rttval_pending_reg == 0, "reset did not clear pending sample state");
            check_that(!sample_valid && !update_valid, "reset left a sample/update pulse asserted");
            check_that(ack_ready, "reset did not restore ACK readiness");
        end
    endtask

    always @(posedge clk) begin : monitor_acceptance
        if (!rst && ack_valid && ack_ready && kcp_pkg::kcp_ge(current_ms, ack_ts)) begin
            accepted_count = accepted_count + 1;
        end
    end

    always @(negedge clk) begin : monitor_pulses_and_coverage
        if (rst) begin
            inflight_count = 0;
            fsm_previous_valid = 0;
            fsm_previous_state = STATE_IDLE;
            input_stall_active = 0;
        end else begin
            check_that(dut.state_reg == STATE_IDLE || dut.state_reg == STATE_FILTER ||
                       dut.state_reg == STATE_COMMIT, "FSM entered an illegal state");
            check_that(ack_ready == (dut.state_reg == STATE_IDLE),
                       "ack_ready does not match the FSM state");
            check_that((sample_valid === 1'b0 || sample_valid === 1'b1) &&
                       (update_valid === 1'b0 || update_valid === 1'b1),
                       "sample/update valid contains X or Z");

            if (sample_valid) begin
                sample_pulse_count = sample_pulse_count + 1;
                inflight_count = inflight_count + 1;
                check_that(inflight_count == 1, "more than one sample is in flight");
            end
            if (update_valid) begin
                update_pulse_count = update_pulse_count + 1;
                check_that(inflight_count == 1, "update arrived without an accepted sample");
                inflight_count = inflight_count - 1;
            end

            if (!fsm_previous_valid) begin
                fsm_previous_valid = 1;
            end else begin
                case (fsm_previous_state)
                    STATE_IDLE: begin
                        case (dut.state_reg)
                            STATE_IDLE: cov_idle_idle = cov_idle_idle + 1;
                            STATE_FILTER: cov_idle_filter = cov_idle_filter + 1;
                            default: fail("illegal IDLE FSM transition");
                        endcase
                    end
                    STATE_FILTER: begin
                        check_that(dut.state_reg == STATE_COMMIT,
                                   "FILTER did not advance to COMMIT");
                        cov_filter_commit = cov_filter_commit + 1;
                    end
                    STATE_COMMIT: begin
                        check_that(dut.state_reg == STATE_IDLE,
                                   "COMMIT did not return to IDLE");
                        cov_commit_idle = cov_commit_idle + 1;
                    end
                    default: fail("invalid previous FSM state");
                endcase
            end
            fsm_previous_state = dut.state_reg;

            if (ack_valid && !ack_ready) begin
                if (input_stall_active) begin
                    check_that(current_ms === held_current_ms && ack_ts === held_ack_ts &&
                               interval_ms === held_interval_ms && min_rto_ms === held_min_rto_ms,
                               "ACK/config inputs changed while backpressured");
                end else begin
                    held_current_ms = current_ms;
                    held_ack_ts = ack_ts;
                    held_interval_ms = interval_ms;
                    held_min_rto_ms = min_rto_ms;
                end
                input_stall_active = 1;
                if (dut.state_reg == STATE_FILTER) begin
                    cov_filter_backpressure = cov_filter_backpressure + 1;
                end else if (dut.state_reg == STATE_COMMIT) begin
                    cov_commit_backpressure = cov_commit_backpressure + 1;
                end else begin
                    fail("ACK backpressure occurred outside FILTER/COMMIT");
                end
            end else begin
                input_stall_active = 0;
            end
        end
    end

    task automatic reset_now;
        begin
            rst = 1;
            ack_valid = 0;
            current_ms = 0;
            ack_ts = 0;
            repeat (2) @(posedge clk);
            @(negedge clk);
            #1ps;
            check_reset_state();
            rst = 0;
        end
    endtask

    task automatic reset_dut;
        begin
            @(negedge clk);
            #1ps;
            reset_now();
        end
    endtask

    task automatic send_sample(
        input logic [31:0] sample_current,
        input logic [31:0] sample_timestamp,
        input integer expected_srtt,
        input integer expected_rttval,
        input integer expected_rto
    );
        integer accepted_before;
        integer samples_before;
        integer updates_before;
        logic signed [31:0] old_srtt;
        logic signed [31:0] old_rttval;
        logic signed [31:0] old_rto;
        logic [31:0] expected_rtt;
        begin
            expected_rtt = sample_current - sample_timestamp;
            @(negedge clk);
            #1ps;
            check_that(!rst && dut.state_reg == STATE_IDLE && ack_ready,
                       "send_sample did not start in IDLE");
            accepted_before = accepted_count;
            samples_before = sample_pulse_count;
            updates_before = update_pulse_count;
            old_srtt = srtt_ms;
            old_rttval = rttval_ms;
            old_rto = rto_ms;
            current_ms = sample_current;
            ack_ts = sample_timestamp;
            ack_valid = 1;

            @(posedge clk);
            @(negedge clk);
            #1ps;
            check_that(dut.state_reg == STATE_FILTER && !ack_ready,
                       "accepted sample did not enter FILTER/backpressure");
            check_that(sample_valid && !update_valid,
                       "accepted sample did not emit exactly one sample_valid pulse");
            check_that(accepted_count == accepted_before + 1 &&
                       sample_pulse_count == samples_before + 1 &&
                       update_pulse_count == updates_before,
                       "FILTER acceptance/sample/update counts are incorrect");
            check_that(dut.rtt_sample_reg == expected_rtt,
                       "FILTER latched the wrong modular RTT");
            check_that(srtt_ms == old_srtt && rttval_ms == old_rttval && rto_ms == old_rto,
                       "FILTER changed estimator outputs before COMMIT");

            @(posedge clk);
            @(negedge clk);
            #1ps;
            check_that(dut.state_reg == STATE_COMMIT && !ack_ready,
                       "FILTER did not enter COMMIT/backpressure");
            check_that(!sample_valid && !update_valid,
                       "COMMIT entered with an early or duplicate pulse");
            check_that(dut.rtt_sample_reg == expected_rtt,
                       "latched RTT changed before COMMIT");
            check_that(srtt_ms == old_srtt && rttval_ms == old_rttval && rto_ms == old_rto,
                       "COMMIT changed outputs before its active edge");

            @(posedge clk);
            @(negedge clk);
            #1ps;
            check_that(dut.state_reg == STATE_IDLE && ack_ready,
                       "COMMIT did not release ACK backpressure");
            check_that(!sample_valid && update_valid,
                       "accepted sample did not produce one update_valid pulse");
            check_that(srtt_ms == expected_srtt && rttval_ms == expected_rttval &&
                       rto_ms == expected_rto, $sformatf(
                       "update mismatch RTT=%0d got=%0d/%0d/%0d expected=%0d/%0d/%0d",
                       expected_rtt, srtt_ms, rttval_ms, rto_ms,
                       expected_srtt, expected_rttval, expected_rto));
            check_that(accepted_count == accepted_before + 1 &&
                       sample_pulse_count == samples_before + 1 &&
                       update_pulse_count == updates_before + 1,
                       "accepted sample did not produce exactly one update");
            ack_valid = 0;

            if (old_srtt == 0) begin
                cov_first_sample = cov_first_sample + 1;
            end else begin
                cov_subsequent_sample = cov_subsequent_sample + 1;
            end
            if (expected_rto == min_rto_ms) begin
                cov_min_clamp = cov_min_clamp + 1;
            end
            if (expected_rto == 60000) begin
                cov_max_clamp = cov_max_clamp + 1;
            end

            @(posedge clk);
            @(negedge clk);
            #1ps;
            check_that(!sample_valid && !update_valid &&
                       sample_pulse_count == samples_before + 1 &&
                       update_pulse_count == updates_before + 1,
                       "accepted sample produced a duplicate or late pulse");
            check_that(srtt_ms == expected_srtt && rttval_ms == expected_rttval &&
                       rto_ms == expected_rto, "committed estimator state did not remain stable");
        end
    endtask

    task automatic reject_sample(
        input logic [31:0] sample_current,
        input logic [31:0] sample_timestamp,
        input logic drive_valid,
        input logic is_future
    );
        integer accepted_before;
        integer samples_before;
        integer updates_before;
        logic signed [31:0] old_srtt;
        logic signed [31:0] old_rttval;
        logic signed [31:0] old_rto;
        begin
            @(negedge clk);
            #1ps;
            check_that(dut.state_reg == STATE_IDLE && ack_ready,
                       "reject_sample did not start in IDLE");
            accepted_before = accepted_count;
            samples_before = sample_pulse_count;
            updates_before = update_pulse_count;
            old_srtt = srtt_ms;
            old_rttval = rttval_ms;
            old_rto = rto_ms;
            current_ms = sample_current;
            ack_ts = sample_timestamp;
            ack_valid = drive_valid;
            @(posedge clk);
            @(negedge clk);
            #1ps;
            ack_valid = 0;
            check_that(dut.state_reg == STATE_IDLE && ack_ready &&
                       !sample_valid && !update_valid,
                       "future/invalid ACK was not filtered in IDLE");
            repeat (2) begin
                @(negedge clk);
                #1ps;
                check_that(dut.state_reg == STATE_IDLE && ack_ready &&
                           !sample_valid && !update_valid,
                           "filtered ACK produced a delayed FSM action or pulse");
            end
            check_that(accepted_count == accepted_before &&
                       sample_pulse_count == samples_before &&
                       update_pulse_count == updates_before,
                       "filtered ACK changed acceptance/sample/update counts");
            check_that(srtt_ms == old_srtt && rttval_ms == old_rttval && rto_ms == old_rto,
                       "filtered ACK changed estimator state");
            if (is_future) begin
                cov_future_filter = cov_future_filter + 1;
            end else begin
                cov_ack_valid_filter = cov_ack_valid_filter + 1;
            end
        end
    endtask

    task automatic cancel_in_stage(input logic [1:0] reset_stage);
        integer accepted_before;
        integer samples_before;
        integer updates_before;
        begin
            @(negedge clk);
            #1ps;
            check_that(dut.state_reg == STATE_IDLE && ack_ready,
                       "cancel_in_stage did not start in IDLE");
            accepted_before = accepted_count;
            samples_before = sample_pulse_count;
            updates_before = update_pulse_count;
            current_ms = 1000;
            ack_ts = 900;
            ack_valid = 1;
            @(posedge clk);
            @(negedge clk);
            #1ps;
            check_that(dut.state_reg == STATE_FILTER && sample_valid &&
                       dut.rtt_sample_reg == 100,
                       "reset setup sample did not reach FILTER");
            if (reset_stage == STATE_COMMIT) begin
                @(posedge clk);
                @(negedge clk);
                #1ps;
                check_that(dut.state_reg == STATE_COMMIT && !update_valid,
                           "reset setup sample did not reach COMMIT");
                check_that(dut.srtt_pending_reg == 100 && dut.rttval_pending_reg == 50,
                           "COMMIT reset setup did not contain the expected pending sample");
            end else begin
                check_that(reset_stage == STATE_FILTER, "invalid reset stage selection");
            end
            check_that(accepted_count == accepted_before + 1 &&
                       sample_pulse_count == samples_before + 1 &&
                       update_pulse_count == updates_before,
                       "reset setup acceptance counts are incorrect");

            reset_now();
            cancelled_sample_count = cancelled_sample_count + 1;
            if (reset_stage == STATE_FILTER) begin
                cov_filter_reset = cov_filter_reset + 1;
            end else begin
                cov_commit_reset = cov_commit_reset + 1;
            end
            check_that(update_pulse_count == updates_before,
                       "in-flight reset committed the cancelled sample");
            repeat (3) begin
                @(negedge clk);
                #1ps;
                check_reset_state();
                check_that(update_pulse_count == updates_before,
                           "cancelled sample produced a delayed update after reset");
            end
            check_that(accepted_count == accepted_before + 1 &&
                       sample_pulse_count == samples_before + 1 &&
                       cancelled_sample_count <= 2,
                       "in-flight reset acceptance/cancellation counts are incorrect");
        end
    endtask

    task automatic test_formulas_and_clamps;
        begin
            current_case = "first_and_subsequent_formulas";
            interval_ms = 10;
            min_rto_ms = 100;
            reset_dut();
            check_reset_state();
            send_sample(1000, 900, 100, 50, 300);
            send_sample(2000, 1950, 93, 50, 293);
            send_sample(3000, 2879, 96, 44, 272);

            current_case = "minimum_rto_and_srtt_floor";
            min_rto_ms = 30;
            reset_dut();
            send_sample(100, 100, 0, 0, 30);
            send_sample(200, 199, 1, 0, 30);
            send_sample(300, 300, 1, 0, 30);
            check_that(cov_min_clamp == 3, "min_rto clamp coverage count is not three");

            current_case = "maximum_rto_clamp";
            min_rto_ms = 100;
            reset_dut();
            send_sample(30000, 0, 30000, 15000, 60000);
            send_sample(31000, 30000, 26375, 18500, 60000);
            check_that(cov_max_clamp == 2, "60000 ms RTO clamp coverage count is not two");
        end
    endtask

    task automatic test_interval_selection;
        begin
            current_case = "interval_versus_rttvar_selection";
            interval_ms = 100;
            min_rto_ms = 1;
            reset_dut();
            send_sample(1000, 999, 1, 0, 101);
            send_sample(2000, 1900, 13, 24, 113);
            send_sample(3000, 2900, 23, 39, 179);
            cov_interval_cases = 3;
            interval_ms = 10;
            min_rto_ms = 100;
        end
    endtask

    task automatic test_ack_filtering;
        begin
            current_case = "future_and_invalid_ack_filtering";
            reset_dut();
            reject_sample(3000, 3001, 1, 1);
            reject_sample(4000, 3900, 0, 0);
            reject_sample(32'hfffffffe, 32'd2, 1, 1);
            check_that(cov_future_filter == 2 && cov_ack_valid_filter == 1,
                       "future/invalid ACK filtering coverage is incomplete");
        end
    endtask

    task automatic test_wraparound;
        begin
            current_case = "timestamp_wraparound";
            reset_dut();
            send_sample(32'h00000000, 32'hffffff9c, 100, 50, 300);
            cov_wrap_samples = cov_wrap_samples + 1;
            send_sample(32'h00000001, 32'hfffffffe, 87, 61, 331);
            cov_wrap_samples = cov_wrap_samples + 1;
            send_sample(32'h00000031, 32'hffffffff, 82, 55, 302);
            cov_wrap_samples = cov_wrap_samples + 1;
            check_that(cov_wrap_samples == 3, "wraparound sample coverage count is not three");
        end
    endtask

    task automatic test_inflight_resets;
        begin
            current_case = "filter_reset_cancellation";
            reset_dut();
            cancel_in_stage(STATE_FILTER);
            check_that(cov_filter_reset == 1, "FILTER reset coverage count is not one");
            send_sample(2000, 1960, 40, 20, 120);

            current_case = "commit_reset_cancellation";
            reset_dut();
            cancel_in_stage(STATE_COMMIT);
            check_that(cov_commit_reset == 1, "COMMIT reset coverage count is not one");
            send_sample(3000, 2940, 60, 30, 180);
        end
    endtask

    initial begin
        test_formulas_and_clamps();
        test_interval_selection();
        test_ack_filtering();
        test_wraparound();
        test_inflight_resets();

        current_case = "final_coverage_checks";
        check_that(accepted_count == 18 && sample_pulse_count == 18,
                   "total accepted/sample counts are not both 18");
        check_that(update_pulse_count == 16 && cancelled_sample_count == 2,
                   "total update/cancelled counts are not 16/2");
        check_that(update_pulse_count + cancelled_sample_count == sample_pulse_count,
                   "accepted samples were not each updated or cancelled exactly once");
        check_that(inflight_count == 0, "a sample remains in flight at end of test");
        check_that(cov_first_sample == 8 && cov_subsequent_sample == 8,
                   "first/subsequent formula coverage counts are incorrect");
        check_that(cov_min_clamp == 3 && cov_max_clamp == 2 &&
                   cov_interval_cases == 3, "RTO selection/clamp coverage hole");
        check_that(cov_future_filter == 2 && cov_ack_valid_filter == 1 &&
                   cov_wrap_samples == 3, "ACK filtering/wrap coverage hole");
        check_that(cov_filter_backpressure == 18 && cov_commit_backpressure == 17,
                   "FILTER/COMMIT backpressure coverage counts are incorrect");
        check_that(cov_filter_reset == 1 && cov_commit_reset == 1,
                   "in-flight reset coverage hole");
        check_that(cov_idle_idle > 0 && cov_idle_filter == 18 &&
                   cov_filter_commit == 17 && cov_commit_idle == 16,
                   "not all normal FSM transitions have the expected nonzero coverage");

        $display("RTO_COUNTS accepted=%0d samples=%0d updates=%0d cancelled=%0d first=%0d subsequent=%0d min_clamp=%0d max_clamp=%0d interval_cases=%0d",
                 accepted_count, sample_pulse_count, update_pulse_count,
                 cancelled_sample_count, cov_first_sample, cov_subsequent_sample,
                 cov_min_clamp, cov_max_clamp, cov_interval_cases);
        $display("FILTER_COUNTS future=%0d ack_valid_low=%0d wrap_samples=%0d filter_backpressure=%0d commit_backpressure=%0d filter_reset=%0d commit_reset=%0d",
                 cov_future_filter, cov_ack_valid_filter, cov_wrap_samples,
                 cov_filter_backpressure, cov_commit_backpressure,
                 cov_filter_reset, cov_commit_reset);
        $display("FSM_COUNTS idle_idle=%0d idle_filter=%0d filter_commit=%0d commit_idle=%0d",
                 cov_idle_idle, cov_idle_filter, cov_filter_commit, cov_commit_idle);
        $display("KCP_RTO_ESTIMATOR_COVERAGE_PASS");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "global kcp_rto_estimator coverage test timeout");
    end
endmodule

`default_nettype wire
