`timescale 1ns / 1ps
`default_nettype none

// Window-probe and keepalive control frames for the TX datapath. While the
// peer advertises rmt_wnd == 0, WASK probes go out on the ikcp_flush
// schedule: an initial 5000 ms wait, then a 1.5x backoff per attempt clamped
// at 120000 ms (IKCP_ASK_SEND). Receiving a WASK -- or the local receive
// window rising from zero -- queues a WINS reply (IKCP_ASK_TELL); WINS has
// priority over WASK and a queued probe is suppressed once rmt_wnd reopens.
// The keepalive policy reuses WASK frames after cfg_keepalive_interval_ms of
// idleness, and cfg_keepalive_timeout_ms without any peer input latches the
// sticky keepalive_dead_link. Every valid input segment refreshes
// peer_seen/last_rx_ms. Each frame is one 24-byte control segment.
module kcp_tx_probe (
    input  wire logic        clk,
    input  wire logic        rst,
    input  wire logic [31:0] current_ms,
    input  wire logic [31:0] cfg_conv,
    input  wire logic [31:0] cfg_keepalive_interval_ms,
    input  wire logic [31:0] cfg_keepalive_timeout_ms,
    input  wire logic [31:0] rx_nxt,
    input  wire logic [15:0] rx_wnd,
    input  wire logic [15:0] rmt_wnd,
    input  wire logic        input_event,
    input  wire logic [7:0]  input_cmd,
    input  wire logic        session_resume,
    output logic [63:0]      m_axis_tdata,
    output logic [7:0]       m_axis_tkeep,
    output logic             m_axis_tvalid,
    input  wire logic        m_axis_tready,
    output logic             m_axis_tlast,
    output logic [15:0]      m_axis_frame_len,
    output logic             peer_seen,
    output logic [31:0]      last_rx_ms,
    output logic             keepalive_dead_link,
    output logic [31:0]      stat_keepalive_count,
    output logic             busy
);
    import kcp_pkg::*;

    // Zero-window probe timings from ikcp.c (IKCP_PROBE_INIT/PROBE_LIMIT).
    localparam logic [31:0] PROBE_INIT = 32'd5000;
    localparam logic [31:0] PROBE_LIMIT = 32'd120000;

    // Output FSM: one 24-byte control segment streamed as three header beats.
    logic state_reg;
    logic [1:0] header_index_reg;
    logic [7:0] cmd_reg;
    logic [31:0] una_reg;
    logic [15:0] wnd_reg;
    // Pending control requests; WINS always wins the frame slot over WASK.
    logic wask_pending_reg;
    logic wins_pending_reg;
    logic keepalive_pending_reg;
    logic keepalive_running_reg;
    // Previous-cycle rx_wnd, to detect the local window 0 -> nonzero edge.
    logic rx_wnd_zero_reg;
    // Zero-window probe state: next deadline and the index into the 1.5x
    // backoff ladder (15 = idle, per ikcp_flush probe_wait/ts_probe).
    logic [31:0] ts_probe_reg;
    logic [31:0] last_probe_ms_reg;
    logic [3:0] probe_wait_level_reg;
    logic [3:0] next_probe_wait_level;
    logic [31:0] probe_wait;
    logic start_frame;
    logic start_wins;
    logic output_transfer;
    logic [31:0] extended_wait;
    logic probe_deadline;
    logic keepalive_due;
    logic keepalive_timeout;
    logic start_wask;

    always_comb begin
        // WINS replies always go first; a plain probe only fires while the
        // peer window is still closed, keepalive WASKs ignore rmt_wnd.
        start_frame = !state_reg &&
                      (wins_pending_reg || (wask_pending_reg && rmt_wnd == 0) ||
                       keepalive_pending_reg);
        start_wins = wins_pending_reg;
        start_wask = start_frame && !start_wins;
        m_axis_tdata = 0;
        if (header_index_reg == 0) begin
            m_axis_tdata = {wnd_reg, 8'd0, cmd_reg, cfg_conv};
        end else if (header_index_reg == 1) begin
            m_axis_tdata = 0;
        end else begin
            m_axis_tdata = {32'd0, una_reg};
        end
        m_axis_tkeep = 8'hff;
        m_axis_tvalid = state_reg;
        m_axis_tlast = header_index_reg == 2;
        m_axis_frame_len = 16'd24;
        output_transfer = m_axis_tvalid && m_axis_tready;
        busy = state_reg || wask_pending_reg || wins_pending_reg || keepalive_pending_reg;
        // Keepalive WASK due once both the last input and the last probe are
        // older than the interval.
        keepalive_due = keepalive_running_reg && cfg_keepalive_interval_ms != 0 &&
                        kcp_ge(current_ms, last_rx_ms + cfg_keepalive_interval_ms) &&
                        kcp_ge(current_ms, last_probe_ms_reg + cfg_keepalive_interval_ms);
        // No input for the timeout: peer considered gone (sticky flag).
        keepalive_timeout = keepalive_running_reg && cfg_keepalive_timeout_ms != 0 &&
                            kcp_ge(current_ms, last_rx_ms + cfg_keepalive_timeout_ms);

        // Precomputed 1.5x backoff ladder, the probe_wait += probe_wait/2
        // sequence of ikcp_flush clamped at PROBE_LIMIT: 5000, 7500, 11250...
        case (probe_wait_level_reg)
            0: begin
                probe_wait = 32'd5000;
                extended_wait = 32'd7500;
            end
            1: begin
                probe_wait = 32'd7500;
                extended_wait = 32'd11250;
            end
            2: begin
                probe_wait = 32'd11250;
                extended_wait = 32'd16875;
            end
            3: begin
                probe_wait = 32'd16875;
                extended_wait = 32'd25312;
            end
            4: begin
                probe_wait = 32'd25312;
                extended_wait = 32'd37968;
            end
            5: begin
                probe_wait = 32'd37968;
                extended_wait = 32'd56952;
            end
            6: begin
                probe_wait = 32'd56952;
                extended_wait = 32'd85428;
            end
            7: begin
                probe_wait = 32'd85428;
                extended_wait = PROBE_LIMIT;
            end
            8: begin
                probe_wait = PROBE_LIMIT;
                extended_wait = PROBE_LIMIT;
            end
            default: begin
                probe_wait = 0;
                extended_wait = 0;
            end
        endcase
        next_probe_wait_level = probe_wait_level_reg == 8 ? 8 : probe_wait_level_reg + 1'b1;
        // Probe timer expired (level 15 means not armed yet).
        probe_deadline = rmt_wnd == 0 && probe_wait_level_reg != 15 &&
                         kcp_ge(current_ms, ts_probe_reg);
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= 1'b0;
            header_index_reg <= 0;
            cmd_reg <= 0;
            una_reg <= 0;
            wnd_reg <= 0;
            wask_pending_reg <= 1'b0;
            wins_pending_reg <= 1'b0;
            keepalive_pending_reg <= 1'b0;
            keepalive_running_reg <= 1'b0;
            rx_wnd_zero_reg <= 1'b0;
            ts_probe_reg <= 0;
            last_probe_ms_reg <= 0;
            probe_wait_level_reg <= 15;
            peer_seen <= 1'b0;
            last_rx_ms <= 0;
            keepalive_dead_link <= 1'b0;
            stat_keepalive_count <= 0;
        end else begin
            rx_wnd_zero_reg <= rx_wnd == 0;

            // Zero-window probing: arm the initial wait on entering
            // rmt_wnd==0, then re-arm with the next backoff step and queue a
            // WASK at each deadline; a reopened window resets and drops any
            // queued probe.
            if (rmt_wnd == 0) begin
                if (probe_wait_level_reg == 15) begin
                    probe_wait_level_reg <= 0;
                    ts_probe_reg <= current_ms + PROBE_INIT;
                end else if (probe_deadline) begin
                    probe_wait_level_reg <= next_probe_wait_level;
                    ts_probe_reg <= current_ms + extended_wait;
                    wask_pending_reg <= 1'b1;
                end
            end else begin
                probe_wait_level_reg <= 15;
                ts_probe_reg <= 0;
                wask_pending_reg <= 1'b0;
            end

            if (input_event) begin
                // Any valid input segment proves the peer is alive.
                peer_seen <= 1'b1;
                last_rx_ms <= current_ms;
                keepalive_pending_reg <= 1'b0;
            end
            // Keepalive supervision: enabling arms the baselines now; a due
            // probe queues a WASK, a timeout latches the dead link.
            if (cfg_keepalive_interval_ms == 0) begin
                keepalive_running_reg <= 1'b0;
                keepalive_pending_reg <= 1'b0;
            end else if (!keepalive_running_reg) begin
                keepalive_running_reg <= 1'b1;
                last_rx_ms <= current_ms;
                last_probe_ms_reg <= current_ms;
                keepalive_pending_reg <= 1'b0;
            end else begin
                if (keepalive_due && !input_event) begin
                    keepalive_pending_reg <= 1'b1;
                end
                if (keepalive_timeout && !input_event) begin
                    keepalive_dead_link <= 1'b1;
                end
            end

            if (input_event && input_cmd == KCP_CMD_WASK) begin
                // Peer probed us: queue a WINS reply (IKCP_ASK_TELL).
                wins_pending_reg <= 1'b1;
            end
            if (rx_wnd_zero_reg && rx_wnd != 0) begin
                // Our receive window recovered from zero: announce it.
                wins_pending_reg <= 1'b1;
            end

            if (start_frame) begin
                state_reg <= 1'b1;
                header_index_reg <= 0;
                cmd_reg <= start_wins ? KCP_CMD_WINS : KCP_CMD_WASK;
                una_reg <= rx_nxt;
                wnd_reg <= rx_wnd;
                if (start_wins) begin
                    wins_pending_reg <= 1'b0;
                end else begin
                    wask_pending_reg <= 1'b0;
                    keepalive_pending_reg <= 1'b0;
                end
            end
            if (start_wask) begin
                // Any WASK counts as a probe for the keepalive interval.
                last_probe_ms_reg <= current_ms;
                if (keepalive_pending_reg) begin
                    stat_keepalive_count <= stat_keepalive_count + 1'b1;
                end
            end

            if (output_transfer) begin
                if (header_index_reg == 2) begin
                    state_reg <= 1'b0;
                    header_index_reg <= 0;
                end else begin
                    header_index_reg <= header_index_reg + 1'b1;
                end
            end

            if (session_resume) begin
                // Restart keepalive baselines from the current time.
                keepalive_running_reg <= 1'b0;
                keepalive_pending_reg <= 1'b0;
                keepalive_dead_link <= 1'b0;
                last_rx_ms <= current_ms;
                last_probe_ms_reg <= current_ms;
            end
        end
    end
endmodule

`default_nettype wire
