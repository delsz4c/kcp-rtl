`timescale 1ns / 1ps
`default_nettype none

// Whole-frame transmit arbiter. Three complete-datagram sources - aggregated
// ACKs, PUSH data from the segment encoder, and WASK/WINS probe frames - are
// muxed beat-by-beat onto the UDP stream, but a grant is held for the entire
// frame: the source never switches mid-frame under output backpressure.
//
// When idle the priority is probe > ack > data (probes are latency-critical
// zero-window/keepalive traffic). ACK vs data additionally alternate when
// both are continuously ready: ACK wins only if no data frame is valid or the
// previous completed frame was data, so neither class starves the other.
module kcp_tx_arbiter (
    input  wire logic        clk,
    input  wire logic        rst,
    input  wire logic [63:0] s_ack_axis_tdata,
    input  wire logic [7:0]  s_ack_axis_tkeep,
    input  wire logic        s_ack_axis_tvalid,
    output logic             s_ack_axis_tready,
    input  wire logic        s_ack_axis_tlast,
    input  wire logic        s_ack_axis_tuser,
    input  wire logic [15:0] s_ack_axis_frame_len,
    input  wire logic [63:0] s_data_axis_tdata,
    input  wire logic [7:0]  s_data_axis_tkeep,
    input  wire logic        s_data_axis_tvalid,
    output logic             s_data_axis_tready,
    input  wire logic        s_data_axis_tlast,
    input  wire logic        s_data_axis_tuser,
    input  wire logic [15:0] s_data_axis_frame_len,
    input  wire logic [63:0] s_probe_axis_tdata,
    input  wire logic [7:0]  s_probe_axis_tkeep,
    input  wire logic        s_probe_axis_tvalid,
    output logic             s_probe_axis_tready,
    input  wire logic        s_probe_axis_tlast,
    input  wire logic [15:0] s_probe_axis_frame_len,
    output logic [63:0]      m_axis_tdata,
    output logic [7:0]       m_axis_tkeep,
    output logic             m_axis_tvalid,
    input  wire logic        m_axis_tready,
    output logic             m_axis_tlast,
    output logic             m_axis_tuser,
    output logic [15:0]      m_axis_frame_len,
    output logic             busy
);
    // Frame source grants; GRANT_NONE means idle. A grant persists from the
    // first beat of a frame to its accepted tlast beat.
    localparam logic [1:0] GRANT_NONE = 2'd0;
    localparam logic [1:0] GRANT_ACK = 2'd1;
    localparam logic [1:0] GRANT_DATA = 2'd2;
    localparam logic [1:0] GRANT_PROBE = 2'd3;

    logic [1:0] grant_reg;
    // Source of the most recently completed frame; breaks the ack/data tie
    // so continuously-ready ACK and data frames alternate.
    logic [1:0] last_grant_reg;
    logic select_ack;
    logic select_data;
    logic select_probe;
    logic selected_last;
    logic selected_valid;
    logic [1:0] selected_grant;
    logic output_transfer;

    always_comb begin
        // While a frame is granted its source passes through unchanged; the
        // GRANT_NONE branch below arbitrates each new frame.
        select_ack = grant_reg == GRANT_ACK;
        select_data = grant_reg == GRANT_DATA;
        select_probe = grant_reg == GRANT_PROBE;
        if (grant_reg == GRANT_NONE) begin
            select_probe = s_probe_axis_tvalid;
            select_ack = !select_probe && s_ack_axis_tvalid &&
                         (!s_data_axis_tvalid || last_grant_reg == GRANT_DATA);
            select_data = !select_probe && s_data_axis_tvalid && !select_ack;
        end

        if (select_probe) begin
            m_axis_tdata = s_probe_axis_tdata;
            m_axis_tkeep = s_probe_axis_tkeep;
            m_axis_tvalid = s_probe_axis_tvalid;
            m_axis_tlast = s_probe_axis_tlast;
            m_axis_tuser = 1'b0;
            m_axis_frame_len = s_probe_axis_frame_len;
            selected_grant = GRANT_PROBE;
        end else if (select_ack) begin
            m_axis_tdata = s_ack_axis_tdata;
            m_axis_tkeep = s_ack_axis_tkeep;
            m_axis_tvalid = s_ack_axis_tvalid;
            m_axis_tlast = s_ack_axis_tlast;
            m_axis_tuser = s_ack_axis_tuser;
            m_axis_frame_len = s_ack_axis_frame_len;
            selected_grant = GRANT_ACK;
        end else begin
            m_axis_tdata = s_data_axis_tdata;
            m_axis_tkeep = s_data_axis_tkeep;
            m_axis_tvalid = s_data_axis_tvalid;
            m_axis_tlast = s_data_axis_tlast;
            m_axis_tuser = s_data_axis_tuser;
            m_axis_frame_len = s_data_axis_frame_len;
            selected_grant = GRANT_DATA;
        end
        s_ack_axis_tready = select_ack && m_axis_tready;
        s_data_axis_tready = select_data && m_axis_tready;
        s_probe_axis_tready = select_probe && m_axis_tready;
        selected_valid = select_ack || select_data || select_probe;
        selected_last = m_axis_tlast;
        busy = grant_reg != GRANT_NONE;
    end

    assign output_transfer = m_axis_tvalid && m_axis_tready;

    always_ff @(posedge clk) begin
        if (rst) begin
            grant_reg <= GRANT_NONE;
            last_grant_reg <= GRANT_DATA;
        end else begin
            // Latch the grant for the whole frame; if its only beat is
            // accepted this cycle, return to idle immediately while still
            // recording the source for the next ack/data tie-break.
            if (grant_reg == GRANT_NONE && selected_valid) begin
                grant_reg <= selected_grant;
                if (output_transfer && selected_last) begin
                    grant_reg <= GRANT_NONE;
                    last_grant_reg <= selected_grant;
                end
            // Frame in progress: release the grant on its accepted tlast.
            end else if (grant_reg != GRANT_NONE && output_transfer &&
                         selected_last) begin
                grant_reg <= GRANT_NONE;
                last_grant_reg <= grant_reg;
            end
        end
    end
endmodule

`default_nettype wire
