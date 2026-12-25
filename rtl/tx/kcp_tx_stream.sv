`timescale 1ns / 1ps
`default_nettype none

// Byte-stream TX entry point. Each input TLAST closes the current local
// chunk; full chunks are also closed at an eight-byte-aligned length no
// greater than MSS. Two banks overlap application input with window ingest.
module kcp_tx_stream #(
    parameter int unsigned MSS = 1376
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic         flush,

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

    output logic              busy,
    output logic              error_valid,
    output logic [1:0]        error_code,
    output logic              error_sticky
);
    localparam int unsigned SEGMENT_BYTES = MSS >= 8 ? (MSS / 8) * 8 : 8;
    localparam int unsigned BANK_WORDS = SEGMENT_BYTES / 8;
    localparam int unsigned WORD_W = BANK_WORDS > 1 ? $clog2(BANK_WORDS) : 1;
    localparam logic [1:0] ERROR_LENGTH = 2'd1;
    localparam logic [1:0] ERROR_STREAM = 2'd2;

    logic [63:0] bank0_mem [0:BANK_WORDS-1];
    logic [63:0] bank1_mem [0:BANK_WORDS-1];
    logic [1:0] bank_valid;
    logic [15:0] bank0_len;
    logic [15:0] bank1_len;
    logic write_bank;
    logic read_bank;
    logic [15:0] write_len;
    logic [15:0] drain_offset;
    logic drain_active;

    logic [WORD_W-1:0] write_word;
    logic [WORD_W-1:0] drain_word;
    logic [15:0] selected_bank_len;
    logic [16:0] write_total;
    logic [31:0] drain_remaining;
    logic [3:0] input_bytes;
    logic input_keep_valid;
    logic input_bad;
    logic input_transfer;
    logic input_closes;
    logic flush_closes;
    logic payload_transfer;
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

    initial begin
        if (MSS < 1 || MSS > 65535) begin
            $error("MSS must be in the range 1..65535");
        end
    end

    always_comb begin
        write_word = write_len[WORD_W+2:3];
        drain_word = drain_offset[WORD_W+2:3];
        selected_bank_len = read_bank ? bank1_len : bank0_len;
        input_bytes = keep_byte_count(s_axis_tkeep);
        input_keep_valid = s_axis_tkeep != 0 &&
                           ((s_axis_tkeep & (s_axis_tkeep + 1'b1)) == 0);
        write_total = {1'b0, write_len} + input_bytes;
        input_bad = !input_keep_valid || (!s_axis_tlast && s_axis_tkeep != 8'hff) ||
                    write_total > SEGMENT_BYTES;
        drain_remaining = {16'b0, selected_bank_len} - {16'b0, drain_offset};
        payload_keep_wide = 0;

        s_axis_tready = MSS >= 8 && !flush && !error_sticky &&
                        !bank_valid[write_bank];
        input_transfer = s_axis_tvalid && s_axis_tready;
        input_closes = input_transfer && !input_bad &&
                       (s_axis_tlast || write_total == SEGMENT_BYTES);
        flush_closes = flush && MSS >= 8 && !error_sticky && write_len != 0 &&
                       !bank_valid[write_bank];

        m_seg_valid = bank_valid[read_bank] && !drain_active && !error_sticky;
        m_seg_frg = 0;
        m_seg_len = {16'b0, selected_bank_len};
        m_payload_axis_tdata = read_bank ? bank1_mem[drain_word] : bank0_mem[drain_word];
        m_payload_axis_tvalid = drain_active;
        m_payload_axis_tlast = drain_remaining <= 8;
        if (drain_remaining >= 8) begin
            m_payload_axis_tkeep = 8'hff;
        end else begin
            payload_keep_wide = (9'h001 << drain_remaining[2:0]) - 1'b1;
            m_payload_axis_tkeep = payload_keep_wide[7:0];
        end
        payload_transfer = m_payload_axis_tvalid && m_payload_axis_tready;

        busy = write_len != 0 || bank_valid != 0 || drain_active || error_sticky;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            bank_valid <= 0;
            bank0_len <= 0;
            bank1_len <= 0;
            write_bank <= 0;
            read_bank <= 0;
            write_len <= 0;
            drain_offset <= 0;
            drain_active <= 0;
            error_valid <= 0;
            error_code <= 0;
            error_sticky <= 0;
        end else begin
            error_valid <= 0;
            error_code <= 0;

            if (s_axis_tvalid && MSS < 8 && !error_sticky) begin
                error_valid <= 1;
                error_code <= ERROR_LENGTH;
                error_sticky <= 1;
            end

            if (input_transfer) begin
                if (write_bank) begin
                    bank1_mem[write_word] <= s_axis_tdata;
                end else begin
                    bank0_mem[write_word] <= s_axis_tdata;
                end
                if (input_bad) begin
                    error_valid <= 1;
                    error_code <= ERROR_STREAM;
                    error_sticky <= 1;
                end else begin
                    write_len <= write_total[15:0];
                end
            end

            if (input_closes || flush_closes) begin
                if (write_bank) begin
                    bank1_len <= input_closes ? write_total[15:0] : write_len;
                    bank_valid[1] <= 1;
                end else begin
                    bank0_len <= input_closes ? write_total[15:0] : write_len;
                    bank_valid[0] <= 1;
                end
                write_bank <= ~write_bank;
                write_len <= 0;
            end

            if (m_seg_valid && m_seg_ready) begin
                drain_active <= 1;
                drain_offset <= 0;
            end

            if (payload_transfer) begin
                if (m_payload_axis_tlast) begin
                    bank_valid[read_bank] <= 0;
                    read_bank <= ~read_bank;
                    drain_active <= 0;
                    drain_offset <= 0;
                end else begin
                    drain_offset <= drain_offset + 8;
                end
            end
        end
    end
endmodule

`default_nettype wire
