`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_priority_encoder #(
    parameter int unsigned N = 1,
    parameter int unsigned INDEX_W = N > 1 ? $clog2(N) : 1
) (
    input  wire logic [N-1:0] req,
    output logic              found,
    output logic [INDEX_W-1:0] index
);
    generate
        if (N == 1) begin : g_leaf
            always_comb begin
                found = req[0];
                index = 0;
            end
        end else begin : g_tree
            localparam int unsigned LEFT = N / 2;
            localparam int unsigned RIGHT = N - LEFT;
            localparam int unsigned LEFT_W = LEFT > 1 ? $clog2(LEFT) : 1;
            localparam int unsigned RIGHT_W = RIGHT > 1 ? $clog2(RIGHT) : 1;
            logic left_found;
            logic right_found;
            logic [LEFT_W-1:0] left_index;
            logic [RIGHT_W-1:0] right_index;

            kcp_stack_priority_encoder #(.N(LEFT)) left (
                .req(req[LEFT-1:0]), .found(left_found), .index(left_index)
            );
            kcp_stack_priority_encoder #(.N(RIGHT)) right (
                .req(req[N-1:LEFT]), .found(right_found), .index(right_index)
            );
            always_comb begin
                found = left_found || right_found;
                index = left_found ? left_index : LEFT + right_index;
            end
        end
    endgenerate
endmodule

// Allocation searches for one free physical slot in the background and keeps
// it in a one-entry prefetch register. Free-bit sampling, candidate encoding
// and result submission are separate stages, and allocation requests are
// registered before arbitration. An active request consumes the prefetched
// slot immediately; searching resumes alongside the mapping commit so the
// scan pipeline does not stall sustained payload writes. The selected slot
// updates the pool bitmap and read mapping on the following cycle;
// the write cache and used count still commit immediately to preserve
// allocation throughput.
// Reads capture mapped requests in a two-entry per-session FIFO with
// registered credit, then use three low-fanout register stages and a sub-bank
// dispatch stage for each bank's RAM inputs. Large banks contain four smaller
// physical memories; raw data returns through local and bank-select registers.
// Invalid metadata marks release_pending; one pending slot per session is
// looked up and then reclaimed on the following cycle, and pending mappings
// reject new reads and writes until they are reclaimed.
module kcp_stack_ram_pool #(
    parameter int unsigned NUM_SESSIONS = 4,
    parameter int unsigned LOCAL_SLOTS = 256,
    parameter int unsigned POOL_SLOTS = 512,
    parameter int unsigned NUM_BANKS = 4,
    parameter int unsigned SLOT_BYTES = 1376
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [NUM_SESSIONS-1:0] payload_write,
    input  wire logic [NUM_SESSIONS*$clog2(LOCAL_SLOTS)-1:0] payload_slot,
    input  wire logic [NUM_SESSIONS*16-1:0] payload_offset,
    input  wire logic [NUM_SESSIONS*64-1:0] payload_data,
    input  wire logic [NUM_SESSIONS*8-1:0] payload_keep,
    input  wire logic [NUM_SESSIONS-1:0] payload_last,
    output logic [NUM_SESSIONS-1:0] payload_write_ready,
    input  wire logic [NUM_SESSIONS-1:0] mem_read_valid,
    input  wire logic [NUM_SESSIONS*$clog2(LOCAL_SLOTS)-1:0] mem_read_slot,
    input  wire logic [NUM_SESSIONS*16-1:0] mem_read_offset,
    input  wire logic [NUM_SESSIONS*4-1:0] mem_read_bytes,
    output logic [NUM_SESSIONS-1:0] mem_read_ready,
    output logic [NUM_SESSIONS*64-1:0] mem_read_data,
    output logic [NUM_SESSIONS-1:0] mem_read_response_valid,
    input  wire logic [NUM_SESSIONS*LOCAL_SLOTS-1:0] session_slot_valid,
    input  wire logic [NUM_SESSIONS*16-1:0] session_credit
);
    localparam int unsigned PHYS_W = POOL_SLOTS > 1 ? $clog2(POOL_SLOTS) : 1;
    localparam int unsigned BANK_DEPTH = POOL_SLOTS / NUM_BANKS;
    localparam int unsigned BANK_SLOT_W = BANK_DEPTH > 1 ? $clog2(BANK_DEPTH) : 1;
    localparam int unsigned BANK_W = NUM_BANKS > 1 ? $clog2(NUM_BANKS) : 1;
    localparam int unsigned SESSION_W = NUM_SESSIONS > 1 ? $clog2(NUM_SESSIONS) : 1;
    localparam int unsigned LOCAL_W = $clog2(LOCAL_SLOTS);
    localparam int unsigned ALLOC_SCAN_SIZE = 8;
    localparam int unsigned ALLOC_OFFSET_W = $clog2(ALLOC_SCAN_SIZE);
    localparam int unsigned NUM_SUB_BANKS = BANK_DEPTH >= 4 && BANK_DEPTH % 4 == 0 ? 4 : 1;
    localparam int unsigned SUB_BANK_SLOTS = BANK_DEPTH / NUM_SUB_BANKS;
    localparam int unsigned SUB_BANK_SLOT_W = SUB_BANK_SLOTS > 1 ? $clog2(SUB_BANK_SLOTS) : 1;
    localparam int unsigned SUB_BANK_W = NUM_SUB_BANKS > 1 ? $clog2(NUM_SUB_BANKS) : 1;

    wire logic [LOCAL_W-1:0] payload_slot_array [0:NUM_SESSIONS-1];
    wire logic [15:0] payload_offset_array [0:NUM_SESSIONS-1];
    wire logic [63:0] payload_data_array [0:NUM_SESSIONS-1];
    wire logic [7:0] payload_keep_array [0:NUM_SESSIONS-1];
    wire logic payload_last_array [0:NUM_SESSIONS-1];
    wire logic [LOCAL_W-1:0] mem_read_slot_array [0:NUM_SESSIONS-1];
    wire logic [15:0] mem_read_offset_array [0:NUM_SESSIONS-1];
    wire logic [3:0] mem_read_bytes_array [0:NUM_SESSIONS-1];
    for (genvar session = 0; session < NUM_SESSIONS; session = session + 1) begin : g_input_arrays
        assign payload_slot_array[session] = payload_slot[session*LOCAL_W +: LOCAL_W];
        assign payload_offset_array[session] = payload_offset[session*16 +: 16];
        assign payload_data_array[session] = payload_data[session*64 +: 64];
        assign payload_keep_array[session] = payload_keep[session*8 +: 8];
        assign payload_last_array[session] = payload_last[session];
        assign mem_read_slot_array[session] = mem_read_slot[session*LOCAL_W +: LOCAL_W];
        assign mem_read_offset_array[session] = mem_read_offset[session*16 +: 16];
        assign mem_read_bytes_array[session] = mem_read_bytes[session*4 +: 4];
    end

    logic [PHYS_W-1:0] physical_map [0:NUM_SESSIONS-1][0:LOCAL_SLOTS-1];
    logic map_valid [0:NUM_SESSIONS-1][0:LOCAL_SLOTS-1];
    logic [POOL_SLOTS-1:0] pool_used;
    logic [15:0] used_count [0:NUM_SESSIONS-1];
    logic [PHYS_W-1:0] alloc_ptr;
    logic alloc_ptr_pending;
    logic [PHYS_W-1:0] alloc_ptr_physical_reg;
    logic [NUM_SESSIONS-1:0] alloc_req;
    logic [NUM_SESSIONS-1:0] alloc_req_pipe;
    logic [NUM_SESSIONS-1:0] alloc_grant;
    logic alloc_found;
    logic [PHYS_W-1:0] alloc_physical;
    logic alloc_commit;
    logic alloc_grant_valid;
    logic [SESSION_W-1:0] alloc_grant_session;
    logic [LOCAL_W-1:0] alloc_grant_local_slot;
    logic alloc_active;
    logic free_slot_valid_reg;
    logic [PHYS_W-1:0] free_slot_physical_reg;
    logic alloc_result_pending;
    logic [PHYS_W-1:0] alloc_result_physical_reg;
    logic [SESSION_W-1:0] alloc_session_reg;
    logic [LOCAL_W-1:0] alloc_local_slot_reg;
    logic [PHYS_W-1:0] alloc_scan_ptr_reg;
    logic [PHYS_W:0] alloc_scan_count_reg;
    logic [ALLOC_SCAN_SIZE-1:0] alloc_free_rotated;
    logic [ALLOC_SCAN_SIZE-1:0] alloc_scan_free_reg;
    logic alloc_scan_pending_reg;
    logic alloc_candidate_pending_reg;
    logic alloc_candidate_valid_reg;
    logic [PHYS_W-1:0] alloc_candidate_physical_reg;
    logic [ALLOC_OFFSET_W-1:0] alloc_offset;
    logic [NUM_SESSIONS-1:0] release_commit;
    logic [PHYS_W-1:0] release_physical [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] release_pipe_valid;
    logic [PHYS_W-1:0] release_pipe_physical [0:NUM_SESSIONS-1];
    logic [LOCAL_W-1:0] release_pipe_slot [0:NUM_SESSIONS-1];
    logic release_pending [0:NUM_SESSIONS-1][0:LOCAL_SLOTS-1];
    logic [$clog2(LOCAL_SLOTS)-1:0] release_scan_slot [0:NUM_SESSIONS-1];

    logic [NUM_BANKS*NUM_SESSIONS-1:0] write_req_packed;
    logic [NUM_BANKS*NUM_SESSIONS-1:0] write_grant_packed;
    logic [NUM_BANKS*NUM_SESSIONS-1:0] read_req_packed;
    logic [NUM_BANKS*NUM_SESSIONS-1:0] read_grant_packed;
    wire logic [NUM_SESSIONS-1:0] write_req [0:NUM_BANKS-1];
    wire logic [NUM_SESSIONS-1:0] write_grant [0:NUM_BANKS-1];
    wire logic [NUM_SESSIONS-1:0] read_req [0:NUM_BANKS-1];
    wire logic [NUM_SESSIONS-1:0] read_grant [0:NUM_BANKS-1];
    logic bank_write [0:NUM_BANKS-1];
    logic [BANK_SLOT_W-1:0] bank_write_slot [0:NUM_BANKS-1];
    logic [15:0] bank_write_offset [0:NUM_BANKS-1];
    logic [63:0] bank_write_data [0:NUM_BANKS-1];
    logic [7:0] bank_write_keep [0:NUM_BANKS-1];
    logic bank_write_last [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic bank_ram_write [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [BANK_SLOT_W-1:0] bank_ram_write_slot [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [15:0] bank_ram_write_offset [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [63:0] bank_ram_write_data [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [7:0] bank_ram_write_keep [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic bank_ram_write_last [0:NUM_BANKS-1];
    logic bank_read_valid [0:NUM_BANKS-1];
    logic [BANK_SLOT_W-1:0] bank_read_slot [0:NUM_BANKS-1];
    logic [15:0] bank_read_offset [0:NUM_BANKS-1];
    logic [3:0] bank_read_bytes [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic bank_ram_read_valid [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [BANK_SLOT_W-1:0] bank_ram_read_slot [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [15:0] bank_ram_read_offset [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [3:0] bank_ram_read_bytes [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic bank_pipe2_write [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [BANK_SLOT_W-1:0] bank_pipe2_write_slot [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [15:0] bank_pipe2_write_offset [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [63:0] bank_pipe2_write_data [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [7:0] bank_pipe2_write_keep [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic bank_pipe2_write_last [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic bank_pipe2_read_valid [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [BANK_SLOT_W-1:0] bank_pipe2_read_slot [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [15:0] bank_pipe2_read_offset [0:NUM_BANKS-1];
    (* max_fanout = 16 *) logic [3:0] bank_pipe2_read_bytes [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic bank_pipe3_write [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [BANK_SLOT_W-1:0] bank_pipe3_write_slot [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [15:0] bank_pipe3_write_offset [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [63:0] bank_pipe3_write_data [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [7:0] bank_pipe3_write_keep [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic bank_pipe3_write_last [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic bank_pipe3_read_valid [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [BANK_SLOT_W-1:0] bank_pipe3_read_slot [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [15:0] bank_pipe3_read_offset [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [3:0] bank_pipe3_read_bytes [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic bank_pipe4_write [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [SUB_BANK_SLOT_W-1:0] bank_pipe4_write_slot [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [15:0] bank_pipe4_write_offset [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [63:0] bank_pipe4_write_data [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [7:0] bank_pipe4_write_keep [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic bank_pipe4_write_last [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic bank_pipe4_read_valid [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [SUB_BANK_SLOT_W-1:0] bank_pipe4_read_slot [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [15:0] bank_pipe4_read_offset [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [3:0] bank_pipe4_read_bytes [0:NUM_BANKS*NUM_SUB_BANKS-1];
    logic [SUB_BANK_W-1:0] bank_pipe4_sub_bank [0:NUM_BANKS-1];
    logic [SUB_BANK_W-1:0] bank_return_sub_bank [0:NUM_BANKS-1];
    (* max_fanout = 4 *) logic [SUB_BANK_W-1:0] bank_return_sub_bank_pipe1 [0:NUM_BANKS-1];
    (* max_fanout = 8 *) logic [63:0] bank_return_pipe1_data [0:NUM_BANKS*NUM_SUB_BANKS-1];
    (* max_fanout = 8 *) logic [63:0] bank_return_pipe2_data [0:NUM_BANKS-1];
    logic [BANK_W-1:0] read_response_bank [0:NUM_SESSIONS-1];
    logic [BANK_W-1:0] read_response_bank_grant [0:NUM_SESSIONS-1];
    logic [BANK_W-1:0] read_response_bank_pipe3 [0:NUM_SESSIONS-1];
    logic [BANK_W-1:0] read_response_bank_pipe4 [0:NUM_SESSIONS-1];
    logic [BANK_W-1:0] read_response_bank_pipe5 [0:NUM_SESSIONS-1];
    logic [BANK_W-1:0] read_response_bank_pipe6 [0:NUM_SESSIONS-1];
    (* max_fanout = 4 *) logic [BANK_W-1:0] read_response_bank_pipe7 [0:NUM_SESSIONS-1];
    (* max_fanout = 8 *) logic [3:0] read_response_bytes [0:NUM_SESSIONS-1][0:6];
    (* max_fanout = 16 *) logic [LOCAL_W-1:0] write_cache_slot [0:NUM_SESSIONS-1];
    (* max_fanout = 16 *) logic [PHYS_W-1:0] write_cache_physical [0:NUM_SESSIONS-1];
    (* max_fanout = 16 *) logic [NUM_SESSIONS-1:0] write_cache_valid;
    logic [NUM_SESSIONS-1:0] read_input_valid;
    logic [PHYS_W-1:0] read_input_physical [0:NUM_SESSIONS-1];
    logic [15:0] read_input_offset [0:NUM_SESSIONS-1];
    logic [3:0] read_input_bytes [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] read_input_pending_valid;
    logic [PHYS_W-1:0] read_input_pending_physical [0:NUM_SESSIONS-1];
    logic [15:0] read_input_pending_offset [0:NUM_SESSIONS-1];
    logic [3:0] read_input_pending_bytes [0:NUM_SESSIONS-1];
    logic [1:0] read_input_count [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] read_credit_reg;
    logic [NUM_SESSIONS-1:0] read_accept;
    logic [NUM_SESSIONS-1:0] read_pop;
    logic [7:0] read_response_valid_shift [0:NUM_SESSIONS-1];
    wire logic [NUM_SESSIONS-1:0] read_response_valid_grant;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_data;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_pipe3;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_pipe4;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_pipe5;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_pipe6;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_pipe7;
    wire logic [NUM_SESSIONS-1:0] read_response_valid_pipe8;
    logic [NUM_SESSIONS-1:0] read_map_valid;
    logic [PHYS_W-1:0] read_map_physical [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] read_map_cache_tag_valid;
    logic [LOCAL_W-1:0] read_map_cache_slot [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] read_map_cache_valid;
    logic [PHYS_W-1:0] read_map_cache_physical [0:NUM_SESSIONS-1];

    integer scan_offset;
    integer scan_index;

    initial begin
        if (LOCAL_SLOTS < 2 || (LOCAL_SLOTS & (LOCAL_SLOTS - 1)) != 0) begin
            $error("LOCAL_SLOTS must be a power of two and at least 2");
        end
        if (NUM_BANKS < 1 || (NUM_BANKS & (NUM_BANKS - 1)) != 0) begin
            $error("NUM_BANKS must be a power of two");
        end
        if (POOL_SLOTS < NUM_BANKS || (POOL_SLOTS % NUM_BANKS) != 0) begin
            $error("POOL_SLOTS must be a multiple of NUM_BANKS");
        end
        if (SLOT_BYTES < 8 || (SLOT_BYTES % 8) != 0) begin
            $error("SLOT_BYTES must be a multiple of 8");
        end
    end

    kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) allocation_arbiter (
        .clk(clk), .rst(rst), .req(alloc_req_pipe), .grant(alloc_grant)
    );

    always_comb begin
        for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
            alloc_req[session] = free_slot_valid_reg && !alloc_result_pending &&
                                 payload_write[session] &&
                                 !map_valid[session][payload_slot_array[session]] &&
                                 used_count[session] < session_credit[session*16 +: 16];
            release_commit[session] = release_pipe_valid[session];
            release_physical[session] = release_pipe_physical[session];
        end
    end

    kcp_stack_priority_encoder #(.N(ALLOC_SCAN_SIZE), .INDEX_W(ALLOC_OFFSET_W)) first_free (
        .req(alloc_scan_free_reg), .found(alloc_found), .index(alloc_offset)
    );

    always_comb begin
        for (scan_offset = 0; scan_offset < ALLOC_SCAN_SIZE; scan_offset = scan_offset + 1) begin
            scan_index = (alloc_scan_ptr_reg + scan_offset) % POOL_SLOTS;
            alloc_free_rotated[scan_offset] = !pool_used[scan_index];
        end
        alloc_physical = (alloc_scan_ptr_reg + alloc_offset) % POOL_SLOTS;
        alloc_grant_valid = 1'b0;
        alloc_grant_session = 0;
        alloc_grant_local_slot = 0;
        for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
            if (alloc_grant[session] && payload_write[session]) begin
                alloc_grant_valid = 1'b1;
                alloc_grant_session = session;
                alloc_grant_local_slot = payload_slot_array[session];
            end
        end
        alloc_commit = free_slot_valid_reg && alloc_grant_valid;
    end

    generate
        for (genvar bank = 0; bank < NUM_BANKS; bank = bank + 1) begin : g_bank_arbiter
            kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) write_arbiter (
                .clk(clk), .rst(rst), .req(write_req_packed[bank*NUM_SESSIONS +: NUM_SESSIONS]),
                .grant(write_grant_packed[bank*NUM_SESSIONS +: NUM_SESSIONS])
            );
            kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) read_arbiter (
                .clk(clk), .rst(rst), .req(read_req_packed[bank*NUM_SESSIONS +: NUM_SESSIONS]),
                .grant(read_grant_packed[bank*NUM_SESSIONS +: NUM_SESSIONS])
            );
            assign write_req[bank] = write_req_packed[bank*NUM_SESSIONS +: NUM_SESSIONS];
            assign write_grant[bank] = write_grant_packed[bank*NUM_SESSIONS +: NUM_SESSIONS];
            assign read_req[bank] = read_req_packed[bank*NUM_SESSIONS +: NUM_SESSIONS];
            assign read_grant[bank] = read_grant_packed[bank*NUM_SESSIONS +: NUM_SESSIONS];
        end
    endgenerate

    always_comb begin
        for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
            write_req_packed[bank*NUM_SESSIONS +: NUM_SESSIONS] = 0;
            read_req_packed[bank*NUM_SESSIONS +: NUM_SESSIONS] = 0;
        end
        for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
            read_map_physical[session] = physical_map[session][mem_read_slot_array[session]];
            read_map_valid[session] = map_valid[session][mem_read_slot_array[session]] &&
                                      !release_pending[session][mem_read_slot_array[session]] &&
                                      !release_commit[session];
            for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
                if (payload_write[session] && write_cache_valid[session] &&
                    write_cache_slot[session] == payload_slot_array[session] &&
                    write_cache_physical[session] % NUM_BANKS == bank) begin
                    write_req_packed[bank*NUM_SESSIONS+session] = 1'b1;
                end
                if (read_input_valid[session] &&
                    read_input_physical[session] % NUM_BANKS == bank) begin
                    read_req_packed[bank*NUM_SESSIONS+session] = 1'b1;
                end
            end
        end
    end

    always_comb begin
        for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
            bank_write[bank] = |write_grant_packed[bank*NUM_SESSIONS +: NUM_SESSIONS];
            bank_write_slot[bank] = 0;
            bank_write_offset[bank] = 0;
            bank_write_data[bank] = 0;
            bank_write_keep[bank] = 0;
            bank_write_last[bank] = 0;
            bank_read_valid[bank] = |read_grant_packed[bank*NUM_SESSIONS +: NUM_SESSIONS];
            bank_read_slot[bank] = 0;
            bank_read_offset[bank] = 0;
            bank_read_bytes[bank] = 0;
        end
        for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
            for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
                if (write_grant_packed[bank*NUM_SESSIONS+session]) begin
                    bank_write_slot[bank] = write_cache_physical[session] / NUM_BANKS;
                    bank_write_offset[bank] = payload_offset_array[session];
                    bank_write_data[bank] = payload_data_array[session];
                    bank_write_keep[bank] = payload_keep_array[session];
                    bank_write_last[bank] = payload_last_array[session];
                end
                if (read_grant_packed[bank*NUM_SESSIONS+session]) begin
                    bank_read_slot[bank] = read_input_physical[session] / NUM_BANKS;
                    bank_read_offset[bank] = read_input_offset[session];
                    bank_read_bytes[bank] = read_input_bytes[session];
                end
            end
        end
    end

    function automatic logic grant_for_session(
        input logic [NUM_BANKS*NUM_SESSIONS-1:0] grant_value,
        input integer session_index
    );
        integer bank;
        begin
            grant_for_session = 1'b0;
            for (bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
                grant_for_session = grant_for_session |
                                    grant_value[bank*NUM_SESSIONS+session_index];
            end
        end
    endfunction

    function automatic logic [63:0] read_data_mask(input logic [3:0] byte_count);
        begin
            case (byte_count)
                0: read_data_mask = 64'h0000000000000000;
                1: read_data_mask = 64'h00000000000000ff;
                2: read_data_mask = 64'h000000000000ffff;
                3: read_data_mask = 64'h0000000000ffffff;
                4: read_data_mask = 64'h00000000ffffffff;
                5: read_data_mask = 64'h000000ffffffffff;
                6: read_data_mask = 64'h0000ffffffffffff;
                7: read_data_mask = 64'h00ffffffffffffff;
                default: read_data_mask = 64'hffffffffffffffff;
            endcase
        end
    endfunction

    generate
        for (genvar session = 0; session < NUM_SESSIONS; session = session + 1) begin : g_session_ready
            assign payload_write_ready[session] = grant_for_session(write_grant_packed, session);
            assign read_response_valid_grant[session] = read_response_valid_shift[session][0];
            assign read_response_valid_data[session] = read_response_valid_shift[session][1];
            assign read_response_valid_pipe3[session] = read_response_valid_shift[session][2];
            assign read_response_valid_pipe4[session] = read_response_valid_shift[session][3];
            assign read_response_valid_pipe5[session] = read_response_valid_shift[session][4];
            assign read_response_valid_pipe6[session] = read_response_valid_shift[session][5];
            assign read_response_valid_pipe7[session] = read_response_valid_shift[session][6];
            assign read_response_valid_pipe8[session] = read_response_valid_shift[session][7];
            assign mem_read_response_valid[session] = read_response_valid_shift[session][7];
            assign read_pop[session] = grant_for_session(read_grant_packed, session);
            assign read_accept[session] = mem_read_valid[session] &&
                                          read_map_cache_tag_valid[session] &&
                                          read_map_cache_slot[session] == mem_read_slot_array[session] &&
                                          read_map_cache_valid[session] &&
                                          read_credit_reg[session] && !release_commit[session];
            assign mem_read_ready[session] = read_accept[session];
        end
    endgenerate

    generate
        for (genvar bank = 0; bank < NUM_BANKS; bank = bank + 1) begin : g_bank
            for (genvar sub_bank = 0; sub_bank < NUM_SUB_BANKS; sub_bank = sub_bank + 1) begin : g_sub_bank
                logic [63:0] ram_read_data;

                always_ff @(posedge clk) begin
                    if (rst) begin
                        bank_pipe4_write[bank*NUM_SUB_BANKS+sub_bank] <= 1'b0;
                        bank_pipe4_write_slot[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_pipe4_write_offset[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_pipe4_write_data[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_pipe4_write_keep[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_pipe4_write_last[bank*NUM_SUB_BANKS+sub_bank] <= 1'b0;
                        bank_pipe4_read_valid[bank*NUM_SUB_BANKS+sub_bank] <= 1'b0;
                        bank_pipe4_read_slot[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_pipe4_read_offset[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_pipe4_read_bytes[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                        bank_return_pipe1_data[bank*NUM_SUB_BANKS+sub_bank] <= 0;
                    end else begin
                        bank_pipe4_write[bank*NUM_SUB_BANKS+sub_bank] <=
                            bank_pipe3_write[bank] &&
                            bank_pipe3_write_slot[bank] / SUB_BANK_SLOTS == sub_bank;
                        if (bank_pipe3_write[bank] &&
                            bank_pipe3_write_slot[bank] / SUB_BANK_SLOTS == sub_bank) begin
                            bank_pipe4_write_slot[bank*NUM_SUB_BANKS+sub_bank] <=
                                bank_pipe3_write_slot[bank] % SUB_BANK_SLOTS;
                            bank_pipe4_write_offset[bank*NUM_SUB_BANKS+sub_bank] <= bank_pipe3_write_offset[bank];
                            bank_pipe4_write_data[bank*NUM_SUB_BANKS+sub_bank] <= bank_pipe3_write_data[bank];
                            bank_pipe4_write_keep[bank*NUM_SUB_BANKS+sub_bank] <= bank_pipe3_write_keep[bank];
                            bank_pipe4_write_last[bank*NUM_SUB_BANKS+sub_bank] <= bank_pipe3_write_last[bank];
                        end
                        bank_pipe4_read_valid[bank*NUM_SUB_BANKS+sub_bank] <=
                            bank_pipe3_read_valid[bank] &&
                            bank_pipe3_read_slot[bank] / SUB_BANK_SLOTS == sub_bank;
                        if (bank_pipe3_read_valid[bank] &&
                            bank_pipe3_read_slot[bank] / SUB_BANK_SLOTS == sub_bank) begin
                            bank_pipe4_read_slot[bank*NUM_SUB_BANKS+sub_bank] <=
                                bank_pipe3_read_slot[bank] % SUB_BANK_SLOTS;
                            bank_pipe4_read_offset[bank*NUM_SUB_BANKS+sub_bank] <= bank_pipe3_read_offset[bank];
                            bank_pipe4_read_bytes[bank*NUM_SUB_BANKS+sub_bank] <= bank_pipe3_read_bytes[bank];
                        end
                        bank_return_pipe1_data[bank*NUM_SUB_BANKS+sub_bank] <= ram_read_data;
                    end
                end

                kcp_payload_ram #(
                    .SLOTS(SUB_BANK_SLOTS), .SLOT_BYTES(SLOT_BYTES), .SLOT_W(SUB_BANK_SLOT_W),
                    .RAW_READ_DATA(1'b1)
                ) ram (
                    .clk(clk), .payload_write(bank_pipe4_write[bank*NUM_SUB_BANKS+sub_bank]),
                    .payload_slot(bank_pipe4_write_slot[bank*NUM_SUB_BANKS+sub_bank]),
                    .payload_offset(bank_pipe4_write_offset[bank*NUM_SUB_BANKS+sub_bank]),
                    .payload_data(bank_pipe4_write_data[bank*NUM_SUB_BANKS+sub_bank]),
                    .payload_keep(bank_pipe4_write_keep[bank*NUM_SUB_BANKS+sub_bank]),
                    .payload_last(bank_pipe4_write_last[bank*NUM_SUB_BANKS+sub_bank]),
                    .mem_read_valid(bank_pipe4_read_valid[bank*NUM_SUB_BANKS+sub_bank]),
                    .mem_read_slot(bank_pipe4_read_slot[bank*NUM_SUB_BANKS+sub_bank]),
                    .mem_read_offset(bank_pipe4_read_offset[bank*NUM_SUB_BANKS+sub_bank]),
                    .mem_read_bytes(bank_pipe4_read_bytes[bank*NUM_SUB_BANKS+sub_bank]),
                    .mem_read_data(ram_read_data)
                );
            end

            always_ff @(posedge clk) begin
                if (rst) begin
                    bank_pipe4_sub_bank[bank] <= 0;
                    bank_return_sub_bank[bank] <= 0;
                    bank_return_sub_bank_pipe1[bank] <= 0;
                    bank_return_pipe2_data[bank] <= 0;
                end else begin
                    if (bank_pipe3_read_valid[bank]) begin
                        bank_pipe4_sub_bank[bank] <= bank_pipe3_read_slot[bank] / SUB_BANK_SLOTS;
                    end
                    bank_return_sub_bank[bank] <= bank_pipe4_sub_bank[bank];
                    bank_return_sub_bank_pipe1[bank] <= bank_return_sub_bank[bank];
                    bank_return_pipe2_data[bank] <=
                        bank_return_pipe1_data[bank*NUM_SUB_BANKS+bank_return_sub_bank_pipe1[bank]];
                end
            end
        end
    endgenerate

    always_ff @(posedge clk) begin
        if (rst) begin
            for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
                read_response_bank[session] <= 0;
                read_response_bank_grant[session] <= 0;
                read_response_bank_pipe3[session] <= 0;
                read_response_bank_pipe4[session] <= 0;
                read_response_bank_pipe5[session] <= 0;
                read_response_bank_pipe6[session] <= 0;
                read_response_bank_pipe7[session] <= 0;
                read_response_valid_shift[session] <= 0;
                for (int stage = 0; stage < 7; stage = stage + 1) begin
                    read_response_bytes[session][stage] <= 0;
                end
                mem_read_data[session*64 +: 64] <= 0;
            end
        end else begin
            for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
                read_response_valid_shift[session] <= {
                    read_response_valid_shift[session][7:0],
                    grant_for_session(read_grant_packed, session)
                };
                read_response_bank_pipe3[session] <= read_response_bank[session];
                read_response_bank_pipe4[session] <= read_response_bank_pipe3[session];
                read_response_bank_pipe5[session] <= read_response_bank_pipe4[session];
                read_response_bank_pipe6[session] <= read_response_bank_pipe5[session];
                read_response_bank_pipe7[session] <= read_response_bank_pipe6[session];
                mem_read_data[session*64 +: 64] <=
                    bank_return_pipe2_data[read_response_bank_pipe7[session]] &
                    read_data_mask(read_response_bytes[session][6]);
                if (grant_for_session(read_grant_packed, session)) begin
                    read_response_bytes[session][0] <= read_input_bytes[session];
                end
                for (int stage = 1; stage < 7; stage = stage + 1) begin
                    read_response_bytes[session][stage] <= read_response_bytes[session][stage-1];
                end
                read_response_bank[session] <= read_response_bank_grant[session];
                for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
                    if (read_grant_packed[bank*NUM_SESSIONS+session]) begin
                        read_response_bank_grant[session] <= bank;
                    end
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            pool_used <= 0;
            alloc_ptr <= 0;
            alloc_ptr_pending <= 1'b0;
            alloc_ptr_physical_reg <= 0;
            alloc_active <= 0;
            free_slot_valid_reg <= 1'b0;
            free_slot_physical_reg <= 0;
            alloc_result_pending <= 1'b0;
            alloc_result_physical_reg <= 0;
            alloc_session_reg <= 0;
            alloc_local_slot_reg <= 0;
            alloc_scan_ptr_reg <= 0;
            alloc_scan_count_reg <= 0;
            alloc_req_pipe <= 0;
            alloc_scan_free_reg <= 0;
            alloc_scan_pending_reg <= 1'b0;
            alloc_candidate_pending_reg <= 1'b0;
            alloc_candidate_valid_reg <= 1'b0;
            alloc_candidate_physical_reg <= 0;
            for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
                bank_ram_write[bank] <= 1'b0;
                bank_ram_write_slot[bank] <= 0;
                bank_ram_write_offset[bank] <= 0;
                bank_ram_write_data[bank] <= 0;
                bank_ram_write_keep[bank] <= 0;
                bank_ram_write_last[bank] <= 1'b0;
                bank_ram_read_valid[bank] <= 1'b0;
                bank_ram_read_slot[bank] <= 0;
                bank_ram_read_offset[bank] <= 0;
                bank_ram_read_bytes[bank] <= 0;
                bank_pipe2_write[bank] <= 1'b0;
                bank_pipe2_write_slot[bank] <= 0;
                bank_pipe2_write_offset[bank] <= 0;
                bank_pipe2_write_data[bank] <= 0;
                bank_pipe2_write_keep[bank] <= 0;
                bank_pipe2_write_last[bank] <= 1'b0;
                bank_pipe2_read_valid[bank] <= 1'b0;
                bank_pipe2_read_slot[bank] <= 0;
                bank_pipe2_read_offset[bank] <= 0;
                bank_pipe2_read_bytes[bank] <= 0;
                bank_pipe3_write[bank] <= 1'b0;
                bank_pipe3_write_slot[bank] <= 0;
                bank_pipe3_write_offset[bank] <= 0;
                bank_pipe3_write_data[bank] <= 0;
                bank_pipe3_write_keep[bank] <= 0;
                bank_pipe3_write_last[bank] <= 1'b0;
                bank_pipe3_read_valid[bank] <= 1'b0;
                bank_pipe3_read_slot[bank] <= 0;
                bank_pipe3_read_offset[bank] <= 0;
                bank_pipe3_read_bytes[bank] <= 0;
            end
            for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
                used_count[session] <= 0;
                write_cache_valid[session] <= 1'b0;
                write_cache_slot[session] <= 0;
                write_cache_physical[session] <= 0;
                read_input_valid[session] <= 1'b0;
                read_input_physical[session] <= 0;
                read_input_offset[session] <= 0;
                read_input_bytes[session] <= 0;
                read_input_pending_valid[session] <= 1'b0;
                read_input_pending_physical[session] <= 0;
                read_input_pending_offset[session] <= 0;
                read_input_pending_bytes[session] <= 0;
                read_input_count[session] <= 0;
                read_credit_reg[session] <= 1'b1;
                read_map_cache_tag_valid[session] <= 1'b0;
                read_map_cache_slot[session] <= 0;
                read_map_cache_valid[session] <= 1'b0;
                read_map_cache_physical[session] <= 0;
                release_pipe_valid[session] <= 1'b0;
                release_pipe_physical[session] <= 0;
                release_pipe_slot[session] <= 0;
                release_scan_slot[session] <= 0;
                for (int slot = 0; slot < LOCAL_SLOTS; slot = slot + 1) begin
                    map_valid[session][slot] <= 0;
                    release_pending[session][slot] <= 0;
                end
            end
        end else begin
            alloc_req_pipe <= alloc_req & {NUM_SESSIONS{!alloc_commit}};
            for (int bank = 0; bank < NUM_BANKS; bank = bank + 1) begin
                bank_ram_write[bank] <= bank_write[bank];
                if (bank_write[bank]) begin
                    bank_ram_write_slot[bank] <= bank_write_slot[bank];
                    bank_ram_write_offset[bank] <= bank_write_offset[bank];
                    bank_ram_write_data[bank] <= bank_write_data[bank];
                    bank_ram_write_keep[bank] <= bank_write_keep[bank];
                    bank_ram_write_last[bank] <= bank_write_last[bank];
                end
                bank_ram_read_valid[bank] <= bank_read_valid[bank];
                if (bank_read_valid[bank]) begin
                    bank_ram_read_slot[bank] <= bank_read_slot[bank];
                    bank_ram_read_offset[bank] <= bank_read_offset[bank];
                    bank_ram_read_bytes[bank] <= bank_read_bytes[bank];
                end
                bank_pipe2_write[bank] <= bank_ram_write[bank];
                if (bank_ram_write[bank]) begin
                    bank_pipe2_write_slot[bank] <= bank_ram_write_slot[bank];
                    bank_pipe2_write_offset[bank] <= bank_ram_write_offset[bank];
                    bank_pipe2_write_data[bank] <= bank_ram_write_data[bank];
                    bank_pipe2_write_keep[bank] <= bank_ram_write_keep[bank];
                    bank_pipe2_write_last[bank] <= bank_ram_write_last[bank];
                end
                bank_pipe2_read_valid[bank] <= bank_ram_read_valid[bank];
                if (bank_ram_read_valid[bank]) begin
                    bank_pipe2_read_slot[bank] <= bank_ram_read_slot[bank];
                    bank_pipe2_read_offset[bank] <= bank_ram_read_offset[bank];
                    bank_pipe2_read_bytes[bank] <= bank_ram_read_bytes[bank];
                end
                bank_pipe3_write[bank] <= bank_pipe2_write[bank];
                if (bank_pipe2_write[bank]) begin
                    bank_pipe3_write_slot[bank] <= bank_pipe2_write_slot[bank];
                    bank_pipe3_write_offset[bank] <= bank_pipe2_write_offset[bank];
                    bank_pipe3_write_data[bank] <= bank_pipe2_write_data[bank];
                    bank_pipe3_write_keep[bank] <= bank_pipe2_write_keep[bank];
                    bank_pipe3_write_last[bank] <= bank_pipe2_write_last[bank];
                end
                bank_pipe3_read_valid[bank] <= bank_pipe2_read_valid[bank];
                if (bank_pipe2_read_valid[bank]) begin
                    bank_pipe3_read_slot[bank] <= bank_pipe2_read_slot[bank];
                    bank_pipe3_read_offset[bank] <= bank_pipe2_read_offset[bank];
                    bank_pipe3_read_bytes[bank] <= bank_pipe2_read_bytes[bank];
                end
                end
            if (alloc_active) begin
                if (alloc_candidate_pending_reg) begin
                    alloc_candidate_pending_reg <= 1'b0;
                    alloc_candidate_valid_reg <= 1'b0;
                    if (alloc_candidate_valid_reg) begin
                        alloc_active <= 1'b0;
                        free_slot_valid_reg <= 1'b1;
                        free_slot_physical_reg <= alloc_candidate_physical_reg;
                    end else if (alloc_scan_count_reg + ALLOC_SCAN_SIZE < POOL_SLOTS) begin
                        alloc_scan_count_reg <= alloc_scan_count_reg + ALLOC_SCAN_SIZE;
                        alloc_scan_ptr_reg <= (alloc_scan_ptr_reg + ALLOC_SCAN_SIZE) % POOL_SLOTS;
                    end else begin
                        alloc_active <= 1'b0;
                        alloc_ptr <= (alloc_scan_ptr_reg + ALLOC_SCAN_SIZE) % POOL_SLOTS;
                    end
                end else if (alloc_scan_pending_reg) begin
                    alloc_scan_pending_reg <= 1'b0;
                    alloc_candidate_pending_reg <= 1'b1;
                    alloc_candidate_valid_reg <= alloc_found;
                    alloc_candidate_physical_reg <= alloc_physical;
                end else begin
                    alloc_scan_free_reg <= alloc_free_rotated;
                    alloc_scan_pending_reg <= 1'b1;
                end
            end else if (alloc_commit) begin
                free_slot_valid_reg <= 1'b0;
                alloc_active <= 1'b1;
                alloc_scan_pending_reg <= 1'b0;
                alloc_candidate_pending_reg <= 1'b0;
                alloc_candidate_valid_reg <= 1'b0;
                if (free_slot_physical_reg == POOL_SLOTS-1) begin
                    alloc_ptr <= 0;
                    alloc_scan_ptr_reg <= 0;
                end else begin
                    alloc_ptr <= free_slot_physical_reg + 1'b1;
                    alloc_scan_ptr_reg <= free_slot_physical_reg + 1'b1;
                end
                alloc_scan_count_reg <= 0;
                for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
                    if (alloc_grant[session] && payload_write[session]) begin
                        alloc_session_reg <= session;
                        alloc_local_slot_reg <= payload_slot_array[session];
                    end
                end
            end else if (!free_slot_valid_reg) begin
                alloc_active <= 1'b1;
                alloc_scan_pending_reg <= 1'b0;
                alloc_candidate_pending_reg <= 1'b0;
                alloc_candidate_valid_reg <= 1'b0;
                alloc_scan_ptr_reg <= alloc_ptr;
                alloc_scan_count_reg <= 0;
            end

            for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
                for (int slot = 0; slot < LOCAL_SLOTS; slot = slot + 1) begin
                    if (map_valid[session][slot] &&
                        !session_slot_valid[session*LOCAL_SLOTS + slot]) begin
                        release_pending[session][slot] <= 1'b1;
                    end
                end
                release_pipe_valid[session] <= release_pending[session][release_scan_slot[session]];
                if (release_pending[session][release_scan_slot[session]]) begin
                    release_pipe_physical[session] <= physical_map[session][release_scan_slot[session]];
                    release_pipe_slot[session] <= release_scan_slot[session];
                end
                if (release_commit[session]) begin
                    pool_used[release_physical[session]] <= 1'b0;
                    map_valid[session][release_pipe_slot[session]] <= 1'b0;
                    release_pending[session][release_pipe_slot[session]] <= 1'b0;
                end
                release_scan_slot[session] <= release_scan_slot[session] + 1'b1;
                if (alloc_commit && alloc_grant_session == session) begin
                    used_count[session] <= used_count[session] + 1'b1 - release_commit[session];
                end else begin
                    used_count[session] <= used_count[session] - release_commit[session];
                end
                if (alloc_result_pending && alloc_session_reg == session) begin
                    physical_map[session][alloc_local_slot_reg] <= alloc_result_physical_reg;
                    map_valid[session][alloc_local_slot_reg] <= 1'b1;
                    release_pending[session][alloc_local_slot_reg] <= 1'b0;
                end
                if (alloc_commit && alloc_grant_session == session &&
                    alloc_grant_local_slot == payload_slot_array[session]) begin
                    write_cache_valid[session] <= 1'b1;
                    write_cache_slot[session] <= payload_slot_array[session];
                    write_cache_physical[session] <= free_slot_physical_reg;
                end else if (write_cache_slot[session] != payload_slot_array[session] ||
                             !write_cache_valid[session] || release_commit[session] ||
                             (map_valid[session][payload_slot_array[session]] &&
                              !session_slot_valid[session*LOCAL_SLOTS + payload_slot_array[session]])) begin
                    write_cache_slot[session] <= payload_slot_array[session];
                    write_cache_physical[session] <= physical_map[session][payload_slot_array[session]];
                    write_cache_valid[session] <=
                        map_valid[session][payload_slot_array[session]] &&
                        !release_pending[session][payload_slot_array[session]] && !release_commit[session];
                end
                read_map_cache_tag_valid[session] <= mem_read_valid[session];
                if (mem_read_valid[session]) begin
                    read_map_cache_slot[session] <= mem_read_slot_array[session];
                    read_map_cache_valid[session] <= read_map_valid[session];
                    read_map_cache_physical[session] <= read_map_physical[session];
                end
                case ({read_accept[session], read_pop[session]})
                    2'b10: begin
                        if (read_input_valid[session]) begin
                            read_input_pending_valid[session] <= 1'b1;
                            read_input_pending_physical[session] <= read_map_cache_physical[session];
                            read_input_pending_offset[session] <= mem_read_offset_array[session];
                            read_input_pending_bytes[session] <= mem_read_bytes_array[session];
                        end else begin
                            read_input_valid[session] <= 1'b1;
                            read_input_physical[session] <= read_map_cache_physical[session];
                            read_input_offset[session] <= mem_read_offset_array[session];
                            read_input_bytes[session] <= mem_read_bytes_array[session];
                        end
                        read_input_count[session] <= read_input_count[session] + 1'b1;
                    end
                    2'b01: begin
                        if (read_input_pending_valid[session]) begin
                            read_input_valid[session] <= 1'b1;
                            read_input_physical[session] <= read_input_pending_physical[session];
                            read_input_offset[session] <= read_input_pending_offset[session];
                            read_input_bytes[session] <= read_input_pending_bytes[session];
                            read_input_pending_valid[session] <= 1'b0;
                        end else begin
                            read_input_valid[session] <= 1'b0;
                        end
                        read_input_count[session] <= read_input_count[session] - 1'b1;
                    end
                    2'b11: begin
                        if (read_input_pending_valid[session]) begin
                            read_input_physical[session] <= read_input_pending_physical[session];
                            read_input_offset[session] <= read_input_pending_offset[session];
                            read_input_bytes[session] <= read_input_pending_bytes[session];
                            read_input_pending_valid[session] <= 1'b1;
                            read_input_pending_physical[session] <= read_map_cache_physical[session];
                            read_input_pending_offset[session] <= mem_read_offset_array[session];
                            read_input_pending_bytes[session] <= mem_read_bytes_array[session];
                        end else begin
                            read_input_physical[session] <= read_map_cache_physical[session];
                            read_input_offset[session] <= mem_read_offset_array[session];
                            read_input_bytes[session] <= mem_read_bytes_array[session];
                            read_input_pending_valid[session] <= 1'b0;
                        end
                        read_input_valid[session] <= 1'b1;
                    end
                    default: read_input_count[session] <= read_input_count[session];
                endcase
                read_credit_reg[session] <=
                    (read_input_count[session] + read_accept[session] - read_pop[session]) < 2;
            end
            if (alloc_result_pending) begin
                pool_used[alloc_result_physical_reg] <= 1'b1;
                alloc_result_pending <= 1'b0;
            end
            if (alloc_commit) begin
                alloc_result_pending <= 1'b1;
                alloc_result_physical_reg <= free_slot_physical_reg;
                alloc_ptr_physical_reg <= free_slot_physical_reg;
                alloc_ptr_pending <= 1'b0;
            end
        end
    end
endmodule

`default_nettype wire
