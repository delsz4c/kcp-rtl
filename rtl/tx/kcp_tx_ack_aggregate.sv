`timescale 1ns / 1ps
`default_nettype none

// Aggregates per-segment ACKs into fixed-size datagrams. The ACK count of a
// datagram is latched when the datagram starts (snapshot of the committed ACK
// inventory, clamped to what fits in one MTU); ACKs arriving later wait for
// the next datagram. The frame length sideband (24 * count bytes) is valid on
// the first accepted beat of each datagram so a cut-through UDP adapter can
// emit its header immediately.
module kcp_tx_ack_aggregate #(
    parameter int unsigned MTU = 1400
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [31:0]  cfg_conv,
    input  wire logic [31:0]  rx_nxt,
    input  wire logic [15:0]  rx_wnd,
    input  wire logic [15:0]  ack_pending,
    input  wire logic         s_ack_valid,
    output logic              s_ack_ready,
    input  wire logic [31:0]  s_ack_sn,
    input  wire logic [31:0]  s_ack_ts,
    output logic [63:0]       m_axis_tdata,
    output logic [7:0]        m_axis_tkeep,
    output logic              m_axis_tvalid,
    input  wire logic         m_axis_tready,
    output logic              m_axis_tlast,
    output logic [15:0]       m_axis_frame_len,
    output logic              busy,
    output logic [31:0]       stat_ack_count,
    output logic [31:0]       stat_datagram_count
);
    // One pure-ACK datagram holds at most floor(MTU/24) segments - the same
    // bound at which the C flush splits its ACK batch. state_reg and
    // wait_ack_reg are independent one-bit flags: STATE_HEADER emits a
    // segment header, STATE_WAIT_ACK parks until a promised ACK arrives.
    localparam int unsigned MAX_ACKS = MTU / 24;
    localparam logic [31:0] MAX_ACKS_WIDE = MAX_ACKS;
    localparam logic STATE_IDLE = 1'b0;
    localparam logic STATE_HEADER = 1'b1;
    localparam logic STATE_WAIT_ACK = 1'b1;

    logic state_reg;
    logic wait_ack_reg;
    logic [1:0] header_index_reg;
    // sn/ts echo the ACK pair currently being encoded (ts is the original
    // PUSH timestamp so the peer can compute RTT); next_* is a one-deep
    // stash taken while the current header is on the wire. una/wnd are
    // latched once per datagram, as the C flush shares one wnd/una across
    // its whole ACK batch.
    logic [31:0] sn_reg;
    logic [31:0] ts_reg;
    logic [31:0] next_sn_reg;
    logic [31:0] next_ts_reg;
    logic next_valid_reg;
    logic [31:0] una_reg;
    logic [15:0] wnd_reg;
    // ACK segments promised for the current datagram (latched snapshot) and
    // segments started so far.
    logic [15:0] datagram_target_reg;
    logic [15:0] seg_index_reg;
    logic [31:0] ack_snapshot;
    logic first_transfer;
    logic next_transfer;
    logic wait_transfer;
    logic output_transfer;
    logic datagram_last;

    initial begin
        if (MTU < 48) begin
            $error("MTU must hold at least two ACK segments");
        end
    end

    always_comb begin
        // Accept ACKs while idle, while parked, or during the first two
        // header beats when the stash is free and promises remain.
        s_ack_ready = (!state_reg && !wait_ack_reg) ||
                      (state_reg && header_index_reg <= 1 && !next_valid_reg &&
                       seg_index_reg < datagram_target_reg) ||
                      wait_ack_reg;
        first_transfer = !state_reg && !wait_ack_reg && s_ack_valid && s_ack_ready;
        next_transfer = state_reg && s_ack_valid && s_ack_ready;
        wait_transfer = wait_ack_reg && s_ack_valid && s_ack_ready;

        // Snapshot of committed ACK inventory clamped to [1, MAX_ACKS];
        // commits after this point wait for the next datagram.
        ack_snapshot = ack_pending == 0 ? 32'd1 : {16'b0, ack_pending};
        if (ack_snapshot > MAX_ACKS_WIDE) begin
            ack_snapshot = MAX_ACKS_WIDE;
        end

        m_axis_tdata = 0;
        // ACK header beats: conv/cmd=82/frg/wnd, echoed {sn, ts}, then una
        // with len = 0 (ACK segments carry no payload).
        if (header_index_reg == 0) begin
            m_axis_tdata = {wnd_reg, 8'd0, 8'd82, cfg_conv};
        end else if (header_index_reg == 1) begin
            m_axis_tdata = {sn_reg, ts_reg};
        end else begin
            m_axis_tdata = {32'd0, una_reg};
        end
        m_axis_tkeep = 8'hff;
        m_axis_tvalid = state_reg;
        datagram_last = seg_index_reg == datagram_target_reg;
        m_axis_tlast = header_index_reg == 2 && datagram_last;
        // Frame length sideband for the cut-through UDP adapter: 24 bytes
        // per promised ACK segment.
        m_axis_frame_len = 16'd24 * datagram_target_reg;
        output_transfer = m_axis_tvalid && m_axis_tready;
        busy = state_reg || wait_ack_reg;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            wait_ack_reg <= 1'b0;
            header_index_reg <= 0;
            sn_reg <= 0;
            ts_reg <= 0;
            next_sn_reg <= 0;
            next_ts_reg <= 0;
            next_valid_reg <= 1'b0;
            una_reg <= 0;
            wnd_reg <= 0;
            datagram_target_reg <= 1;
            seg_index_reg <= 0;
            stat_ack_count <= 0;
            stat_datagram_count <= 0;
        end else begin
            // Datagram start: latch una/wnd, the count snapshot and the
            // first ACK pair.
            if (first_transfer) begin
                state_reg <= STATE_HEADER;
                wait_ack_reg <= 1'b0;
                header_index_reg <= 0;
                sn_reg <= s_ack_sn;
                ts_reg <= s_ack_ts;
                una_reg <= rx_nxt;
                wnd_reg <= rx_wnd;
                next_valid_reg <= 1'b0;
                datagram_target_reg <= ack_snapshot[15:0];
                seg_index_reg <= 16'd1;
            end

            // Stash the next ACK while the current header is still emitting.
            if (next_transfer) begin
                next_sn_reg <= s_ack_sn;
                next_ts_reg <= s_ack_ts;
                next_valid_reg <= 1'b1;
            end

            // Parked datagram resumes: the promised ACK starts the next
            // segment header.
            if (wait_transfer) begin
                sn_reg <= s_ack_sn;
                ts_reg <= s_ack_ts;
                next_valid_reg <= 1'b0;
                header_index_reg <= 0;
                seg_index_reg <= seg_index_reg + 1'b1;
                state_reg <= STATE_HEADER;
                wait_ack_reg <= 1'b0;
            end

            // Third header beat accepted: one ACK segment is done. Continue
            // from the stash, finish the datagram, or park (see below).
            if (output_transfer) begin
                if (header_index_reg == 2) begin
                    stat_ack_count <= stat_ack_count + 1'b1;
                    if (datagram_last) begin
                        state_reg <= STATE_IDLE;
                        header_index_reg <= 0;
                        seg_index_reg <= 0;
                        stat_datagram_count <= stat_datagram_count + 1'b1;
                    end else if (next_valid_reg) begin
                        sn_reg <= next_sn_reg;
                        ts_reg <= next_ts_reg;
                        next_valid_reg <= 1'b0;
                        header_index_reg <= 0;
                        seg_index_reg <= seg_index_reg + 1'b1;
                    end else begin
                        // The snapshot promised another committed ACK that has
                        // not been presented yet; hold the output until it is.
                        wait_ack_reg <= 1'b1;
                        state_reg <= STATE_IDLE;
                    end
                end else begin
                    header_index_reg <= header_index_reg + 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire
