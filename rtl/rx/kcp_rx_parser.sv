`timescale 1ns / 1ps
`default_nettype none

// Streaming wire parser for KCP datagrams: the decode loop of ikcp_input.
// Peels 24-byte little-endian segment headers (conv/cmd/frg/wnd/ts/sn/
// una/len) off the 64-bit input stream and emits one header handshake
// followed by that segment's payload beats, validating conv, command and
// the declared len against the bytes actually received; a trailing tail
// shorter than a header after a complete segment is ignored, as in C.
// Completion is registered one beat before packet_done/packet_error so
// the dispatcher and reorder buffer roll the whole datagram back at one
// commit point.
module kcp_rx_parser (
    input  wire logic         clk,
    input  wire logic         rst,
    // Expected session conv (first header word) and the shared overflow
    // abort pulse from kcp_rx_core; pause_input blocks new datagrams
    // while the dispatcher finishes the previous one.
    input  wire logic [31:0]  cfg_conv,
    input  wire logic         abort_packet,
    input  wire logic         pause_input,

    input  wire logic [63:0]  s_axis_tdata,
    input  wire logic [7:0]   s_axis_tkeep,
    input  wire logic         s_axis_tvalid,
    output logic         s_axis_tready,
    input  wire logic         s_axis_tlast,
    input  wire logic         s_axis_tuser,

    output logic         m_hdr_valid,
    input  wire logic         m_hdr_ready,
    output logic [31:0]  m_hdr_conv,
    output logic [7:0]   m_hdr_cmd,
    output logic [7:0]   m_hdr_frg,
    output logic [15:0]  m_hdr_wnd,
    output logic [31:0]  m_hdr_ts,
    output logic [31:0]  m_hdr_sn,
    output logic [31:0]  m_hdr_una,
    output logic [31:0]  m_hdr_len,

    output logic [63:0]  m_payload_axis_tdata,
    output logic [7:0]   m_payload_axis_tkeep,
    output logic         m_payload_axis_tvalid,
    input  wire logic         m_payload_axis_tready,
    output logic         m_payload_axis_tlast,

    output logic         busy,
    output logic         packet_done,
    output logic         packet_error,
    output logic [2:0]   packet_error_code
);
    import kcp_pkg::*;

    // HEADER accumulates header bytes, VALIDATE checks the decoded fields,
    // PAYLOAD streams a segment payload, DROP flushes a bad datagram.
    localparam logic [1:0] STATE_HEADER = 2'd0;
    localparam logic [1:0] STATE_PAYLOAD = 2'd1;
    localparam logic [1:0] STATE_DROP = 2'd2;
    localparam logic [1:0] STATE_VALIDATE = 2'd3;

    // Datagram error codes: 1 short datagram, 2 conv mismatch, 3 unknown
    // command, 4 length overrun/truncation, 5 malformed input stream
    // (tkeep/tuser), 6 resource-overflow abort from kcp_rx_core. The
    // first error of a datagram wins.
    localparam logic [2:0] ERROR_NONE = 3'd0;
    localparam logic [2:0] ERROR_SHORT = 3'd1;
    localparam logic [2:0] ERROR_CONV = 3'd2;
    localparam logic [2:0] ERROR_CMD = 3'd3;
    localparam logic [2:0] ERROR_LENGTH = 3'd4;
    localparam logic [2:0] ERROR_INPUT = 3'd5;
    localparam logic [2:0] ERROR_RESOURCE = 3'd6;

    logic [1:0] state_reg, state_next;
    logic [255:0] data_reg, data_next;
    logic [5:0] count_reg, count_next;
    logic [31:0] payload_remaining_reg, payload_remaining_next;
    logic [3:0] payload_bytes_reg, payload_bytes_next;
    logic payload_last_reg, payload_last_next;
    logic [2:0] header_error_reg, header_error_next;
    // end_reg: the datagram's tlast was accepted, no more input bytes.
    logic end_reg, end_next;
    // A complete segment was seen; a trailing <24-byte tail is then
    // ignored instead of erroring (official behavior).
    logic seen_segment_reg, seen_segment_next;
    logic active_reg, active_next;
    // Holds the abort pulse high across its multi-cycle handling so one
    // abort yields exactly one completion event.
    logic abort_reported_reg;
    logic [2:0] error_reg, error_next;
    logic [2:0] completed_error;

    logic [5:0] consume_bytes;
    logic [3:0] input_bytes;
    logic [3:0] accepted_input_bytes;
    logic input_transfer;
    logic finish_packet;
    logic finish_request;
    logic finish_pending_reg;
    logic discard_buffer;
    logic input_keep_valid;
    logic [63:0] input_data_masked;
    logic [8:0] payload_keep_wide;

    function automatic [3:0] keep_byte_count(input logic [7:0] keep);
        case (keep)
            8'h01: keep_byte_count = 1;
            8'h03: keep_byte_count = 2;
            8'h07: keep_byte_count = 3;
            8'h0f: keep_byte_count = 4;
            8'h1f: keep_byte_count = 5;
            8'h3f: keep_byte_count = 6;
            8'h7f: keep_byte_count = 7;
            8'hff: keep_byte_count = 8;
            default: keep_byte_count = 0;
        endcase
    endfunction

    function automatic [63:0] keep_data_mask(input logic [7:0] keep);
        integer lane;
        begin
            keep_data_mask = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                if (keep[lane]) begin
                    keep_data_mask[lane*8 +: 8] = 8'hff;
                end
            end
        end
    endfunction

    always_comb begin
        // Header fields decoded from the front of the shift buffer
        // (little-endian wire order, byte 0 in the low lane).
        m_hdr_conv = data_reg[31:0];
        m_hdr_cmd = data_reg[39:32];
        m_hdr_frg = data_reg[47:40];
        m_hdr_wnd = data_reg[63:48];
        m_hdr_ts = data_reg[95:64];
        m_hdr_sn = data_reg[127:96];
        m_hdr_una = data_reg[159:128];
        m_hdr_len = data_reg[191:160];

        m_hdr_valid = 1'b0;
        m_payload_axis_tdata = data_reg[63:0];
        m_payload_axis_tkeep = 0;
        m_payload_axis_tvalid = 1'b0;
        m_payload_axis_tlast = 1'b0;
        s_axis_tready = 1'b0;
        busy = active_reg;

        state_next = state_reg;
        data_next = data_reg;
        count_next = count_reg;
        payload_remaining_next = payload_remaining_reg;
        payload_bytes_next = payload_bytes_reg;
        payload_last_next = payload_last_reg;
        header_error_next = header_error_reg;
        end_next = end_reg;
        seen_segment_next = seen_segment_reg;
        active_next = active_reg;
        error_next = error_reg;

        consume_bytes = 0;
        input_bytes = keep_byte_count(s_axis_tkeep);
        payload_keep_wide = 0;
        finish_packet = finish_pending_reg;
        finish_request = 1'b0;
        discard_buffer = 1'b0;
        input_keep_valid = (s_axis_tkeep != 0) &&
                           ((s_axis_tkeep & (s_axis_tkeep + 1'b1)) == 0);

        // Abort (resource overflow upstream): end the datagram as a
        // resource error. A fully buffered header is still presented so
        // dispatcher/reorder observe and discard it in order; a datagram
        // still streaming goes to DROP to flush the remaining bytes.
        if (abort_packet && !abort_reported_reg) begin
            m_hdr_valid = (state_reg == STATE_HEADER || state_reg == STATE_VALIDATE) &&
                          count_reg >= KCP_OVERHEAD;
            if (error_reg == ERROR_NONE) begin
                error_next = ERROR_RESOURCE;
            end
            discard_buffer = 1'b1;
            if (end_reg || !active_reg) begin
                finish_request = 1'b1;
            end else begin
                state_next = STATE_DROP;
            end
        end else if (abort_packet) begin
            m_hdr_valid = (state_reg == STATE_HEADER || state_reg == STATE_VALIDATE) &&
                          count_reg >= KCP_OVERHEAD;
            discard_buffer = 1'b1;
        end else if (state_reg == STATE_HEADER) begin
            // Full header buffered: validate conv, command and len bounds.
            if (count_reg >= KCP_OVERHEAD) begin
                header_error_next = ERROR_NONE;
                if (m_hdr_conv != cfg_conv) begin
                    header_error_next = ERROR_CONV;
                end else if (m_hdr_cmd != KCP_CMD_PUSH && m_hdr_cmd != KCP_CMD_ACK &&
                             m_hdr_cmd != KCP_CMD_WASK && m_hdr_cmd != KCP_CMD_WINS) begin
                    header_error_next = ERROR_CMD;
                end else if (end_reg && m_hdr_len > count_reg - KCP_OVERHEAD) begin
                    header_error_next = ERROR_LENGTH;
                end
                state_next = STATE_VALIDATE;
            end else if (end_reg) begin
                // Datagram ended inside a header: an error only when no
                // segment completed before it (short datagram).
                if (!seen_segment_reg && error_reg == ERROR_NONE) begin
                    error_next = ERROR_SHORT;
                end
                finish_request = 1'b1;
            end
        end else if (state_reg == STATE_VALIDATE) begin
            if (header_error_reg != ERROR_NONE) begin
                if (error_reg == ERROR_NONE) begin
                    error_next = header_error_reg;
                end
                discard_buffer = 1'b1;
                if (end_reg) begin
                    finish_request = 1'b1;
                end else begin
                    state_next = STATE_DROP;
                end
            end else begin
                m_hdr_valid = 1'b1;
                if (m_hdr_ready) begin
                    consume_bytes = KCP_OVERHEAD;
                    seen_segment_next = 1'b1;
                    header_error_next = ERROR_NONE;
                    if (m_hdr_len == 0) begin
                        // Zero-length segment: header only, back to HEADER.
                        state_next = STATE_HEADER;
                        payload_bytes_next = 0;
                        payload_last_next = 1'b0;
                    end else begin
                        payload_remaining_next = m_hdr_len;
                        if (m_hdr_len >= 8) begin
                            payload_bytes_next = 8;
                        end else begin
                            payload_bytes_next = m_hdr_len[3:0];
                        end
                        payload_last_next = m_hdr_len <= 8;
                        state_next = STATE_PAYLOAD;
                    end
                end
            end
        end else if (state_reg == STATE_PAYLOAD) begin
            // Offer payload beats as accumulated bytes allow; the final
            // short beat carries a reduced tkeep.
            payload_keep_wide = (9'h001 << payload_bytes_reg) - 1'b1;
            m_payload_axis_tkeep = payload_keep_wide[7:0];
            m_payload_axis_tvalid = count_reg >= payload_bytes_reg;
            m_payload_axis_tlast = payload_last_reg;

            if (count_reg >= payload_bytes_reg) begin
                if (m_payload_axis_tready) begin
                    consume_bytes = payload_bytes_reg;
                    payload_remaining_next = payload_remaining_reg - payload_bytes_reg;
                    if (payload_remaining_next >= 8) begin
                        payload_bytes_next = 8;
                    end else begin
                        payload_bytes_next = payload_remaining_next[3:0];
                    end
                    payload_last_next = payload_remaining_next <= 8;
                    if (payload_last_reg) begin
                        state_next = STATE_HEADER;
                    end
                end
            end else if (end_reg) begin
                // Datagram ended before the declared payload length was
                // streamed: truncated datagram.
                if (error_reg == ERROR_NONE) begin
                    error_next = ERROR_LENGTH;
                end
                finish_request = 1'b1;
            end
        end else begin
            count_next = 0;
        end

        // Input backpressure: DROP keeps accepting to flush the datagram;
        // otherwise accept only while buffering is safe: no discard or
        // finish pending, no decoded header waiting in VALIDATE, and at
        // most a header plus one beat (count <= 24) in the buffer.
        if (state_reg == STATE_DROP) begin
            s_axis_tready = active_reg || !pause_input;
        end else if (state_reg != STATE_VALIDATE &&
                     (active_reg || !pause_input) && !end_reg &&
                     !discard_buffer && !finish_packet &&
                     !(state_reg == STATE_HEADER && count_reg >= KCP_OVERHEAD) &&
                     count_reg <= 24) begin
            s_axis_tready = 1'b1;
        end

        input_transfer = s_axis_tvalid && s_axis_tready;
        accepted_input_bytes = input_transfer ? input_bytes : 0;
        input_data_masked = s_axis_tdata & keep_data_mask(s_axis_tkeep);

        // Consume bytes off the buffer front and append accepted input at
        // the tail; the first beat of a datagram starts a fresh buffer.
        // Discards and DROP flush the buffer instead.
        if (!discard_buffer && state_reg != STATE_DROP) begin
            case (consume_bytes)
                1: data_next = {8'b0, data_reg[255:8]};
                2: data_next = {16'b0, data_reg[255:16]};
                3: data_next = {24'b0, data_reg[255:24]};
                4: data_next = {32'b0, data_reg[255:32]};
                5: data_next = {40'b0, data_reg[255:40]};
                6: data_next = {48'b0, data_reg[255:48]};
                7: data_next = {56'b0, data_reg[255:56]};
                8: data_next = {64'b0, data_reg[255:64]};
                24: data_next = {192'b0, data_reg[255:192]};
                default: data_next = data_reg;
            endcase
            if (input_transfer) begin
                if (!active_reg) begin
                    data_next = input_data_masked;
                end else begin
                    data_next = data_next |
                                (input_data_masked << ((count_reg - consume_bytes) * 8));
                end
            end
            count_next = count_reg + accepted_input_bytes - consume_bytes;
        end else begin
            count_next = 0;
        end

        if (input_transfer) begin
            active_next = 1'b1;
            if (s_axis_tlast) begin
                end_next = 1'b1;
            end
            // Malformed stream: a partial keep mid-frame, or tuser / an
            // illegal keep on the last beat, poison the datagram.
            if ((!s_axis_tlast && s_axis_tkeep != 8'hff) ||
                (s_axis_tlast && (!input_keep_valid || s_axis_tuser))) begin
                if (error_reg == ERROR_NONE) begin
                    error_next = ERROR_INPUT;
                end
            end
        end

        if (state_reg == STATE_DROP && input_transfer && s_axis_tlast) begin
            finish_request = 1'b1;
        end

        // Finish overrides everything: completed_error captures the error
        // accumulated up to this cycle (the resets below clear it for the
        // next datagram) and per-datagram state restarts clean.
        completed_error = error_next;
        if (finish_packet) begin
            error_next = ERROR_NONE;
            state_next = STATE_HEADER;
            count_next = 0;
            payload_remaining_next = 0;
            payload_bytes_next = 0;
            payload_last_next = 1'b0;
            header_error_next = ERROR_NONE;
            end_next = 1'b0;
            seen_segment_next = 1'b0;
            active_next = 1'b0;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_HEADER;
            data_reg <= 0;
            count_reg <= 0;
            payload_remaining_reg <= 0;
            payload_bytes_reg <= 0;
            payload_last_reg <= 1'b0;
            header_error_reg <= ERROR_NONE;
            end_reg <= 1'b0;
            seen_segment_reg <= 1'b0;
            active_reg <= 1'b0;
            abort_reported_reg <= 1'b0;
            error_reg <= ERROR_NONE;
            finish_pending_reg <= 1'b0;
            packet_done <= 1'b0;
            packet_error <= 1'b0;
            packet_error_code <= ERROR_NONE;
        end else begin
            if (finish_pending_reg) begin
                finish_pending_reg <= 1'b0;
            end else begin
                finish_pending_reg <= finish_request;
            end
            if (abort_packet) begin
                abort_reported_reg <= 1'b1;
            end else if (!finish_pending_reg) begin
                abort_reported_reg <= 1'b0;
            end
            state_reg <= state_next;
            data_reg <= data_next;
            count_reg <= count_next;
            payload_remaining_reg <= payload_remaining_next;
            payload_bytes_reg <= payload_bytes_next;
            payload_last_reg <= payload_last_next;
            header_error_reg <= header_error_next;
            end_reg <= end_next;
            seen_segment_reg <= seen_segment_next;
            active_reg <= active_next;
            error_reg <= error_next;

            // The finish request is registered first; the done/error pulse
            // fires the following cycle.
            packet_done <= finish_pending_reg;
            if (finish_pending_reg) begin
                packet_error <= completed_error != ERROR_NONE;
                packet_error_code <= completed_error;
            end
        end
    end
endmodule

`default_nettype wire
