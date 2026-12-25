`timescale 1ns / 1ps
`default_nettype none

// One direction's KCP payload slot storage: byte-lane writes, fixed
// one-cycle reads. RAW_READ_DATA lets the shared pool defer the short-read
// mask to its final output register. Each slot is SLOT_BYTES laid out linearly; payload_offset
// is a byte offset inside the slot and only the payload_keep lanes change on
// a write. Reads always accept a request and mem_read_data is valid the next
// cycle, the timing contract the KCP core's prefetch logic relies on. No
// valid bits or SN tags live here; slot lifecycle is the core's job. The
// flat array is intended to infer block RAM.
module kcp_payload_ram #(
    parameter int unsigned SLOTS = 2048,
    parameter int unsigned SLOT_BYTES = 1376,
    parameter int unsigned SLOT_W = $clog2(SLOTS),
    parameter bit RAW_READ_DATA = 1'b0
) (
    input  wire logic              clk,
    input  wire logic              payload_write,
    input  wire logic [SLOT_W-1:0] payload_slot,
    input  wire logic [15:0]       payload_offset,
    input  wire logic [63:0]       payload_data,
    input  wire logic [7:0]        payload_keep,
    input  wire logic              payload_last,
    input  wire logic              mem_read_valid,
    input  wire logic [SLOT_W-1:0] mem_read_slot,
    input  wire logic [15:0]       mem_read_offset,
    input  wire logic [3:0]        mem_read_bytes,
    output logic [63:0]            mem_read_data
);
    localparam int unsigned SLOT_BEATS = SLOT_BYTES / 8; // 64-bit words/slot

    logic [63:0] payload_mem [0:SLOTS*SLOT_BEATS-1];
    logic [63:0] mem_read_data_raw;
    logic [3:0] mem_read_bytes_reg;
    logic [63:0] read_keep_mask;
    integer byte_index;

    always_comb begin
        case (mem_read_bytes_reg)
            0: read_keep_mask = 64'h0000000000000000;
            1: read_keep_mask = 64'h00000000000000ff;
            2: read_keep_mask = 64'h000000000000ffff;
            3: read_keep_mask = 64'h0000000000ffffff;
            4: read_keep_mask = 64'h00000000ffffffff;
            5: read_keep_mask = 64'h000000ffffffffff;
            6: read_keep_mask = 64'h0000ffffffffffff;
            7: read_keep_mask = 64'h00ffffffffffffff;
            default: read_keep_mask = 64'hffffffffffffffff;
        endcase
        mem_read_data = RAW_READ_DATA ? mem_read_data_raw : mem_read_data_raw & read_keep_mask;
    end

    initial begin
        if (SLOTS < 1 || SLOT_BYTES == 0 || (SLOT_BYTES % 8) != 0) begin
            $error("SLOTS must be nonzero and SLOT_BYTES must be a multiple of 8");
        end
    end

    // Interleave words by slot. Power-of-two slot counts turn the address
    // calculation into concatenation instead of a slot*SLOT_BEATS carry chain.
    // The raw RAM read register is kept separate from the short-read mask so
    // synthesis can map the storage and its output register to block RAM.
    always_ff @(posedge clk) begin
        if (payload_write) begin
            for (byte_index = 0; byte_index < 8; byte_index = byte_index + 1) begin
                if (payload_keep[byte_index]) begin
                    payload_mem[(payload_offset >> 3) * SLOTS + payload_slot]
                        [byte_index*8 +: 8] <= payload_data[byte_index*8 +: 8];
                end
            end
        end
        if (mem_read_valid) begin
            mem_read_data_raw <= payload_mem[(mem_read_offset >> 3) * SLOTS + mem_read_slot];
            mem_read_bytes_reg <= mem_read_bytes;
        end
    end
endmodule

`default_nettype wire
