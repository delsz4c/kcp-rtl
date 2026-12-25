`timescale 1ns / 1ps
`default_nettype none

// Byte-stream RX exit: consume ordered segment descriptors and release each
// payload slot after its last beat is accepted. TLAST marks a KCP segment,
// not an application message boundary.
module kcp_rx_stream #(
    parameter int unsigned RCV_SLOTS = 2048,
    parameter int unsigned SEG_DEPTH = 128,
    parameter int unsigned MAX_PAYLOAD_BYTES = 1376,
    parameter int unsigned MEM_READ_LATENCY = 1
) (
    input  wire logic         clk,
    input  wire logic         rst,

    input  wire logic         s_seg_valid,
    output logic              s_seg_ready,
    input  wire logic [$clog2(RCV_SLOTS)-1:0] s_seg_slot,
    input  wire logic [15:0]  s_seg_len,

    output logic              m_mem_read_valid,
    input  wire logic         m_mem_read_ready,
    output logic [$clog2(RCV_SLOTS)-1:0] m_mem_read_slot,
    output logic [15:0]       m_mem_read_offset,
    output logic [3:0]        m_mem_read_bytes,
    input  wire logic [63:0]  s_mem_read_data,
    input  wire logic         s_mem_read_response_valid,

    output logic [63:0]       m_axis_tdata,
    output logic [7:0]        m_axis_tkeep,
    output logic              m_axis_tvalid,
    input  wire logic         m_axis_tready,
    output logic              m_axis_tlast,

    output logic              release_valid,
    output logic [$clog2(RCV_SLOTS)-1:0] release_slot,

    output logic              busy,
    output logic [15:0]       segment_count,
    output logic              error_valid,
    output logic [2:0]        error_code,
    output logic              error_sticky,
    output logic [31:0]       stat_segment_count,
    output logic [31:0]       stat_error_count
);
    localparam int unsigned SEG_W = $clog2(SEG_DEPTH);
    localparam int unsigned SLOT_W = $clog2(RCV_SLOTS);
    localparam int unsigned READ_DELAY_STAGES = MEM_READ_LATENCY > 0 ? MEM_READ_LATENCY : 1;
    localparam int unsigned READ_FIFO_DEPTH = MEM_READ_LATENCY == 0 ? 16 :
                                               (MEM_READ_LATENCY > 1 ? MEM_READ_LATENCY + 1 : 3);
    localparam int unsigned PENDING_COUNT_W = $clog2(READ_FIFO_DEPTH + 1);
    localparam int unsigned FIFO_COUNT_W = $clog2(READ_FIFO_DEPTH + 1);
    localparam int unsigned FIFO_PTR_W = READ_FIFO_DEPTH > 1 ? $clog2(READ_FIFO_DEPTH) : 1;
    localparam logic [2:0] ERROR_LENGTH = 3'd1;

    logic [SLOT_W-1:0] seg_slot_mem [0:SEG_DEPTH-1];
    logic [15:0] seg_len_mem [0:SEG_DEPTH-1];
    logic [SEG_W:0] seg_write_ptr;
    logic [SEG_W:0] seg_request_ptr;
    logic [SEG_W:0] seg_release_ptr;

    logic segment_active_reg;
    logic [15:0] segment_req_remaining_reg;
    logic [15:0] segment_req_offset_reg;

    logic [63:0] fifo_data_mem [0:READ_FIFO_DEPTH-1];
    logic [7:0] fifo_keep_mem [0:READ_FIFO_DEPTH-1];
    logic fifo_last_mem [0:READ_FIFO_DEPTH-1];
    logic [SLOT_W-1:0] fifo_slot_mem [0:READ_FIFO_DEPTH-1];
    logic [FIFO_PTR_W-1:0] fifo_write_ptr;
    logic [FIFO_PTR_W-1:0] fifo_read_ptr;
    logic [FIFO_COUNT_W-1:0] fifo_count;
    logic [READ_DELAY_STAGES-1:0] read_pending_pipe;
    logic [PENDING_COUNT_W-1:0] read_pending_count;
    logic [7:0] read_pending_keep_mem [0:READ_FIFO_DEPTH-1];
    logic read_pending_last_mem [0:READ_FIFO_DEPTH-1];
    logic [SLOT_W-1:0] read_pending_slot_mem [0:READ_FIFO_DEPTH-1];
    logic [FIFO_PTR_W-1:0] read_meta_write_ptr;
    logic [FIFO_PTR_W-1:0] read_meta_read_ptr;
    logic read_accept_reg;
    logic read_accept_zero_reg;
    logic [7:0] read_accept_keep_reg;
    logic read_accept_last_reg;
    logic [SLOT_W-1:0] read_accept_slot_reg;
    logic read_meta_push;
    logic read_event;
    logic read_response_zero_reg;
    wire logic read_pending_reg;
    wire logic [7:0] read_pending_keep_reg;
    wire logic read_pending_last_reg;
    wire logic [SLOT_W-1:0] read_pending_slot_reg;
    assign read_pending_reg = read_pending_count != 0 &&
                              (MEM_READ_LATENCY == 0 ?
                               (read_response_zero_reg || s_mem_read_response_valid) :
                               read_pending_pipe[READ_DELAY_STAGES-1]);
    assign read_pending_keep_reg = read_pending_keep_mem[read_meta_read_ptr];
    assign read_pending_last_reg = read_pending_last_mem[read_meta_read_ptr];
    assign read_pending_slot_reg = read_pending_slot_mem[read_meta_read_ptr];
    assign read_meta_push = MEM_READ_LATENCY == 0 ? read_accept_reg : read_event;

    // Local command queue: the request cursor advances on cmd_push, while
    // RAM grants only pop commands and capture their return metadata.
    logic [SLOT_W-1:0] cmd_slot_mem [0:1];
    logic [15:0] cmd_offset_mem [0:1];
    logic [3:0] cmd_bytes_mem [0:1];
    logic [7:0] cmd_keep_mem [0:1];
    logic cmd_last_mem [0:1];
    logic cmd_read_ptr;
    logic cmd_write_ptr;
    logic [1:0] cmd_count;
    logic cmd_push;
    logic cmd_pop;
    logic zero_event;

    logic [SEG_W:0] seg_occupancy;
    logic seg_full;
    logic seg_transfer;
    logic input_length_bad;
    logic [SLOT_W-1:0] current_slot;
    logic [15:0] current_segment_len;
    logic current_zero_segment;
    logic seg_zero_mem [0:SEG_DEPTH-1];
    logic [15:0] request_remaining;
    logic [15:0] request_offset;
    logic request_valid;
    logic request_event;
    logic fifo_pop;
    logic zero_output_pop;
    logic output_pop;
    logic release_event;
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
    logic [3:0] request_bytes;
    logic [8:0] request_keep_wide;
    logic request_segment_last;

    initial begin
        if (RCV_SLOTS < 2 || (RCV_SLOTS & (RCV_SLOTS - 1)) != 0) begin
            $error("RCV_SLOTS must be a power of two and at least 2");
        end
        if (SEG_DEPTH < 2 || (SEG_DEPTH & (SEG_DEPTH - 1)) != 0) begin
            $error("SEG_DEPTH must be a power of two and at least 2");
        end
        if (MAX_PAYLOAD_BYTES < 1 || MAX_PAYLOAD_BYTES > 65535) begin
            $error("MAX_PAYLOAD_BYTES must be in the range 1..65535");
        end

    end

    always_comb begin
        seg_occupancy = seg_write_ptr - seg_release_ptr;
        seg_full = seg_occupancy == SEG_DEPTH;
        segment_count = seg_occupancy;
        s_seg_ready = !error_sticky && !seg_full;
        seg_transfer = s_seg_valid && s_seg_ready;
        input_length_bad = s_seg_len > MAX_PAYLOAD_BYTES;

        current_slot = seg_slot_mem[seg_request_ptr[SEG_W-1:0]];
        current_segment_len = seg_len_mem[seg_request_ptr[SEG_W-1:0]];
        current_zero_segment = seg_zero_mem[seg_request_ptr[SEG_W-1:0]];
        if (segment_active_reg) begin
            request_remaining = segment_req_remaining_reg;
            request_offset = segment_req_offset_reg;
        end else begin
            request_remaining = current_segment_len;
            request_offset = 0;
        end
        request_bytes = request_remaining >= 8 ? 8 : request_remaining[3:0];
        request_keep_wide = (9'h001 << request_bytes) - 1'b1;
        request_segment_last = request_remaining <= 8;
        request_valid = seg_request_ptr != seg_write_ptr && !error_sticky;

        direct_bypass = 1'b0;
        m_mem_read_slot = direct_bypass ? current_slot : cmd_slot_mem[cmd_read_ptr];
        m_mem_read_offset = direct_bypass ? request_offset : cmd_offset_mem[cmd_read_ptr];
        m_mem_read_bytes = direct_bypass ? request_bytes : cmd_bytes_mem[cmd_read_ptr];

        response_bypass = MEM_READ_LATENCY == 0 && read_pending_reg && fifo_count == 0 && !error_sticky;
        m_axis_tdata = response_bypass ? s_mem_read_data : fifo_data_mem[fifo_read_ptr];
        m_axis_tkeep = response_bypass ? read_pending_keep_reg : fifo_keep_mem[fifo_read_ptr];
        m_axis_tlast = response_bypass ? read_pending_last_reg : fifo_last_mem[fifo_read_ptr];
        m_axis_tvalid = response_bypass ? (read_pending_keep_reg != 0) :
                        (fifo_count != 0 && fifo_keep_mem[fifo_read_ptr] != 0 && !error_sticky);
        output_pop = m_axis_tvalid && m_axis_tready;
        zero_output_pop = response_bypass ? (read_pending_keep_reg == 0) :
                          (fifo_count != 0 && fifo_keep_mem[fifo_read_ptr] == 0 && !error_sticky);
        fifo_pop = output_pop || zero_output_pop;
        storage_pop = fifo_pop && fifo_count != 0;
        response_write = read_pending_reg && !(response_bypass && fifo_pop);

        fifo_occupancy = {1'b0, fifo_count} + read_pending_count;
        read_credit = read_credit_reg;
        m_mem_read_valid = (cmd_count != 0 || direct_bypass) && read_credit;
        cmd_pop = m_mem_read_valid && m_mem_read_ready;
        cmd_pop_storage = cmd_pop && cmd_count != 0;
        direct_event = direct_bypass && read_credit && m_mem_read_ready;
        cmd_push = request_valid && request_bytes != 0 && cmd_count != 2 && !direct_event;
        zero_event = request_valid && current_zero_segment && cmd_count == 0 && read_credit &&
                     (MEM_READ_LATENCY != 0 || read_pending_count == 0);
        read_event = cmd_pop || zero_event;
        credit_release_event = (response_bypass && fifo_pop) || storage_pop;
        request_event = cmd_push || direct_event || zero_event;

        release_valid = fifo_pop && (response_bypass ? read_pending_last_reg : fifo_last_mem[fifo_read_ptr]);
        release_slot = response_bypass ? read_pending_slot_reg : fifo_slot_mem[fifo_read_ptr];
        release_event = release_valid;
        busy = segment_active_reg || seg_write_ptr != seg_release_ptr || cmd_count != 0 ||
               read_pending_count != 0;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            cmd_read_ptr <= 1'b0;
            cmd_write_ptr <= 1'b0;
            cmd_count <= 0;
        end else begin
            if (cmd_push) begin
                cmd_slot_mem[cmd_write_ptr] <= current_slot;
                cmd_offset_mem[cmd_write_ptr] <= request_offset;
                cmd_bytes_mem[cmd_write_ptr] <= request_bytes;
                cmd_keep_mem[cmd_write_ptr] <= request_keep_wide[7:0];
                cmd_last_mem[cmd_write_ptr] <= request_segment_last;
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
            seg_write_ptr <= 0;
            seg_request_ptr <= 0;
            seg_release_ptr <= 0;
            segment_active_reg <= 0;
            segment_req_remaining_reg <= 0;
            segment_req_offset_reg <= 0;
            fifo_write_ptr <= 0;
            fifo_read_ptr <= 0;
            fifo_count <= 0;
            read_credit_reg <= 1'b0;
            read_pending_pipe <= 0;
            read_pending_count <= 0;
            read_meta_write_ptr <= 0;
            read_meta_read_ptr <= 0;
            read_accept_reg <= 1'b0;
            read_accept_zero_reg <= 1'b0;
            read_accept_keep_reg <= 0;
            read_accept_last_reg <= 1'b0;
            read_accept_slot_reg <= 0;
            read_response_zero_reg <= 1'b0;
            for (int stage = 0; stage < READ_FIFO_DEPTH; stage = stage + 1) begin
                read_pending_keep_mem[stage] <= 0;
                read_pending_last_mem[stage] <= 0;
                read_pending_slot_mem[stage] <= 0;
            end
            error_valid <= 0;
            error_code <= 0;
            error_sticky <= 0;
            stat_segment_count <= 0;
            stat_error_count <= 0;
        end else begin
            error_valid <= 0;
            error_code <= 0;
            case ({read_event, credit_release_event})
                2'b10: read_credit_reg <= fifo_occupancy < READ_FIFO_DEPTH-1;
                2'b01: read_credit_reg <= 1'b1;
                default: read_credit_reg <= fifo_occupancy < READ_FIFO_DEPTH;
            endcase

            if (MEM_READ_LATENCY == 0) begin
                read_accept_reg <= read_event;
                read_accept_zero_reg <= zero_event;
                if (read_event) begin
                    if (direct_event) begin
                        read_accept_keep_reg <= request_keep_wide[7:0];
                        read_accept_last_reg <= request_segment_last;
                        read_accept_slot_reg <= current_slot;
                    end else if (cmd_pop) begin
                        read_accept_keep_reg <= cmd_keep_mem[cmd_read_ptr];
                        read_accept_last_reg <= cmd_last_mem[cmd_read_ptr];
                        read_accept_slot_reg <= cmd_slot_mem[cmd_read_ptr];
                    end else begin
                        read_accept_keep_reg <= 0;
                        read_accept_last_reg <= 1'b1;
                        read_accept_slot_reg <= current_slot;
                    end
                end
            end else begin
                read_accept_reg <= 1'b0;
                read_accept_zero_reg <= 1'b0;
            end
            read_response_zero_reg <= MEM_READ_LATENCY == 0 && read_accept_reg && read_accept_zero_reg;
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
                    read_pending_slot_mem[read_meta_write_ptr] <= read_accept_slot_reg;
                end else if (cmd_pop) begin
                    read_pending_keep_mem[read_meta_write_ptr] <= cmd_keep_mem[cmd_read_ptr];
                    read_pending_last_mem[read_meta_write_ptr] <= cmd_last_mem[cmd_read_ptr];
                    read_pending_slot_mem[read_meta_write_ptr] <= cmd_slot_mem[cmd_read_ptr];
                end else begin
                    read_pending_keep_mem[read_meta_write_ptr] <= 0;
                    read_pending_last_mem[read_meta_write_ptr] <= 1'b1;
                    read_pending_slot_mem[read_meta_write_ptr] <= current_slot;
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
            if (request_event) begin
                if (request_segment_last) begin
                    segment_active_reg <= 0;
                    seg_request_ptr <= seg_request_ptr + 1'b1;
                end else begin
                    segment_active_reg <= 1;
                    segment_req_offset_reg <= request_offset + request_bytes;
                    segment_req_remaining_reg <= request_remaining - request_bytes;
                end
            end

            if (response_write) begin
                fifo_data_mem[fifo_write_ptr] <= s_mem_read_data;
                fifo_keep_mem[fifo_write_ptr] <= read_pending_keep_reg;
                fifo_last_mem[fifo_write_ptr] <= read_pending_last_reg;
                fifo_slot_mem[fifo_write_ptr] <= read_pending_slot_reg;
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

            if (seg_transfer) begin
                seg_slot_mem[seg_write_ptr[SEG_W-1:0]] <= s_seg_slot;
                seg_len_mem[seg_write_ptr[SEG_W-1:0]] <= s_seg_len;
                seg_zero_mem[seg_write_ptr[SEG_W-1:0]] <= s_seg_len == 0;
                seg_write_ptr <= seg_write_ptr + 1'b1;
                stat_segment_count <= stat_segment_count + 1'b1;
                if (input_length_bad) begin
                    error_valid <= 1;
                    error_code <= ERROR_LENGTH;
                    error_sticky <= 1;
                    stat_error_count <= stat_error_count + 1'b1;
                end
            end

            if (release_event) begin
                seg_release_ptr <= seg_release_ptr + 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
