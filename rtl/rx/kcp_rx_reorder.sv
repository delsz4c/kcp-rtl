`timescale 1ns / 1ps
`default_nettype none

// Receive reorder buffer: the window check, duplicate suppression and
// ordered delivery of ikcp_parse_data plus the rcv_buf -> rcv_queue move
// of ikcp_recv/ikcp_parse_data. Segment metadata lives in slot arrays
// indexed by sn mod RCV_SLOTS with full-SN tags; payload bytes stream to
// the external slot RAM. Every segment with sn below rcv_nxt+rcv_wnd is
// ACKed (old duplicates included, as in C); only rcv_nxt <= sn can occupy
// a slot. Segments of one datagram stay temporary until the dispatcher's
// commit marks them READY; an error rewinds the ACK FIFO and frees them.
// Delivery walks forward from rcv_nxt only, one segment per cycle, while
// delivered-not-released slots leave advertised-window credit.
module kcp_rx_reorder #(
    parameter int unsigned RCV_SLOTS = 2048,
    parameter int unsigned ACK_DEPTH = 64,
    parameter int unsigned PENDING_DEPTH = 64,
    parameter int unsigned MAX_PAYLOAD_BYTES = 1376
) (
    input  wire logic         clk,
    input  wire logic         rst,

    input  wire logic [15:0]  cfg_rcv_wnd,
    input  wire logic         cfg_rcv_nxt_valid,
    input  wire logic [31:0]  cfg_rcv_nxt,
    output logic              config_ready,

    input  wire logic         s_seg_valid,
    output logic              s_seg_ready,
    output logic              s_seg_overflow,
    input  wire logic [7:0]   s_seg_frg,
    input  wire logic [31:0]  s_seg_ts,
    input  wire logic [31:0]  s_seg_sn,
    input  wire logic [31:0]  s_seg_len,

    input  wire logic [63:0]  s_payload_axis_tdata,
    input  wire logic [7:0]   s_payload_axis_tkeep,
    input  wire logic         s_payload_axis_tvalid,
    output logic              s_payload_axis_tready,
    input  wire logic         s_payload_axis_tlast,

    output logic              m_payload_write,
    output logic [$clog2(RCV_SLOTS)-1:0] m_payload_slot,
    output logic [15:0]       m_payload_offset,
    output logic [63:0]       m_payload_data,
    output logic [7:0]        m_payload_keep,
    output logic              m_payload_last,
    input  wire logic         m_payload_write_ready,

    input  wire logic         packet_done,
    input  wire logic         packet_error,
    output logic              packet_ready,
    output logic              packet_fault,

    output logic              m_ack_valid,
    input  wire logic         m_ack_ready,
    output logic [31:0]       m_ack_sn,
    output logic [31:0]       m_ack_ts,

    output logic              m_seg_valid,
    input  wire logic         m_seg_ready,
    output logic [$clog2(RCV_SLOTS)-1:0] m_seg_slot,
    output logic [31:0]       m_seg_sn,
    output logic [7:0]        m_seg_frg,
    output logic [15:0]       m_seg_len,

    input  wire logic         release_valid,
    input  wire logic [$clog2(RCV_SLOTS)-1:0] release_slot,

    output logic [31:0]       rcv_nxt,
    output logic [15:0]       rcv_wnd,
    output logic [15:0]       queued_count,
    output logic [15:0]       slot_count,
    output logic [RCV_SLOTS-1:0] slot_allocated,
    output logic [15:0]       pending_count,
    output logic [15:0]       ack_count,
    output logic [15:0]       ack_committed_count,
    output logic              busy,

    output logic              error_valid,
    output logic [2:0]        error_code,
    output logic [31:0]       stat_duplicate_count,
    output logic [31:0]       stat_old_count,
    output logic [31:0]       stat_outside_count,
    output logic [31:0]       stat_commit_count,
    output logic [31:0]       stat_abort_count,
    output logic [31:0]       stat_error_count
);
    import kcp_pkg::*;

    localparam int unsigned SLOT_W = $clog2(RCV_SLOTS);
    localparam int unsigned ACK_W = $clog2(ACK_DEPTH) + 1;
    localparam int unsigned PENDING_W = $clog2(PENDING_DEPTH);

    // Slot lifecycle: FREE unused, PENDING held by an uncommitted
    // datagram, READY committed and awaiting in-order delivery, APP
    // owned by the selected application frontend until release_valid returns it.
    localparam logic [1:0] SLOT_FREE = 2'd0;
    localparam logic [1:0] SLOT_PENDING = 2'd1;
    localparam logic [1:0] SLOT_READY = 2'd2;
    localparam logic [1:0] SLOT_APP = 2'd3;

    // Segment path: IDLE captures a segment, CLASSIFY/EXECUTE resolve the
    // window/duplicate/slot decision over two cycles, then COMMIT/ABORT
    // walk the pending list one slot per cycle at datagram completion.
    localparam logic [2:0] STATE_IDLE = 3'd0;
    localparam logic [2:0] STATE_COMMIT = 3'd1;
    localparam logic [2:0] STATE_ABORT = 3'd2;
    localparam logic [2:0] STATE_CLASSIFY = 3'd3;
    localparam logic [2:0] STATE_EXECUTE = 3'd4;

    // 1 slot payload over MAX_PAYLOAD_BYTES, 2 slot tag conflict,
    // 3 payload stream length/format error, 4 illegal slot release.
    localparam logic [2:0] ERROR_LENGTH = 3'd1;
    localparam logic [2:0] ERROR_SLOT = 3'd2;
    localparam logic [2:0] ERROR_PAYLOAD = 3'd3;
    localparam logic [2:0] ERROR_RELEASE = 3'd4;

    logic [2:0] state_reg;
    logic [1:0] slot_state [0:RCV_SLOTS-1];
    logic [31:0] slot_sn [0:RCV_SLOTS-1];
    logic [7:0] slot_frg [0:RCV_SLOTS-1];
    logic [15:0] slot_len [0:RCV_SLOTS-1];

    // Slots taken by the datagram in flight, in arrival order; the
    // commit/abort scan walks this list after packet_done.
    logic [SLOT_W-1:0] pending_slots [0:PENDING_DEPTH-1];
    logic [15:0] cleanup_index;
    logic packet_active_reg;
    logic packet_fault_reg;

    // ACK FIFO with three pointers: alloc registers the current
    // datagram's temporary ACKs, commit publishes (or rewinds past) them
    // when the datagram completes, read drives the output with
    // synchronous prefetch.
    logic [31:0] ack_sn_mem [0:ACK_DEPTH-1];
    logic [31:0] ack_ts_mem [0:ACK_DEPTH-1];
    logic [ACK_W-1:0] ack_alloc_ptr;
    logic [ACK_W-1:0] ack_commit_ptr;
    logic [ACK_W-1:0] ack_read_ptr;
    logic [ACK_W-1:0] ack_prefetch_ptr;
    logic ack_output_valid_reg;
    logic ack_prefetch;

    // Payload beat tracking for the segment just accepted; store=0 drains
    // beats of duplicate/old/conflicted segments without RAM writes.
    logic payload_active_reg;
    logic payload_store_reg;
    logic [31:0] payload_remaining_reg;
    logic [SLOT_W-1:0] payload_slot_reg;
    logic [15:0] payload_offset_reg;
    logic payload_write_int;
    logic payload_write_ready_int;

    logic [31:0] window_end;
    logic classify_ack_needed;
    logic classify_in_window;
    logic input_ack_needed_reg;
    logic input_in_window_reg;
    logic [7:0] input_frg_reg;
    logic [31:0] input_ts_reg;
    logic [31:0] input_sn_reg;
    logic [31:0] input_len_reg;
    logic input_duplicate_reg;
    logic input_taken_reg;
    logic input_oversize_reg;
    logic classify_duplicate;
    logic classify_taken;
    logic capture_input;
    logic input_ack_needed;
    logic input_in_window;
    logic input_old;
    logic input_outside;
    logic input_oversize;
    logic input_conflict;
    logic input_duplicate;
    logic input_need_slot;
    logic [SLOT_W-1:0] input_slot;
    logic release_valid_reg;
    logic [SLOT_W-1:0] release_slot_reg;
    logic [1:0] release_state_reg;
    logic delivery_pending_reg;
    logic delivery_hold;
    logic [1:0] delivery_state_reg;
    logic [ACK_W-1:0] ack_occupancy_after_read;
    logic [ACK_W-1:0] ack_commit_occupancy_after_read;
    logic packet_rollback;
    logic input_ack_blocked;
    logic input_pending_blocked;
    logic [ACK_W-1:0] ack_occupancy;
    logic seg_transfer;
    logic ack_transfer;
    logic allocate_slot;
    logic release_ok;
    logic rollback_slot;
    logic payload_transfer;
    logic payload_bad;
    logic [3:0] payload_bytes;
    logic [3:0] payload_expected_bytes;
    logic payload_keep_valid;
    logic payload_expected_last;
    logic [SLOT_W-1:0] cleanup_slot;
    logic [SLOT_W-1:0] cleanup_slot_reg;
    logic [PENDING_W-1:0] pending_read_address;
    logic cleanup_advance;
    integer reset_slot;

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

    generate
        for (genvar slot = 0; slot < RCV_SLOTS; slot = slot + 1) begin : g_slot_allocated
            assign slot_allocated[slot] = slot_state[slot] != SLOT_FREE;
        end
    endgenerate

    initial begin
        if (RCV_SLOTS < 2 || (RCV_SLOTS & (RCV_SLOTS - 1)) != 0) begin
            $error("RCV_SLOTS must be a power of two and at least 2");
        end
        if (RCV_SLOTS > 65536) begin
            $error("RCV_SLOTS must not exceed 65536");
        end
        if (ACK_DEPTH < 2 || (ACK_DEPTH & (ACK_DEPTH - 1)) != 0) begin
            $error("ACK_DEPTH must be a power of two and at least 2");
        end
        if (PENDING_DEPTH < 2 || (PENDING_DEPTH & (PENDING_DEPTH - 1)) != 0) begin
            $error("PENDING_DEPTH must be a power of two and at least 2");
        end
        if (MAX_PAYLOAD_BYTES < 1 || MAX_PAYLOAD_BYTES > 65535) begin
            $error("MAX_PAYLOAD_BYTES must be in the range 1..65535");
        end
    end

    always_comb begin
        // Window arithmetic mirrors ikcp_parse_data with mod-2^32 compares:
        // ACK everything below rcv_nxt+rcv_wnd (old duplicates too), take
        // a slot only for rcv_nxt <= sn < rcv_nxt+rcv_wnd.
        window_end = rcv_nxt + {16'b0, cfg_rcv_wnd};
        classify_duplicate = slot_state[input_slot] != SLOT_FREE &&
                             slot_sn[input_slot] == input_sn_reg;
        classify_taken = slot_state[input_slot] != SLOT_FREE &&
                         slot_sn[input_slot] != input_sn_reg;
        classify_ack_needed = kcp_lt(input_sn_reg, window_end);
        classify_in_window = classify_ack_needed && kcp_ge(input_sn_reg, rcv_nxt);
        input_ack_needed = input_ack_needed_reg;
        input_in_window = input_in_window_reg;
        input_old = input_ack_needed && !input_in_window;
        input_outside = !input_ack_needed;
        input_oversize = input_oversize_reg;
        input_duplicate = input_duplicate_reg;
        input_conflict = input_in_window && input_taken_reg;
        input_need_slot = input_in_window && !input_duplicate;

        m_ack_valid = ack_output_valid_reg;
        ack_transfer = m_ack_valid && m_ack_ready;
        ack_occupancy = ack_alloc_ptr - ack_read_ptr;
        ack_occupancy_after_read = ack_occupancy - ack_transfer;
        ack_commit_occupancy_after_read = ack_commit_ptr - ack_read_ptr - ack_transfer;
        packet_rollback = packet_done && packet_active_reg &&
                          (packet_error || packet_fault_reg);
        ack_count = ack_occupancy;
        // Committed ACKs are what the TX aggregator may send; this count
        // snapshots the ACK datagram size in kcp_session.
        ack_committed_count = {3'b0, ack_commit_ptr - ack_read_ptr};

        // No room for this segment's ACK or pending slot: report overflow
        // so kcp_rx_core aborts the datagram instead of dropping state.
        release_ok = release_valid_reg && release_state_reg == SLOT_APP;
        // In-order delivery (the rcv_buf -> rcv_queue move): only the slot
        // at rcv_nxt with a matching full-SN tag, and only while delivered
        // slots still leave advertised-window credit. Delivery pauses
        // while another segment is classified/allocated (it may be the
        // next in-order one).
        m_seg_valid = delivery_pending_reg && delivery_state_reg == SLOT_READY &&
                      m_seg_sn == rcv_nxt && queued_count < cfg_rcv_wnd &&
                      state_reg != STATE_CLASSIFY && state_reg != STATE_EXECUTE;
        delivery_hold = m_seg_valid && !m_seg_ready;
        capture_input = state_reg == STATE_IDLE && s_seg_valid &&
                        !payload_active_reg && !packet_done && !cfg_rcv_nxt_valid &&
                        !delivery_hold;
        // Acceptance defers one cycle when the target slot frees on this
        // same edge (registered release completing below), so the FREE
        // write never collides with the new segment's PENDING write.
        s_seg_ready = state_reg == STATE_EXECUTE &&
                      !packet_done && !cfg_rcv_nxt_valid &&
                      !(release_ok && release_slot_reg == input_slot) &&
                      !input_ack_blocked && !input_pending_blocked;
        s_seg_overflow = state_reg == STATE_EXECUTE && s_seg_valid &&
                         !cfg_rcv_nxt_valid &&
                         (input_ack_blocked || input_pending_blocked);
        seg_transfer = s_seg_valid && s_seg_ready;
        allocate_slot = seg_transfer && input_need_slot &&
                        !input_conflict && !input_oversize;

        payload_bytes = keep_byte_count(s_payload_axis_tkeep);
        payload_keep_valid = (s_payload_axis_tkeep != 0) &&
                             ((s_payload_axis_tkeep & (s_payload_axis_tkeep + 1'b1)) == 0);
        payload_expected_last = payload_remaining_reg[31:4] == 0 && payload_remaining_reg[3:0] <= 8;
        if (|payload_remaining_reg[31:3]) begin
            payload_expected_bytes = 8;
        end else begin
            payload_expected_bytes = payload_remaining_reg[3:0];
        end
        payload_bad = !payload_keep_valid ||
                      payload_bytes != payload_expected_bytes ||
                      s_payload_axis_tlast != payload_expected_last;

        payload_write_int = s_payload_axis_tvalid && state_reg == STATE_IDLE &&
                            payload_active_reg && payload_store_reg;
        payload_write_ready_int = !m_payload_write || m_payload_write_ready;
        s_payload_axis_tready = state_reg == STATE_IDLE && payload_active_reg &&
                                (!payload_store_reg || payload_bad || payload_write_ready_int);
        payload_transfer = s_payload_axis_tvalid && s_payload_axis_tready;
        // Only newly allocated slots are written. Format faults roll back the
        // whole datagram, so payload_bad stays out of the RAM arbitration path.

        ack_prefetch = ack_commit_ptr != ack_prefetch_ptr &&
                       (!ack_output_valid_reg || ack_transfer);

        // Commit/abort scan: apply one pending slot per cycle after the final
        // RAM write is accepted, prefetching the next list entry.
        rollback_slot = state_reg == STATE_ABORT && pending_count != 0 &&
                        payload_write_ready_int;
        cleanup_advance = (state_reg == STATE_COMMIT || state_reg == STATE_ABORT) &&
                          pending_count != 0 && payload_write_ready_int;
        pending_read_address = cleanup_advance ? cleanup_index + 1'b1 : cleanup_index;
        cleanup_slot = cleanup_slot_reg;

        // Advertised window = configured minus delivered-not-released
        // (ikcp_wnd_unused).
        if (queued_count >= cfg_rcv_wnd) begin
            rcv_wnd = 0;
        end else begin
            rcv_wnd = cfg_rcv_wnd - queued_count;
        end

        packet_ready = state_reg == STATE_IDLE && !payload_active_reg;
        packet_fault = packet_fault_reg;
        config_ready = state_reg == STATE_IDLE && !packet_active_reg &&
                       !payload_active_reg && slot_count == 0 &&
                       pending_count == 0 && queued_count == 0 &&
                       ack_alloc_ptr == ack_read_ptr;
        busy = state_reg != STATE_IDLE || packet_active_reg || payload_active_reg ||
               m_payload_write || ack_alloc_ptr != ack_read_ptr;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            m_payload_write <= 1'b0;
            m_payload_slot <= 0;
            m_payload_offset <= 0;
            m_payload_data <= 0;
            m_payload_keep <= 0;
            m_payload_last <= 1'b0;
        end else if (payload_write_ready_int) begin
            m_payload_write <= payload_write_int && (!payload_bad || m_payload_write_ready);
            if (payload_write_int) begin
                m_payload_slot <= payload_slot_reg;
                m_payload_offset <= payload_offset_reg;
                m_payload_data <= s_payload_axis_tdata;
                m_payload_keep <= s_payload_axis_tkeep;
                m_payload_last <= s_payload_axis_tlast;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            input_frg_reg <= 0;
            input_ts_reg <= 0;
            input_sn_reg <= 0;
            input_len_reg <= 0;
            input_oversize_reg <= 1'b0;
            input_slot <= 0;
            input_duplicate_reg <= 1'b0;
            input_taken_reg <= 1'b0;
            input_ack_needed_reg <= 1'b0;
            input_in_window_reg <= 1'b0;
            input_ack_blocked <= 1'b0;
            input_pending_blocked <= 1'b0;
            release_valid_reg <= 1'b0;
            release_slot_reg <= 0;
            release_state_reg <= SLOT_FREE;
            delivery_pending_reg <= 1'b0;
            delivery_state_reg <= SLOT_FREE;
            m_seg_slot <= 0;
            m_seg_sn <= 0;
            m_seg_frg <= 0;
            m_seg_len <= 0;
            cleanup_index <= 0;
            cleanup_slot_reg <= 0;
            packet_active_reg <= 1'b0;
            packet_fault_reg <= 1'b0;
            ack_alloc_ptr <= 0;
            ack_commit_ptr <= 0;
            ack_read_ptr <= 0;
            ack_prefetch_ptr <= 0;
            ack_output_valid_reg <= 1'b0;
            m_ack_sn <= 0;
            m_ack_ts <= 0;
            payload_active_reg <= 1'b0;
            payload_store_reg <= 1'b0;
            payload_remaining_reg <= 0;
            payload_slot_reg <= 0;
            payload_offset_reg <= 0;
            rcv_nxt <= 0;
            queued_count <= 0;
            slot_count <= 0;
            pending_count <= 0;
            error_valid <= 1'b0;
            error_code <= 0;
            stat_duplicate_count <= 0;
            stat_old_count <= 0;
            stat_outside_count <= 0;
            stat_commit_count <= 0;
            stat_abort_count <= 0;
            stat_error_count <= 0;
            for (reset_slot = 0; reset_slot < RCV_SLOTS; reset_slot = reset_slot + 1) begin
                slot_state[reset_slot] <= SLOT_FREE;
            end
        end else begin
            error_valid <= 1'b0;
            error_code <= 0;
            cleanup_slot_reg <= pending_slots[pending_read_address];
            // The release handshake is registered, but its state snapshot
            // is bypassed by every same-cycle update (allocation, commit
            // and abort scans, delivery, a release completing now) so it
            // observes the slot state as it will be after this edge.
            release_valid_reg <= release_valid;
            if (release_valid) begin
                release_slot_reg <= release_slot;
                release_state_reg <= slot_state[release_slot];
                if (allocate_slot && release_slot == input_slot) begin
                    release_state_reg <= SLOT_PENDING;
                end
                if (state_reg == STATE_COMMIT && pending_count != 0 &&
                    release_slot == cleanup_slot) begin
                    release_state_reg <= SLOT_READY;
                end
                if (state_reg == STATE_ABORT && pending_count != 0 &&
                    release_slot == cleanup_slot) begin
                    release_state_reg <= SLOT_FREE;
                end
                if (m_seg_valid && m_seg_ready && release_slot == m_seg_slot) begin
                    release_state_reg <= SLOT_APP;
                end
                if (release_ok && release_slot == release_slot_reg) begin
                    release_state_reg <= SLOT_FREE;
                end
            end

            // Delivery metadata re-snapshots the slot at rcv_nxt every
            // cycle (frozen while backpressured) so it tracks the slot
            // reaching READY through the commit scan.
            if (!delivery_hold) begin
                delivery_pending_reg <= 1'b1;
                delivery_state_reg <= slot_state[rcv_nxt[SLOT_W-1:0]];
                m_seg_slot <= rcv_nxt[SLOT_W-1:0];
                m_seg_sn <= slot_sn[rcv_nxt[SLOT_W-1:0]];
                m_seg_frg <= slot_frg[rcv_nxt[SLOT_W-1:0]];
                m_seg_len <= slot_len[rcv_nxt[SLOT_W-1:0]];
            end

            if (cfg_rcv_nxt_valid && config_ready) begin
                rcv_nxt <= cfg_rcv_nxt;
            end

            if (ack_prefetch) begin
                m_ack_sn <= ack_sn_mem[ack_prefetch_ptr[ACK_W-2:0]];
                m_ack_ts <= ack_ts_mem[ack_prefetch_ptr[ACK_W-2:0]];
                ack_prefetch_ptr <= ack_prefetch_ptr + 1'b1;
                ack_output_valid_reg <= 1'b1;
            end else if (ack_transfer) begin
                ack_output_valid_reg <= 1'b0;
            end

            if (ack_transfer) begin
                ack_read_ptr <= ack_read_ptr + 1'b1;
            end

            if (capture_input) begin
                input_frg_reg <= s_seg_frg;
                input_ts_reg <= s_seg_ts;
                input_sn_reg <= s_seg_sn;
                input_len_reg <= s_seg_len;
                input_oversize_reg <= s_seg_len > MAX_PAYLOAD_BYTES;
                input_slot <= s_seg_sn[SLOT_W-1:0];
                state_reg <= STATE_CLASSIFY;
            end

            if (state_reg == STATE_CLASSIFY) begin
                if (cfg_rcv_nxt_valid) begin
                    // A rcv_nxt load request preempts segment processing.
                    state_reg <= STATE_IDLE;
                end else begin
                    // A release completing this cycle on the same slot
                    // makes it look free (duplicate/taken cleared).
                    if (packet_rollback) begin
                        input_ack_blocked <= classify_ack_needed &&
                                             ack_commit_occupancy_after_read >= ACK_DEPTH;
                    end else begin
                        input_ack_blocked <= classify_ack_needed &&
                                             ack_occupancy_after_read >= ACK_DEPTH;
                    end
                    input_pending_blocked <= classify_in_window &&
                        (!classify_duplicate || (release_ok && release_slot_reg == input_slot)) &&
                        (!classify_taken || (release_ok && release_slot_reg == input_slot)) &&
                        !input_oversize_reg && pending_count == PENDING_DEPTH;
                    input_ack_needed_reg <= classify_ack_needed;
                    input_in_window_reg <= classify_in_window;
                    input_duplicate_reg <= classify_duplicate &&
                                           !(release_ok && release_slot_reg == input_slot);
                    input_taken_reg <= classify_taken &&
                                       !(release_ok && release_slot_reg == input_slot);
                    state_reg <= STATE_EXECUTE;
                end
            end

            if (state_reg == STATE_EXECUTE && release_ok &&
                release_slot_reg == input_slot) begin
                input_duplicate_reg <= 1'b0;
                input_taken_reg <= 1'b0;
            end

            if (state_reg == STATE_EXECUTE &&
                ((!s_seg_valid && (input_ack_blocked ||
                                   (input_in_window && pending_count == PENDING_DEPTH))) ||
                 cfg_rcv_nxt_valid)) begin
                state_reg <= STATE_IDLE;
            end

            // Apply the EXECUTE decision: register the ACK (all sn below
            // the window end, duplicates included), take the slot, count
            // old/outside/duplicate cases, and fault the datagram on slot
            // conflicts or oversized lengths.
            if (seg_transfer) begin
                state_reg <= STATE_IDLE;
                packet_active_reg <= 1'b1;
                if (input_old) begin
                    stat_old_count <= stat_old_count + 1'b1;
                    stat_duplicate_count <= stat_duplicate_count + 1'b1;
                end
                if (input_outside) begin
                    stat_outside_count <= stat_outside_count + 1'b1;
                end
                if (input_in_window && input_duplicate) begin
                    stat_duplicate_count <= stat_duplicate_count + 1'b1;
                end

                if (input_ack_needed) begin
                    ack_sn_mem[ack_alloc_ptr[ACK_W-2:0]] <= input_sn_reg;
                    ack_ts_mem[ack_alloc_ptr[ACK_W-2:0]] <= input_ts_reg;
                    ack_alloc_ptr <= ack_alloc_ptr + 1'b1;
                end

                if (allocate_slot) begin
                    slot_state[input_slot] <= SLOT_PENDING;
                    slot_sn[input_slot] <= input_sn_reg;
                    slot_frg[input_slot] <= input_frg_reg;
                    slot_len[input_slot] <= input_len_reg[15:0];
                    pending_slots[pending_count[PENDING_W-1:0]] <= input_slot;
                    pending_count <= pending_count + 1'b1;
                end

                if (input_conflict) begin
                    packet_fault_reg <= 1'b1;
                    error_valid <= 1'b1;
                    error_code <= ERROR_SLOT;
                end else if (input_oversize) begin
                    packet_fault_reg <= 1'b1;
                    error_valid <= 1'b1;
                    error_code <= ERROR_LENGTH;
                end

                // Nonzero length starts the payload stream; beats only
                // reach RAM when the slot was actually allocated.
                if (input_len_reg != 0) begin
                    payload_active_reg <= 1'b1;
                    payload_store_reg <= allocate_slot;
                    payload_remaining_reg <= input_len_reg;
                    payload_slot_reg <= input_slot;
                    payload_offset_reg <= 0;
                end else begin
                    payload_active_reg <= 1'b0;
                    payload_store_reg <= 1'b0;
                end
            end

            if (payload_transfer) begin
                if (payload_bad) begin
                    packet_fault_reg <= 1'b1;
                    payload_active_reg <= 1'b0;
                    payload_store_reg <= 1'b0;
                    error_valid <= 1'b1;
                    error_code <= ERROR_PAYLOAD;
                end else begin
                    if (s_payload_axis_tlast) begin
                        payload_active_reg <= 1'b0;
                        payload_store_reg <= 1'b0;
                    end else begin
                        payload_remaining_reg <= payload_remaining_reg - payload_bytes;
                        payload_offset_reg <= payload_offset_reg + payload_bytes;
                    end
                end
            end

            // Datagram completion: publish (commit) or rewind (abort) the
            // temporary ACKs, then walk the pending slots to READY or
            // FREE. A payload fault latched mid-datagram counts as error.
            if (packet_done && packet_active_reg) begin
                packet_active_reg <= 1'b0;
                packet_fault_reg <= 1'b0;
                payload_active_reg <= 1'b0;
                payload_store_reg <= 1'b0;
                cleanup_index <= 0;
                if (packet_error || packet_fault_reg) begin
                    stat_abort_count <= stat_abort_count + 1'b1;
                    ack_alloc_ptr <= ack_commit_ptr;
                    if (pending_count != 0) begin
                        state_reg <= STATE_ABORT;
                    end
                end else begin
                    stat_commit_count <= stat_commit_count + 1'b1;
                    ack_commit_ptr <= ack_alloc_ptr;
                    if (pending_count != 0) begin
                        state_reg <= STATE_COMMIT;
                    end
                end
            end

            if (state_reg == STATE_COMMIT && cleanup_advance) begin
                slot_state[cleanup_slot] <= SLOT_READY;
                if (cleanup_index + 1'b1 == pending_count) begin
                    cleanup_index <= 0;
                    pending_count <= 0;
                    state_reg <= STATE_IDLE;
                end else begin
                    cleanup_index <= cleanup_index + 1'b1;
                end
            end

            if (state_reg == STATE_ABORT && rollback_slot) begin
                slot_state[cleanup_slot] <= SLOT_FREE;
                if (cleanup_index + 1'b1 == pending_count) begin
                    cleanup_index <= 0;
                    pending_count <= 0;
                    state_reg <= STATE_IDLE;
                end else begin
                    cleanup_index <= cleanup_index + 1'b1;
                end
            end

            // Delivery accepted: slot becomes APP and rcv_nxt advances;
            // the contiguous move stops at the first hole via m_seg_valid.
            if (m_seg_valid && m_seg_ready) begin
                slot_state[m_seg_slot] <= SLOT_APP;
                rcv_nxt <= rcv_nxt + 1'b1;
            end

            if (release_valid_reg && !release_ok) begin
                error_valid <= 1'b1;
                error_code <= ERROR_RELEASE;
                stat_error_count <= stat_error_count + 1'b1;
            end
            if (release_ok) begin
                slot_state[release_slot_reg] <= SLOT_FREE;
            end

            case ({seg_transfer && (input_conflict || input_oversize),
                   payload_transfer && payload_bad,
                   release_valid_reg && !release_ok})
                3'b001, 3'b010, 3'b100: stat_error_count <= stat_error_count + 1'b1;
                3'b011, 3'b101, 3'b110: stat_error_count <= stat_error_count + 2'd2;
                3'b111: stat_error_count <= stat_error_count + 2'd3;
                default: stat_error_count <= stat_error_count;
            endcase

            case ({allocate_slot, rollback_slot, release_ok})
                3'b100: slot_count <= slot_count + 1'b1;
                3'b010, 3'b001: slot_count <= slot_count - 1'b1;
                3'b011: slot_count <= slot_count - 2'd2;
                default: slot_count <= slot_count;
            endcase

            case ({m_seg_valid && m_seg_ready, release_ok})
                2'b10: queued_count <= queued_count + 1'b1;
                2'b01: queued_count <= queued_count - 1'b1;
                default: queued_count <= queued_count;
            endcase
        end
    end
endmodule

`default_nettype wire
