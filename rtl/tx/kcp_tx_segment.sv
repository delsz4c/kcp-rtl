`timescale 1ns / 1ps
`default_nettype none

// TX segment encoder: serializes one KCP segment header plus its payload into
// a single-segment UDP-payload datagram. The 24-byte header (conv, cmd, frg,
// wnd, ts, sn, una, len, in KCP little-endian wire order per ikcp_encode_seg)
// is emitted as three full beats; payload beats follow cut-through from
// s_payload_axis. Zero-length segments end with tlast on the third header
// beat. Payload length, tkeep shape and tlast placement are checked against
// the header length latched at the handshake; violations terminate the frame
// with tuser=1 and raise frame_error alongside the frame_done pulse. The
// frame length sideband is valid on the first accepted beat of each frame.
module kcp_tx_segment (
    input  wire logic         clk,
    input  wire logic         rst,

    input  wire logic         s_hdr_valid,
    output logic         s_hdr_ready,
    input  wire logic [31:0]  s_hdr_conv,
    input  wire logic [7:0]   s_hdr_cmd,
    input  wire logic [7:0]   s_hdr_frg,
    input  wire logic [15:0]  s_hdr_wnd,
    input  wire logic [31:0]  s_hdr_ts,
    input  wire logic [31:0]  s_hdr_sn,
    input  wire logic [31:0]  s_hdr_una,
    input  wire logic [31:0]  s_hdr_len,

    input  wire logic [63:0]  s_payload_axis_tdata,
    input  wire logic [7:0]   s_payload_axis_tkeep,
    input  wire logic         s_payload_axis_tvalid,
    output logic         s_payload_axis_tready,
    input  wire logic         s_payload_axis_tlast,

    output logic [63:0]  m_axis_tdata,
    output logic [7:0]   m_axis_tkeep,
    output logic         m_axis_tvalid,
    input  wire logic         m_axis_tready,
    output logic         m_axis_tlast,
    output logic         m_axis_tuser,
    output logic [15:0]  m_axis_frame_len,

    output logic         busy,
    output logic         frame_done,
    output logic         frame_start,
    output logic         frame_error
);
    // IDLE waits for the segment header handshake, HEADER emits the latched
    // 24-byte header in three beats, PAYLOAD forwards the payload stream.
    localparam logic [1:0] STATE_IDLE = 2'd0;
    localparam logic [1:0] STATE_HEADER = 2'd1;
    localparam logic [1:0] STATE_PAYLOAD = 2'd2;

    logic [1:0] state_reg;
    // header_reg latches the 24-byte header at the handshake and is sent
    // lowest 64-bit slice first (conv/cmd/frg/wnd, then ts/sn, then una/len);
    // payload_remaining_reg counts payload bytes still to forward and drives
    // the frame length sideband and the tlast/tkeep checks below.
    logic [191:0] header_reg;
    logic [1:0] header_index_reg;
    logic [31:0] payload_remaining_reg;
    logic payload_error;
    logic expected_last;
    logic input_keep_valid;
    logic [7:0] expected_keep;
    logic [8:0] expected_keep_wide;

    always_comb begin
        s_hdr_ready = state_reg == STATE_IDLE;
        frame_start = state_reg == STATE_HEADER && header_index_reg == 0 && m_axis_tready;
        // Cut-through: accept payload beats only while the output beat is
        // accepted, so no payload is buffered here.
        s_payload_axis_tready = state_reg == STATE_PAYLOAD && m_axis_tready;
        busy = state_reg != STATE_IDLE;

        m_axis_tdata = 0;
        m_axis_tkeep = 8'hff;
        m_axis_tvalid = 1'b0;
        m_axis_tlast = 1'b0;
        m_axis_tuser = 1'b0;

        // frame length sideband: total datagram bytes (header + payload),
        // sampled by the consumer on the first accepted beat of each frame.
        m_axis_frame_len = 16'd24 + payload_remaining_reg[15:0];

        if (state_reg == STATE_HEADER) begin
            case (header_index_reg)
                0: m_axis_tdata = header_reg[63:0];
                1: m_axis_tdata = header_reg[127:64];
                default: m_axis_tdata = header_reg[191:128];
            endcase
            m_axis_tvalid = 1'b1;
            m_axis_tlast = header_index_reg == 2 && payload_remaining_reg == 0;
        end else if (state_reg == STATE_PAYLOAD) begin
            m_axis_tdata = s_payload_axis_tdata;
            m_axis_tkeep = s_payload_axis_tkeep;
            m_axis_tvalid = s_payload_axis_tvalid;
        end

        // Expected final beat: the remaining 1..8 bytes as contiguous low
        // tkeep lanes; every earlier beat must be full.
        expected_last = payload_remaining_reg <= 8;
        expected_keep_wide = (9'h001 << payload_remaining_reg[2:0]) - 1'b1;
        if (payload_remaining_reg >= 8) begin
            expected_keep = 8'hff;
        end else begin
            expected_keep = expected_keep_wide[7:0];
        end
        input_keep_valid = (s_payload_axis_tkeep != 0) &&
                           ((s_payload_axis_tkeep & (s_payload_axis_tkeep + 1'b1)) == 0);
        payload_error = !input_keep_valid;
        if (s_payload_axis_tlast != expected_last) begin
            payload_error = 1'b1;
        end
        if (s_payload_axis_tlast && s_payload_axis_tkeep != expected_keep) begin
            payload_error = 1'b1;
        end
        if (!expected_last && s_payload_axis_tkeep != 8'hff) begin
            payload_error = 1'b1;
        end

        // Payload violations force tlast+tuser so the consumer sees a
        // terminated bad frame rather than a truncated prefix.
        if (state_reg == STATE_PAYLOAD && s_payload_axis_tvalid) begin
            m_axis_tlast = expected_last || s_payload_axis_tlast || payload_error;
            m_axis_tuser = payload_error;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            header_reg <= 0;
            header_index_reg <= 0;
            payload_remaining_reg <= 0;
            frame_done <= 1'b0;
            frame_error <= 1'b0;
        end else begin
            // frame_done pulses for one cycle after the final accepted
            // output beat; frame_error is only meaningful alongside it.
            frame_done <= 1'b0;

            case (state_reg)
                STATE_IDLE: begin
                    if (s_hdr_valid && s_hdr_ready) begin
                        header_reg <= {
                            s_hdr_len, s_hdr_una, s_hdr_sn, s_hdr_ts,
                            s_hdr_wnd, s_hdr_frg, s_hdr_cmd, s_hdr_conv
                        };
                        header_index_reg <= 0;
                        payload_remaining_reg <= s_hdr_len;
                        state_reg <= STATE_HEADER;
                    end
                end

                STATE_HEADER: begin
                    if (m_axis_tvalid && m_axis_tready) begin
                        if (m_axis_tlast) begin
                            state_reg <= STATE_IDLE;
                            frame_done <= 1'b1;
                            frame_error <= 1'b0;
                        end else if (header_index_reg == 2) begin
                            state_reg <= STATE_PAYLOAD;
                        end else begin
                            header_index_reg <= header_index_reg + 1'b1;
                        end
                    end
                end

                STATE_PAYLOAD: begin
                    if (s_payload_axis_tvalid && s_payload_axis_tready) begin
                        if (m_axis_tlast) begin
                            state_reg <= STATE_IDLE;
                            frame_done <= 1'b1;
                            frame_error <= payload_error;
                        end else begin
                            payload_remaining_reg <= payload_remaining_reg - 8;
                        end
                    end
                end

                default: begin
                    state_reg <= STATE_IDLE;
                    frame_error <= 1'b1;
                end
            endcase
        end
    end
endmodule

`default_nettype wire
