`timescale 1ns / 1ps
`default_nettype none

// Per-datagram command dispatcher between the parser and the reorder
// buffer / TX window. Each parsed header is buffered here; PUSH headers
// are forwarded to the reorder buffer and every accepted segment also
// becomes a control event for the TX window in ikcp_input's parse order.
// This module is the atomic commit point of the RX pipeline: a good
// datagram replays its buffered events to TX and then completes, while a
// bad or aborted datagram discards them, so no half-applied datagram ever
// reaches the protocol state.
module kcp_rx_dispatch #(
    parameter int unsigned EVENT_DEPTH = 64
) (
    input  wire logic         clk,
    input  wire logic         rst,

    // Parsed segment header stream from the parser (one per segment).
    input  wire logic         s_hdr_valid,
    output logic              s_hdr_ready,
    input  wire logic [7:0]   s_hdr_cmd,
    input  wire logic [7:0]   s_hdr_frg,
    input  wire logic [31:0]  s_hdr_ts,
    input  wire logic [31:0]  s_hdr_sn,
    input  wire logic [31:0]  s_hdr_una,
    input  wire logic [15:0]  s_hdr_wnd,
    input  wire logic [31:0]  s_hdr_len,
    // Parser completion for the current datagram and the shared overflow
    // abort pulse from kcp_rx_core.
    input  wire logic         packet_done,
    input  wire logic         packet_error,
    input  wire logic         abort_packet,
    input  wire logic         completion_pending,

    // Buffered PUSH header handed to the reorder buffer (frg/ts/sn/len);
    // the segment's payload beats follow on the parser payload stream.
    output logic              m_push_valid,
    input  wire logic         m_push_ready,
    output logic [7:0]        m_push_frg,
    output logic [31:0]       m_push_ts,
    output logic [31:0]       m_push_sn,
    output logic [31:0]       m_push_len,

    // Replay of the committed datagram's control events to the TX window.
    output logic              m_input_valid,
    input  wire logic         m_input_ready,
    output logic [7:0]        m_input_cmd,
    output logic [31:0]       m_input_ts,
    output logic [31:0]       m_input_sn,
    output logic [31:0]       m_input_una,
    output logic [15:0]       m_input_wnd,
    output logic              m_packet_done,
    input  wire logic         m_packet_ready,

    output logic              busy,
    output logic [15:0]       event_count,
    // Overflow asks kcp_rx_core to abort the datagram instead of stalling.
    output logic              event_overflow,
    // Holds new parser datagrams from registered completion until the
    // commit and the TX replay have finished.
    output logic              packet_pause,
    // Unified commit edge the rest of the RX pipeline binds to (reorder
    // commit/rollback and TX replay both key off packet_commit). A late abort
    // consumes its error completion as packet_discard, not a second commit.
    output logic              packet_commit,
    output logic              packet_commit_error,
    output logic              packet_discard
);
    import kcp_pkg::*;

    localparam int unsigned EVENT_W = $clog2(EVENT_DEPTH);
    // IDLE buffers headers and forwards them; REPLAY drains the event FIFO
    // to TX one event per cycle; FINALIZE raises m_packet_done.
    localparam logic [1:0] STATE_IDLE = 2'd0;
    localparam logic [1:0] STATE_REPLAY = 2'd1;
    localparam logic [1:0] STATE_FINALIZE = 2'd2;

    logic [1:0] state_reg;
    // Control event FIFO: one entry per accepted segment of the datagram
    // currently in flight (una/wnd always, sn/ts for ACKs).
    logic [7:0] event_cmd [0:EVENT_DEPTH-1];
    logic [31:0] event_ts [0:EVENT_DEPTH-1];
    logic [31:0] event_sn [0:EVENT_DEPTH-1];
    logic [31:0] event_una [0:EVENT_DEPTH-1];
    logic [15:0] event_wnd [0:EVENT_DEPTH-1];
    logic [EVENT_W-1:0] read_ptr;
    logic [EVENT_W-1:0] write_ptr;
    logic [EVENT_W:0] event_count_reg;
    logic event_full;
    logic event_transfer;
    logic replay_transfer;
    logic replay_data_valid_reg;
    logic [EVENT_W-1:0] event_read_address;

    // One-deep header buffer between the parser handshake and event-FIFO /
    // reorder acceptance.
    logic header_valid_reg;
    logic [7:0] header_cmd_reg;
    logic [7:0] header_frg_reg;
    logic [31:0] header_ts_reg;
    logic [31:0] header_sn_reg;
    logic [31:0] header_una_reg;
    logic [15:0] header_wnd_reg;
    logic [31:0] header_len_reg;
    // Registered parser completion, waiting for the buffered header to
    // drain before the packet commits.
    logic done_valid_reg;
    logic done_error_reg;
    logic discard_done_reg;
    logic header_accept;
    logic header_pop;
    logic commit_packet;
    logic commit_error;

    initial begin
        if (EVENT_DEPTH < 2 || (EVENT_DEPTH & (EVENT_DEPTH - 1)) != 0) begin
            $error("EVENT_DEPTH must be a power of two and at least 2");
        end
    end

    always_comb begin
        event_count = event_count_reg;
        event_full = event_count_reg == EVENT_DEPTH;
        event_overflow = state_reg == STATE_IDLE && event_full;
        s_hdr_ready = state_reg == STATE_IDLE && !event_full &&
                      !header_valid_reg && !done_valid_reg && !completion_pending;

        header_accept = s_hdr_valid && s_hdr_ready;
        // A header leaves the buffer when the reorder buffer accepts a PUSH
        // (control headers go straight to the event FIFO); either way it
        // also becomes an event, keeping TX in ikcp_input's parse order.
        header_pop = state_reg == STATE_IDLE && header_valid_reg && !packet_done &&
                     (header_cmd_reg != KCP_CMD_PUSH || m_push_ready);
        // Unified commit: fire once the parser completion is registered and
        // no buffered header remains; errors and aborts commit immediately
        // as rollback (packet_commit_error) with no TX replay.
        commit_packet = !discard_done_reg && state_reg == STATE_IDLE &&
                        done_valid_reg &&
                        (done_error_reg || !header_valid_reg || abort_packet);
        commit_error = done_error_reg || abort_packet;
        packet_commit = commit_packet;
        packet_commit_error = commit_error;
        packet_discard = discard_done_reg && packet_done;
        packet_pause = done_valid_reg || state_reg != STATE_IDLE || discard_done_reg;

        // Registered completion state drains before PUSH valid can request
        // more resources. This breaks the completion/abort combinational loop.
        m_push_valid = state_reg == STATE_IDLE && header_valid_reg &&
                       !completion_pending && header_cmd_reg == KCP_CMD_PUSH;
        m_push_frg = header_frg_reg;
        m_push_ts = header_ts_reg;
        m_push_sn = header_sn_reg;
        m_push_len = header_len_reg;

        // Replay reads are registered: valid rises one cycle after REPLAY
        // starts, then one event per cycle; it drops once the last event
        // is accepted.
        m_input_valid = state_reg == STATE_REPLAY && replay_data_valid_reg;
        event_read_address = (m_input_valid && m_input_ready) ? read_ptr + 1'b1 : read_ptr;
        m_packet_done = state_reg == STATE_FINALIZE;

        event_transfer = header_pop;
        replay_transfer = m_input_valid && m_input_ready;
        busy = state_reg != STATE_IDLE || event_count_reg != 0 ||
               header_valid_reg || done_valid_reg || discard_done_reg;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            read_ptr <= 0;
            write_ptr <= 0;
            event_count_reg <= 0;
            header_valid_reg <= 1'b0;
            header_cmd_reg <= 0;
            header_frg_reg <= 0;
            header_ts_reg <= 0;
            header_sn_reg <= 0;
            header_una_reg <= 0;
            header_wnd_reg <= 0;
            header_len_reg <= 0;
            done_valid_reg <= 1'b0;
            done_error_reg <= 1'b0;
            discard_done_reg <= 1'b0;
            replay_data_valid_reg <= 1'b0;
            m_input_cmd <= 0;
            m_input_ts <= 0;
            m_input_sn <= 0;
            m_input_una <= 0;
            m_input_wnd <= 0;
        end else begin
            m_input_cmd <= event_cmd[event_read_address];
            m_input_ts <= event_ts[event_read_address];
            m_input_sn <= event_sn[event_read_address];
            m_input_una <= event_una[event_read_address];
            m_input_wnd <= event_wnd[event_read_address];
            // Valid clears when leaving REPLAY or when the just-accepted
            // event was the last one in the FIFO.
            if (state_reg != STATE_REPLAY ||
                (replay_transfer && read_ptr + 1'b1 == write_ptr)) begin
                replay_data_valid_reg <= 1'b0;
            end else begin
                replay_data_valid_reg <= 1'b1;
            end

            if (header_accept) begin
                header_valid_reg <= 1'b1;
                header_cmd_reg <= s_hdr_cmd;
                header_frg_reg <= s_hdr_frg;
                header_ts_reg <= s_hdr_ts;
                header_sn_reg <= s_hdr_sn;
                header_una_reg <= s_hdr_una;
                header_wnd_reg <= s_hdr_wnd;
                header_len_reg <= s_hdr_len;
            end

            if (event_transfer) begin
                header_valid_reg <= 1'b0;
                event_cmd[write_ptr] <= header_cmd_reg;
                event_ts[write_ptr] <= header_ts_reg;
                event_sn[write_ptr] <= header_sn_reg;
                event_una[write_ptr] <= header_una_reg;
                event_wnd[write_ptr] <= header_wnd_reg;
                write_ptr <= write_ptr + 1'b1;
                event_count_reg <= event_count_reg + 1'b1;
            end

            // A late abort can arrive after the parser's normal completion.
            // Roll back immediately, then consume the parser's single error
            // completion as a correction instead of committing a second packet.
            if (commit_packet && commit_error && abort_packet && !packet_done) begin
                discard_done_reg <= 1'b1;
            end
            if (packet_discard) begin
                discard_done_reg <= 1'b0;
            end

            if (commit_packet) begin
                done_valid_reg <= 1'b0;
                done_error_reg <= 1'b0;
                if (commit_error) begin
                    // Rollback: drop every buffered event of this datagram.
                    state_reg <= STATE_IDLE;
                    read_ptr <= write_ptr;
                    event_count_reg <= 0;
                    header_valid_reg <= 1'b0;
                end else if (event_count_reg != 0) begin
                    read_ptr <= write_ptr - event_count_reg[EVENT_W-1:0];
                    state_reg <= STATE_REPLAY;
                end
            end else if (packet_done && !discard_done_reg) begin
                done_valid_reg <= 1'b1;
                done_error_reg <= packet_error;
            end

            if (replay_transfer) begin
                read_ptr <= read_ptr + 1'b1;
                if (read_ptr + 1'b1 == write_ptr) begin
                    state_reg <= STATE_FINALIZE;
                end
            end

            if (m_packet_done && m_packet_ready) begin
                state_reg <= STATE_IDLE;
                read_ptr <= write_ptr;
                event_count_reg <= 0;
            end
        end
    end
endmodule

`default_nettype wire
