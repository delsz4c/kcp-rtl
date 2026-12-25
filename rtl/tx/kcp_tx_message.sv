`timescale 1ns / 1ps
`default_nettype none

// Message-mode TX entry point: takes one application message descriptor
// (s_msg_length first, then exactly that many payload bytes) and splits it
// into MSS-sized segments for the send window -- the fragmentation half of
// ikcp_send. The fragment count ceil(len/MSS) is computed by a small
// iterative divider and fragments are numbered in reverse (m_seg_frg counts
// down to 0 on the last fragment); a zero-length message becomes a single
// empty segment. The module assigns no SNs and keeps no retransmission
// state -- that belongs to the window. Payload beats that deviate from the
// descriptor (tkeep pattern or tlast position) are a sticky session error
// and payload_abort lets the window discard the not-yet-activated fragment.
module kcp_tx_message #(
    parameter int unsigned MSS = 1376
) (
    input  wire logic         clk,
    input  wire logic         rst,

    input  wire logic         s_msg_valid,
    output logic              s_msg_ready,
    input  wire logic [31:0]  s_msg_length,

    input  wire logic [63:0]  s_axis_tdata,
    input  wire logic [7:0]   s_axis_tkeep,
    input  wire logic         s_axis_tvalid,
    output logic              s_axis_tready,
    input  wire logic         s_axis_tlast,

    output logic              m_seg_valid,
    input  wire logic         m_seg_ready,
    output logic [7:0]        m_seg_frg,
    output logic [31:0]       m_seg_len,

    output logic [63:0]       m_payload_axis_tdata,
    output logic [7:0]        m_payload_axis_tkeep,
    output logic              m_payload_axis_tvalid,
    input  wire logic         m_payload_axis_tready,
    output logic              m_payload_axis_tlast,
    output logic              payload_abort,

    output logic              msg_done,
    output logic              busy,
    output logic              error_valid,
    output logic [1:0]        error_code,
    output logic              error_sticky
);
    // Longest supported message: 127 fragments (frg is 7 bits, ending at 0).
    localparam int unsigned MAX_MESSAGE_BYTES = 127 * MSS;
    localparam int unsigned MESSAGE_W = $clog2(MAX_MESSAGE_BYTES + 1);
    localparam logic [MESSAGE_W:0] MSS_WIDE = MSS;
    // FRAG1/FRAG2 run the seven-iteration divider that computes
    // ceil(s_msg_length / MSS), the ikcp_send fragment count.
    localparam logic [2:0] STATE_IDLE = 3'd0;
    localparam logic [2:0] STATE_HEADER = 3'd1;
    localparam logic [2:0] STATE_PAYLOAD = 3'd2;
    localparam logic [2:0] STATE_FRAG1 = 3'd3;
    localparam logic [2:0] STATE_FRAG2 = 3'd4;
    // error_code: 1 = message longer than 127 fragments, 2 = payload stream
    // format mismatch (sticky session error).
    localparam logic [1:0] ERROR_LENGTH = 2'd1;
    localparam logic [1:0] ERROR_STREAM = 2'd2;

    // m_seg_frg uses the pre-handshake count and counts down to 0 on the
    // last fragment. fragments_reg counts later fragments after the current
    // descriptor is accepted, so payload completion tests it against zero.
    logic [2:0] state_reg;
    logic [31:0] remaining_reg;
    logic [7:0] fragments_reg;
    logic [31:0] segment_len_reg;
    logic [31:0] segment_remaining_reg;
    logic [31:0] next_segment_len_reg;
    logic [31:0] header_remaining;
    // Expected format of the next input beat: tkeep must match the bytes the
    // beat carries and tlast may only close the final byte of the final
    // fragment.
    logic [7:0] expected_keep_reg;
    logic expected_input_last_reg;
    logic segment_last_reg;
    logic [31:0] next_segment_remaining;
    // Restoring-divider state for ceil(len/MSS): a one-hot index walks bits
    // 6..0 across FRAG1/FRAG2, trying remainder - (MSS << index) per step.
    logic [MESSAGE_W:0] fragment_dividend;
    logic [MESSAGE_W:0] fragment_remainder_reg;
    logic [6:0] fragment_quotient_reg;
    logic [2:0] fragment_index_reg;
    logic [MESSAGE_W+1:0] fragment_trial;
    logic [MESSAGE_W:0] fragment_remainder_next;
    logic [6:0] fragment_quotient_next;
    logic [7:0] next_expected_keep;
    logic next_expected_input_last;
    logic next_segment_last;
    logic payload_error;
    logic payload_transfer;

    function automatic [7:0] keep_for_remaining(input logic [31:0] remaining);
        logic [8:0] keep_wide;
        begin
            keep_wide = 0;
            if (remaining >= 8) begin
                keep_for_remaining = 8'hff;
            end else begin
                keep_wide = (9'h001 << remaining[2:0]) - 1'b1;
                keep_for_remaining = keep_wide[7:0];
            end
        end
    endfunction

    initial begin
        if (MSS < 1 || MSS > 65535) begin
            $error("MSS must be in the range 1..65535");
        end
    end

    always_comb begin
        // One divide iteration: a borrow keeps the remainder and leaves the
        // quotient bit clear.
        fragment_trial = {1'b0, fragment_remainder_reg} -
                         ({1'b0, MSS_WIDE} << fragment_index_reg);
        fragment_remainder_next = fragment_trial[MESSAGE_W+1] ?
                                  fragment_remainder_reg : fragment_trial[MESSAGE_W:0];
        fragment_quotient_next = fragment_quotient_reg;
        if (!fragment_trial[MESSAGE_W+1]) begin
            fragment_quotient_next[fragment_index_reg] = 1'b1;
        end
    end

    always_comb begin
        s_msg_ready = state_reg == STATE_IDLE && !error_sticky;
        m_seg_valid = state_reg == STATE_HEADER && !error_sticky;
        m_seg_frg = fragments_reg - 1'b1;
        header_remaining = remaining_reg - segment_len_reg;
        m_seg_len = next_segment_len_reg;
        // Ceiling dividend for the fragment count: len + MSS - 1.
        fragment_dividend = {1'b0, s_msg_length[MESSAGE_W-1:0]} + MSS_WIDE - 1'b1;

        m_payload_axis_tdata = s_axis_tdata;
        m_payload_axis_tkeep = s_axis_tkeep;
        m_payload_axis_tvalid = state_reg == STATE_PAYLOAD && s_axis_tvalid && !error_sticky;
        m_payload_axis_tlast = segment_last_reg;
        s_axis_tready = state_reg == STATE_PAYLOAD && m_payload_axis_tready && !error_sticky;
        payload_transfer = m_payload_axis_tvalid && m_payload_axis_tready;

        next_segment_remaining = segment_remaining_reg >= 8 ? segment_remaining_reg - 8 : 0;
        next_segment_last = next_segment_remaining <= 8;
        next_expected_keep = keep_for_remaining(next_segment_remaining);
        next_expected_input_last = fragments_reg == 0 &&
                                   remaining_reg == segment_len_reg && next_segment_last;
        // Any deviation from the descriptor format is a sticky session error.
        // Validation does not depend on downstream RAM readiness.
        payload_error = s_axis_tkeep != expected_keep_reg ||
                        s_axis_tlast != expected_input_last_reg;
        payload_abort = m_payload_axis_tvalid && payload_error;
        busy = state_reg != STATE_IDLE || error_sticky;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            remaining_reg <= 0;
            fragments_reg <= 0;
            fragment_remainder_reg <= 0;
            fragment_quotient_reg <= 0;
            fragment_index_reg <= 0;
            segment_len_reg <= 0;
            segment_remaining_reg <= 0;
            next_segment_len_reg <= 0;
            expected_keep_reg <= 0;
            expected_input_last_reg <= 0;
            segment_last_reg <= 0;
            msg_done <= 1'b0;
            error_valid <= 1'b0;
            error_code <= 0;
            error_sticky <= 1'b0;
        end else begin
            msg_done <= 1'b0;
            error_valid <= 1'b0;
            error_code <= 0;

            case (state_reg)
                STATE_IDLE: begin
                    if (s_msg_valid && s_msg_ready) begin
                        // Overlong messages are rejected up front (error 1).
                        if (s_msg_length > MAX_MESSAGE_BYTES) begin
                            error_valid <= 1'b1;
                            error_code <= ERROR_LENGTH;
                        end else begin
                            remaining_reg <= {{(32-MESSAGE_W){1'b0}}, s_msg_length[MESSAGE_W-1:0]};
                            if (s_msg_length == 0) begin
                                fragments_reg <= 1;
                                segment_len_reg <= 0;
                                next_segment_len_reg <= 0;
                                state_reg <= STATE_HEADER;
                            end else begin
                                fragment_remainder_reg <= fragment_dividend;
                                fragment_quotient_reg <= 0;
                                fragment_index_reg <= 6;
                                state_reg <= STATE_FRAG1;
                            end
                        end
                    end
                end

                STATE_FRAG1: begin
                    fragment_remainder_reg <= fragment_remainder_next;
                    fragment_quotient_reg <= fragment_quotient_next;
                    if (fragment_index_reg == 3) begin
                        fragment_index_reg <= 2;
                        state_reg <= STATE_FRAG2;
                    end else begin
                        fragment_index_reg <= fragment_index_reg - 1'b1;
                    end
                end

                STATE_FRAG2: begin
                    fragment_remainder_reg <= fragment_remainder_next;
                    fragment_quotient_reg <= fragment_quotient_next;
                    if (fragment_index_reg == 0) begin
                        // Divide done: latch the fragment count and open the
                        // first (largest) segment descriptor.
                        fragments_reg <= fragment_quotient_next;
                        segment_len_reg <= remaining_reg >= MSS ? MSS : remaining_reg;
                        next_segment_len_reg <= remaining_reg >= MSS ? MSS : remaining_reg;
                        remaining_reg <= remaining_reg +
                                         (remaining_reg >= MSS ? MSS : remaining_reg);
                        state_reg <= STATE_HEADER;
                    end else begin
                        fragment_index_reg <= fragment_index_reg - 1'b1;
                    end
                end

                STATE_HEADER: begin
                    // Offer the next fragment descriptor to the window; a
                    // zero-length message completes here without payload beats.
                    if (m_seg_valid && m_seg_ready) begin
                        fragments_reg <= fragments_reg - 1'b1;
                        remaining_reg <= header_remaining;
                        next_segment_len_reg <= header_remaining - m_seg_len >= MSS ?
                                                  MSS : header_remaining - m_seg_len;
                        segment_len_reg <= m_seg_len;
                        segment_remaining_reg <= m_seg_len;
                        if (m_seg_len == 0) begin
                            state_reg <= STATE_IDLE;
                            expected_keep_reg <= 0;
                            expected_input_last_reg <= 0;
                            segment_last_reg <= 0;
                            msg_done <= 1'b1;
                        end else begin
                            state_reg <= STATE_PAYLOAD;
                            expected_keep_reg <= keep_for_remaining(m_seg_len);
                            expected_input_last_reg <= fragments_reg == 1 &&
                                                       header_remaining == m_seg_len && m_seg_len <= 8;
                            segment_last_reg <= m_seg_len <= 8;
                        end
                    end
                end

                STATE_PAYLOAD: begin
                    if (payload_abort) begin
                        state_reg <= STATE_IDLE;
                        expected_keep_reg <= 0;
                        expected_input_last_reg <= 0;
                        segment_last_reg <= 0;
                        error_valid <= 1'b1;
                        error_code <= ERROR_STREAM;
                        error_sticky <= 1'b1;
                    end else if (payload_transfer) begin
                        if (m_payload_axis_tlast) begin
                            // Fragment closed cleanly: open the next one or
                            // finish the message (msg_done frees the app
                            // buffer; it is not a peer ACK).
                            expected_keep_reg <= 0;
                            expected_input_last_reg <= 0;
                            segment_last_reg <= 0;
                            if (fragments_reg == 0) begin
                                state_reg <= STATE_IDLE;
                                msg_done <= 1'b1;
                            end else begin
                                state_reg <= STATE_HEADER;
                            end
                        end else begin
                            segment_remaining_reg <= next_segment_remaining;
                            expected_keep_reg <= next_expected_keep;
                            expected_input_last_reg <= next_expected_input_last;
                            segment_last_reg <= next_segment_last;
                        end
                    end
                end

                default: begin
                    state_reg <= STATE_IDLE;
                    remaining_reg <= 0;
                    fragments_reg <= 0;
                    error_valid <= 1'b1;
                    error_code <= ERROR_STREAM;
                end
            endcase
        end
    end
endmodule

`default_nettype wire
