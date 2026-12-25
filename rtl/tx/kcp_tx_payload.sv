`timescale 1ns / 1ps
`default_nettype none

// Streams one segment's payload from the external TX payload RAM onto a
// 64-bit AXI-Stream. A local two-entry command FIFO decouples the request
// cursor from RAM grants. MEM_READ_LATENCY=0 selects the explicit response-
// valid interface; positive values use the local fixed-delay return pipeline.
// The ordered metadata and output FIFOs bound all accepted, incomplete reads.
// Reads advance in 8-byte beats (shorter only on the final beat) and
// request_done pulses when the segment's last beat has been accepted.
module kcp_tx_payload #(
    parameter int unsigned SND_SLOTS = 1024,
    parameter int unsigned MEM_READ_LATENCY = 1
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic         s_req_valid,
    output logic              s_req_ready,
    input  wire logic [$clog2(SND_SLOTS)-1:0] s_req_slot,
    input  wire logic [31:0]  s_req_len,
    output logic              m_mem_read_valid,
    input  wire logic         m_mem_read_ready,
    output logic [$clog2(SND_SLOTS)-1:0] m_mem_read_slot,
    output logic [15:0]       m_mem_read_offset,
    output logic [3:0]        m_mem_read_bytes,
    input  wire logic [63:0]  s_mem_read_data,
    input  wire logic         s_mem_read_response_valid,
    output logic [63:0]       m_axis_tdata,
    output logic [7:0]        m_axis_tkeep,
    output logic              m_axis_tvalid,
    input  wire logic         m_axis_tready,
    output logic              m_axis_tlast,
    output logic              request_done,
    output logic              busy
);
    localparam int unsigned READ_DELAY_STAGES = MEM_READ_LATENCY > 0 ? MEM_READ_LATENCY : 1;
    localparam int unsigned READ_FIFO_DEPTH = MEM_READ_LATENCY == 0 ? 16 :
                                               (MEM_READ_LATENCY > 1 ? MEM_READ_LATENCY + 1 : 3);
    localparam int unsigned PENDING_COUNT_W = $clog2(READ_FIFO_DEPTH + 1);
    localparam int unsigned FIFO_COUNT_W = $clog2(READ_FIFO_DEPTH + 1);
    localparam int unsigned FIFO_PTR_W = READ_FIFO_DEPTH > 1 ? $clog2(READ_FIFO_DEPTH) : 1;

    logic active_reg;
    logic [$clog2(SND_SLOTS)-1:0] slot_reg;
    logic [31:0] remaining_reg;
    logic [15:0] offset_reg;
    // Elastic skid buffer between the RAM return path and the output.
    logic [63:0] fifo_data [0:READ_FIFO_DEPTH-1];
    logic [7:0] fifo_keep [0:READ_FIFO_DEPTH-1];
    logic fifo_last [0:READ_FIFO_DEPTH-1];
    logic [FIFO_PTR_W-1:0] fifo_write_ptr;
    logic [FIFO_PTR_W-1:0] fifo_read_ptr;
    logic [FIFO_COUNT_W-1:0] fifo_count;
    logic [READ_DELAY_STAGES-1:0] read_pending_pipe;
    logic [PENDING_COUNT_W-1:0] read_pending_count;
    logic [7:0] read_pending_keep_mem [0:READ_FIFO_DEPTH-1];
    logic read_pending_last_mem [0:READ_FIFO_DEPTH-1];
    logic [FIFO_PTR_W-1:0] read_meta_write_ptr;
    logic [FIFO_PTR_W-1:0] read_meta_read_ptr;
    logic read_accept_reg;
    logic [7:0] read_accept_keep_reg;
    logic read_accept_last_reg;
    logic read_meta_push;
    logic read_event;
    wire logic read_pending_reg;
    wire logic [7:0] read_pending_keep_reg;
    wire logic read_pending_last_reg;
    assign read_pending_reg = read_pending_count != 0 &&
                              (MEM_READ_LATENCY == 0 ? s_mem_read_response_valid :
                               read_pending_pipe[READ_DELAY_STAGES-1]);
    assign read_pending_keep_reg = read_pending_keep_mem[read_meta_read_ptr];
    assign read_pending_last_reg = read_pending_last_mem[read_meta_read_ptr];
    assign read_meta_push = MEM_READ_LATENCY == 0 ? read_accept_reg : read_event;
    // The byte cursor advances on cmd_push, never on a RAM grant.
    logic [$clog2(SND_SLOTS)-1:0] cmd_slot_mem [0:1];
    logic [15:0] cmd_offset_mem [0:1];
    logic [3:0] cmd_bytes_mem [0:1];
    logic [7:0] cmd_keep_mem [0:1];
    logic cmd_last_mem [0:1];
    logic cmd_read_ptr;
    logic cmd_write_ptr;
    logic [1:0] cmd_count;
    logic cmd_push;
    logic cmd_pop;
    logic [3:0] request_bytes;
    logic [8:0] request_keep_wide;
    logic output_pop;
    logic [FIFO_COUNT_W:0] fifo_occupancy;
    logic credit_release_event;
    logic response_bypass;
    logic response_write;
    logic storage_pop;
    logic direct_bypass;
    logic direct_event;
    logic cmd_pop_storage;
    logic read_credit;
    logic read_credit_reg;
    logic request_event;

    always_comb begin
        // Form the current request before using it on the fall-through path.
        s_req_ready = !active_reg;
        direct_bypass = 1'b0;
        m_mem_read_slot = direct_bypass ? slot_reg : cmd_slot_mem[cmd_read_ptr];
        m_mem_read_offset = direct_bypass ? offset_reg : cmd_offset_mem[cmd_read_ptr];
        // Never ask for more bytes than remain (final beat may be short).
        if (remaining_reg >= 8) begin
            request_bytes = 8;
        end else begin
            request_bytes = remaining_reg[3:0];
        end
        request_keep_wide = (9'h001 << request_bytes) - 1'b1;
        m_mem_read_bytes = direct_bypass ? request_bytes : cmd_bytes_mem[cmd_read_ptr];

        response_bypass = MEM_READ_LATENCY == 0 && read_pending_reg && fifo_count == 0;
        m_axis_tdata = response_bypass ? s_mem_read_data : fifo_data[fifo_read_ptr];
        m_axis_tkeep = response_bypass ? read_pending_keep_reg : fifo_keep[fifo_read_ptr];
        m_axis_tvalid = response_bypass ? (read_pending_keep_reg != 0) : (fifo_count != 0);
        m_axis_tlast = response_bypass ? read_pending_last_reg : fifo_last[fifo_read_ptr];
        output_pop = m_axis_tvalid && m_axis_tready;
        storage_pop = output_pop && fifo_count != 0;
        response_write = read_pending_reg && !(response_bypass && output_pop);
        fifo_occupancy = {1'b0, fifo_count} + read_pending_count;
        read_credit = read_credit_reg;
        m_mem_read_valid = (cmd_count != 0 || direct_bypass) && read_credit;
        cmd_pop = m_mem_read_valid && m_mem_read_ready;
        cmd_pop_storage = cmd_pop && cmd_count != 0;
        direct_event = direct_bypass && read_credit && m_mem_read_ready;
        read_event = cmd_pop;
        credit_release_event = (response_bypass && output_pop) || storage_pop;
        cmd_push = active_reg && remaining_reg != 0 && cmd_count != 2 && !direct_event;
        request_event = cmd_push || direct_event;
        busy = active_reg || fifo_count != 0 || read_pending_count != 0 || cmd_count != 0;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            cmd_read_ptr <= 1'b0;
            cmd_write_ptr <= 1'b0;
            cmd_count <= 0;
        end else begin
            if (cmd_push) begin
                cmd_slot_mem[cmd_write_ptr] <= slot_reg;
                cmd_offset_mem[cmd_write_ptr] <= offset_reg;
                cmd_bytes_mem[cmd_write_ptr] <= request_bytes;
                cmd_keep_mem[cmd_write_ptr] <= request_keep_wide[7:0];
                cmd_last_mem[cmd_write_ptr] <= remaining_reg == request_bytes;
                cmd_write_ptr <= ~cmd_write_ptr;
            end
            if (cmd_pop_storage) begin
                cmd_read_ptr <= ~cmd_read_ptr;
            end
            case ({cmd_push, cmd_pop_storage})
                2'b10: cmd_count <= cmd_count + 1'b1;
                2'b01: cmd_count <= cmd_count - 1'b1;
                default: cmd_count <= cmd_count;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            active_reg <= 1'b0;
            slot_reg <= 0;
            remaining_reg <= 0;
            offset_reg <= 0;
            fifo_write_ptr <= 0;
            fifo_read_ptr <= 0;
            fifo_count <= 0;
            read_credit_reg <= 1'b0;
            read_pending_pipe <= 0;
            read_pending_count <= 0;
            read_meta_write_ptr <= 0;
            read_meta_read_ptr <= 0;
            read_accept_reg <= 1'b0;
            read_accept_keep_reg <= 0;
            read_accept_last_reg <= 1'b0;
            for (int stage = 0; stage < READ_FIFO_DEPTH; stage = stage + 1) begin
                read_pending_keep_mem[stage] <= 0;
                read_pending_last_mem[stage] <= 1'b0;
            end
            request_done <= 1'b0;
        end else begin
            request_done <= 1'b0;
            case ({read_event, credit_release_event})
                2'b10: read_credit_reg <= fifo_occupancy < READ_FIFO_DEPTH-1;
                2'b01: read_credit_reg <= 1'b1;
                default: read_credit_reg <= fifo_occupancy < READ_FIFO_DEPTH;
            endcase
            if (MEM_READ_LATENCY == 0) begin
                read_accept_reg <= read_event;
                if (read_event) begin
                    if (direct_event) begin
                        read_accept_keep_reg <= request_keep_wide[7:0];
                        read_accept_last_reg <= remaining_reg == request_bytes;
                    end else begin
                        read_accept_keep_reg <= cmd_keep_mem[cmd_read_ptr];
                        read_accept_last_reg <= cmd_last_mem[cmd_read_ptr];
                    end
                end
            end else begin
                read_accept_reg <= 1'b0;
            end
            if (MEM_READ_LATENCY != 0) begin
                read_pending_pipe[0] <= read_event;
                for (int stage = 1; stage < READ_DELAY_STAGES; stage = stage + 1) begin
                    read_pending_pipe[stage] <= read_pending_pipe[stage-1];
                end
            end else begin
                read_pending_pipe <= 0;
            end
            if (read_meta_push) begin
                if (MEM_READ_LATENCY == 0) begin
                    read_pending_keep_mem[read_meta_write_ptr] <= read_accept_keep_reg;
                    read_pending_last_mem[read_meta_write_ptr] <= read_accept_last_reg;
                end else begin
                    read_pending_keep_mem[read_meta_write_ptr] <= cmd_keep_mem[cmd_read_ptr];
                    read_pending_last_mem[read_meta_write_ptr] <= cmd_last_mem[cmd_read_ptr];
                end
                if (read_meta_write_ptr == READ_FIFO_DEPTH-1) begin
                    read_meta_write_ptr <= 0;
                end else begin
                    read_meta_write_ptr <= read_meta_write_ptr + 1'b1;
                end
            end
            if (read_pending_reg) begin
                if (read_meta_read_ptr == READ_FIFO_DEPTH-1) begin
                    read_meta_read_ptr <= 0;
                end else begin
                    read_meta_read_ptr <= read_meta_read_ptr + 1'b1;
                end
            end
            case ({read_event, read_pending_reg})
                2'b10: read_pending_count <= read_pending_count + 1'b1;
                2'b01: read_pending_count <= read_pending_count - 1'b1;
                default: read_pending_count <= read_pending_count;
            endcase

            if (s_req_valid && s_req_ready) begin
                slot_reg <= s_req_slot;
                remaining_reg <= s_req_len;
                offset_reg <= 0;
                active_reg <= s_req_len != 0;
            end

            if (request_event) begin
                // Queue the next RAM read and advance the local byte cursor.
                remaining_reg <= remaining_reg - request_bytes;
                offset_reg <= offset_reg + request_bytes;
            end

            if (response_write) begin
                // RAM data returned: land it in the skid buffer.
                fifo_data[fifo_write_ptr] <= s_mem_read_data;
                fifo_keep[fifo_write_ptr] <= read_pending_keep_reg;
                fifo_last[fifo_write_ptr] <= read_pending_last_reg;
                if (fifo_write_ptr == READ_FIFO_DEPTH-1) begin
                    fifo_write_ptr <= 0;
                end else begin
                    fifo_write_ptr <= fifo_write_ptr + 1'b1;
                end
            end
            if (storage_pop) begin
                if (fifo_read_ptr == READ_FIFO_DEPTH-1) begin
                    fifo_read_ptr <= 0;
                end else begin
                    fifo_read_ptr <= fifo_read_ptr + 1'b1;
                end
            end
            case ({response_write, storage_pop})
                2'b10: fifo_count <= fifo_count + 1'b1;
                2'b01: fifo_count <= fifo_count - 1'b1;
                default: fifo_count <= fifo_count;
            endcase

            if (output_pop && m_axis_tlast) begin
                // Segment fully streamed: release and report completion.
                active_reg <= 1'b0;
                request_done <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
