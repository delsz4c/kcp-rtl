`timescale 1ns / 1ps
`default_nettype none

// RTT/RTO estimator on the TX side. One ACK timestamp sample is taken per
// ack_valid/ack_ready handshake and processed with the ikcp_update_ack() math
// from reference/kcp/ikcp.c: first sample srtt = rtt, rttval = rtt/2; then
// rttval = (3*rttval + |rtt - srtt|)/4, srtt = (7*srtt + rtt)/8 clamped to
// >= 1, and rto = srtt + max(interval, 4*rttval) clamped to
// [min_rto_ms, KCP_RTO_MAX]. All quantities are signed 32-bit ms integers and
// every division is an arithmetic shift, keeping the C integer truncation.
//
// To meet timing the update is a three-stage pipeline (accept, filter,
// commit): a sample can be accepted roughly every third cycle, sample_valid
// pulses when a sample is latched and update_valid when srtt/rttval/rto are
// committed together. Reset values: srtt=0, rttval=0, rto=200.
module kcp_rto_estimator (
    input  wire logic               clk,
    input  wire logic               rst,

    // ACK sample: rtt = current_ms - ack_ts (modular), only accepted when
    // current_ms >= ack_ts so future timestamps are dropped.
    input  wire logic               ack_valid,
    output logic                    ack_ready,
    input  wire logic [31:0]        current_ms,
    input  wire logic [31:0]        ack_ts,

    // Config: interval_ms floors the RTO term max(interval, 4*rttval),
    // min_rto_ms is the lower clamp (rx_minrto: 100 normal, 30 with nodelay).
    input  wire logic [31:0]        interval_ms,
    input  wire logic [31:0]        min_rto_ms,

    // Registered estimator state; sample_valid marks the accepted sample,
    // update_valid the cycle the new srtt/rttval/rto become visible.
    output logic signed [31:0] srtt_ms,
    output logic signed [31:0] rttval_ms,
    output logic signed [31:0] rto_ms,
    output logic               sample_valid,
    output logic               update_valid
);
    import kcp_pkg::*;

    // Pipeline stages: latch a sample, compute srtt/rttval, commit outputs.
    localparam logic [1:0] STATE_IDLE = 2'd0;
    localparam logic [1:0] STATE_FILTER = 2'd1;
    localparam logic [1:0] STATE_COMMIT = 2'd2;

    logic [1:0] state_reg;
    // Latched sample rtt and the filter-stage results committed in stage 3.
    logic signed [31:0] rtt_sample_reg;
    logic signed [31:0] srtt_pending_reg;
    logic signed [31:0] rttval_pending_reg;

    logic signed [31:0] delta_sample;
    logic signed [31:0] srtt_filtered;
    logic signed [31:0] rttval_filtered;
    logic signed [33:0] math_wide;
    logic [33:0] rttval_wide;
    logic [33:0] interval_wide;
    logic [33:0] rto_wide;
    logic signed [31:0] rto_clamped;

    always_comb begin
        ack_ready = state_reg == STATE_IDLE;

        // |rtt - srtt| delta term of the rttval update.
        delta_sample = rtt_sample_reg - srtt_ms;
        if (delta_sample < 0) begin
            delta_sample = -delta_sample;
        end

        srtt_filtered = srtt_ms;
        rttval_filtered = rttval_ms;
        math_wide = 0;
        if (srtt_ms == 0) begin
            // First sample ever: srtt = rtt, rttval = rtt/2. srtt is clamped
            // to >= 1 afterwards, so srtt == 0 stays "no sample yet".
            srtt_filtered = rtt_sample_reg;
            rttval_filtered = rtt_sample_reg >>> 1;
        end else begin
            // rttval = (3*rttval + delta)/4, then srtt = (7*srtt + rtt)/8.
            // (x <<< n) +/- x builds the 3x/7x terms and >>> n performs the
            // C integer division; all terms are non-negative so >>> is exact.
            math_wide = {{2{rttval_ms[31]}}, rttval_ms};
            math_wide = (math_wide <<< 1) + math_wide + delta_sample;
            rttval_filtered = math_wide >>> 2;

            math_wide = {{2{srtt_ms[31]}}, srtt_ms};
            math_wide = (math_wide <<< 3) - math_wide + rtt_sample_reg;
            srtt_filtered = math_wide >>> 3;
            if (srtt_filtered < 1) begin
                srtt_filtered = 1;
            end
        end

        // rto = srtt + max(interval, 4*rttval), evaluated widened, then
        // clamped to [min_rto_ms, KCP_RTO_MAX] (_ibound_ in ikcp.c). The
        // pending regs hold the stage-2 values so RTO uses the post-update
        // smoother state, as in the C flow.
        rttval_wide = {2'b00, rttval_pending_reg};
        interval_wide = {2'b00, interval_ms};
        if ((rttval_wide <<< 2) > interval_wide) begin
            rto_wide = {2'b00, srtt_pending_reg} + (rttval_wide <<< 2);
        end else begin
            rto_wide = {2'b00, srtt_pending_reg} + interval_wide;
        end

        if (rto_wide < {2'b00, min_rto_ms}) begin
            rto_clamped = $signed(min_rto_ms);
        end else if (rto_wide > {2'b00, KCP_RTO_MAX}) begin
            rto_clamped = $signed(KCP_RTO_MAX);
        end else begin
            rto_clamped = $signed(rto_wide[31:0]);
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            rtt_sample_reg <= 0;
            srtt_pending_reg <= 0;
            rttval_pending_reg <= 0;
            srtt_ms <= 0;
            rttval_ms <= 0;
            rto_ms <= $signed(KCP_RTO_DEFAULT);
            sample_valid <= 1'b0;
            update_valid <= 1'b0;
        end else begin
            sample_valid <= 1'b0;
            update_valid <= 1'b0;

            case (state_reg)
                STATE_IDLE: begin
                    // ikcp_input's guard: sample only when
                    // _itimediff(current, ts) >= 0, keeping rtt >= 0.
                    if (ack_valid && ack_ready && kcp_ge(current_ms, ack_ts)) begin
                        rtt_sample_reg <= $signed(current_ms - ack_ts);
                        sample_valid <= 1'b1;
                        state_reg <= STATE_FILTER;
                    end
                end

                STATE_FILTER: begin
                    srtt_pending_reg <= srtt_filtered;
                    rttval_pending_reg <= rttval_filtered;
                    state_reg <= STATE_COMMIT;
                end

                STATE_COMMIT: begin
                    // Publish filter results and the derived RTO together.
                    srtt_ms <= srtt_pending_reg;
                    rttval_ms <= rttval_pending_reg;
                    rto_ms <= rto_clamped;
                    update_valid <= 1'b1;
                    state_reg <= STATE_IDLE;
                end

                default: begin
                    state_reg <= STATE_IDLE;
                end
            endcase
        end
    end
endmodule

`default_nettype wire
