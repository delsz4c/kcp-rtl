`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_ram_pool_tb;
    localparam int unsigned N = 4;
    localparam int unsigned L = 32;
    localparam int unsigned P = 64;
`ifdef KCP_RAM_POOL_BANKS_2
    localparam int unsigned B = 2;
`elsif KCP_RAM_POOL_BANKS_8
    localparam int unsigned B = 8;
`else
    localparam int unsigned B = 4;
`endif
    localparam int unsigned SLOT_BYTES = 64;
    localparam int unsigned WORDS = SLOT_BYTES / 8;
    localparam int unsigned LW = $clog2(L);
    localparam int unsigned ALLOC_SCAN_SIZE = 8;
    localparam int unsigned ALLOC_GROUPS = (P + ALLOC_SCAN_SIZE - 1) / ALLOC_SCAN_SIZE;
    localparam int unsigned SUB_BANKS = (P / B) >= 4 && (P / B) % 4 == 0 ? 4 : 1;
    localparam int unsigned SUB_SLOTS = (P / B) / SUB_BANKS;
    localparam int unsigned RANDOM_CYCLES = 600;
    localparam int unsigned SEED = 32'h51a7c0de;

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [N-1:0] payload_write = 0;
    logic [LW-1:0] payload_slot [0:N-1];
    logic [15:0] payload_offset [0:N-1];
    logic [63:0] payload_data [0:N-1];
    logic [7:0] payload_keep [0:N-1];
    logic payload_last [0:N-1];
    wire logic [N-1:0] payload_write_ready;
    logic [N-1:0] mem_read_valid = 0;
    logic [LW-1:0] mem_read_slot [0:N-1];
    logic [15:0] mem_read_offset [0:N-1];
    logic [3:0] mem_read_bytes [0:N-1];
    wire logic [N*LW-1:0] pool_payload_slot;
    wire logic [N*16-1:0] pool_payload_offset;
    wire logic [N*64-1:0] pool_payload_data;
    wire logic [N*8-1:0] pool_payload_keep;
    wire logic [N-1:0] pool_payload_last;
    wire logic [N*LW-1:0] pool_mem_read_slot;
    wire logic [N*16-1:0] pool_mem_read_offset;
    wire logic [N*4-1:0] pool_mem_read_bytes;
    wire logic [N-1:0] mem_read_ready;
    wire logic [N*64-1:0] mem_read_data;
    wire logic [N-1:0] mem_read_response_valid;
    logic [N*L-1:0] session_slot_valid = 0;
    logic [N*16-1:0] session_credit = 0;

    logic [N-1:0] rr_req = 0;
    logic [N-1:0] rr_grant;

    kcp_stack_ram_pool #(
        .NUM_SESSIONS(N), .LOCAL_SLOTS(L), .POOL_SLOTS(P),
        .NUM_BANKS(B), .SLOT_BYTES(SLOT_BYTES)
    ) dut (
        .clk(clk), .rst(rst),
        .payload_write(payload_write), .payload_slot(pool_payload_slot),
        .payload_offset(pool_payload_offset), .payload_data(pool_payload_data),
        .payload_keep(pool_payload_keep), .payload_last(pool_payload_last),
        .payload_write_ready(payload_write_ready),
        .mem_read_valid(mem_read_valid), .mem_read_slot(pool_mem_read_slot),
        .mem_read_offset(pool_mem_read_offset), .mem_read_bytes(pool_mem_read_bytes),
        .mem_read_ready(mem_read_ready), .mem_read_data(mem_read_data),
        .mem_read_response_valid(mem_read_response_valid),
        .session_slot_valid(session_slot_valid), .session_credit(session_credit)
    );

    for (genvar session = 0; session < N; session = session + 1) begin : g_pool_inputs
        assign pool_payload_slot[session*LW +: LW] = payload_slot[session];
        assign pool_payload_offset[session*16 +: 16] = payload_offset[session];
        assign pool_payload_data[session*64 +: 64] = payload_data[session];
        assign pool_payload_keep[session*8 +: 8] = payload_keep[session];
        assign pool_payload_last[session] = payload_last[session];
        assign pool_mem_read_slot[session*LW +: LW] = mem_read_slot[session];
        assign pool_mem_read_offset[session*16 +: 16] = mem_read_offset[session];
        assign pool_mem_read_bytes[session*4 +: 4] = mem_read_bytes[session];
    end

    kcp_stack_rr_arbiter #(.N(N)) rr_dut (
        .clk(clk), .rst(rst), .req(rr_req), .grant(rr_grant)
    );

    integer ref_map [0:N-1][0:L-1];
    logic ref_valid [0:N-1][0:L-1];
    logic ref_pending [0:N-1][0:L-1];
    integer ref_write_cache_slot [0:N-1];
    integer ref_write_cache_physical [0:N-1];
    logic ref_write_cache_valid [0:N-1];
    integer ref_read_input_physical [0:N-1];
    integer ref_read_input_offset [0:N-1];
    integer ref_read_input_bytes [0:N-1];
    logic ref_read_input_valid [0:N-1];
    logic ref_read_pending_valid [0:N-1];
    integer ref_read_pending_physical [0:N-1];
    integer ref_read_pending_offset [0:N-1];
    integer ref_read_pending_bytes [0:N-1];
    integer ref_read_input_count [0:N-1];
    logic [N-1:0] ref_read_pop;
    logic ref_read_input_ready [0:N-1];
    logic ref_read_cache_tag_valid [0:N-1];
    integer ref_read_cache_slot [0:N-1];
    logic ref_read_cache_valid [0:N-1];
    integer ref_read_cache_physical [0:N-1];
    integer ref_read_map_physical [0:N-1];
    logic ref_read_map_valid [0:N-1];
    logic [7:0] ref_read_valid_shift [0:N-1];
    logic ref_read_grant_now;
    logic ref_read_response_valid [0:N-1];
    integer ref_read_response_physical [0:N-1];
    integer ref_read_response_word [0:N-1];
    integer ref_read_response_bytes [0:N-1];
    logic ref_read_ram_valid [0:N-1];
    integer ref_read_ram_physical [0:N-1];
    integer ref_read_ram_word [0:N-1];
    integer ref_read_ram_bytes [0:N-1];
    logic ref_read_pipe3_valid [0:N-1];
    logic ref_read_return_valid [0:N-1];
    logic [63:0] ref_read_return_data [0:N-1];
    logic ref_read_output_valid [0:N-1];
    logic [63:0] ref_read_output_data [0:N-1];
    logic [63:0] ref_bank_ram_data [0:B-1];
    logic ref_read_write_collision [0:B-1];
    logic [63:0] ref_read_write_old_data [0:B-1];
    logic [63:0] ref_bank_ram_data_q [0:B-1];
    logic [63:0] ref_bank_output_data [0:B-1];
    logic [63:0] ref_bank_return2_data [0:B-1];
    integer ref_read_output_physical [0:N-1];
    integer ref_bank_output_physical [0:B-1];
    integer ref_bank_output_word [0:B-1];
    integer ref_read_output_bank [0:N-1];
    integer exp_read_grant_physical [0:N-1];
    integer exp_read_grant_word [0:N-1];
    integer exp_read_grant_bytes [0:N-1];
    logic ref_pool [0:P-1];
    integer ref_used [0:N-1];
    integer ref_release_scan [0:N-1];
    logic ref_release_pipe_valid [0:N-1];
    integer ref_release_pipe_physical [0:N-1];
    integer ref_release_pipe_slot [0:N-1];
    integer pending_age [0:N-1][0:L-1];
    logic pending_reuse_wait [0:N-1][0:L-1];
    integer ref_alloc_ptr;
    logic ref_alloc_ptr_pending;
    integer ref_alloc_ptr_physical;
    integer ref_alloc_rr;
    logic [N-1:0] ref_alloc_req_pipe;
    logic ref_alloc_active;
    logic ref_free_slot_valid;
    integer ref_free_slot_physical;
    logic ref_alloc_scan_pending;
    logic [ALLOC_SCAN_SIZE-1:0] ref_alloc_scan_free;
    logic ref_alloc_candidate_pending;
    logic ref_alloc_candidate_valid;
    integer ref_alloc_candidate_physical;
    logic ref_alloc_result_pending;
    integer ref_alloc_result_physical;
    integer ref_alloc_session;
    integer ref_alloc_local_slot;
    integer ref_alloc_scan_ptr;
    integer ref_alloc_scan_count;
    integer ref_alloc_age;
    integer ref_write_rr [0:B-1];
    logic ref_write_pending_valid [0:B-1];
    integer ref_write_pending_physical [0:B-1];
    integer ref_write_pending_word [0:B-1];
    logic [63:0] ref_write_pending_data [0:B-1];
    logic [7:0] ref_write_pending_keep [0:B-1];
    logic ref_write_pipe2_valid [0:B-1];
    integer ref_write_pipe2_physical [0:B-1];
    integer ref_write_pipe2_word [0:B-1];
    logic [63:0] ref_write_pipe2_data [0:B-1];
    logic [7:0] ref_write_pipe2_keep [0:B-1];
    logic ref_write_pipe3_valid [0:B-1];
    integer ref_write_pipe3_physical [0:B-1];
    integer ref_write_pipe3_word [0:B-1];
    logic [63:0] ref_write_pipe3_data [0:B-1];
    logic [7:0] ref_write_pipe3_keep [0:B-1];
    logic ref_write_pipe4_valid [0:B-1];
    integer ref_write_pipe4_physical [0:B-1];
    integer ref_write_pipe4_word [0:B-1];
    logic [63:0] ref_write_pipe4_data [0:B-1];
    logic [7:0] ref_write_pipe4_keep [0:B-1];
    integer ref_read_rr [0:B-1];
    integer ref_rr_ptr;
    logic [63:0] ref_mem [0:P-1][0:WORDS-1];
    logic ref_word_valid [0:P-1][0:WORDS-1];
    logic slot_ever_allocated [0:N-1][0:L-1];

    logic [N-1:0] last_write_ready;
    logic [N-1:0] last_read_ready;
    logic [N-1:0] exp_write_ready;
    logic [N-1:0] exp_read_ready;
    logic [N-1:0] exp_rr_grant;
    logic [63:0] exp_read_data [0:N-1];
    logic [P-1:0] exp_pool_bits;
    integer exp_write_grant [0:B-1];
    integer exp_read_grant [0:B-1];
    integer exp_release_count [0:N-1];
    integer exp_release_slot [0:N-1];
    logic [N-1:0] exp_release_capture;
    integer exp_release_capture_physical [0:N-1];
    integer exp_release_capture_slot [0:N-1];
    integer exp_alloc_session;
    integer exp_alloc_physical;
    integer exp_latch_session;
    integer exp_latch_local_slot;
    logic exp_alloc_cancel;
    logic exp_alloc_scan_last;
    logic [N-1:0] exp_alloc_req;
    logic [ALLOC_SCAN_SIZE-1:0] exp_alloc_free;

    integer cycle_count = 0;
    logic debug_same_cycle = 0;
    integer previous_release_count = 0;
    logic previous_alloc_commit = 0;
    integer unsigned prng_state = SEED;

    integer cov_alloc = 0;
    integer cov_release = 0;
    integer cov_writes = 0;
    integer cov_reads = 0;
    integer cov_multi_bank_write = 0;
    integer cov_multi_bank_read = 0;
    integer cov_write_conflict = 0;
    integer cov_read_conflict = 0;
    integer cov_pool_full = 0;
    integer cov_pool_full_block = 0;
    integer cov_credit_block = 0;
    integer cov_same_cycle_alloc_release = 0;
    integer cov_near_alloc_release = 0;
    integer cov_back_to_back_alloc = 0;
    integer cov_slot_reuse = 0;
    integer cov_batch_invalidate = 0;
    integer cov_partial_write = 0;
    integer cov_short_read = 0;
    integer cov_pending_set = 0;
    integer cov_pending_reuse = 0;
    integer cov_pending_realloc = 0;
    integer cov_pending_write_block = 0;
    integer cov_pending_read_block = 0;
    integer cov_multi_pending = 0;
    integer cov_ordered_pending_release = 0;
    integer cov_release_samples = 0;
    integer cov_release_delay_total = 0;
    integer cov_release_delay_max = 0;
    integer cov_drain_cycles_max = 0;
    integer cov_alloc_latch = 0;
    integer cov_alloc_scan_cross = 0;
    integer cov_alloc_full_retry = 0;
    integer cov_alloc_cancel = 0;
    integer cov_alloc_latency_samples = 0;
    integer cov_alloc_latency_total = 0;
    integer cov_alloc_latency_max = 0;
    integer cov_alloc_full_retry_latency_max = 0;
    integer cov_alloc_cross_commit = 0;
    integer rr_directed_grants [0:N-1];
    integer rr_random_grants [0:N-1];
    logic rr_directed_active = 0;
    logic rr_random_active = 0;

    integer random_write_count = 0;
    integer random_read_count = 0;
    integer random_alloc_start;
    integer random_release_start;

    task automatic fail(input string message);
        begin
            $display("ERROR: cycle=%0d %s", cycle_count, message);
            $fatal(1, "kcp_stack_ram_pool_tb failure");
        end
    endtask

    function automatic integer model_pool_count();
        integer physical;
        begin
            model_pool_count = 0;
            for (physical = 0; physical < P; physical = physical + 1) begin
                model_pool_count = model_pool_count + ref_pool[physical];
            end
        end
    endfunction

    function automatic integer model_pending_count();
        integer session;
        integer slot;
        begin
            model_pending_count = 0;
            for (session = 0; session < N; session = session + 1) begin
                for (slot = 0; slot < L; slot = slot + 1) begin
                    model_pending_count = model_pending_count + ref_pending[session][slot];
                end
            end
        end
    endfunction

    function automatic int unsigned prng_next();
        int unsigned value;
        begin
            value = prng_state;
            value = value ^ (value << 13);
            value = value ^ (value >> 17);
            value = value ^ (value << 5);
            prng_state = value;
            prng_next = value;
        end
    endfunction

    function automatic logic [63:0] make_data(
        input integer session,
        input integer slot,
        input integer word,
        input integer tag
    );
        begin
            make_data = 64'h9e37_79b9_0000_0000 ^
                        (64'h0100_0000_0000_0000 * (session + 1)) ^
                        (64'h0001_0000_0000_0000 * (slot + 1)) ^
                        (64'h0000_0100_0000_0000 * (word + 1)) ^ tag;
        end
    endfunction

    task automatic model_tick;
        integer session;
        integer slot;
        integer bank;
        integer offset;
        integer index;
        integer physical;
        integer word;
        integer lane;
        integer request_count;
        integer accepted_count;
        integer total_release;
        integer total_new_pending;
        integer pending_count;
        integer release_delay;
        integer alloc_group_size;
        integer alloc_latency;
        integer queued_alloc;
        integer sub_bank;
        integer owner_count;
        integer ref_pool_total;
        integer ref_used_total;
        logic alloc_commit;
        logic finish_alloc_pending;
        logic [63:0] write_value;
        begin
            if (rst) begin
                last_write_ready = 0;
                last_read_ready = 0;
                for (session = 0; session < N; session = session + 1) begin
                    ref_read_input_valid[session] = 1'b0;
                    ref_read_pending_valid[session] = 1'b0;
                    ref_read_input_count[session] = 0;
                    ref_read_input_ready[session] = 1'b1;
                    ref_read_cache_tag_valid[session] = 1'b0;
                    ref_read_cache_slot[session] = 0;
                    ref_read_cache_valid[session] = 1'b0;
                    ref_read_cache_physical[session] = 0;
                    ref_release_pipe_valid[session] = 1'b0;
                    ref_release_pipe_physical[session] = 0;
                    ref_release_pipe_slot[session] = 0;
                    ref_read_response_valid[session] = 1'b0;
                    ref_read_valid_shift[session] = 0;
                    ref_read_ram_valid[session] = 1'b0;
                    ref_read_pipe3_valid[session] = 1'b0;
                    ref_read_return_valid[session] = 1'b0;
                    ref_read_output_valid[session] = 1'b0;
                end
                for (bank = 0; bank < B; bank = bank + 1) begin
                    ref_write_pending_valid[bank] = 1'b0;
                    ref_write_pipe2_valid[bank] = 1'b0;
                    ref_write_pipe3_valid[bank] = 1'b0;
                    ref_write_pipe4_valid[bank] = 1'b0;
                end
                @(posedge clk);
                #1;
                @(negedge clk);
            end else begin
                #1;
                finish_alloc_pending = ref_alloc_result_pending;
                for (bank = 0; bank < B; bank = bank + 1) begin
                    ref_read_write_collision[bank] = 1'b0;
                    for (sub_bank = 0; sub_bank < SUB_BANKS; sub_bank = sub_bank + 1) begin
                        if (ref_write_pipe4_valid[bank] &&
                            dut.bank_pipe4_read_valid[bank*SUB_BANKS+sub_bank] &&
                            ref_write_pipe4_physical[bank] ==
                            ((sub_bank*SUB_SLOTS + dut.bank_pipe4_read_slot[bank*SUB_BANKS+sub_bank])*B + bank) &&
                            ref_write_pipe4_word[bank] ==
                            (dut.bank_pipe4_read_offset[bank*SUB_BANKS+sub_bank] >> 3)) begin
                            ref_read_write_collision[bank] = 1'b1;
                            ref_read_write_old_data[bank] =
                                ref_mem[ref_write_pipe4_physical[bank]][ref_write_pipe4_word[bank]];
                        end
                    end
                    if (ref_write_pipe4_valid[bank]) begin
                        ref_mem[ref_write_pipe4_physical[bank]][ref_write_pipe4_word[bank]] =
                            ref_write_pipe4_data[bank];
                        if (ref_write_pipe4_keep[bank] == 8'hff) begin
                            ref_word_valid[ref_write_pipe4_physical[bank]][ref_write_pipe4_word[bank]] = 1'b1;
                        end
                    end
                    ref_write_pipe4_valid[bank] = ref_write_pipe3_valid[bank];
                    ref_write_pipe4_physical[bank] = ref_write_pipe3_physical[bank];
                    ref_write_pipe4_word[bank] = ref_write_pipe3_word[bank];
                    ref_write_pipe4_data[bank] = ref_write_pipe3_data[bank];
                    ref_write_pipe4_keep[bank] = ref_write_pipe3_keep[bank];
                    ref_write_pipe3_valid[bank] = ref_write_pipe2_valid[bank];
                    ref_write_pipe3_physical[bank] = ref_write_pipe2_physical[bank];
                    ref_write_pipe3_word[bank] = ref_write_pipe2_word[bank];
                    ref_write_pipe3_data[bank] = ref_write_pipe2_data[bank];
                    ref_write_pipe3_keep[bank] = ref_write_pipe2_keep[bank];
                    ref_write_pipe2_valid[bank] = ref_write_pending_valid[bank];
                    ref_write_pipe2_physical[bank] = ref_write_pending_physical[bank];
                    ref_write_pipe2_word[bank] = ref_write_pending_word[bank];
                    ref_write_pipe2_data[bank] = ref_write_pending_data[bank];
                    ref_write_pipe2_keep[bank] = ref_write_pending_keep[bank];
                    ref_write_pending_valid[bank] = 1'b0;
                end
                exp_write_ready = 0;
                exp_read_ready = 0;
                exp_rr_grant = 0;
                exp_alloc_session = -1;
                exp_alloc_physical = -1;
                exp_latch_session = -1;
                exp_latch_local_slot = -1;
                exp_alloc_cancel = 1'b0;
                exp_alloc_scan_last = 1'b0;
                total_release = 0;
                total_new_pending = 0;

                for (offset = 0; offset < N; offset = offset + 1) begin
                    index = ref_rr_ptr + offset;
                    if (index >= N) index = index - N;
                    if (exp_rr_grant == 0 && rr_req[index]) begin
                        exp_rr_grant[index] = 1'b1;
                    end
                end
                if (rr_grant !== exp_rr_grant) begin
                    fail($sformatf("standalone RR grant=%b expected=%b req=%b ptr=%0d dut_ptr=%b rst=%b",
                                   rr_grant, exp_rr_grant, rr_req, ref_rr_ptr,
                                   rr_dut.rr_ptr, rst));
                end
                if (exp_rr_grant != 0) begin
                    for (session = 0; session < N; session = session + 1) begin
                        if (exp_rr_grant[session]) begin
                            ref_rr_ptr = (session + 1) % N;
                            if (rr_directed_active) rr_directed_grants[session]++;
                            if (rr_random_active) rr_random_grants[session]++;
                        end
                    end
                end

                for (session = 0; session < N; session = session + 1) begin
                    exp_release_slot[session] = ref_release_pipe_slot[session];
                    exp_release_count[session] = ref_release_pipe_valid[session] ? 1 : 0;
                    exp_release_capture[session] = ref_pending[session][ref_release_scan[session]];
                    exp_release_capture_physical[session] = ref_map[session][ref_release_scan[session]];
                    exp_release_capture_slot[session] = ref_release_scan[session];
                    total_release = total_release + exp_release_count[session];
                    pending_count = 0;
                    for (slot = 0; slot < L; slot = slot + 1) begin
                        pending_count = pending_count + ref_pending[session][slot];
                        if (ref_valid[session][slot] && !ref_pending[session][slot] &&
                            !session_slot_valid[session*L + slot]) begin
                            total_new_pending++;
                        end
                        if (ref_pending[session][slot] &&
                            session_slot_valid[session*L + slot] &&
                            ((payload_write[session] && payload_slot[session] == slot) ||
                             (mem_read_valid[session] && mem_read_slot[session] == slot)) &&
                            !pending_reuse_wait[session][slot]) begin
                            pending_reuse_wait[session][slot] = 1'b1;
                            cov_pending_reuse++;
                        end
                        if (ref_pending[session][slot] &&
                            !(exp_release_count[session] && exp_release_slot[session] == slot)) begin
                            if (pending_age[session][slot] + 1 > L + 1) begin
                                fail($sformatf("pending bound exceeded session=%0d slot=%0d age=%0d",
                                               session, slot, pending_age[session][slot] + 1));
                            end
                        end
                    end
                    if (pending_count >= 2) cov_multi_pending++;
                    if (exp_release_count[session] && pending_count >= 2) begin
                        cov_ordered_pending_release++;
                    end
                    if (exp_release_count[session]) begin
                        slot = exp_release_slot[session];
                        if (!ref_valid[session][slot]) begin
                            fail($sformatf("pending without map_valid session=%0d slot=%0d", session, slot));
                        end
                        release_delay = pending_age[session][slot] + 1;
                        cov_release_samples++;
                        cov_release_delay_total = cov_release_delay_total + release_delay;
                        if (release_delay > cov_release_delay_max) begin
                            cov_release_delay_max = release_delay;
                        end
                        if (release_delay > L + 1) begin
                            fail($sformatf("release delay %0d exceeds bound %0d", release_delay, L + 1));
                        end
                    end
                    if (payload_write[session] && ref_pending[session][payload_slot[session]]) begin
                        cov_pending_write_block++;
                    end
                    if (mem_read_valid[session] && ref_pending[session][mem_read_slot[session]]) begin
                        cov_pending_read_block++;
                    end
                    if (payload_write[session] &&
                        !ref_valid[session][payload_slot[session]] &&
                        !ref_pending[session][payload_slot[session]] &&
                        ref_used[session] >= session_credit[session*16 +: 16]) begin
                        cov_credit_block++;
                    end
                end

                for (session = 0; session < N; session = session + 1) begin
                    exp_alloc_req[session] = ref_free_slot_valid && !ref_alloc_result_pending &&
                                             payload_write[session] &&
                                             !ref_valid[session][payload_slot[session]] &&
                                             !ref_pending[session][payload_slot[session]] &&
                                             ref_used[session] < session_credit[session*16 +: 16];
                end
                exp_alloc_free = 0;
                if (ref_alloc_active) begin
                    alloc_group_size = P - ref_alloc_scan_count;
                    if (alloc_group_size > ALLOC_SCAN_SIZE) begin
                        alloc_group_size = ALLOC_SCAN_SIZE;
                    end
                    exp_alloc_scan_last = ref_alloc_scan_count + alloc_group_size >= P;
                    if (!ref_alloc_scan_pending && !ref_alloc_candidate_pending) begin
                        for (offset = 0; offset < alloc_group_size; offset = offset + 1) begin
                            physical = (ref_alloc_scan_ptr + offset) % P;
                            exp_alloc_free[offset] = !ref_pool[physical];
                        end
                    end else if (ref_alloc_scan_pending) begin
                        for (offset = 0; offset < ALLOC_SCAN_SIZE; offset = offset + 1) begin
                            physical = (ref_alloc_scan_ptr + offset) % P;
                            if (exp_alloc_physical < 0 && ref_alloc_scan_free[offset]) begin
                                exp_alloc_physical = physical;
                            end
                        end
                    end else if (ref_alloc_candidate_pending && ref_alloc_candidate_valid) begin
                        exp_alloc_physical = ref_alloc_candidate_physical;
                    end
                end
                for (offset = 0; offset < N; offset = offset + 1) begin
                    index = ref_alloc_rr + offset;
                    if (index >= N) index = index - N;
                    if (exp_latch_session < 0 && ref_alloc_req_pipe[index]) begin
                        exp_latch_session = index;
                        exp_latch_local_slot = payload_slot[index];
                    end
                end
                exp_alloc_cancel = exp_latch_session >= 0 && ref_free_slot_valid &&
                                   !payload_write[exp_latch_session];
                alloc_commit = exp_latch_session >= 0 && ref_free_slot_valid &&
                               !exp_alloc_cancel;
                if (alloc_commit) begin
                    exp_alloc_session = exp_latch_session;
                    exp_alloc_physical = ref_free_slot_physical;
                end

                for (bank = 0; bank < B; bank = bank + 1) begin
                    exp_write_grant[bank] = -1;
                    exp_read_grant[bank] = -1;
                    request_count = 0;
                    for (session = 0; session < N; session = session + 1) begin
                        if (payload_write[session] && ref_write_cache_valid[session] &&
                            ref_write_cache_slot[session] == payload_slot[session] &&
                            ref_write_cache_physical[session] % B == bank) begin
                            request_count++;
                        end
                    end
                    if (request_count >= 2) cov_write_conflict++;
                    for (offset = 0; offset < N; offset = offset + 1) begin
                        index = ref_write_rr[bank] + offset;
                        if (index >= N) index = index - N;
                        if (exp_write_grant[bank] < 0 && payload_write[index] &&
                            ref_write_cache_valid[index] &&
                            ref_write_cache_slot[index] == payload_slot[index] &&
                            ref_write_cache_physical[index] % B == bank) begin
                            exp_write_grant[bank] = index;
                        end
                    end
                    if (exp_write_grant[bank] >= 0) begin
                        session = exp_write_grant[bank];
                        exp_write_ready[session] = 1'b1;
                        ref_write_rr[bank] = (session + 1) % N;
                    end

                    request_count = 0;
                    for (session = 0; session < N; session = session + 1) begin
                        if (ref_read_input_valid[session] &&
                            ref_read_input_physical[session] % B == bank) begin
                            request_count++;
                        end
                    end
                    if (request_count >= 2) cov_read_conflict++;
                    for (offset = 0; offset < N; offset = offset + 1) begin
                        index = ref_read_rr[bank] + offset;
                        if (index >= N) index = index - N;
                        if (exp_read_grant[bank] < 0 && ref_read_input_valid[index] &&
                            ref_read_input_physical[index] % B == bank) begin
                            exp_read_grant[bank] = index;
                        end
                    end
                    if (exp_read_grant[bank] >= 0) begin
                        session = exp_read_grant[bank];
                        ref_read_rr[bank] = (session + 1) % N;
                        exp_read_grant_physical[session] = ref_read_input_physical[session];
                        exp_read_grant_word[session] = ref_read_input_offset[session] >> 3;
                        exp_read_grant_bytes[session] = ref_read_input_bytes[session];
                    end
                end

                for (session = 0; session < N; session = session + 1) begin
                    ref_read_pop[session] = 1'b0;
                    ref_read_cache_physical[session] = ref_map[session][mem_read_slot[session]];
                    ref_read_map_valid[session] = ref_valid[session][mem_read_slot[session]] &&
                                                  !ref_pending[session][mem_read_slot[session]] &&
                                                  !exp_release_count[session];
                    for (bank = 0; bank < B; bank = bank + 1) begin
                        if (exp_read_grant[bank] == session) begin
                            ref_read_pop[session] = 1'b1;
                        end
                    end
                    exp_read_ready[session] = mem_read_valid[session] &&
                                              ref_read_cache_tag_valid[session] &&
                                              ref_read_cache_slot[session] == mem_read_slot[session] &&
                                              ref_read_cache_valid[session] &&
                                              ref_read_input_ready[session] &&
                                              !exp_release_count[session];
                end

                if (payload_write_ready !== exp_write_ready) begin
                    fail($sformatf("write_ready=%b/%b expected=%b write=%b map00=%b req0=%b grant0=%b bank_write0=%b bank0_ptr=%b active=%b cache=%b/%0d/%0d/%0d ref=%b/%0d/%0d",
                                   payload_write_ready, dut.payload_write_ready, exp_write_ready, payload_write,
                                   dut.map_valid[0][0], dut.write_req[0], dut.write_grant[0], dut.bank_write[0],
                                   dut.g_bank_arbiter[0].write_arbiter.rr_ptr, dut.alloc_active,
                                   dut.write_cache_valid[0], dut.write_cache_slot[0],
                                   dut.write_cache_physical[0], payload_slot[0],
                                   ref_write_cache_valid[0], ref_write_cache_slot[0],
                                   ref_write_cache_physical[0]));
                end
                if (mem_read_ready !== exp_read_ready) begin
                    fail($sformatf("read_ready=%b expected=%b read=%b",
                                   mem_read_ready, exp_read_ready, mem_read_valid));
                end
                last_write_ready = payload_write_ready;
                last_read_ready = mem_read_ready;

                accepted_count = 0;
                for (bank = 0; bank < B; bank = bank + 1) begin
                    if (exp_write_grant[bank] >= 0) begin
                        accepted_count++;
                        session = exp_write_grant[bank];
                        physical = ref_write_cache_physical[session];
                        word = payload_offset[session] >> 3;
                        if (ref_write_pending_valid[bank] &&
                            ref_write_pending_physical[bank] == physical &&
                            ref_write_pending_word[bank] == word) begin
                            write_value = ref_write_pending_data[bank];
                        end else if (ref_write_pipe2_valid[bank] &&
                                     ref_write_pipe2_physical[bank] == physical &&
                                     ref_write_pipe2_word[bank] == word) begin
                            write_value = ref_write_pipe2_data[bank];
                        end else if (ref_write_pipe3_valid[bank] &&
                                     ref_write_pipe3_physical[bank] == physical &&
                                     ref_write_pipe3_word[bank] == word) begin
                            write_value = ref_write_pipe3_data[bank];
                        end else if (ref_write_pipe4_valid[bank] &&
                                     ref_write_pipe4_physical[bank] == physical &&
                                     ref_write_pipe4_word[bank] == word) begin
                            write_value = ref_write_pipe4_data[bank];
                        end else begin
                            write_value = ref_mem[physical][word];
                        end
                        for (lane = 0; lane < 8; lane = lane + 1) begin
                            if (payload_keep[session][lane]) begin
                                write_value[lane*8 +: 8] = payload_data[session][lane*8 +: 8];
                            end
                        end
                        ref_write_pending_valid[bank] = 1'b1;
                        ref_write_pending_physical[bank] = physical;
                        ref_write_pending_word[bank] = word;
                        ref_write_pending_data[bank] = write_value;
                        ref_write_pending_keep[bank] = payload_keep[session];
                        if (payload_keep[session] != 8'hff) cov_partial_write++;
                    end
                end
                cov_writes = cov_writes + accepted_count;
                if (accepted_count >= 2) cov_multi_bank_write++;
                accepted_count = 0;
                for (session = 0; session < N; session = session + 1) begin
                    accepted_count = accepted_count + exp_read_ready[session];
                end
                cov_reads = cov_reads + accepted_count;
                if (accepted_count >= 2) cov_multi_bank_read++;

                for (session = 0; session < N; session = session + 1) begin
                    if (alloc_commit && exp_alloc_session == session &&
                        exp_latch_local_slot == payload_slot[session]) begin
                        ref_write_cache_valid[session] = 1'b1;
                        ref_write_cache_slot[session] = payload_slot[session];
                        ref_write_cache_physical[session] = exp_alloc_physical;
                    end else if (ref_write_cache_slot[session] != payload_slot[session] ||
                                 !ref_write_cache_valid[session] || exp_release_count[session] ||
                                 (ref_valid[session][payload_slot[session]] &&
                                  !session_slot_valid[session*L + payload_slot[session]])) begin
                        ref_write_cache_slot[session] = payload_slot[session];
                        ref_write_cache_physical[session] = ref_map[session][payload_slot[session]];
                        ref_write_cache_valid[session] =
                            ref_valid[session][payload_slot[session]] &&
                            !ref_pending[session][payload_slot[session]] && !exp_release_count[session];
                    end
                    ref_read_cache_tag_valid[session] = mem_read_valid[session];
                    if (mem_read_valid[session]) begin
                        ref_read_cache_slot[session] = mem_read_slot[session];
                        ref_read_cache_valid[session] = ref_read_map_valid[session];
                    end
                    case ({exp_read_ready[session], ref_read_pop[session]})
                        2'b10: begin
                            if (ref_read_input_valid[session]) begin
                                ref_read_pending_valid[session] = 1'b1;
                                ref_read_pending_physical[session] = ref_read_cache_physical[session];
                                ref_read_pending_offset[session] = mem_read_offset[session];
                                ref_read_pending_bytes[session] = mem_read_bytes[session];
                            end else begin
                                ref_read_input_valid[session] = 1'b1;
                                ref_read_input_physical[session] = ref_read_cache_physical[session];
                                ref_read_input_offset[session] = mem_read_offset[session];
                                ref_read_input_bytes[session] = mem_read_bytes[session];
                            end
                            ref_read_input_count[session] = ref_read_input_count[session] + 1;
                        end
                        2'b01: begin
                            if (ref_read_pending_valid[session]) begin
                                ref_read_input_valid[session] = 1'b1;
                                ref_read_input_physical[session] = ref_read_pending_physical[session];
                                ref_read_input_offset[session] = ref_read_pending_offset[session];
                                ref_read_input_bytes[session] = ref_read_pending_bytes[session];
                                ref_read_pending_valid[session] = 1'b0;
                            end else begin
                                ref_read_input_valid[session] = 1'b0;
                            end
                            ref_read_input_count[session] = ref_read_input_count[session] - 1;
                        end
                        2'b11: begin
                            if (ref_read_pending_valid[session]) begin
                                ref_read_input_physical[session] = ref_read_pending_physical[session];
                                ref_read_input_offset[session] = ref_read_pending_offset[session];
                                ref_read_input_bytes[session] = ref_read_pending_bytes[session];
                                ref_read_pending_valid[session] = 1'b1;
                                ref_read_pending_physical[session] = ref_read_cache_physical[session];
                                ref_read_pending_offset[session] = mem_read_offset[session];
                                ref_read_pending_bytes[session] = mem_read_bytes[session];
                            end else begin
                                ref_read_input_physical[session] = ref_read_cache_physical[session];
                                ref_read_input_offset[session] = mem_read_offset[session];
                                ref_read_input_bytes[session] = mem_read_bytes[session];
                                ref_read_pending_valid[session] = 1'b0;
                            end
                            ref_read_input_valid[session] = 1'b1;
                        end
                        default: ref_read_input_count[session] = ref_read_input_count[session];
                    endcase
                    ref_read_input_ready[session] = ref_read_input_count[session] < 2;
                end

                for (session = 0; session < N; session = session + 1) begin
                    for (slot = 0; slot < L; slot = slot + 1) begin
                        if (exp_release_count[session] && exp_release_slot[session] == slot) begin
                            ref_pool[ref_map[session][slot]] = 1'b0;
                            ref_valid[session][slot] = 1'b0;
                            ref_pending[session][slot] = 1'b0;
                            pending_age[session][slot] = 0;
                        end else begin
                            if (ref_pending[session][slot]) begin
                                pending_age[session][slot]++;
                            end
                            if (ref_valid[session][slot] &&
                                !session_slot_valid[session*L + slot]) begin
                                ref_pending[session][slot] = 1'b1;
                            end
                        end
                    end
                    ref_used[session] = ref_used[session] - exp_release_count[session];
                    ref_release_pipe_valid[session] = exp_release_capture[session];
                    if (exp_release_capture[session]) begin
                        ref_release_pipe_physical[session] = exp_release_capture_physical[session];
                        ref_release_pipe_slot[session] = exp_release_capture_slot[session];
                    end
                    ref_release_scan[session] = (ref_release_scan[session] + 1) % L;
                end
                if (ref_alloc_active) begin
                    if (ref_alloc_candidate_pending) begin
                        ref_alloc_candidate_pending = 1'b0;
                        ref_alloc_candidate_valid = 1'b0;
                        if (exp_alloc_physical >= 0) begin
                            ref_free_slot_valid = 1'b1;
                            ref_free_slot_physical = exp_alloc_physical;
                            ref_alloc_active = 1'b0;
                        end else if (exp_alloc_scan_last) begin
                            alloc_latency = ref_alloc_age + 1;
                            if (alloc_latency > cov_alloc_full_retry_latency_max) begin
                                cov_alloc_full_retry_latency_max = alloc_latency;
                            end
                            ref_alloc_active = 1'b0;
                            ref_alloc_ptr = (ref_alloc_scan_ptr + ALLOC_SCAN_SIZE) % P;
                            ref_alloc_age = 0;
                            cov_alloc_full_retry++;
                            cov_pool_full_block++;
                        end else begin
                            ref_alloc_scan_ptr =
                                (ref_alloc_scan_ptr + ALLOC_SCAN_SIZE) % P;
                            ref_alloc_scan_count = ref_alloc_scan_count + ALLOC_SCAN_SIZE;
                            ref_alloc_age++;
                            cov_alloc_scan_cross++;
                            if (ref_alloc_age >= ALLOC_GROUPS) begin
                                fail("allocation scan exceeded its bounded group count");
                            end
                        end
                    end else if (ref_alloc_scan_pending) begin
                        ref_alloc_scan_pending = 1'b0;
                        ref_alloc_candidate_pending = 1'b1;
                        ref_alloc_candidate_valid = exp_alloc_physical >= 0;
                        ref_alloc_candidate_physical = exp_alloc_physical;
                    end else begin
                        ref_alloc_scan_free = exp_alloc_free;
                        ref_alloc_scan_pending = 1'b1;
                    end
                end else if (alloc_commit) begin
                    alloc_latency = ref_alloc_age + 1;
                    if (alloc_latency > ALLOC_GROUPS) begin
                        fail($sformatf("allocation group count %0d exceeds %0d",
                                       alloc_latency, ALLOC_GROUPS));
                    end
                    cov_alloc_latency_samples++;
                    cov_alloc_latency_total = cov_alloc_latency_total + alloc_latency;
                    if (alloc_latency > cov_alloc_latency_max) begin
                        cov_alloc_latency_max = alloc_latency;
                    end
                    if (alloc_latency > 1) cov_alloc_cross_commit++;
                    ref_free_slot_valid = 1'b0;
                    ref_alloc_active = 1'b1;
                    ref_alloc_scan_pending = 1'b0;
                    ref_alloc_candidate_pending = 1'b0;
                    ref_alloc_candidate_valid = 1'b0;
                    ref_alloc_session = exp_latch_session;
                    ref_alloc_local_slot = exp_latch_local_slot;
                    ref_alloc_ptr = (ref_free_slot_physical + 1) % P;
                    ref_alloc_scan_ptr = ref_alloc_ptr;
                    ref_alloc_scan_count = 0;
                    ref_alloc_age = 0;
                    ref_alloc_result_pending = 1'b1;
                    ref_alloc_result_physical = ref_free_slot_physical;
                    cov_alloc_latch++;
                end else if (!ref_free_slot_valid) begin
                    ref_alloc_active = 1'b1;
                    ref_alloc_scan_pending = 1'b0;
                    ref_alloc_candidate_pending = 1'b0;
                    ref_alloc_candidate_valid = 1'b0;
                    ref_alloc_scan_ptr = ref_alloc_ptr;
                    ref_alloc_scan_count = 0;
                    ref_alloc_age = 0;
                end
                if (exp_alloc_cancel) begin
                    cov_alloc_cancel++;
                end
                if (exp_latch_session >= 0) begin
                    ref_alloc_rr = (exp_latch_session + 1) % N;
                end
                ref_alloc_req_pipe = exp_alloc_req & {N{!alloc_commit}};
                if (alloc_commit) begin
                    session = exp_alloc_session;
                    slot = ref_alloc_local_slot;
                    queued_alloc = 0;
                    for (index = 0; index < N; index = index + 1) begin
                        if (index != session && payload_write[index] &&
                            !ref_valid[index][payload_slot[index]] &&
                            !ref_pending[index][payload_slot[index]] &&
                            ref_used[index] < session_credit[index*16 +: 16]) begin
                            queued_alloc = 1;
                        end
                    end
                    if (queued_alloc) cov_back_to_back_alloc++;
                    if (slot_ever_allocated[session][slot]) cov_slot_reuse++;
                    slot_ever_allocated[session][slot] = 1'b1;
                    if (pending_reuse_wait[session][slot]) begin
                        cov_pending_realloc++;
                        pending_reuse_wait[session][slot] = 1'b0;
                    end
                    if (ref_valid[session][slot] || ref_pending[session][slot]) begin
                        fail("reference overwrote a valid or pending local slot");
                    end
                    if (ref_pool[exp_alloc_physical]) fail("reference allocated an occupied physical slot");
                    ref_used[session]++;
                    ref_alloc_ptr_physical = exp_alloc_physical;
                    ref_alloc_ptr_pending = 1'b0;
                    cov_alloc++;
                end
                cov_release = cov_release + total_release;
                cov_pending_set = cov_pending_set + total_new_pending;
                if (total_new_pending >= 2) cov_batch_invalidate++;
                if (alloc_commit && total_release > 0) cov_same_cycle_alloc_release++;
                if (alloc_commit && previous_release_count > 0) cov_near_alloc_release++;
                previous_release_count = total_release;
                previous_alloc_commit = alloc_commit;
                if (model_pool_count() == P) cov_pool_full++;
                for (session = 0; session < N; session = session + 1) begin
                    ref_read_output_bank[session] = dut.read_response_bank_pipe7[session];
                end
                for (bank = 0; bank < B; bank = bank + 1) begin
                    for (sub_bank = 0; sub_bank < SUB_BANKS; sub_bank = sub_bank + 1) begin
                        if (dut.bank_pipe4_read_valid[bank*SUB_BANKS+sub_bank]) begin
                            physical = (sub_bank*SUB_SLOTS +
                                        dut.bank_pipe4_read_slot[bank*SUB_BANKS+sub_bank])*B + bank;
                            word = dut.bank_pipe4_read_offset[bank*SUB_BANKS+sub_bank] >> 3;
                            if (!ref_word_valid[physical][word] && !ref_read_write_collision[bank]) begin
                                fail($sformatf("read of uninitialized physical=%0d word=%0d", physical, word));
                            end
                            if (ref_read_write_collision[bank]) begin
                                write_value = ref_read_write_old_data[bank];
                            end else begin
                                write_value = ref_mem[physical][word];
                            end
                            if (dut.bank_pipe4_read_bytes[bank*SUB_BANKS+sub_bank] < 8) cov_short_read++;
                            for (lane = 0; lane < 8; lane = lane + 1) begin
                                if (lane >= dut.bank_pipe4_read_bytes[bank*SUB_BANKS+sub_bank]) begin
                                    write_value[lane*8 +: 8] = 0;
                                end
                            end
                            ref_bank_ram_data[bank] = write_value;
                            ref_bank_output_physical[bank] = physical;
                            ref_bank_output_word[bank] = word;
                        end
                    end
                end

                @(posedge clk);
                #1;
                if (finish_alloc_pending) begin
                    ref_pool[ref_alloc_result_physical] = 1'b1;
                    ref_map[ref_alloc_session][ref_alloc_local_slot] = ref_alloc_result_physical;
                    ref_valid[ref_alloc_session][ref_alloc_local_slot] = 1'b1;
                    ref_pending[ref_alloc_session][ref_alloc_local_slot] = 1'b0;
                    pending_age[ref_alloc_session][ref_alloc_local_slot] = 0;
                    ref_alloc_result_pending = 1'b0;
                end
                cycle_count++;
                for (session = 0; session < N; session = session + 1) begin
                    ref_read_output_data[session] = ref_bank_return2_data[ref_read_output_bank[session]];
                end
                for (bank = 0; bank < B; bank = bank + 1) begin
                    ref_bank_return2_data[bank] = ref_bank_output_data[bank];
                    ref_bank_output_data[bank] = ref_bank_ram_data_q[bank];
                    ref_bank_ram_data_q[bank] = ref_bank_ram_data[bank];
                end
                if (dut.alloc_active !== ref_alloc_active ||
                    dut.alloc_req_pipe !== ref_alloc_req_pipe ||
                    dut.alloc_scan_pending_reg !== ref_alloc_scan_pending ||
                    dut.alloc_candidate_pending_reg !== ref_alloc_candidate_pending ||
                    dut.alloc_candidate_valid_reg !== ref_alloc_candidate_valid ||
                    dut.free_slot_valid_reg !== ref_free_slot_valid ||
                    (ref_free_slot_valid &&
                     dut.free_slot_physical_reg !== ref_free_slot_physical) ||
                    dut.alloc_result_pending !== ref_alloc_result_pending ||
                    (ref_alloc_result_pending &&
                     dut.alloc_result_physical_reg !== ref_alloc_result_physical) ||
                    dut.alloc_session_reg !== ref_alloc_session ||
                    dut.alloc_local_slot_reg !== ref_alloc_local_slot ||
                    dut.alloc_scan_ptr_reg !== ref_alloc_scan_ptr ||
                    dut.alloc_scan_count_reg !== ref_alloc_scan_count ||
                    dut.alloc_ptr !== ref_alloc_ptr) begin
                    fail($sformatf("allocator FSM mismatch active=%b/%b session=%0d/%0d local=%0d/%0d scan_ptr=%0d/%0d scan_count=%0d/%0d alloc_ptr=%0d/%0d req=%b/%b scan_pending=%b/%b candidate_pending=%b/%b candidate_valid=%b/%b",
                                   dut.alloc_active, ref_alloc_active,
                                   dut.alloc_session_reg, ref_alloc_session,
                                   dut.alloc_local_slot_reg, ref_alloc_local_slot,
                                   dut.alloc_scan_ptr_reg, ref_alloc_scan_ptr,
                                   dut.alloc_scan_count_reg, ref_alloc_scan_count,
                                   dut.alloc_ptr, ref_alloc_ptr,
                                   dut.alloc_req_pipe, ref_alloc_req_pipe,
                                   dut.alloc_scan_pending_reg, ref_alloc_scan_pending,
                                   dut.alloc_candidate_pending_reg, ref_alloc_candidate_pending,
                                   dut.alloc_candidate_valid_reg, ref_alloc_candidate_valid));
                end
                for (session = 0; session < N; session = session + 1) begin
                    if (dut.write_cache_valid[session] !== ref_write_cache_valid[session] ||
                        (ref_write_cache_valid[session] &&
                         (dut.write_cache_slot[session] !== ref_write_cache_slot[session] ||
                          dut.write_cache_physical[session] !== ref_write_cache_physical[session]))) begin
                        fail($sformatf("write mapping cache mismatch session=%0d", session));
                    end
                    if (dut.read_input_valid[session] !== ref_read_input_valid[session] ||
                        (ref_read_input_valid[session] &&
                         (dut.read_input_physical[session] !== ref_read_input_physical[session] ||
                          dut.read_input_offset[session] !== ref_read_input_offset[session] ||
                          dut.read_input_bytes[session] !== ref_read_input_bytes[session]))) begin
                        fail($sformatf("read input pipeline mismatch session=%0d dut=%b/%0d/%0d/%0d ref=%b/%0d/%0d/%0d cache_dut=%b/%b/%0d/%b/%0d cache_ref=%b/%b/%0d/%b/%0d valid=%b slot=%0d accept=%b pop=%b",
                                       session, dut.read_input_valid[session], dut.read_input_physical[session],
                                       dut.read_input_offset[session], dut.read_input_bytes[session],
                                       ref_read_input_valid[session], ref_read_input_physical[session],
                                       ref_read_input_offset[session], ref_read_input_bytes[session],
                                       dut.read_map_cache_tag_valid[session], dut.read_map_cache_valid[session],
                                       dut.read_map_cache_slot[session], dut.read_map_cache_valid[session],
                                       dut.read_map_cache_physical[session], ref_read_cache_tag_valid[session],
                                       ref_read_cache_valid[session], ref_read_cache_slot[session],
                                       ref_read_cache_valid[session], ref_read_cache_physical[session],
                                       mem_read_valid[session], mem_read_slot[session],
                                       exp_read_ready[session], ref_read_pop[session]));
                    end
                    if (dut.read_input_pending_valid[session] !== ref_read_pending_valid[session] ||
                        (ref_read_pending_valid[session] &&
                         (dut.read_input_pending_physical[session] !== ref_read_pending_physical[session] ||
                          dut.read_input_pending_offset[session] !== ref_read_pending_offset[session] ||
                          dut.read_input_pending_bytes[session] !== ref_read_pending_bytes[session])) ||
                        dut.read_input_count[session] !== ref_read_input_count[session] ||
                        dut.read_credit_reg[session] !== ref_read_input_ready[session]) begin
                        fail($sformatf("read input credit mismatch session=%0d count=%0d/%0d credit=%b/%b pending=%b/%b",
                                       session, dut.read_input_count[session], ref_read_input_count[session],
                                       dut.read_credit_reg[session], ref_read_input_ready[session],
                                       dut.read_input_pending_valid[session], ref_read_pending_valid[session]));
                    end
                    if (mem_read_response_valid[session] !== ref_read_output_valid[session]) begin
                        fail($sformatf("read response valid session=%0d dut=%b expected=%b rst=%b dut_shift=%b ref_shift=%b",
                                       session, mem_read_response_valid[session],
                                       ref_read_output_valid[session], rst,
                                       dut.read_response_valid_shift[session], ref_read_valid_shift[session]));
                    end
                    if (ref_read_output_valid[session] &&
                        mem_read_data[session*64 +: 64] !== ref_read_output_data[session]) begin
                        fail($sformatf("read response session=%0d data=%h expected=%h response_bank=%0d",
                                       session, mem_read_data[session*64 +: 64],
                                       ref_read_output_data[session], ref_read_output_bank[session]));
                    end
                    ref_read_grant_now = 1'b0;
                    for (bank = 0; bank < B; bank = bank + 1) begin
                        if (exp_read_grant[bank] == session) begin
                            ref_read_grant_now = 1'b1;
                        end
                    end
                    ref_read_valid_shift[session] = {
                        ref_read_valid_shift[session][6:0], ref_read_grant_now
                    };
                    ref_read_output_valid[session] = ref_read_valid_shift[session][6];
                    ref_read_response_valid[session] = ref_read_valid_shift[session][0];
                    ref_read_pipe3_valid[session] = ref_read_valid_shift[session][1];
                    ref_read_ram_valid[session] = ref_read_valid_shift[session][2];
                    ref_read_return_valid[session] = ref_read_valid_shift[session][3];
                    if (dut.used_count[session] !== ref_used[session]) begin
                        fail($sformatf("used_count session=%0d dut=%0d ref=%0d",
                                       session, dut.used_count[session], ref_used[session]));
                    end
                    if (dut.release_scan_slot[session] !== ref_release_scan[session]) begin
                        fail($sformatf("release_scan_slot session=%0d dut=%0d ref=%0d",
                                       session, dut.release_scan_slot[session], ref_release_scan[session]));
                    end
                    if (dut.release_pipe_valid[session] !== ref_release_pipe_valid[session] ||
                        (ref_release_pipe_valid[session] &&
                         (dut.release_pipe_physical[session] !== ref_release_pipe_physical[session] ||
                          dut.release_pipe_slot[session] !== ref_release_pipe_slot[session]))) begin
                        fail($sformatf("release pipeline mismatch session=%0d valid=%b/%b slot=%0d/%0d",
                                       session, dut.release_pipe_valid[session], ref_release_pipe_valid[session],
                                       dut.release_pipe_slot[session], ref_release_pipe_slot[session]));
                    end
                    for (slot = 0; slot < L; slot = slot + 1) begin
                        if (dut.map_valid[session][slot] !== ref_valid[session][slot]) begin
                            fail($sformatf("map_valid session=%0d slot=%0d dut=%b ref=%b",
                                           session, slot, dut.map_valid[session][slot], ref_valid[session][slot]));
                        end
                        if (dut.release_pending[session][slot] !== ref_pending[session][slot]) begin
                            fail($sformatf("release_pending session=%0d slot=%0d dut=%b ref=%b scan=%0d",
                                           session, slot, dut.release_pending[session][slot],
                                           ref_pending[session][slot], ref_release_scan[session]));
                        end
                        if (ref_pending[session][slot] && !ref_valid[session][slot]) begin
                            fail($sformatf("reference pending lacks ownership session=%0d slot=%0d", session, slot));
                        end
                        if (ref_valid[session][slot] &&
                            dut.physical_map[session][slot] !== ref_map[session][slot]) begin
                            fail($sformatf("physical_map session=%0d slot=%0d dut=%0d ref=%0d",
                                           session, slot, dut.physical_map[session][slot], ref_map[session][slot]));
                        end
                    end
                end
                exp_pool_bits = 0;
                for (physical = 0; physical < P; physical = physical + 1) begin
                    exp_pool_bits[physical] = ref_pool[physical];
                end
                if (dut.pool_used !== exp_pool_bits) begin
                    fail($sformatf("pool_used dut=%b ref=%b", dut.pool_used, exp_pool_bits));
                end

                ref_pool_total = 0;
                ref_used_total = 0;
                for (session = 0; session < N; session = session + 1) begin
                    ref_used_total = ref_used_total + ref_used[session];
                end
                for (physical = 0; physical < P; physical = physical + 1) begin
                    owner_count = 0;
                    for (session = 0; session < N; session = session + 1) begin
                        for (slot = 0; slot < L; slot = slot + 1) begin
                            if (ref_valid[session][slot] && ref_map[session][slot] == physical) begin
                                owner_count++;
                            end
                        end
                    end
                    if (owner_count > 1) begin
                        fail($sformatf("reference physical slot %0d has %0d owners", physical, owner_count));
                    end
                    if ((owner_count == 1) != ref_pool[physical] &&
                        !(ref_alloc_result_pending &&
                          ref_alloc_result_physical == physical && owner_count == 1 &&
                          !ref_pool[physical])) begin
                        fail($sformatf("reference pool/owner mismatch physical=%0d", physical));
                    end
                    ref_pool_total = ref_pool_total + ref_pool[physical];
                    owner_count = 0;
                    for (session = 0; session < N; session = session + 1) begin
                        for (slot = 0; slot < L; slot = slot + 1) begin
                            if (dut.map_valid[session][slot] &&
                                dut.physical_map[session][slot] == physical) begin
                                owner_count++;
                            end
                        end
                    end
                    if (owner_count > 1 ||
                        ((owner_count == 1) != ref_pool[physical] &&
                         !(dut.alloc_result_pending &&
                           dut.alloc_result_physical_reg == physical && owner_count == 1 &&
                           !ref_pool[physical]))) begin
                        fail($sformatf("DUT physical slot %0d owner/pool mismatch owners=%0d used=%b",
                                       physical, owner_count, ref_pool[physical]));
                    end
                end
                if (ref_pool_total != ref_used_total &&
                    ref_pool_total + ref_alloc_result_pending != ref_used_total) begin
                    fail($sformatf("pool/count divergence pool=%0d used_sum=%0d",
                                   ref_pool_total, ref_used_total));
                end
                @(negedge clk);
            end
        end
    endtask

    task automatic write_one(
        input integer session,
        input integer slot,
        input integer word,
        input logic [63:0] data,
        input logic [7:0] keep
    );
        integer timeout;
        begin
            payload_write[session] = 1'b1;
            payload_slot[session] = slot;
            payload_offset[session] = word * 8;
            payload_data[session] = data;
            payload_keep[session] = keep;
            payload_last[session] = 1'b1;
            session_slot_valid[session*L + slot] = 1'b1;
            timeout = 0;
            do begin
                model_tick();
                timeout++;
                if (timeout > 100) begin
                    $display("WRITE_DBG session=%0d slot=%0d used=%0d credit=%0d req=%b active=%b scan=%0d map=%b pending=%b ready=%b",
                             session, slot, dut.used_count[session],
                             dut.session_credit[session*16 +: 16], dut.alloc_req,
                             dut.alloc_active, dut.alloc_scan_ptr_reg,
                             dut.map_valid[session][payload_slot[session]],
                             dut.release_pending[session][payload_slot[session]],
                             payload_write_ready);
                    fail($sformatf("write timeout session=%0d slot=%0d", session, slot));
                end
            end while (!last_write_ready[session]);
            payload_write[session] = 1'b0;
        end
    endtask

    task automatic read_one(
        input integer session,
        input integer slot,
        input integer word
    );
        integer timeout;
        begin
            mem_read_valid[session] = 1'b1;
            mem_read_slot[session] = slot;
            mem_read_offset[session] = word * 8;
            mem_read_bytes[session] = 8;
            timeout = 0;
            do begin
                model_tick();
                timeout++;
                if (timeout > 100) fail($sformatf("read timeout session=%0d slot=%0d", session, slot));
            end while (!last_read_ready[session]);
            mem_read_valid[session] = 1'b0;
            timeout = 0;
            do begin
                model_tick();
                timeout++;
                if (timeout > 100) fail($sformatf("read response timeout session=%0d", session));
            end while (mem_read_response_valid[session] !== 1'b1);
        end
    endtask

    task automatic parallel_write4(
        input integer slot0,
        input integer slot1,
        input integer slot2,
        input integer slot3,
        input integer word,
        input logic [7:0] keep,
        input integer tag
    );
        integer slots [0:N-1];
        logic [N-1:0] done;
        integer session;
        integer timeout;
        begin
            slots[0] = slot0;
            slots[1] = slot1;
            slots[2] = slot2;
            slots[3] = slot3;
            done = 0;
            for (session = 0; session < N; session = session + 1) begin
                payload_write[session] = 1'b1;
                payload_slot[session] = slots[session];
                payload_offset[session] = word * 8;
                payload_data[session] = make_data(session, slots[session], word, tag);
                payload_keep[session] = keep;
                payload_last[session] = 1'b1;
                session_slot_valid[session*L + slots[session]] = 1'b1;
            end
            timeout = 0;
            while (done != {N{1'b1}}) begin
                model_tick();
                for (session = 0; session < N; session = session + 1) begin
                    if (last_write_ready[session]) begin
                        done[session] = 1'b1;
                        payload_write[session] = 1'b0;
                    end
                end
                timeout++;
                if (timeout > 100) fail("parallel write timeout");
            end
            payload_write = 0;
        end
    endtask

    task automatic parallel_read4(
        input integer slot0,
        input integer slot1,
        input integer slot2,
        input integer slot3,
        input integer word
    );
        integer slots [0:N-1];
        logic [N-1:0] done;
        integer session;
        integer timeout;
        begin
            slots[0] = slot0;
            slots[1] = slot1;
            slots[2] = slot2;
            slots[3] = slot3;
            done = 0;
            for (session = 0; session < N; session = session + 1) begin
                mem_read_valid[session] = 1'b1;
                mem_read_slot[session] = slots[session];
                mem_read_offset[session] = word * 8;
                mem_read_bytes[session] = 8;
            end
            timeout = 0;
            while (done != {N{1'b1}}) begin
                model_tick();
                for (session = 0; session < N; session = session + 1) begin
                    if (last_read_ready[session]) begin
                        done[session] = 1'b1;
                        mem_read_valid[session] = 1'b0;
                    end
                end
                timeout++;
                if (timeout > 100) fail("parallel read timeout");
            end
            mem_read_valid = 0;
        end
    endtask

    task automatic conflict_write(
        input integer session_a,
        input integer slot_a,
        input integer session_b,
        input integer slot_b,
        input integer word,
        input integer tag
    );
        integer count_a;
        integer count_b;
        integer iteration;
        begin
            if (!ref_valid[session_a][slot_a] || !ref_valid[session_b][slot_b] ||
                ref_map[session_a][slot_a] % B != ref_map[session_b][slot_b] % B) begin
                fail("write conflict setup does not name two valid slots in one bank");
            end
            payload_write[session_a] = 1'b1;
            payload_slot[session_a] = slot_a;
            payload_offset[session_a] = word * 8;
            payload_data[session_a] = make_data(session_a, slot_a, word, tag);
            payload_keep[session_a] = 8'hff;
            payload_last[session_a] = 1'b1;
            payload_write[session_b] = 1'b1;
            payload_slot[session_b] = slot_b;
            payload_offset[session_b] = word * 8;
            payload_data[session_b] = make_data(session_b, slot_b, word, tag);
            payload_keep[session_b] = 8'hff;
            payload_last[session_b] = 1'b1;
            count_a = 0;
            count_b = 0;
            for (iteration = 0; iteration < 8; iteration = iteration + 1) begin
                model_tick();
                count_a = count_a + last_write_ready[session_a];
                count_b = count_b + last_write_ready[session_b];
            end
            payload_write[session_a] = 1'b0;
            payload_write[session_b] = 1'b0;
            if (count_a < 2 || count_b < 2) begin
                fail($sformatf("write RR starvation counts=%0d,%0d", count_a, count_b));
            end
        end
    endtask

    task automatic conflict_read(
        input integer session_a,
        input integer slot_a,
        input integer session_b,
        input integer slot_b,
        input integer word
    );
        integer count_a;
        integer count_b;
        integer iteration;
        begin
            if (!ref_valid[session_a][slot_a] || !ref_valid[session_b][slot_b] ||
                ref_map[session_a][slot_a] % B != ref_map[session_b][slot_b] % B) begin
                fail("read conflict setup does not name two valid slots in one bank");
            end
            mem_read_valid[session_a] = 1'b1;
            mem_read_slot[session_a] = slot_a;
            mem_read_offset[session_a] = word * 8;
            mem_read_bytes[session_a] = 8;
            mem_read_valid[session_b] = 1'b1;
            mem_read_slot[session_b] = slot_b;
            mem_read_offset[session_b] = word * 8;
            mem_read_bytes[session_b] = 8;
            count_a = 0;
            count_b = 0;
            for (iteration = 0; iteration < 8; iteration = iteration + 1) begin
                model_tick();
                count_a = count_a + last_read_ready[session_a];
                count_b = count_b + last_read_ready[session_b];
            end
            mem_read_valid[session_a] = 1'b0;
            mem_read_valid[session_b] = 1'b0;
            if (count_a < 2 || count_b < 2) begin
                fail($sformatf("read RR starvation counts=%0d,%0d", count_a, count_b));
            end
        end
    endtask

    task automatic invalidate_all;
        integer wait_cycles;
        begin
            payload_write = 0;
            mem_read_valid = 0;
            session_slot_valid = 0;
            wait_cycles = 0;
            while ((wait_cycles == 0 || model_pool_count() != 0 || model_pending_count() != 0 ||
                    ref_alloc_active) && wait_cycles < L + 9) begin
                model_tick();
                wait_cycles++;
            end
            if (wait_cycles > cov_drain_cycles_max) cov_drain_cycles_max = wait_cycles;
            if (model_pool_count() != 0 || model_pending_count() != 0 || ref_alloc_active ||
                dut.pool_used !== 0) begin
                fail($sformatf("bulk invalidation did not converge within %0d cycles", L + 8));
            end
            for (integer session = 0; session < N; session = session + 1) begin
                if (ref_used[session] != 0 || dut.used_count[session] !== 0) begin
                    fail($sformatf("session %0d count did not converge to zero", session));
                end
                for (integer slot = 0; slot < L; slot = slot + 1) begin
                    if (dut.release_pending[session][slot] !== 0) begin
                        fail($sformatf("session %0d slot %0d pending did not clear", session, slot));
                    end
                end
            end
        end
    endtask

    task automatic pending_reuse_test;
        integer slot;
        integer victim;
        integer guard;
        integer realloc_start;
        logic [63:0] new_data;
        begin
            session_credit[0*16 +: 16] = L;
            for (slot = 0; slot < L; slot = slot + 1) begin
                write_one(0, slot, 0, make_data(0, slot, 0, 512 + slot), 8'hff);
            end
            victim = ref_release_scan[0];
            realloc_start = cov_pending_realloc;
            for (slot = 0; slot < L; slot = slot + 1) begin
                session_slot_valid[0*L + slot] = 1'b0;
            end
            model_tick();
            if (model_pending_count() != L) begin
                fail($sformatf("directed pending setup expected %0d pending, got %0d",
                               L, model_pending_count()));
            end

            session_slot_valid[0*L + victim] = 1'b1;
            new_data = make_data(0, victim, 0, 600);
            payload_write[0] = 1'b1;
            payload_slot[0] = victim;
            payload_offset[0] = 0;
            payload_data[0] = new_data;
            payload_keep[0] = 8'hff;
            payload_last[0] = 1'b1;
            mem_read_valid[0] = 1'b1;
            mem_read_slot[0] = victim;
            mem_read_offset[0] = 0;
            mem_read_bytes[0] = 8;
            guard = 0;
            do begin
                model_tick();
                guard++;
                if (guard > 4*L) fail("pending revalidated slot did not reallocate in bounded time");
            end while (!last_write_ready[0]);
            payload_write[0] = 1'b0;
            mem_read_valid[0] = 1'b0;
            if (!ref_valid[0][victim] || ref_pending[0][victim] ||
                cov_pending_realloc == realloc_start) begin
                fail("revalidated pending slot was not released and reallocated");
            end
            read_one(0, victim, 0);
            if (mem_read_data[0 +: 64] !== new_data) begin
                fail("pending reuse returned stale data after reallocation");
            end

            guard = 0;
            while (model_pending_count() != 0) begin
                model_tick();
                guard++;
                if (guard > L + 1) fail("multiple pending releases did not drain in bounded time");
            end
            if (cov_release_delay_max < L) begin
                fail($sformatf("directed release delay did not reach %0d cycles", L));
            end
        end
    endtask

    task automatic same_cycle_pending_release_test;
        integer guard;
        integer same_cycle_start;
        begin
            debug_same_cycle = $test$plusargs("SYNC_RELEASE_TRACE");
            write_one(0, 1, 0, make_data(0, 1, 0, 640), 8'hff);
            write_one(1, 0, 0, make_data(1, 0, 0, 641), 8'hff);
            session_slot_valid[0*L + 1] = 1'b1;
            guard = 0;
            while (ref_release_scan[0] != 0) begin
                model_tick();
                guard++;
                if (guard > L) fail("release scanner did not reach the directed setup slot");
            end
            same_cycle_start = cov_same_cycle_alloc_release;
            guard = 0;
            while (!ref_free_slot_valid) begin
                model_tick();
                guard++;
                if (guard > 2*L) fail("free-slot prefetch was not ready for directed release");
            end
            session_slot_valid[0*L + 1] = 1'b0;
            session_credit[2*16 +: 16] = 0;
            payload_write[2] = 1'b1;
            payload_slot[2] = 0;
            payload_offset[2] = 0;
            payload_data[2] = make_data(2, 0, 0, 642);
            payload_keep[2] = 8'hff;
            payload_last[2] = 1'b1;
            session_slot_valid[2*L + 0] = 1'b1;
            model_tick();
            guard = 0;
            while (!(ref_free_slot_valid && dut.release_pending[0][1] &&
                     dut.release_scan_slot[0] == 1)) begin
                model_tick();
                guard++;
                if (guard > 2*L) fail("directed release did not reach its registered capture stage");
            end
            session_credit[2*16 +: 16] = L;
            model_tick();
            guard = 0;
            while (!(ref_alloc_result_pending || ref_valid[2][0])) begin
                model_tick();
                guard++;
                if (guard > 8) begin
                    $display("ALLOC_PREFETCH_DBG free=%b/%b physical=%0d req_pipe=%b grant=%b write=%b commit=%b pending=%b/%b valid=%b/%b session=%0d local=%0d",
                             ref_free_slot_valid, dut.free_slot_valid_reg, ref_free_slot_physical, ref_alloc_req_pipe,
                             dut.alloc_grant, payload_write, dut.alloc_commit,
                             ref_alloc_result_pending, dut.alloc_result_pending,
                             ref_valid[2][0], dut.map_valid[2][0], dut.alloc_session_reg, dut.alloc_local_slot_reg);
                    fail("prefetched allocation did not commit in bounded time");
                end
            end
            guard = 0;
            while (!ref_valid[2][0]) begin
                model_tick();
                guard++;
                if (guard > 2*L) fail("registered allocation commit timeout");
            end
            if (ref_valid[0][1] || cov_same_cycle_alloc_release == same_cycle_start) begin
                fail($sformatf("same-cycle release/allocation missing valid=%b pending=%b scan=%0d cov=%0d/%0d result_pending=%b",
                               ref_valid[0][1], ref_pending[0][1], ref_release_scan[0],
                               cov_same_cycle_alloc_release, same_cycle_start, ref_alloc_result_pending));
            end
            while (!last_write_ready[2]) begin
                model_tick();
                guard++;
                if (guard > 2*L) fail("same-cycle release/allocation write timeout");
            end
            payload_write[2] = 1'b0;
            debug_same_cycle = 1'b0;
        end
    endtask

    task automatic alloc_fsm_test;
        integer slot;
        integer guard;
        integer cancel_start;
        integer cross_start;
        integer expected_physical;
        begin
            invalidate_all();
            @(negedge clk);
            rst = 1'b1;
            ref_alloc_ptr = 0;
            ref_alloc_rr = 0;
            ref_alloc_req_pipe = 0;
            ref_alloc_active = 0;
            ref_free_slot_valid = 0;
            ref_free_slot_physical = 0;
            ref_alloc_scan_pending = 0;
            ref_alloc_scan_free = 0;
            ref_alloc_candidate_pending = 0;
            ref_alloc_candidate_valid = 0;
            ref_alloc_candidate_physical = 0;
            ref_alloc_result_pending = 0;
            ref_alloc_result_physical = 0;
            ref_alloc_session = 0;
            ref_alloc_local_slot = 0;
            ref_alloc_scan_ptr = 0;
            ref_alloc_scan_count = 0;
            ref_rr_ptr = 0;
            for (integer bank = 0; bank < B; bank = bank + 1) begin
                ref_write_rr[bank] = 0;
                ref_read_rr[bank] = 0;
            end
            for (integer session = 0; session < N; session = session + 1) begin
                ref_release_scan[session] = 0;
                ref_release_pipe_valid[session] = 0;
            end
            repeat (3) model_tick();
            @(negedge clk);
            rst = 1'b0;
            model_tick();

            for (integer session = 0; session < N; session = session + 1) begin
                session_credit[session*16 +: 16] = 32;
            end
            for (slot = 0; slot < L; slot = slot + 1) begin
                write_one(0, slot, 0, make_data(0, slot, 0, 1500 + slot), 8'hff);
            end
            for (slot = 0; slot < L; slot = slot + 1) begin
                write_one(1, slot, 0, make_data(1, slot, 0, 1600 + slot), 8'hff);
            end
            if (model_pool_count() != P || ref_alloc_ptr != 0) begin
                $display("CROSS_DBG pool=%0d ref_ptr=%0d dut_ptr=%0d", model_pool_count(),
                         ref_alloc_ptr, dut.alloc_ptr);
                fail("cross-group setup did not fill and wrap the physical pool");
            end
            for (slot = 0; slot < L; slot = slot + 1) begin
                session_slot_valid[1*L + slot] = 1'b0;
            end
            guard = 0;
            while (ref_used[1] != 0) begin
                model_tick();
                guard++;
                if (guard > L + 2 && ref_used[1] != 0) begin
                    $display("RELEASE_DBG ref_used=%0d dut_used=%0d ref_pending=%b dut_pending=%b scan=%0d",
                             ref_used[1], dut.used_count[1],
                             ref_pending[1][dut.release_scan_slot[1]],
                             dut.release_pending[1][dut.release_scan_slot[1]],
                             dut.release_scan_slot[1]);
                    fail("upper-half pool release did not converge");
                end
            end
            if (model_pool_count() != 32 || ref_alloc_ptr != 0) begin
                fail("cross-group setup did not leave the first 32 slots occupied");
            end

            cancel_start = cov_alloc_cancel;
            payload_write[2] = 1'b1;
            payload_slot[2] = 0;
            payload_offset[2] = 0;
            payload_data[2] = make_data(2, 0, 0, 1700);
            payload_keep[2] = 8'hff;
            payload_last[2] = 1'b1;
            session_slot_valid[2*L + 0] = 1'b1;
            guard = 0;
            while (!ref_free_slot_valid && guard < 3*ALLOC_GROUPS + 6) begin
                model_tick();
                guard++;
            end
            if (!ref_free_slot_valid) fail("background free-slot prefetch timed out");
            model_tick();
            payload_write[2] = 1'b0;
            session_slot_valid[2*L + 0] = 1'b0;
            repeat (2) model_tick();
            if (ref_valid[2][0] || cov_alloc_cancel == cancel_start) begin
                fail("withdrawn allocation request was not canceled");
            end

            cross_start = cov_alloc_cross_commit;
            expected_physical = ref_free_slot_physical;
            payload_write[2] = 1'b1;
            payload_slot[2] = 0;
            session_slot_valid[2*L + 0] = 1'b1;
            repeat (2) model_tick();
            if (!ref_alloc_result_pending || ref_alloc_local_slot != 0) begin
                fail("second cross-group request was not committed");
            end
            payload_slot[2] = 1;
            model_tick();
            if (ref_alloc_local_slot != 0) begin
                fail("latched local slot changed during mapping commit");
            end
            guard = 0;
            while (!ref_valid[2][0] && guard < 3*ALLOC_GROUPS + 6) begin
                model_tick();
                guard++;
                if (ref_alloc_local_slot != 0) begin
                    fail("latched local slot changed during cross-group scan");
                end
            end
            if (!ref_valid[2][0] || ref_valid[2][1] ||
                ref_map[2][0] != expected_physical || expected_physical < 32 ||
                cov_alloc_cross_commit == cross_start) begin
                fail($sformatf("cross-group commit mismatch valid=%b/%b map=%0d cross=%0d/%0d cache=%b/%0d age=%0d ptr=%0d",
                               ref_valid[2][0], ref_valid[2][1], ref_map[2][0],
                               cov_alloc_cross_commit, cross_start, ref_free_slot_valid,
                               ref_free_slot_physical, ref_alloc_age, ref_alloc_ptr));
            end
            payload_write[2] = 1'b0;
            write_one(2, 0, 0, make_data(2, 0, 0, 1701), 8'hff);
            read_one(2, 0, 0);
        end
    endtask

    task automatic random_phase;
        integer iteration;
        integer session;
        integer slot;
        integer word;
        integer candidate;
        integer choice;
        logic found;
        logic [63:0] random_data;
        begin
            random_alloc_start = cov_alloc;
            random_release_start = cov_release;
            last_write_ready = 0;
            last_read_ready = 0;
            for (iteration = 0; iteration < RANDOM_CYCLES; iteration = iteration + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    if (payload_write[session] && last_write_ready[session]) begin
                        payload_write[session] = 1'b0;
                        random_write_count++;
                    end
                    if (mem_read_valid[session] && last_read_ready[session]) begin
                        mem_read_valid[session] = 1'b0;
                        random_read_count++;
                    end
                end
                for (session = 0; session < N; session = session + 1) begin
                    for (slot = 0; slot < L; slot = slot + 1) begin
                        if (ref_pending[session][slot] &&
                            !session_slot_valid[session*L + slot] &&
                            prng_next() % 5 == 0) begin
                            session_slot_valid[session*L + slot] = 1'b1;
                        end else if (ref_valid[session][slot] && !ref_pending[session][slot] &&
                            (!payload_write[session] || payload_slot[session] != slot) &&
                            (!mem_read_valid[session] || mem_read_slot[session] != slot) &&
                            prng_next() % 24 == 0) begin
                            session_slot_valid[session*L + slot] = 1'b0;
                        end
                    end
                end
                for (session = 0; session < N; session = session + 1) begin
                    if (!payload_write[session] && prng_next() % 100 < 65) begin
                        slot = prng_next() % L;
                        if ((ref_valid[session][slot] && session_slot_valid[session*L + slot]) ||
                            (!ref_valid[session][slot] && !ref_pending[session][slot] &&
                             ref_used[session] < 2 && model_pool_count() < P)) begin
                            payload_write[session] = 1'b1;
                            payload_slot[session] = slot;
                            payload_offset[session] = (prng_next() % WORDS) * 8;
                            random_data = {prng_next(), prng_next()};
                            payload_data[session] = random_data;
                            if (prng_next() % 4 == 0) begin
                                payload_keep[session] = prng_next();
                            end else begin
                                payload_keep[session] = 8'hff;
                            end
                            payload_last[session] = prng_next();
                            session_slot_valid[session*L + slot] = 1'b1;
                        end
                    end
                    if (!mem_read_valid[session] && prng_next() % 100 < 60) begin
                        found = 0;
                        choice = prng_next() % L;
                        for (candidate = 0; candidate < L; candidate = candidate + 1) begin
                            slot = (choice + candidate) % L;
                            if (!found && ref_valid[session][slot] && !ref_pending[session][slot] &&
                                session_slot_valid[session*L + slot]) begin
                                word = prng_next() % WORDS;
                                if (ref_word_valid[ref_map[session][slot]][word]) begin
                                    found = 1;
                                    mem_read_valid[session] = 1'b1;
                                    mem_read_slot[session] = slot;
                                    mem_read_offset[session] = word * 8;
                                    mem_read_bytes[session] = 1 + prng_next() % 8;
                                end
                            end
                        end
                    end
                end
                model_tick();
            end
            for (session = 0; session < N; session = session + 1) begin
                if (payload_write[session] && last_write_ready[session]) random_write_count++;
                if (mem_read_valid[session] && last_read_ready[session]) random_read_count++;
            end
            payload_write = 0;
            mem_read_valid = 0;
        end
    endtask

    initial begin
        integer session;
        integer slot;
        integer physical;
        integer word;
        integer iteration;
        integer round;
        integer guard;

        for (session = 0; session < N; session = session + 1) begin
            payload_slot[session] = 0;
            payload_offset[session] = 0;
            payload_data[session] = 0;
            payload_keep[session] = 0;
            payload_last[session] = 0;
            mem_read_slot[session] = 'x;
            mem_read_offset[session] = 0;
            mem_read_bytes[session] = 0;
            session_credit[session*16 +: 16] = 4;
            ref_used[session] = 0;
            ref_write_cache_valid[session] = 0;
            ref_write_cache_slot[session] = 0;
            ref_write_cache_physical[session] = 0;
            ref_read_input_valid[session] = 0;
            ref_read_input_physical[session] = 0;
            ref_read_input_offset[session] = 0;
            ref_read_input_bytes[session] = 0;
            ref_read_pending_valid[session] = 0;
            ref_read_pending_physical[session] = 0;
            ref_read_pending_offset[session] = 0;
            ref_read_pending_bytes[session] = 0;
            ref_read_input_count[session] = 0;
            ref_read_input_ready[session] = 1;
            ref_read_cache_tag_valid[session] = 0;
            ref_read_cache_slot[session] = 0;
            ref_read_cache_valid[session] = 0;
            ref_read_cache_physical[session] = 0;
            ref_release_pipe_valid[session] = 0;
            ref_release_pipe_physical[session] = 0;
            ref_release_pipe_slot[session] = 0;
            ref_read_response_valid[session] = 0;
            ref_read_valid_shift[session] = 0;
            ref_read_response_physical[session] = 0;
            ref_read_response_word[session] = 0;
            ref_read_response_bytes[session] = 0;
            ref_read_ram_valid[session] = 0;
            ref_read_ram_physical[session] = 0;
            ref_read_ram_word[session] = 0;
            ref_read_ram_bytes[session] = 0;
            ref_read_pipe3_valid[session] = 0;
            ref_read_return_valid[session] = 0;
            ref_read_return_data[session] = 0;
            ref_read_output_valid[session] = 0;
            ref_read_output_data[session] = 0;
            ref_release_scan[session] = 0;
            rr_directed_grants[session] = 0;
            rr_random_grants[session] = 0;
            for (slot = 0; slot < L; slot = slot + 1) begin
                ref_map[session][slot] = 0;
                ref_valid[session][slot] = 0;
                ref_pending[session][slot] = 0;
                pending_age[session][slot] = 0;
                pending_reuse_wait[session][slot] = 0;
                slot_ever_allocated[session][slot] = 0;
            end
        end
        for (physical = 0; physical < P; physical = physical + 1) begin
            ref_pool[physical] = 0;
            for (word = 0; word < WORDS; word = word + 1) begin
                ref_mem[physical][word] = 0;
                ref_word_valid[physical][word] = 0;
            end
        end
        ref_alloc_ptr = 0;
        ref_alloc_ptr_pending = 0;
        ref_alloc_ptr_physical = 0;
        ref_alloc_rr = 0;
        ref_alloc_req_pipe = 0;
        ref_alloc_active = 0;
        ref_free_slot_valid = 0;
        ref_free_slot_physical = 0;
        ref_alloc_scan_pending = 0;
        ref_alloc_scan_free = 0;
        ref_alloc_candidate_pending = 0;
        ref_alloc_candidate_valid = 0;
        ref_alloc_candidate_physical = 0;
        ref_alloc_result_pending = 0;
        ref_alloc_result_physical = 0;
        ref_alloc_session = 0;
        ref_alloc_local_slot = 0;
        ref_alloc_scan_ptr = 0;
        ref_alloc_scan_count = 0;
        ref_alloc_age = 0;
        ref_rr_ptr = 0;
        for (integer bank = 0; bank < B; bank = bank + 1) begin
            ref_write_rr[bank] = 0;
            ref_read_rr[bank] = 0;
            ref_write_pending_valid[bank] = 0;
            ref_read_write_collision[bank] = 0;
            ref_read_write_old_data[bank] = 0;
            ref_write_pending_physical[bank] = 0;
            ref_write_pending_word[bank] = 0;
            ref_write_pending_data[bank] = 0;
            ref_write_pending_keep[bank] = 0;
            ref_write_pipe2_valid[bank] = 0;
            ref_write_pipe2_physical[bank] = 0;
            ref_write_pipe2_word[bank] = 0;
            ref_write_pipe2_data[bank] = 0;
            ref_write_pipe2_keep[bank] = 0;
            ref_write_pipe3_valid[bank] = 0;
            ref_write_pipe3_physical[bank] = 0;
            ref_write_pipe3_word[bank] = 0;
            ref_write_pipe3_data[bank] = 0;
            ref_write_pipe3_keep[bank] = 0;
            ref_write_pipe4_valid[bank] = 0;
            ref_write_pipe4_physical[bank] = 0;
            ref_write_pipe4_word[bank] = 0;
            ref_write_pipe4_data[bank] = 0;
            ref_write_pipe4_keep[bank] = 0;
            ref_bank_ram_data[bank] = 0;
            ref_bank_ram_data_q[bank] = 0;
            ref_bank_output_data[bank] = 0;
            ref_bank_return2_data[bank] = 0;
        end

        repeat (4) model_tick();
        rst = 1'b0;
        model_tick();

        rr_directed_active = 1;
        rr_req = 4'b1111;
        repeat (12) model_tick();
        rr_req = 4'b1010;
        repeat (8) model_tick();
        rr_req = 4'b0101;
        repeat (8) model_tick();
        rr_req = 0;
        model_tick();
        rr_directed_active = 0;
        for (session = 0; session < N; session = session + 1) begin
            if (rr_directed_grants[session] < 3) begin
                fail($sformatf("standalone RR requester %0d received only %0d directed grants",
                               session, rr_directed_grants[session]));
            end
        end
        rr_random_active = 1;
        for (iteration = 0; iteration < 96; iteration = iteration + 1) begin
            rr_req = prng_next();
            model_tick();
        end
        rr_random_active = 0;
        rr_req = 0;
        model_tick();
        for (session = 0; session < N; session = session + 1) begin
            if (rr_random_grants[session] == 0) begin
                fail($sformatf("standalone RR requester %0d had no random grants", session));
            end
        end

        write_one(0, 0, 0, make_data(0, 0, 0, 1), 8'hff);
        write_one(1, 0, 0, make_data(1, 0, 0, 2), 8'hff);
        write_one(2, 0, 0, make_data(2, 0, 0, 3), 8'hff);
        write_one(3, 0, 0, make_data(3, 0, 0, 4), 8'hff);
        parallel_write4(0, 0, 0, 0, 1, 8'hff, 16);
        parallel_read4(0, 0, 0, 0, 1);
        parallel_write4(0, 0, 0, 0, 2, 8'hff, 32);
        parallel_write4(0, 0, 0, 0, 2, 8'h3c, 48);
        parallel_read4(0, 0, 0, 0, 2);

        write_one(0, 1, 0, make_data(0, 1, 0, 64), 8'hff);
        write_one(0, 2, 0, make_data(0, 2, 0, 65), 8'hff);
        write_one(1, 1, 0, make_data(1, 1, 0, 66), 8'hff);
        write_one(2, 1, 0, make_data(2, 1, 0, 67), 8'hff);
        for (session = 0; session < N; session = session + 1) begin
            session_credit[session*16 +: 16] = 16;
        end
        for (slot = 4; slot <= 16; slot = slot + 1) begin
            write_one(0, slot, 0, make_data(0, slot, 0, 1000 + slot), 8'hff);
        end
        for (slot = 3; slot <= 16; slot = slot + 1) begin
            write_one(1, slot, 0, make_data(1, slot, 0, 1100 + slot), 8'hff);
        end
        for (slot = 2; slot <= 15; slot = slot + 1) begin
            write_one(2, slot, 0, make_data(2, slot, 0, 1200 + slot), 8'hff);
        end
        for (slot = 2; slot <= 16; slot = slot + 1) begin
            write_one(3, slot, 0, make_data(3, slot, 0, 1300 + slot), 8'hff);
        end
        if (model_pool_count() != P || dut.pool_used !== {P{1'b1}}) begin
            fail("directed setup did not fill the pool");
        end

        session_credit[3*16 +: 16] = 17;
        payload_write[3] = 1'b1;
        payload_slot[3] = 1;
        payload_offset[3] = 0;
        payload_data[3] = make_data(3, 1, 0, 68);
        payload_keep[3] = 8'hff;
        payload_last[3] = 1'b1;
        session_slot_valid[3*L + 1] = 1'b1;
        repeat (3*ALLOC_GROUPS + 6) begin
            model_tick();
            if (last_write_ready[3]) fail("full pool unexpectedly accepted a new allocation");
        end
        session_credit[3*16 +: 16] = 17;
        payload_write[3] = 1'b1;
        repeat (3*ALLOC_GROUPS + 6) begin
            model_tick();
            if (last_write_ready[3]) fail("full pool unexpectedly accepted a new allocation on retry");
        end
        payload_write[3] = 1'b0;
        session_credit[3*16 +: 16] = 16;
        session_slot_valid[3*L + 1] = 1'b0;

        session_credit[0*16 +: 16] = 16;
        payload_write[0] = 1'b1;
        payload_slot[0] = 3;
        payload_offset[0] = 0;
        payload_data[0] = make_data(0, 3, 0, 69);
        payload_keep[0] = 8'hff;
        session_slot_valid[0*L + 3] = 1'b1;
        repeat (4) begin
            model_tick();
            if (last_write_ready[0]) fail("session credit limit was exceeded");
        end
        payload_write[0] = 1'b0;
        session_slot_valid[0*L + 3] = 1'b0;
        session_credit[0*16 +: 16] = 16;

        if (B == 8) begin
            conflict_write(0, 2, 2, 12, 3, 80);
            conflict_read(0, 2, 2, 12, 3);
            conflict_write(1, 1, 3, 7, 3, 96);
            conflict_read(1, 1, 3, 7, 3);
            conflict_write(2, 1, 3, 16, 3, 112);
            conflict_read(2, 1, 3, 16, 3);
        end else begin
            conflict_write(0, 2, 1, 0, 3, 80);
            conflict_read(0, 2, 1, 0, 3);
            conflict_write(1, 1, 2, 0, 3, 96);
            conflict_read(1, 1, 2, 0, 3);
            conflict_write(2, 1, 3, 0, 3, 112);
            conflict_read(2, 1, 3, 0, 3);
        end

        payload_write[3] = 1'b1;
        payload_slot[3] = 1;
        payload_offset[3] = 0;
        payload_data[3] = make_data(3, 1, 0, 128);
        payload_keep[3] = 8'hff;
        payload_last[3] = 1'b1;
        session_slot_valid[3*L + 1] = 1'b1;
        session_slot_valid[1*L + 0] = 1'b0;
        session_slot_valid[2*L + 0] = 1'b0;
        session_slot_valid[3*L + 2] = 1'b0;
        guard = 0;
        do begin
            model_tick();
            guard++;
            if (guard > 4*L) begin
                $display("ALLOC_DBG used=%0d credit=%0d req=%b active=%b found=%b commit=%b scan=%0d pool=%b",
                         dut.used_count[3], dut.session_credit[3*16 +: 16], dut.alloc_req,
                         dut.alloc_active, dut.alloc_found, dut.alloc_commit,
                         dut.alloc_scan_ptr_reg, dut.pool_used);
                fail("delayed full-pool release/allocation write timeout");
            end
        end while (!last_write_ready[3]);
        payload_write[3] = 1'b0;
        write_one(1, 2, 0, make_data(1, 2, 0, 129), 8'hff);

        invalidate_all();
        for (round = 0; round < 3; round = round + 1) begin
            parallel_write4(0, 0, 0, 0, 0, 8'hff, 256 + round*16);
            parallel_write4(1, 1, 1, 1, 0, 8'hff, 257 + round*16);
            parallel_read4(0, 0, 0, 0, 0);
            parallel_read4(1, 1, 1, 1, 0);
            parallel_write4(0, 0, 0, 0, 4, 8'hff, 258 + round*16);
            parallel_write4(0, 0, 0, 0, 4, 8'hc3, 259 + round*16);
            parallel_read4(0, 0, 0, 0, 4);
            invalidate_all();
        end

        alloc_fsm_test();
        invalidate_all();
        pending_reuse_test();
        invalidate_all();
        same_cycle_pending_release_test();
        invalidate_all();

        for (session = 0; session < N; session = session + 1) begin
            session_credit[session*16 +: 16] = 2;
        end
        random_phase();
        invalidate_all();

        $display("ALLOC_FINAL_DBG full=%0d full_block=%0d full_retry=%0d latency_max=%0d groups=%0d latch=%0d commit=%0d samples=%0d",
                 cov_pool_full, cov_pool_full_block, cov_alloc_full_retry,
                 cov_alloc_latency_max, ALLOC_GROUPS, cov_alloc_latch, cov_alloc,
                 cov_alloc_latency_samples);
        if (cov_alloc < 30) fail($sformatf("allocation coverage too low: %0d", cov_alloc));
        if (cov_release < 30) fail($sformatf("release coverage too low: %0d", cov_release));
        if (cov_writes < 60 || cov_reads < 30) fail("read/write coverage too low");
        if (cov_multi_bank_write == 0 || cov_multi_bank_read == 0) fail("missing multi-bank coverage");
        if (cov_write_conflict == 0 || cov_read_conflict == 0) fail("missing bank conflict coverage");
        if (cov_pool_full == 0 || cov_pool_full_block == 0) fail("missing full-pool coverage");
        if (cov_credit_block == 0) fail("missing session credit coverage");
        if (cov_same_cycle_alloc_release == 0 || cov_near_alloc_release == 0) begin
            fail("missing same-cycle or adjacent allocation/release coverage");
        end
        if (cov_back_to_back_alloc == 0) fail("missing continuous allocation coverage");
        if (cov_slot_reuse < 16) fail($sformatf("slot reuse coverage too low: %0d", cov_slot_reuse));
        if (cov_batch_invalidate < 4) fail("missing bulk invalidation coverage");
        if (cov_partial_write == 0) fail("missing byte-lane write coverage");
        if (cov_short_read == 0) fail("missing short-read zero-fill coverage");
        if (cov_pending_set == 0 || cov_pending_reuse == 0 || cov_pending_realloc == 0 ||
            cov_pending_write_block == 0 || cov_pending_read_block == 0 ||
            cov_multi_pending == 0 || cov_ordered_pending_release == 0) begin
            fail("missing pending reuse, blocking, or ordered-release coverage");
        end
        if (cov_release_samples != cov_release || cov_pending_set != cov_release) begin
            fail($sformatf("pending/release accounting mismatch set=%0d released=%0d samples=%0d",
                           cov_pending_set, cov_release, cov_release_samples));
        end
        if (cov_release_delay_max < L || cov_drain_cycles_max == 0) begin
            fail("missing bounded release-delay coverage");
        end
        if (cov_alloc_scan_cross == 0 || cov_alloc_full_retry < 2 ||
            cov_alloc_cancel == 0 || cov_alloc_cross_commit == 0) begin
            fail("missing allocation cross-group, full-retry, or cancellation coverage");
        end
        if (cov_alloc_latency_samples != cov_alloc ||
            cov_alloc_full_retry_latency_max != ALLOC_GROUPS ||
            cov_alloc_latency_max > ALLOC_GROUPS || cov_alloc_latch < cov_alloc) begin
            fail($sformatf("allocation latency accounting mismatch latch=%0d commit=%0d samples=%0d max=%0d",
                           cov_alloc_latch, cov_alloc, cov_alloc_latency_samples,
                           cov_alloc_latency_max));
        end
        if (random_write_count == 0 || random_read_count == 0 ||
            cov_alloc == random_alloc_start || cov_release == random_release_start) begin
            fail($sformatf("random coverage absent writes=%0d reads=%0d allocations=%0d releases=%0d",
                           random_write_count, random_read_count,
                           cov_alloc-random_alloc_start, cov_release-random_release_start));
        end

        $display("COVERAGE seed=%08x cycles=%0d alloc=%0d release=%0d writes=%0d reads=%0d multi_write=%0d multi_read=%0d write_conflict=%0d read_conflict=%0d",
                 SEED, cycle_count, cov_alloc, cov_release, cov_writes, cov_reads,
                 cov_multi_bank_write, cov_multi_bank_read, cov_write_conflict, cov_read_conflict);
        $display("COVERAGE full=%0d full_block=%0d credit_block=%0d same_alloc_release=%0d near_alloc_release=%0d back_to_back_alloc=%0d slot_reuse=%0d batch_invalidate=%0d partial_write=%0d",
                 cov_pool_full, cov_pool_full_block, cov_credit_block,
                 cov_same_cycle_alloc_release, cov_near_alloc_release,
                 cov_back_to_back_alloc, cov_slot_reuse, cov_batch_invalidate, cov_partial_write);
        $display("ALLOC_COVERAGE groups=%0d latch=%0d cross=%0d full_retry=%0d cancel=%0d latency_samples=%0d delay_total=%0d delay_max=%0d cross_commit=%0d",
                 ALLOC_GROUPS, cov_alloc_latch, cov_alloc_scan_cross, cov_alloc_full_retry,
                 cov_alloc_cancel, cov_alloc_latency_samples, cov_alloc_latency_total,
                 cov_alloc_latency_max, cov_alloc_cross_commit);
        $display("PENDING_COVERAGE set=%0d reuse=%0d realloc=%0d write_block=%0d read_block=%0d multi=%0d ordered_release=%0d release_samples=%0d delay_total=%0d delay_max=%0d drain_max=%0d",
                 cov_pending_set, cov_pending_reuse, cov_pending_realloc,
                 cov_pending_write_block, cov_pending_read_block, cov_multi_pending,
                 cov_ordered_pending_release, cov_release_samples, cov_release_delay_total,
                 cov_release_delay_max, cov_drain_cycles_max);
        $display("RR_COVERAGE directed=%0d,%0d,%0d,%0d random=%0d,%0d,%0d,%0d",
                 rr_directed_grants[0], rr_directed_grants[1], rr_directed_grants[2], rr_directed_grants[3],
                 rr_random_grants[0], rr_random_grants[1], rr_random_grants[2], rr_random_grants[3]);
        $display("RANDOM_COVERAGE cycles=%0d writes=%0d reads=%0d allocations=%0d releases=%0d short_reads=%0d",
                 RANDOM_CYCLES, random_write_count, random_read_count,
                 cov_alloc-random_alloc_start, cov_release-random_release_start, cov_short_read);
        $display("KCP_STACK_RAM_POOL_TB_PASS banks=%0d", B);
        $finish;
    end

    initial begin
        #1000000;
        $display("ERROR: global timeout");
        $fatal(1, "kcp_stack_ram_pool_tb timeout");
    end
endmodule

`default_nettype wire
