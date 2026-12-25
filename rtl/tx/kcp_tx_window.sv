`timescale 1ns / 1ps
`default_nettype none

// Send-window and retransmission engine for the TX datapath, the hardware
// counterpart of the snd_buf bookkeeping in ikcp.c (ikcp_flush and the
// ikcp_parse_ack / una / fastack helpers). Segments are admitted from the
// selected application frontend while window credit lasts (min(snd_wnd,
// rmt_wnd, cwnd) in
// normal mode), tagged with their full SN in a slot indexed by the SN low
// bits, and their payloads stream into the external TX payload RAM. A
// rotating scanner over [snd_una, snd_nxt) issues first sends, RTO timeouts
// and fast resends -- the per-segment part of the ikcp_flush loop -- and each
// latched scan decision is re-validated against the slot tag just before
// dispatch so a segment ACKed in the meantime is never resent. ACK/UNA events
// retire slots with wrap-safe comparisons, and normal-mode cwnd growth and
// loss backoff follow the ikcp_input / ikcp_flush ssthresh policies, with the
// congestion-avoidance increment computed by a multi-cycle iterative divider.
module kcp_tx_window #(
    // Slot count must be a power of two: slots are indexed by the SN low bits
    // and each slot carries the full SN as its tag.
    parameter int unsigned SND_SLOTS = 1024,
    // Per-slot payload capacity in bytes; also used as MSS by the cwnd math.
    parameter int unsigned MAX_PAYLOAD_BYTES = 1376
) (
    input  wire logic         clk,
    input  wire logic         rst,
    // Free-running ms time; deadlines compare against it via kcp_ge/kcp_lt.
    input  wire logic [31:0]  current_ms,
    // Current RTO estimate from the RTT estimator (rx_rto in ikcp.c).
    input  wire logic [31:0]  rx_rto,
    // Retransmission config, same intent as the matching ikcp.c fields
    // (fastresend=0 disables fast resends).
    input  wire logic [15:0]  cfg_snd_wnd,
    input  wire logic         cfg_nocwnd,
    input  wire logic [1:0]   cfg_nodelay,
    input  wire logic [31:0]  cfg_fastresend,
    input  wire logic [31:0]  cfg_fastlimit,
    input  wire logic [31:0]  cfg_dead_link,
    input  wire logic         session_resume,
    input  wire logic [31:0]  rx_nxt,
    input  wire logic [15:0]  rx_wnd,

    input  wire logic         s_seg_valid,
    output logic              s_seg_ready,
    input  wire logic [7:0]   s_seg_frg,
    input  wire logic [31:0]  s_seg_len,
    input  wire logic [63:0]  s_payload_axis_tdata,
    input  wire logic [7:0]   s_payload_axis_tkeep,
    input  wire logic         s_payload_axis_tvalid,
    output logic              s_payload_axis_tready,
    input  wire logic         s_payload_axis_tlast,
    input  wire logic         payload_abort,

    output logic              m_payload_write,
    output logic [$clog2(SND_SLOTS)-1:0] m_payload_slot,
    output logic [15:0]       m_payload_offset,
    output logic [63:0]       m_payload_data,
    output logic [7:0]        m_payload_keep,
    output logic              m_payload_last,
    input  wire logic         m_payload_write_ready,

    // Control event from RX dispatch, in original segment order; every valid
    // input carries una/wnd, ACKs additionally carry sn/ts.
    input  wire logic         input_valid,
    input  wire logic [7:0]   input_cmd,
    input  wire logic [31:0]  input_sn,
    input  wire logic [31:0]  input_ts,
    input  wire logic [31:0]  input_una,
    input  wire logic [15:0]  input_wnd,
    output logic              input_ready,
    input  wire logic         packet_done,
    output logic              packet_ready,

    // Transmit request to the segment encoder (one active + one queued).
    // Reason: 0 = first send / resume replay, 1 = RTO timeout, 2 = fast resend.
    output logic              m_req_valid,
    input  wire logic         m_req_ready,
    output logic [31:0]       m_req_sn,
    output logic [7:0]        m_req_frg,
    output logic [31:0]       m_req_len,
    output logic [$clog2(SND_SLOTS)-1:0] m_req_slot,
    output logic [31:0]       m_req_ts,
    output logic [31:0]       m_req_una,
    output logic [15:0]       m_req_wnd,
    output logic [1:0]        m_req_reason,
    // Consumed with m_req_valid/m_req_ready, but suppresses encoder startup.
    // This lets an ACKed queued request retire without violating valid stability.
    output logic              m_req_cancel,
    // request_done: segment's last beat left the encoder (slot release
    // point). request_start: first beat accepted on the wire -- the snapshot
    // point that refreshes ts/xmit/rto/resendts and statistics.
    input  wire logic         request_done,
    input  wire logic [31:0]  request_done_sn,
    input  wire logic         request_start,
    output logic [31:0]       active_req_sn,
    output logic [31:0]       active_req_len,

    output logic [31:0]       snd_una,
    output logic [31:0]       snd_nxt,
    output logic [15:0]       rmt_wnd,
    output logic [31:0]       cwnd,
    output logic [31:0]       ssthresh,
    output logic [31:0]       inflight_count,
    output logic [SND_SLOTS-1:0] slot_valid_vector,
    output logic              dead_link,
    output logic              error_sticky,
    output logic              busy,
    output logic              reconnect_ready,
    output logic [31:0]       stat_ack_count,
    output logic [31:0]       stat_timeout_count,
    output logic [31:0]       stat_fast_count
);
    import kcp_pkg::*;

    // Slot address width; MSS feeds the congestion-avoidance increment math.
    localparam int unsigned SLOT_W = $clog2(SND_SLOTS);
    localparam int unsigned RELEASE_GROUPS = (SND_SLOTS + 7) / 8;
    localparam logic [31:0] MSS_VALUE = MAX_PAYLOAD_BYTES;
    localparam logic [31:0] MSS_SQUARED = MSS_VALUE * MSS_VALUE;
    // STATE_UNA / STATE_ACK retire slots one per cycle; STATE_FAST is the
    // conservative fastack counting sweep of ikcp_parse_fastack.
    localparam logic [1:0] STATE_IDLE = 2'd0;
    localparam logic [1:0] STATE_UNA = 2'd1;
    localparam logic [1:0] STATE_ACK = 2'd2;
    localparam logic [1:0] STATE_FAST = 2'd3;
    // Congestion-avoidance divider: one restore-division bit per cycle for
    // the (mss*mss)/incr and ceil(incr/mss) steps (ikcp_input CA branch).
    localparam logic [2:0] CA_IDLE = 3'd0;
    localparam logic [2:0] CA_DIV_SQUARE = 3'd1;
    localparam logic [2:0] CA_EVALUATE = 3'd2;
    localparam logic [2:0] CA_DIV_CEIL = 3'd3;
    localparam logic [2:0] CA_COMMIT = 3'd4;

    logic [1:0] state_reg;
    // Per-segment metadata indexed by SN low bits; slot_sn is the full SN
    // tag. valid = outstanding, ready = payload fully written, busy = its
    // request active/queued at the encoder or its writeback pending,
    // acked = ACKed while busy (freed at completion). ts/resendts/rto/fastack/xmit mirror the ikcp.c snd_buf
    // entry fields.
    logic slot_valid [0:SND_SLOTS-1];
    logic slot_ready [0:SND_SLOTS-1];
    wire logic slot_encoder_busy [0:SND_SLOTS-1];
    wire logic slot_release_busy [0:SND_SLOTS-1];
    wire logic slot_busy [0:SND_SLOTS-1];
    logic slot_acked [0:SND_SLOTS-1];
    logic [SND_SLOTS-1:0] slot_encoder_busy_reg;
    logic [31:0] slot_sn [0:SND_SLOTS-1];
    logic [7:0] slot_frg [0:SND_SLOTS-1];
    logic [31:0] slot_len [0:SND_SLOTS-1];
    (* ram_style = "distributed" *) logic [31:0] slot_ts [0:SND_SLOTS-1];
    (* ram_style = "distributed" *) logic [31:0] slot_resendts [0:SND_SLOTS-1];
    (* ram_style = "distributed" *) logic [31:0] slot_rto [0:SND_SLOTS-1];
    (* ram_style = "distributed" *) logic [31:0] slot_fastack [0:SND_SLOTS-1];
    (* ram_style = "distributed" *) logic [31:0] slot_xmit [0:SND_SLOTS-1];

    // Payload ingest to RAM: active while a segment's beats stream in.
    logic payload_active_reg;
    logic [15:0] payload_remaining_reg;
    logic [63:0] payload_fifo_data [0:2];
    logic [7:0] payload_fifo_keep [0:2];
    logic payload_fifo_last [0:2];
    logic [1:0] payload_fifo_write_ptr;
    logic [1:0] payload_fifo_read_ptr;
    logic [1:0] payload_fifo_count;
    logic payload_fifo_push;
    logic payload_fifo_pop;
    logic payload_fifo_output_last;
    logic payload_complete_pending_reg;
    logic [SLOT_W-1:0] payload_complete_slot_reg;
    logic [SND_SLOTS-1:0] direct_release_mask_reg;
    logic [SND_SLOTS-1:0] protocol_release_mask_reg;
    logic [7:0] direct_release_busy_group_reg [0:RELEASE_GROUPS-1];
    logic [7:0] protocol_release_busy_group_reg [0:RELEASE_GROUPS-1];
    logic retire_release_pending_reg;
    logic [SLOT_W-1:0] protocol_release_slot;
    logic [2:0] direct_release_lane;
    logic [2:0] protocol_release_lane;
    logic direct_release_start;
    logic head_release_start;
    logic una_release_start;
    logic ack_release_start;
    logic protocol_release_start;
    // Local one-hot writeback isolates slot retirement from wide busy lookups.
    logic scan_payload_ready;
    // STATE_UNA target: retire every slot below this UNA first, then process
    // the ACK of the same input event (ack_pending_*).
    logic [31:0] una_target_reg;
    logic ack_pending_reg;
    logic [31:0] ack_pending_sn_reg;
    logic ack_flag_valid_reg;
    logic [SLOT_W-1:0] ack_flag_slot_reg;
    // Max ACK sn/ts of the last datagram (ikcp_input maxack/latest_ts); the
    // STATE_FAST sweep bumps fastack on older slots whose ts <= ack ts.
    logic fast_candidate_reg;
    logic [31:0] fast_maxack_reg;
    logic [31:0] fast_ts_reg;
    logic [31:0] fast_scan_sn_reg;
    // Rotating scanner cursor over [snd_una, snd_nxt); wraps to snd_una.
    logic [31:0] scan_sn_reg;
    // Request currently driving the segment encoder (reason/resume sideband).
    logic request_active_reg;
    logic m_req_cancel_reg;
    logic done_pending_reg;
    logic [SLOT_W-1:0] done_pending_slot_reg;
    logic [SND_SLOTS-1:0] done_pending_mask_reg;
    logic done_pending_retire_reg;
    logic cancel_pending_reg;
    logic [SLOT_W-1:0] cancel_pending_slot_reg;
    logic [SND_SLOTS-1:0] cancel_pending_mask_reg;
    logic cancel_pending_retire_reg;
    logic [1:0] active_req_reason_reg;
    logic active_req_resume_reg;
    logic m_req_resume_reg;
    // Resume flag carried with a scan snapshot into the queued request.
    logic scan_decision_resume_reg;
    // Writeback snapshot latched at the request's first accepted wire beat
    // (request_start), applied to the slot on the following cycle.
    logic start_resume_reg;
    // RESUME reconnect replay: rescan every unacked slot once, to snd_nxt.
    logic resume_reg;
    logic session_resume_reg;
    logic [31:0] resume_end_reg;
    // Session-sticky error latched from payload_abort.
    logic fatal_reg;

    logic [SLOT_W-1:0] alloc_slot;
    logic [SLOT_W-1:0] input_slot;
    logic [SLOT_W-1:0] head_slot;
    logic [SLOT_W-1:0] scan_slot;
    logic [SLOT_W-1:0] done_slot;
    logic [SLOT_W-1:0] active_slot;
    logic [31:0] base_window;
    logic [31:0] effective_window;
    logic [15:0] window_cfg_snd_wnd_reg;
    logic window_cfg_nocwnd_reg;
    logic admit_pending_reg;
    logic alloc_slot_free_reg;
    logic admit_zero_reg;
    logic [SLOT_W-1:0] admit_slot_reg;
    logic [31:0] admit_sn_reg;
    logic [7:0] admit_frg_reg;
    logic [31:0] admit_len_reg;
    logic [31:0] admit_timestamp_reg;
    logic [31:0] admit_rx_rto_reg;
    logic [15:0] window_rmt_wnd_reg;
    logic [31:0] window_cwnd_reg;
    logic [31:0] window_effective_reg;
    logic signed [32:0] window_credit_reg;
    logic window_change;
    logic window_reload;
    logic [1:0] window_reload_delay_reg;
    logic window_available;
    logic una_advance;
    logic segment_accept;
    logic [31:0] incr;
    logic [31:0] packet_prev_una_reg;
    logic packet_ack_growth;
    logic ca_start;
    logic [31:0] ack_cwnd_next;
    logic [31:0] ack_incr_next;
    logic [31:0] ack_cwnd_next_reg;
    logic [31:0] ack_incr_next_reg;
    logic [31:0] ack_cwnd_base_reg;
    logic [31:0] ack_incr_base_reg;
    logic [31:0] ack_cwnd_plus_reg;
    logic [31:0] ack_incr_plus_reg;
    logic [15:0] ack_rmt_wnd_base_reg;
    logic [31:0] ack_rmt_incr_reg;
    logic ack_remote_limited_reg;
    logic ack_slow_start_reg;
    logic ack_ca_mode_reg;
    logic [31:0] ack_ssthresh_reg;
    logic ack_precompute_ready;
    logic ack_precompute_valid_reg;
    logic [2:0] ca_state_reg;
    logic [5:0] ca_count_reg;
    logic [31:0] ca_cwnd_reg;
    logic [15:0] ca_rmt_wnd_reg;
    logic [31:0] ca_incr_base_reg;
    logic [31:0] ca_incr_result_reg;
    logic [31:0] ca_cwnd_limit_reg;
    logic [31:0] ca_dividend_reg;
    logic [31:0] ca_divisor_reg;
    logic [31:0] ca_quotient_reg;
    logic [32:0] ca_remainder_reg;
    logic [32:0] ca_remainder_shift;
    logic [32:0] ca_remainder_next;
    logic [31:0] ca_quotient_next;
    logic [31:0] ca_commit_cwnd_next;
    logic [31:0] ca_commit_incr_next;
    logic retrans_round_active_reg;
    logic retrans_round_fast_pending_reg;
    logic retrans_round_boundary_reg;
    logic retrans_round_prior_ca_reg;
    logic retrans_round_change_reg;
    logic retrans_round_lost_reg;
    logic retrans_round_wrapped_reg;
    logic retrans_round_pending_wrapped_reg;
    logic retrans_round_pending_end_reg;
    logic retrans_round_start_event;
    logic retrans_round_start_reg;
    logic [31:0] retrans_round_origin_reg;
    logic [31:0] retrans_round_prior_cwnd_reg;
    logic [31:0] retrans_round_resent_reg;
    logic [31:0] retrans_round_fast_ssthresh_reg;
    logic [31:0] retrans_round_fast_cwnd_reg;
    logic [31:0] retrans_round_fast_incr_reg;
    logic [31:0] retrans_round_prior_cwnd;
    logic retrans_round_drained;
    logic retrans_round_commit;
    logic [31:0] fast_ssthresh_next;
    logic [31:0] fast_cwnd_next;
    logic [31:0] fast_incr_next;
    logic [31:0] timeout_ssthresh_next;
    logic retire_head_comb;
    logic retire_head_reg;
    logic retire_pending;
    logic input_transfer;
    logic input_ack_range;
    logic input_ack_event;
    logic ack_now;
    logic [31:0] una_clamped;
    logic scan_in_range;
    logic scan_match;
    logic [31:0] resend_threshold;
    logic scan_timeout;
    logic scan_fast;
    logic scan_send;
    logic scan_candidate_eligible;
    logic [1:0] scan_reason;
    logic scan_advance;
    logic scan_wrap;
    logic retrans_round_end;
    logic scan_emit;
    logic scan_decision_valid_reg;
    logic scan_tag_match_reg;
    logic [31:0] scan_decision_sn_reg;
    logic [7:0] scan_decision_frg_reg;
    logic [31:0] scan_decision_len_reg;
    logic [SLOT_W-1:0] scan_decision_slot_reg;
    logic [31:0] scan_decision_ts_reg;
    logic [31:0] scan_decision_una_reg;
    logic [15:0] scan_decision_wnd_reg;
    logic [1:0] scan_decision_reason_reg;
    logic scan_decision_pending_valid_reg;
    logic scan_pending_tag_match_reg;
    logic [31:0] scan_pending_sn_reg;
    logic [7:0] scan_pending_frg_reg;
    logic [31:0] scan_pending_len_reg;
    logic [SLOT_W-1:0] scan_pending_slot_reg;
    logic [31:0] scan_pending_ts_reg;
    logic [31:0] scan_pending_una_reg;
    logic [15:0] scan_pending_wnd_reg;
    logic [1:0] scan_pending_reason_reg;
    logic scan_pending_resume_reg;
    logic scan_timeout_hit_reg;
    logic scan_fastack_hit_reg;
    logic scan_fastlimit_hit_reg;
    logic scan_pending_timeout_hit_reg;
    logic scan_pending_fastack_hit_reg;
    logic scan_pending_fastlimit_hit_reg;
    logic scan_decision_cancel_reg;
    logic scan_pending_cancel_reg;
    logic scan_head_cancel_event;
    logic scan_pending_cancel_event;
    logic scan_capture_cancel_event;
    logic scan_decision_pop;
    logic scan_decision_ready;
    logic scan_decision_drop;
    logic scan_revalidate;
    logic start_pending_reg;
    logic [SLOT_W-1:0] start_slot_reg;
    logic [31:0] start_sn_reg;
    logic [1:0] start_reason_reg;
    logic [1:0] start_nodelay_reg;
    logic [31:0] start_timestamp_reg;
    logic [31:0] start_rx_rto_reg;
    logic [31:0] start_slot_rto_reg;
    logic [31:0] start_xmit_reg;
    logic [31:0] start_rtomin_reg;
    logic [31:0] start_timeout_rto_reg;
    logic request_load;
    logic request_transfer;
    logic request_cancel;
    logic request_start_event;
    logic [31:0] timeout_rto;
    logic [31:0] timeout_step;
    logic [31:0] rtomin;
    logic [31:0] new_xmit;
    integer reset_index;

    generate
        if (SLOT_W >= 3) begin : g_release_lane_wide
            assign direct_release_lane = input_slot[2:0];
            assign protocol_release_lane = protocol_release_slot[2:0];
        end else begin : g_release_lane_narrow
            assign direct_release_lane = {{(3-SLOT_W){1'b0}}, input_slot};
            assign protocol_release_lane = {{(3-SLOT_W){1'b0}}, protocol_release_slot};
        end
        for (genvar slot = 0; slot < SND_SLOTS; slot = slot + 1) begin : g_slot_valid_vector
            assign slot_valid_vector[slot] = slot_valid[slot];
            assign slot_encoder_busy[slot] = slot_encoder_busy_reg[slot];
            assign slot_release_busy[slot] = slot_encoder_busy_reg[slot];
            assign slot_busy[slot] = slot_encoder_busy[slot] || direct_release_mask_reg[slot] ||
                                     protocol_release_mask_reg[slot] || done_pending_mask_reg[slot] ||
                                     cancel_pending_mask_reg[slot];
        end
    endgenerate

    function automatic logic scan_cancel_event(
        input logic [31:0] sn,
        input logic [SLOT_W-1:0] slot
    );
        begin
            scan_cancel_event = (input_transfer && input_cmd == KCP_CMD_ACK && input_sn == sn) ||
                                (ack_flag_valid_reg && ack_flag_slot_reg == slot) ||
                                (input_transfer && kcp_lt(sn, input_una)) ||
                                (state_reg == STATE_UNA && una_advance && sn == snd_una) ||
                                (admit_pending_reg && admit_slot_reg == slot &&
                                 admit_sn_reg[31:SLOT_W] != sn[31:SLOT_W]);
        end
    endfunction

    always_comb begin
        // Slot addresses are SN low bits; correctness comes from the full SN
        // tags, never from the wrapped address alone.
        alloc_slot = snd_nxt[SLOT_W-1:0];
        input_slot = input_sn[SLOT_W-1:0];
        head_slot = snd_una[SLOT_W-1:0];
        scan_slot = scan_sn_reg[SLOT_W-1:0];
        done_slot = request_done_sn[SLOT_W-1:0];
        active_slot = active_req_sn[SLOT_W-1:0];
        // Send window: min(snd_wnd, rmt_wnd), further limited by cwnd in
        // normal mode (the ikcp_flush window calculation; nocwnd skips it).
        base_window = {16'b0, (cfg_snd_wnd < rmt_wnd ? cfg_snd_wnd : rmt_wnd)};
        effective_window = !cfg_nocwnd && cwnd < base_window ? cwnd : base_window;
        window_change = cfg_snd_wnd != window_cfg_snd_wnd_reg ||
                        cfg_nocwnd != window_cfg_nocwnd_reg ||
                        rmt_wnd != window_rmt_wnd_reg || cwnd != window_cwnd_reg;
        window_reload = window_change || |window_reload_delay_reg;
        // New segments need positive credit (effective window minus inflight);
        // window_reload freezes admission while a window input changed so
        // credit is recomputed from a coherent sample.
        window_available = !window_reload && window_credit_reg > 0;
        // Head slot already retired (ACKed individually): snd_una steps over
        // the hole -- the UNA-crossover part of ikcp_parse_una.
        retire_head_comb = state_reg == STATE_IDLE && !admit_pending_reg && snd_una != snd_nxt &&
                           (!slot_valid[head_slot] || slot_acked[head_slot]);
        retire_pending = retire_head_reg;
        una_advance = retire_head_reg && state_reg == STATE_IDLE;
        if (state_reg == STATE_UNA && snd_una != una_target_reg &&
            kcp_lt(snd_una, una_target_reg)) begin
            una_advance = 1'b1;
        end
        error_sticky = fatal_reg;
        busy = state_reg != STATE_IDLE || payload_active_reg || payload_fifo_count != 0 ||
               request_active_reg || m_req_valid || scan_decision_valid_reg || fatal_reg ||
               done_pending_reg || cancel_pending_reg || retire_release_pending_reg ||
               admit_pending_reg || snd_una != snd_nxt || ca_state_reg != CA_IDLE ||
               retrans_round_active_reg || resume_reg;
        reconnect_ready = state_reg == STATE_IDLE && !payload_active_reg && payload_fifo_count == 0 &&
                          !request_active_reg && !m_req_valid && !scan_decision_valid_reg &&
                          !done_pending_reg && !cancel_pending_reg && !retire_release_pending_reg &&
                          !start_pending_reg && !fatal_reg && !resume_reg && !admit_pending_reg &&
                          !fast_candidate_reg && ca_state_reg == CA_IDLE &&
                          !retrans_round_active_reg && !retire_pending && !session_resume_reg;

        // Admit a segment only with window credit and a free alloc slot.
        s_seg_ready = state_reg == STATE_IDLE && !fatal_reg && !resume_reg &&
                      !start_pending_reg && !retire_pending && !admit_zero_reg &&
                      !payload_active_reg && payload_fifo_count == 0 &&
                      window_available && alloc_slot_free_reg &&
                      !(m_req_valid && m_req_ready) &&
                      !(ack_flag_valid_reg && alloc_slot == ack_flag_slot_reg) &&
                      s_seg_len <= MAX_PAYLOAD_BYTES;
        segment_accept = s_seg_valid && s_seg_ready;
        s_payload_axis_tready = payload_active_reg && !fatal_reg && payload_fifo_count < 3;
        payload_fifo_push = s_payload_axis_tvalid && s_payload_axis_tready;
        m_payload_write = payload_fifo_count != 0 && !fatal_reg;
        case (payload_fifo_read_ptr)
            0: begin
                m_payload_data = payload_fifo_data[0];
                m_payload_keep = payload_fifo_keep[0];
                m_payload_last = payload_fifo_last[0];
            end
            1: begin
                m_payload_data = payload_fifo_data[1];
                m_payload_keep = payload_fifo_keep[1];
                m_payload_last = payload_fifo_last[1];
            end
            default: begin
                m_payload_data = payload_fifo_data[2];
                m_payload_keep = payload_fifo_keep[2];
                m_payload_last = payload_fifo_last[2];
            end
        endcase
        payload_fifo_pop = m_payload_write && m_payload_write_ready;
        payload_fifo_output_last = m_payload_last;

        input_ready = state_reg == STATE_IDLE && ca_state_reg == CA_IDLE && !resume_reg &&
                      !retire_pending && (!packet_done || input_valid);
        input_transfer = input_valid && input_ready;
        // The lower UNA bound filters old ACKs. A valid full-SN tag already
        // proves sn < snd_nxt, so that comparison need not be repeated.
        input_ack_range = input_transfer && input_cmd == KCP_CMD_ACK &&
                          kcp_ge(input_sn, snd_una);
        input_ack_event = input_ack_range &&
                          slot_valid[input_slot] && !slot_acked[input_slot] &&
                          !direct_release_mask_reg[input_slot] &&
                          slot_sn[input_slot][31:SLOT_W] == input_sn[31:SLOT_W];
        una_clamped = kcp_lt(input_una, snd_nxt) ? input_una : snd_nxt;
        // Precomputed cwnd-growth results are usable at packet_done only if
        // ssthresh has not moved since they were computed.
        ack_precompute_ready = ack_precompute_valid_reg &&
                               !window_reload && ssthresh == ack_ssthresh_reg;

        // ikcp_flush: resent = fastresend, or "never" when fastresend is 0.
        resend_threshold = cfg_fastresend == 0 ? 32'hffffffff : cfg_fastresend;
        // Fast-resend response: ssthresh = inflight/2 (>= 2), then
        // cwnd = ssthresh + resent (the change branch of ikcp_flush).
        fast_ssthresh_next = inflight_count >> 1;
        if (fast_ssthresh_next < 2) begin
            fast_ssthresh_next = 2;
        end
        fast_cwnd_next = retrans_round_fast_ssthresh_reg + retrans_round_resent_reg;
        fast_incr_next = fast_cwnd_next * MSS_VALUE;
        if (fast_cwnd_next == 0) begin
            fast_cwnd_next = 1;
            fast_incr_next = MSS_VALUE;
        end
        // Timeout backoff uses the pre-loss cwnd; if a CA step was still
        // running when the round opened, its committed cwnd is the baseline
        // (CA finishes before this round's backoff).
        retrans_round_prior_cwnd = retrans_round_prior_ca_reg ? cwnd :
                                   retrans_round_prior_cwnd_reg;
        // Timeout response: ssthresh = prior_cwnd/2 (>= 2), cwnd = 1.
        timeout_ssthresh_next = retrans_round_prior_cwnd >> 1;
        if (timeout_ssthresh_next < 2) begin
            timeout_ssthresh_next = 2;
        end
        retrans_round_drained = (!request_active_reg || active_req_reason_reg == 0) &&
                                (!m_req_valid || m_req_reason == 0) &&
                                (!scan_decision_valid_reg || scan_decision_reason_reg == 0) &&
                                (!scan_decision_pending_valid_reg || scan_pending_reason_reg == 0);
        retrans_round_commit = retrans_round_active_reg && retrans_round_boundary_reg &&
                               !retrans_round_fast_pending_reg && ca_state_reg == CA_IDLE &&
                               state_reg == STATE_IDLE && !retire_pending && retrans_round_drained;
        // Grace added to the first-send resend deadline (ikcp_flush rtomin).
        rtomin = cfg_nodelay == 0 ? rx_rto >> 3 : 0;
        // A scan hit needs a full SN tag match and complete payload. Timeout
        // and fast-resend eligibility are captured as per-snapshot hit bits;
        // a busy or ACKed candidate is discarded through the cancellation path.
        scan_in_range = kcp_ge(scan_sn_reg, snd_una) && kcp_lt(scan_sn_reg, snd_nxt);
        scan_payload_ready = slot_ready[scan_slot] ||
                             (payload_complete_pending_reg && payload_complete_slot_reg == scan_slot);
        scan_match = scan_in_range && slot_valid[scan_slot] &&
                     slot_sn[scan_slot][31:SLOT_W] == scan_sn_reg[31:SLOT_W] && scan_payload_ready;
        scan_timeout = scan_match && slot_xmit[scan_slot] != 0 &&
                       kcp_ge(current_ms, slot_resendts[scan_slot]);
        scan_fast = scan_match && slot_xmit[scan_slot] != 0 &&
                    cfg_fastresend != 0 && slot_fastack[scan_slot] >= cfg_fastresend &&
                    (slot_xmit[scan_slot] <= cfg_fastlimit || cfg_fastlimit == 0);
        scan_send = scan_match;
        scan_candidate_eligible = resume_reg || slot_xmit[scan_slot] == 0 ||
                                  scan_timeout || scan_fast;
        // Reasons share the m_req_reason encoding: 0 first send / resume,
        // 1 RTO timeout, 2 fast resend.
        if (resume_reg || slot_xmit[scan_slot] == 0) begin
            scan_reason = 0;
        end else if (scan_timeout) begin
            scan_reason = 1;
        end else begin
            scan_reason = 2;
        end
        // ACK completion is independent of PUSH output backpressure. Input
        // events and CA are complete, and retransmission updates retain their
        // explicit priority; waiting for frames can deadlock bidirectional links.
        packet_ready = state_reg == STATE_IDLE && ca_state_reg == CA_IDLE &&
                       !retire_pending && !input_valid && ack_precompute_ready;
        packet_ack_growth = packet_done && packet_ready &&
                            kcp_lt(packet_prev_una_reg, snd_una);
        ca_start = packet_ack_growth && ack_ca_mode_reg;
        // Snapshots carry their initial busy/acked state and subsequent
        // cancellation events, so a stale or in-flight segment is never resent.
        scan_revalidate = scan_decision_valid_reg && scan_tag_match_reg &&
                          !scan_decision_cancel_reg && !scan_head_cancel_event &&
                          (scan_decision_reason_reg == 0 ||
                           (scan_decision_reason_reg == 1 && scan_timeout_hit_reg) ||
                           (scan_decision_reason_reg == 2 && scan_fastack_hit_reg &&
                            scan_fastlimit_hit_reg));
        scan_head_cancel_event = scan_cancel_event(scan_decision_sn_reg, scan_decision_slot_reg);
        scan_pending_cancel_event = scan_cancel_event(scan_pending_sn_reg, scan_pending_slot_reg);
        scan_capture_cancel_event = scan_cancel_event(scan_sn_reg, scan_slot);
        scan_decision_drop = scan_decision_valid_reg && !scan_revalidate;
        request_load = state_reg == STATE_IDLE && !fatal_reg &&
                       (!m_req_valid || m_req_ready) && scan_revalidate &&
                       !scan_decision_cancel_reg && !scan_head_cancel_event &&
                       (scan_decision_reason_reg == 0 || retrans_round_active_reg);
        scan_decision_ready = !scan_decision_pending_valid_reg &&
                              (!scan_decision_valid_reg || scan_decision_drop ||
                               ((!m_req_valid || m_req_ready) &&
                                (scan_decision_reason_reg == 0 || retrans_round_active_reg) &&
                                !scan_decision_cancel_reg && !scan_head_cancel_event));
        scan_decision_pop = request_load || scan_decision_drop;
        m_req_cancel = m_req_valid && (m_req_cancel_reg || scan_cancel_event(m_req_sn, m_req_slot));
        request_cancel = m_req_cancel;
        request_transfer = m_req_valid && m_req_ready && !payload_abort;
        request_start_event = request_start && request_active_reg;

        // RTO backoff (ikcp_flush): nodelay=0 adds max(rto, rx_rto), doubling
        // when rto >= rx_rto; nodelay=1 adds rto/2; nodelay>=2 adds rx_rto/2.
        timeout_step = cfg_nodelay < 2 ? slot_rto[active_slot] : rx_rto;
        if (cfg_nodelay == 0) begin
            timeout_rto = slot_rto[active_slot] +
                          (slot_rto[active_slot] > rx_rto ? slot_rto[active_slot] : rx_rto);
        end else begin
            timeout_rto = slot_rto[active_slot] + (timeout_step >> 1);
        end
        new_xmit = active_req_resume_reg ? 32'd1 : slot_xmit[active_slot] + 1'b1;

        direct_release_start = input_ack_event && !kcp_lt(snd_una, input_una);
        protocol_release_slot = state_reg == STATE_ACK ? ack_pending_sn_reg[SLOT_W-1:0] : head_slot;
        head_release_start = retire_head_reg && state_reg == STATE_IDLE &&
                             slot_valid[head_slot] && slot_acked[head_slot] &&
                             !direct_release_mask_reg[head_slot];
        una_release_start = state_reg == STATE_UNA && snd_una != una_target_reg &&
                            kcp_lt(snd_una, una_target_reg) && slot_valid[head_slot] &&
                            !direct_release_mask_reg[head_slot];
        ack_release_start = state_reg == STATE_ACK && ack_pending_reg &&
                            slot_valid[ack_pending_sn_reg[SLOT_W-1:0]] &&
                            !direct_release_mask_reg[ack_pending_sn_reg[SLOT_W-1:0]];
        protocol_release_start = head_release_start || una_release_start || ack_release_start;
    end

    assign scan_advance = state_reg == STATE_IDLE && scan_decision_ready && !session_resume_reg;
    assign scan_wrap = !scan_in_range || scan_sn_reg + 1'b1 == snd_nxt;
    // Round boundary: the scanner reaches its origin or UNA has moved beyond it.
    assign retrans_round_end = scan_wrap ?
                               (retrans_round_active_reg ?
                                (retrans_round_origin_reg == snd_una ||
                                 kcp_lt(retrans_round_origin_reg, snd_una)) : scan_sn_reg == snd_una) :
                               (retrans_round_active_reg && retrans_round_wrapped_reg &&
                                scan_sn_reg + 1'b1 == retrans_round_origin_reg);
    assign scan_emit = scan_send && (!retrans_round_boundary_reg || resume_reg || slot_xmit[scan_slot] == 0);
    // A retransmission decision opens an aggregation round unless one runs.
    assign retrans_round_start_event = state_reg == STATE_IDLE && scan_decision_valid_reg &&
                                 scan_decision_reason_reg != 0 && !retrans_round_active_reg &&
                                 !packet_done && !input_valid && scan_revalidate;

    always_ff @(posedge clk) begin
        if (rst) begin
            retrans_round_start_reg <= 1'b0;
        end else begin
            retrans_round_start_reg <= retrans_round_start_event &&
                                       !scan_decision_cancel_reg && !scan_head_cancel_event;
        end
    end

    // One restoring-division iteration (shared by the incr increment and the
    // final ceil(incr/mss) divide) plus the precomputed slow-start result.
    always_comb begin
        ca_remainder_shift = {ca_remainder_reg[31:0], ca_dividend_reg[31]};
        ca_remainder_next = ca_remainder_shift;
        ca_quotient_next = {ca_quotient_reg[30:0], 1'b0};
        if (ca_remainder_shift >= {1'b0, ca_divisor_reg}) begin
            ca_remainder_next = ca_remainder_shift - {1'b0, ca_divisor_reg};
            ca_quotient_next[0] = 1'b1;
        end

        // UNA-advance growth precomputed one cycle ahead: slow start adds one
        // segment (cwnd++, incr += mss); CA runs through the divider instead.
        // Clamped to rmt_wnd and floored at 1, as in the ikcp_input branch.
        ack_cwnd_next = ack_cwnd_base_reg;
        ack_incr_next = ack_incr_base_reg;
        if (ack_remote_limited_reg) begin
            if (ack_slow_start_reg) begin
                ack_cwnd_next = ack_cwnd_plus_reg;
                ack_incr_next = ack_incr_plus_reg;
            end
            if (ack_cwnd_next > {16'b0, ack_rmt_wnd_base_reg}) begin
                ack_cwnd_next = {16'b0, ack_rmt_wnd_base_reg};
                ack_incr_next = ack_rmt_incr_reg;
            end
        end
        if (ack_cwnd_next == 0) begin
            ack_cwnd_next = 1;
            ack_incr_next = MSS_VALUE;
        end

        ca_commit_cwnd_next = ca_cwnd_reg;
        ca_commit_incr_next = ca_incr_result_reg;
        if (ca_cwnd_reg > {16'b0, ca_rmt_wnd_reg}) begin
            ca_commit_cwnd_next = {16'b0, ca_rmt_wnd_reg};
            ca_commit_incr_next = {16'b0, ca_rmt_wnd_reg} * MSS_VALUE;
        end
        if (ca_commit_cwnd_next == 0) begin
            ca_commit_cwnd_next = 1;
            ca_commit_incr_next = MSS_VALUE;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            cwnd <= 1;
            ssthresh <= 2;
            incr <= MSS_VALUE;
            packet_prev_una_reg <= 0;
            ca_state_reg <= CA_IDLE;
            ca_count_reg <= 0;
            ca_cwnd_reg <= 0;
            ca_rmt_wnd_reg <= 0;
            ca_incr_base_reg <= 0;
            ca_incr_result_reg <= 0;
            ca_cwnd_limit_reg <= 0;
            ca_dividend_reg <= 0;
            ca_divisor_reg <= 0;
            ca_quotient_reg <= 0;
            ca_remainder_reg <= 0;
            retrans_round_active_reg <= 1'b0;
            retrans_round_fast_pending_reg <= 1'b0;
            retrans_round_boundary_reg <= 1'b0;
            retrans_round_prior_ca_reg <= 1'b0;
            retrans_round_change_reg <= 1'b0;
            retrans_round_lost_reg <= 1'b0;
            retrans_round_wrapped_reg <= 1'b0;
            retrans_round_pending_wrapped_reg <= 1'b0;
            retrans_round_pending_end_reg <= 1'b0;
            retrans_round_origin_reg <= 0;
            retrans_round_prior_cwnd_reg <= 0;
            retrans_round_resent_reg <= 0;
            retrans_round_fast_ssthresh_reg <= 0;
            retrans_round_fast_cwnd_reg <= 0;
            retrans_round_fast_incr_reg <= 0;
        end else begin
            case (ca_state_reg)
                // Divide loops: 32 shift/subtract cycles, then either the new
                // incr (incr += (mss*mss)/incr + mss/16) or the ceil quotient.
                CA_DIV_SQUARE, CA_DIV_CEIL: begin
                    ca_dividend_reg <= {ca_dividend_reg[30:0], 1'b0};
                    ca_quotient_reg <= ca_quotient_next;
                    ca_remainder_reg <= ca_remainder_next;
                    if (ca_count_reg == 31) begin
                        ca_count_reg <= 0;
                        if (ca_state_reg == CA_DIV_SQUARE) begin
                            ca_incr_result_reg <= ca_incr_base_reg + ca_quotient_next +
                                                  (MSS_VALUE >> 4);
                            ca_state_reg <= CA_EVALUATE;
                        end else begin
                            ca_cwnd_reg <= ca_quotient_next;
                            ca_state_reg <= CA_COMMIT;
                        end
                    end else begin
                        ca_count_reg <= ca_count_reg + 1'b1;
                    end
                end
                // (cwnd+1)*mss <= incr decides whether cwnd advances at all.
                CA_EVALUATE: begin
                    if (ca_cwnd_limit_reg <= ca_incr_result_reg) begin
                        ca_dividend_reg <= ca_incr_result_reg + MSS_VALUE - 1'b1;
                        ca_divisor_reg <= MSS_VALUE;
                        ca_quotient_reg <= 0;
                        ca_remainder_reg <= 0;
                        ca_count_reg <= 0;
                        ca_state_reg <= CA_DIV_CEIL;
                    end else begin
                        ca_state_reg <= CA_COMMIT;
                    end
                end
                CA_COMMIT: begin
                    cwnd <= ca_commit_cwnd_next;
                    incr <= ca_commit_incr_next;
                    ca_state_reg <= CA_IDLE;
                end
                // Entry cycle: latch the CA operands; the ca_start override
                // below then selects CA_DIV_SQUARE (last write wins).
                default: begin
                    ca_cwnd_reg <= cwnd;
                    ca_rmt_wnd_reg <= rmt_wnd;
                    ca_incr_base_reg <= incr < MSS_VALUE ? MSS_VALUE : incr;
                    ca_cwnd_limit_reg <= (cwnd + 1'b1) * MSS_VALUE;
                    ca_dividend_reg <= MSS_SQUARED;
                    ca_divisor_reg <= incr < MSS_VALUE ? MSS_VALUE : incr;
                    ca_quotient_reg <= 0;
                    ca_remainder_reg <= 0;
                    ca_count_reg <= 0;
                    ca_state_reg <= CA_IDLE;
                end
            endcase

            // Commit the precomputed growth when the packet's last buffered
            // event completes; the una snapshot baselines the next check.
            if (packet_done && packet_ready) begin
                packet_prev_una_reg <= snd_una;
                if (packet_ack_growth) begin
                    cwnd <= ack_cwnd_next_reg;
                    incr <= ack_incr_next_reg;
                    if (ca_start) begin
                        ca_state_reg <= CA_DIV_SQUARE;
                    end
                end
            end

            // Track the sweep between rounds so a round opened mid-sweep knows
            // where its boundary lies.
            if (scan_advance && !retrans_round_active_reg) begin
                retrans_round_pending_wrapped_reg <= scan_wrap;
                retrans_round_pending_end_reg <= retrans_round_end;
            end
            if (state_reg == STATE_IDLE && !retrans_round_active_reg &&
                !scan_decision_valid_reg) begin
                retrans_round_origin_reg <= scan_sn_reg;
            end
            // Open a round: snapshot the pre-loss cwnd, the fast-resend
            // ssthresh target and the resent threshold for this whole sweep.
            if (retrans_round_start_reg && scan_decision_valid_reg &&
                !scan_decision_cancel_reg && !scan_head_cancel_event) begin
                retrans_round_active_reg <= 1'b1;
                retrans_round_fast_pending_reg <= 1'b1;
                retrans_round_fast_ssthresh_reg <= fast_ssthresh_next;
                retrans_round_prior_ca_reg <= ca_state_reg != CA_IDLE;
                retrans_round_prior_cwnd_reg <= cwnd;
                retrans_round_resent_reg <= resend_threshold;
                retrans_round_wrapped_reg <= retrans_round_pending_wrapped_reg || scan_wrap;
                retrans_round_boundary_reg <= retrans_round_pending_end_reg;
                retrans_round_change_reg <= 1'b0;
                retrans_round_lost_reg <= 1'b0;
            end
            if (retrans_round_fast_pending_reg) begin
                retrans_round_fast_pending_reg <= 1'b0;
                retrans_round_fast_cwnd_reg <= fast_cwnd_next;
                retrans_round_fast_incr_reg <= fast_incr_next;
            end
            if (scan_advance && scan_wrap && retrans_round_active_reg) begin
                retrans_round_wrapped_reg <= 1'b1;
            end
            if (scan_advance && retrans_round_end && retrans_round_active_reg) begin
                retrans_round_boundary_reg <= 1'b1;
            end
            // Attribute each retransmission to its round at its real first
            // wire beat: RTO sets lost, fast resend sets change (lost wins at
            // commit).
            if (retrans_round_active_reg && request_start_event &&
                slot_valid[active_slot] && slot_sn[active_slot][31:SLOT_W] == active_req_sn[31:SLOT_W]) begin
                if (active_req_reason_reg == 1) begin
                    retrans_round_lost_reg <= 1'b1;
                end else if (active_req_reason_reg == 2) begin
                    retrans_round_change_reg <= 1'b1;
                end
            end
            // Round commit at the drained boundary: the timeout response
            // (lost) takes priority over the fast-resend response (change).
            if (retrans_round_commit) begin
                if (retrans_round_lost_reg) begin
                    cwnd <= 1;
                    ssthresh <= timeout_ssthresh_next;
                    incr <= MSS_VALUE;
                end else if (retrans_round_change_reg) begin
                    cwnd <= retrans_round_fast_cwnd_reg;
                    ssthresh <= retrans_round_fast_ssthresh_reg;
                    incr <= retrans_round_fast_incr_reg;
                end
                retrans_round_active_reg <= 1'b0;
                retrans_round_boundary_reg <= 1'b0;
                retrans_round_wrapped_reg <= 1'b0;
                retrans_round_prior_ca_reg <= 1'b0;
                retrans_round_change_reg <= 1'b0;
                retrans_round_lost_reg <= 1'b0;
            end
        end
    end

    // One-cycle-ahead sample of the growth inputs so an ACK growth can commit
    // within the packet_done cycle; samples go stale (invalidated via
    // ack_precompute_valid_reg) when ssthresh moves or the window reloads.
    always_ff @(posedge clk) begin
        if (rst) begin
            ack_cwnd_next_reg <= 1;
            ack_incr_next_reg <= MSS_VALUE;
            ack_cwnd_base_reg <= 1;
            ack_incr_base_reg <= MSS_VALUE;
            ack_cwnd_plus_reg <= 2;
            ack_incr_plus_reg <= MSS_VALUE * 2;
            ack_rmt_wnd_base_reg <= 0;
            ack_rmt_incr_reg <= 0;
            ack_remote_limited_reg <= 1'b0;
            ack_slow_start_reg <= 1'b0;
            ack_ca_mode_reg <= 1'b0;
            ack_ssthresh_reg <= 0;
            ack_precompute_valid_reg <= 1'b0;
        end else begin
            ack_cwnd_next_reg <= ack_cwnd_next;
            ack_incr_next_reg <= ack_incr_next;
            ack_cwnd_base_reg <= cwnd;
            ack_incr_base_reg <= incr;
            ack_cwnd_plus_reg <= cwnd + 1'b1;
            ack_incr_plus_reg <= incr + MSS_VALUE;
            ack_rmt_wnd_base_reg <= rmt_wnd;
            ack_rmt_incr_reg <= {16'b0, rmt_wnd} * MSS_VALUE;
            ack_remote_limited_reg <= cwnd < {16'b0, rmt_wnd};
            ack_slow_start_reg <= cwnd < ssthresh;
            ack_ca_mode_reg <= !cfg_nocwnd &&
                               cwnd < {16'b0, rmt_wnd} && cwnd >= ssthresh;
            ack_ssthresh_reg <= ssthresh;
            if (window_reload || ssthresh != ack_ssthresh_reg) begin
                ack_precompute_valid_reg <= 1'b0;
            end else begin
                ack_precompute_valid_reg <= 1'b1;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            direct_release_mask_reg <= 0;
            protocol_release_mask_reg <= 0;
        end else begin
            direct_release_mask_reg <= 0;
            protocol_release_mask_reg <= 0;
            if (direct_release_start) begin
                direct_release_mask_reg[input_slot] <= 1'b1;
            end
            if (protocol_release_start) begin
                protocol_release_mask_reg[protocol_release_slot] <= 1'b1;
            end
        end
    end

    generate
        for (genvar release_group = 0; release_group < RELEASE_GROUPS; release_group = release_group + 1) begin : g_release_busy_groups
            always_ff @(posedge clk) begin
                if (rst) begin
                    direct_release_busy_group_reg[release_group] <= 0;
                    protocol_release_busy_group_reg[release_group] <= 0;
                end else begin
                    for (int release_lane = 0; release_lane < 8; release_lane = release_lane + 1) begin
                        if (release_group * 8 + release_lane < SND_SLOTS) begin
                            direct_release_busy_group_reg[release_group][release_lane] <=
                                slot_release_busy[release_group * 8 + direct_release_lane];
                            protocol_release_busy_group_reg[release_group][release_lane] <=
                                slot_release_busy[release_group * 8 + protocol_release_lane];
                        end else begin
                            direct_release_busy_group_reg[release_group][release_lane] <= 1'b0;
                            protocol_release_busy_group_reg[release_group][release_lane] <= 1'b0;
                        end
                    end
                end
            end
        end
    endgenerate

    always_ff @(posedge clk) begin
        if (rst) begin
            state_reg <= STATE_IDLE;
            payload_active_reg <= 1'b0;
            payload_remaining_reg <= 0;
            admit_pending_reg <= 1'b0;
            alloc_slot_free_reg <= 1'b1;
            admit_zero_reg <= 1'b0;
            admit_slot_reg <= 0;
            admit_sn_reg <= 0;
            admit_frg_reg <= 0;
            admit_len_reg <= 0;
            admit_timestamp_reg <= 0;
            admit_rx_rto_reg <= 0;
            payload_fifo_write_ptr <= 0;
            payload_fifo_read_ptr <= 0;
            payload_fifo_count <= 0;
            payload_complete_pending_reg <= 1'b0;
            payload_complete_slot_reg <= 0;
            retire_release_pending_reg <= 1'b0;
            m_payload_slot <= 0;
            m_payload_offset <= 0;
            una_target_reg <= 0;
            ack_pending_reg <= 1'b0;
            ack_pending_sn_reg <= 0;
            ack_flag_valid_reg <= 1'b0;
            ack_flag_slot_reg <= 0;
            fast_candidate_reg <= 1'b0;
            fast_maxack_reg <= 0;
            fast_ts_reg <= 0;
            fast_scan_sn_reg <= 0;
            scan_sn_reg <= 0;
            scan_decision_valid_reg <= 1'b0;
            scan_tag_match_reg <= 1'b0;
            scan_decision_sn_reg <= 0;
            scan_decision_frg_reg <= 0;
            scan_decision_len_reg <= 0;
            scan_decision_slot_reg <= 0;
            scan_decision_ts_reg <= 0;
            scan_decision_una_reg <= 0;
            scan_decision_wnd_reg <= 0;
            scan_decision_reason_reg <= 0;
            scan_decision_resume_reg <= 1'b0;
            scan_timeout_hit_reg <= 1'b0;
            scan_fastack_hit_reg <= 1'b0;
            scan_fastlimit_hit_reg <= 1'b0;
            scan_decision_pending_valid_reg <= 1'b0;
            scan_pending_tag_match_reg <= 1'b0;
            scan_pending_sn_reg <= 0;
            scan_pending_frg_reg <= 0;
            scan_pending_len_reg <= 0;
            scan_pending_slot_reg <= 0;
            scan_pending_ts_reg <= 0;
            scan_pending_una_reg <= 0;
            scan_pending_wnd_reg <= 0;
            scan_pending_reason_reg <= 0;
            scan_pending_resume_reg <= 1'b0;
            scan_pending_timeout_hit_reg <= 1'b0;
            scan_pending_fastack_hit_reg <= 1'b0;
            scan_pending_fastlimit_hit_reg <= 1'b0;
            scan_decision_cancel_reg <= 1'b0;
            scan_pending_cancel_reg <= 1'b0;
            request_active_reg <= 1'b0;
            done_pending_reg <= 1'b0;
            done_pending_slot_reg <= 0;
            done_pending_mask_reg <= 0;
            done_pending_retire_reg <= 1'b0;
            cancel_pending_reg <= 1'b0;
            cancel_pending_slot_reg <= 0;
            cancel_pending_mask_reg <= 0;
            cancel_pending_retire_reg <= 1'b0;
            active_req_sn <= 0;
            active_req_len <= 0;
            active_req_reason_reg <= 0;
            active_req_resume_reg <= 1'b0;
            m_req_resume_reg <= 1'b0;
            resume_reg <= 1'b0;
            session_resume_reg <= 1'b0;
            resume_end_reg <= 0;
            start_pending_reg <= 1'b0;
            start_slot_reg <= 0;
            start_sn_reg <= 0;
            start_reason_reg <= 0;
            start_resume_reg <= 1'b0;
            start_nodelay_reg <= 0;
            start_timestamp_reg <= 0;
            start_rx_rto_reg <= 0;
            start_slot_rto_reg <= 0;
            start_xmit_reg <= 0;
            start_rtomin_reg <= 0;
            start_timeout_rto_reg <= 0;
            fatal_reg <= 1'b0;
            retire_head_reg <= 1'b0;
            snd_una <= 0;
            snd_nxt <= 0;
            rmt_wnd <= 128;
            dead_link <= 1'b0;
            m_req_valid <= 1'b0;
            slot_encoder_busy_reg <= 0;
            m_req_cancel_reg <= 1'b0;
            m_req_sn <= 0;
            m_req_frg <= 0;
            m_req_len <= 0;
            m_req_slot <= 0;
            m_req_ts <= 0;
            m_req_una <= 0;
            m_req_wnd <= 0;
            m_req_reason <= 0;
            stat_ack_count <= 0;
            stat_timeout_count <= 0;
            stat_fast_count <= 0;
            for (reset_index = 0; reset_index < SND_SLOTS; reset_index = reset_index + 1) begin
                slot_valid[reset_index] <= 1'b0;
                slot_ready[reset_index] <= 1'b0;
                slot_acked[reset_index] <= 1'b0;
            end
        end else begin
            session_resume_reg <= session_resume;
            retire_release_pending_reg <= direct_release_start || protocol_release_start;
            alloc_slot_free_reg <= !slot_valid[alloc_slot];
            retire_head_reg <= retire_head_comb && !retire_head_reg && !session_resume_reg;
            // RESUME replay: rescan every unacked slot as reason-0 first
            // sends (no retransmit stats, xmit restarts at 1).
            if (session_resume_reg) begin
                resume_reg <= snd_una != snd_nxt;
                resume_end_reg <= snd_nxt;
                scan_sn_reg <= snd_una;
                scan_decision_valid_reg <= 1'b0;
                fast_candidate_reg <= 1'b0;
                dead_link <= 1'b0;
            end

            if (retire_head_reg && state_reg == STATE_IDLE) begin
                snd_una <= snd_una + 1'b1;
                if (head_release_start) begin
                    slot_acked[head_slot] <= 1'b1;
                end
            end

            // Commit the accepted descriptor into the wide metadata arrays on
            // the following cycle. The pending bit blocks a second admission
            // and head retirement until this write has completed.
            if (admit_pending_reg) begin
                admit_zero_reg <= 1'b0;
                slot_valid[admit_slot_reg] <= 1'b1;
                slot_ready[admit_slot_reg] <= admit_len_reg == 0;
                slot_acked[admit_slot_reg] <= 1'b0;
                slot_sn[admit_slot_reg] <= admit_sn_reg;
                slot_frg[admit_slot_reg] <= admit_frg_reg;
                slot_len[admit_slot_reg] <= admit_len_reg;
                admit_pending_reg <= 1'b0;
            end

            // Admission advances the SN and captures the descriptor. Payload
            // ingest may start immediately; the RAM write follows the metadata
            // commit through the existing payload FIFO.
            if (segment_accept) begin
                admit_zero_reg <= s_seg_len == 0;
                admit_pending_reg <= 1'b1;
                admit_slot_reg <= alloc_slot;
                admit_sn_reg <= snd_nxt;
                admit_frg_reg <= s_seg_frg;
                admit_len_reg <= s_seg_len;
                admit_timestamp_reg <= current_ms;
                admit_rx_rto_reg <= rx_rto;
                snd_nxt <= snd_nxt + 1'b1;
                payload_active_reg <= s_seg_len != 0;
                payload_remaining_reg <= s_seg_len[15:0];
                m_payload_slot <= alloc_slot;
                m_payload_offset <= 0;
            end

            if (payload_fifo_push) begin
                payload_fifo_data[payload_fifo_write_ptr] <= s_payload_axis_tdata;
                payload_fifo_keep[payload_fifo_write_ptr] <= s_payload_axis_tkeep;
                payload_fifo_last[payload_fifo_write_ptr] <= s_payload_axis_tlast;
                if (payload_fifo_write_ptr == 2) begin
                    payload_fifo_write_ptr <= 0;
                end else begin
                    payload_fifo_write_ptr <= payload_fifo_write_ptr + 1'b1;
                end
                if (s_payload_axis_tlast) begin
                    payload_active_reg <= 1'b0;
                end else begin
                    payload_remaining_reg <= payload_remaining_reg -
                                             keep_count(s_payload_axis_tkeep);
                end
            end
            if (payload_complete_pending_reg && !payload_abort) begin
                slot_ready[payload_complete_slot_reg] <= 1'b1;
            end
            if (payload_fifo_pop) begin
                if (payload_fifo_read_ptr == 2) begin
                    payload_fifo_read_ptr <= 0;
                end else begin
                    payload_fifo_read_ptr <= payload_fifo_read_ptr + 1'b1;
                end
                if (!payload_fifo_output_last) begin
                    m_payload_offset <= m_payload_offset +
                                        keep_count(payload_fifo_keep[payload_fifo_read_ptr]);
                end
            end
            if (payload_abort) begin
                payload_complete_pending_reg <= 1'b0;
            end else begin
                payload_complete_pending_reg <= payload_fifo_pop && payload_fifo_output_last;
            end
            if (payload_fifo_pop && payload_fifo_output_last) begin
                payload_complete_slot_reg <= m_payload_slot;
            end
            case ({payload_fifo_push, payload_fifo_pop})
                2'b10: payload_fifo_count <= payload_fifo_count + 1'b1;
                2'b01: payload_fifo_count <= payload_fifo_count - 1'b1;
                default: payload_fifo_count <= payload_fifo_count;
            endcase

            // Stream format error from the framer: kill the in-flight write,
            // drop any pending request/decision and latch the sticky error.
            if (payload_abort) begin
                payload_active_reg <= 1'b0;
                slot_ready[m_payload_slot] <= 1'b0;
                m_req_valid <= 1'b0;
                scan_decision_valid_reg <= 1'b0;
                fatal_reg <= 1'b1;
            end

            // One control event per cycle, in datagram order: rmt_wnd always,
            // maxack tracking for ACKs, then a UNA or direct slot retirement.
            if (input_transfer) begin
                rmt_wnd <= input_wnd;
                if (input_cmd == KCP_CMD_ACK) begin
                    if (!fast_candidate_reg) begin
                        fast_candidate_reg <= 1'b1;
                        fast_maxack_reg <= input_sn;
                        fast_ts_reg <= input_ts;
                    end else if (kcp_lt(fast_maxack_reg, input_sn) &&
                                 kcp_lt(fast_ts_reg, input_ts)) begin
                        fast_maxack_reg <= input_sn;
                        fast_ts_reg <= input_ts;
                    end
                end
                if (kcp_lt(snd_una, input_una)) begin
                    una_target_reg <= una_clamped;
                    ack_pending_reg <= input_ack_event;
                    ack_pending_sn_reg <= input_sn;
                    state_reg <= STATE_UNA;
                end else if (input_ack_event) begin
                    stat_ack_count <= stat_ack_count + 1'b1;
                end
            end

            // Register the ACK for request cancellation in parallel with its
            // one-hot physical release event.
            ack_flag_valid_reg <= input_ack_event && !kcp_lt(snd_una, input_una);
            if (input_ack_event) begin
                ack_flag_slot_reg <= input_slot;
            end

            for (reset_index = 0; reset_index < SND_SLOTS; reset_index = reset_index + 1) begin
                if (direct_release_mask_reg[reset_index] || protocol_release_mask_reg[reset_index]) begin
                    if (slot_valid[reset_index] &&
                        ((direct_release_mask_reg[reset_index] &&
                          direct_release_busy_group_reg[reset_index/8][reset_index%8]) ||
                         (protocol_release_mask_reg[reset_index] &&
                          protocol_release_busy_group_reg[reset_index/8][reset_index%8]))) begin
                        slot_acked[reset_index] <= 1'b1;
                    end else begin
                        slot_valid[reset_index] <= 1'b0;
                        slot_acked[reset_index] <= 1'b0;
                    end
                end
            end

            // UNA retires protocol credit immediately. A busy slot keeps its
            // allocation and SN tag until the old frame finishes, so advancing
            // snd_una cannot make the payload storage reusable too early.
            if (state_reg == STATE_UNA) begin
                if (snd_una == una_target_reg || !kcp_lt(snd_una, una_target_reg)) begin
                    if (ack_pending_reg) begin
                        state_reg <= STATE_ACK;
                    end else begin
                        state_reg <= STATE_IDLE;
                    end
                end else begin
                    if (slot_valid[head_slot] && slot_sn[head_slot][31:SLOT_W] == snd_una[31:SLOT_W]) begin
                        if (!slot_acked[head_slot] && !direct_release_mask_reg[head_slot]) begin
                            stat_ack_count <= stat_ack_count + 1'b1;
                        end
                        if (ack_pending_reg && ack_pending_sn_reg == snd_una) begin
                            ack_pending_reg <= 1'b0;
                        end
                        if (una_release_start) begin
                            slot_acked[head_slot] <= 1'b1;
                        end
                    end else if (ack_pending_reg && ack_pending_sn_reg == snd_una) begin
                        stat_ack_count <= stat_ack_count + 1'b1;
                        ack_pending_reg <= 1'b0;
                    end
                    snd_una <= snd_una + 1'b1;
                end
            end

            // The deferred ACK was validated on input. UNA may have released
            // its slot in the meantime, so count it unless the UNA sweep already
            // consumed the same event; the pending state prevents slot reuse.
            if (state_reg == STATE_ACK) begin
                ack_pending_reg <= 1'b0;
                state_reg <= STATE_IDLE;
                if (ack_pending_reg) begin
                    stat_ack_count <= stat_ack_count + 1'b1;
                    if (ack_release_start) begin
                        slot_acked[ack_pending_sn_reg[SLOT_W-1:0]] <= 1'b1;
                    end
                end
            end

            if (packet_done && packet_ready) begin
                if (fast_candidate_reg) begin
                    fast_candidate_reg <= 1'b0;
                    if (kcp_ge(fast_maxack_reg, snd_una) &&
                        kcp_lt(fast_maxack_reg, snd_nxt)) begin
                        fast_scan_sn_reg <= snd_una;
                        state_reg <= STATE_FAST;
                    end
                end
            end

            // Fastack sweep: one SN per cycle over the range the maxack
            // covers; slot_fastack block below does the counting.
            if (state_reg == STATE_FAST) begin
                if (kcp_ge(fast_scan_sn_reg, fast_maxack_reg) ||
                    kcp_ge(fast_scan_sn_reg, snd_nxt)) begin
                    state_reg <= STATE_IDLE;
                end else begin
                    fast_scan_sn_reg <= fast_scan_sn_reg + 1'b1;
                end
            end

            done_pending_reg <= 1'b0;
            done_pending_mask_reg <= 0;
            cancel_pending_reg <= 1'b0;
            cancel_pending_mask_reg <= 0;
            if (done_pending_reg) begin
                slot_acked[done_pending_slot_reg] <= 1'b0;
                if (done_pending_retire_reg) begin
                    slot_valid[done_pending_slot_reg] <= 1'b0;
                end
            end
            if (cancel_pending_reg) begin
                slot_acked[cancel_pending_slot_reg] <= 1'b0;
                if (cancel_pending_retire_reg) begin
                    slot_valid[cancel_pending_slot_reg] <= 1'b0;
                end
            end

            // Capture completion and cancellation writeback locally instead of
            // driving every slot's write decoder through these wide conditions.
            if (request_done) begin
                request_active_reg <= 1'b0;
                if (slot_valid[done_slot] && slot_sn[done_slot][31:SLOT_W] == request_done_sn[31:SLOT_W]) begin
                    done_pending_reg <= 1'b1;
                    done_pending_slot_reg <= done_slot;
                    done_pending_mask_reg[done_slot] <= 1'b1;
                    done_pending_retire_reg <= slot_acked[done_slot] ||
                                               (input_ack_range && input_sn == request_done_sn) ||
                                               (ack_flag_valid_reg && ack_flag_slot_reg == done_slot) ||
                                               (una_advance && request_done_sn == snd_una);
                end
            end

            if (request_cancel && m_req_ready) begin
                m_req_valid <= 1'b0;
                if (slot_valid[m_req_slot] && slot_sn[m_req_slot][31:SLOT_W] == m_req_sn[31:SLOT_W]) begin
                    cancel_pending_reg <= 1'b1;
                    cancel_pending_slot_reg <= m_req_slot;
                    cancel_pending_mask_reg[m_req_slot] <= 1'b1;
                    cancel_pending_retire_reg <= slot_acked[m_req_slot] ||
                                                 (input_ack_range && input_sn == m_req_sn) ||
                                                 (ack_flag_valid_reg && ack_flag_slot_reg == m_req_slot) ||
                                                 kcp_lt(m_req_sn, snd_una) ||
                                                 (state_reg == STATE_UNA && una_advance && m_req_sn == snd_una);
                end
            end

            if (request_transfer) begin
                m_req_valid <= 1'b0;
                if (request_cancel) begin
                    request_active_reg <= request_active_reg && active_req_sn != m_req_sn &&
                                          !request_done;
                end else begin
                    request_active_reg <= 1'b1;
                end
                if (!request_cancel) begin
                    active_req_sn <= m_req_sn;
                    active_req_len <= m_req_len;
                    active_req_reason_reg <= m_req_reason;
                    active_req_resume_reg <= m_req_resume_reg;
                end
            end

            if (payload_abort) begin
                slot_encoder_busy_reg[m_req_slot] <= 1'b0;
            end
            if (request_done) begin
                slot_encoder_busy_reg[done_slot] <= 1'b0;
            end
            if (m_req_valid && m_req_ready) begin
                slot_encoder_busy_reg[m_req_slot] <= 1'b0;
            end
            if (request_transfer && request_cancel && active_req_sn == m_req_sn) begin
                slot_encoder_busy_reg[m_req_slot] <= 1'b0;
            end
            if (request_transfer && !request_cancel && active_req_sn != m_req_sn) begin
                slot_encoder_busy_reg[active_slot] <= 1'b0;
            end
            if (request_load && !payload_abort) begin
                slot_encoder_busy_reg[scan_decision_slot_reg] <= 1'b1;
            end
            if (request_transfer && !request_cancel) begin
                slot_encoder_busy_reg[m_req_slot] <= 1'b1;
            end

            if (start_pending_reg && !admit_pending_reg) begin
                start_pending_reg <= 1'b0;
            end
            // First wire beat: latch the metadata snapshot (time, sampled
            // rx_rto, new xmit, backoff targets). Statistics and dead_link
            // count here, not while still queued.
            if (request_start_event && slot_valid[active_slot] &&
                slot_sn[active_slot][31:SLOT_W] == active_req_sn[31:SLOT_W]) begin
                start_pending_reg <= 1'b1;
                start_slot_reg <= active_slot;
                start_sn_reg <= active_req_sn;
                start_reason_reg <= active_req_reason_reg;
                start_resume_reg <= active_req_resume_reg;
                start_nodelay_reg <= cfg_nodelay;
                start_timestamp_reg <= current_ms;
                start_rx_rto_reg <= rx_rto;
                start_slot_rto_reg <= slot_rto[active_slot];
                start_xmit_reg <= new_xmit;
                start_rtomin_reg <= rtomin;
                start_timeout_rto_reg <= timeout_rto;
                if (active_req_reason_reg == 1) begin
                    stat_timeout_count <= stat_timeout_count + 1'b1;
                end else if (active_req_reason_reg == 2) begin
                    stat_fast_count <= stat_fast_count + 1'b1;
                end
                // ikcp_flush: xmit >= dead_link declares the link dead.
                if (new_xmit >= cfg_dead_link) begin
                    dead_link <= 1'b1;
                end
            end

            // Two scan snapshots decouple cursor advance from dispatch revalidation.
            if (scan_decision_pop && scan_decision_pending_valid_reg) begin
                scan_tag_match_reg <= scan_pending_tag_match_reg;
                scan_decision_sn_reg <= scan_pending_sn_reg;
                scan_decision_frg_reg <= scan_pending_frg_reg;
                scan_decision_len_reg <= scan_pending_len_reg;
                scan_decision_slot_reg <= scan_pending_slot_reg;
                scan_decision_ts_reg <= scan_pending_ts_reg;
                scan_decision_una_reg <= scan_pending_una_reg;
                scan_decision_wnd_reg <= scan_pending_wnd_reg;
                scan_decision_reason_reg <= scan_pending_reason_reg;
                scan_decision_resume_reg <= scan_pending_resume_reg;
                scan_timeout_hit_reg <= scan_pending_timeout_hit_reg;
                scan_fastack_hit_reg <= scan_pending_fastack_hit_reg;
                scan_fastlimit_hit_reg <= scan_pending_fastlimit_hit_reg;
            end else if (scan_advance && scan_emit) begin
                if (!scan_decision_valid_reg || scan_decision_pop) begin
                    scan_tag_match_reg <= slot_sn[scan_slot][31:SLOT_W] == scan_sn_reg[31:SLOT_W];
                    scan_decision_sn_reg <= scan_sn_reg;
                    scan_decision_frg_reg <= slot_frg[scan_slot];
                    scan_decision_len_reg <= slot_len[scan_slot];
                    scan_decision_slot_reg <= scan_slot;
                    scan_decision_ts_reg <= current_ms;
                    scan_decision_una_reg <= rx_nxt;
                    scan_decision_wnd_reg <= rx_wnd;
                    scan_decision_reason_reg <= scan_reason;
                    scan_decision_resume_reg <= resume_reg;
                    scan_timeout_hit_reg <= scan_timeout;
                    scan_fastack_hit_reg <= cfg_fastresend != 0 &&
                                              slot_fastack[scan_slot] >= cfg_fastresend;
                    scan_fastlimit_hit_reg <= slot_xmit[scan_slot] <= cfg_fastlimit ||
                                                cfg_fastlimit == 0;
                end else begin
                    scan_pending_tag_match_reg <= slot_sn[scan_slot][31:SLOT_W] == scan_sn_reg[31:SLOT_W];
                    scan_pending_sn_reg <= scan_sn_reg;
                    scan_pending_frg_reg <= slot_frg[scan_slot];
                    scan_pending_len_reg <= slot_len[scan_slot];
                    scan_pending_slot_reg <= scan_slot;
                    scan_pending_ts_reg <= current_ms;
                    scan_pending_una_reg <= rx_nxt;
                    scan_pending_wnd_reg <= rx_wnd;
                    scan_pending_reason_reg <= scan_reason;
                    scan_pending_resume_reg <= resume_reg;
                    scan_pending_timeout_hit_reg <= scan_timeout;
                    scan_pending_fastack_hit_reg <= cfg_fastresend != 0 &&
                                                      slot_fastack[scan_slot] >= cfg_fastresend;
                    scan_pending_fastlimit_hit_reg <= slot_xmit[scan_slot] <= cfg_fastlimit ||
                                                        cfg_fastlimit == 0;
                end
            end
            if (scan_decision_pop && scan_decision_pending_valid_reg) begin
                scan_decision_cancel_reg <= scan_pending_cancel_reg || scan_pending_cancel_event;
            end else if (scan_advance && scan_emit) begin
                if (!scan_decision_valid_reg || scan_decision_pop) begin
                    scan_decision_cancel_reg <= scan_capture_cancel_event ||
                                                slot_acked[scan_slot] || slot_busy[scan_slot] ||
                                                (request_load && scan_decision_slot_reg == scan_slot);
                end else begin
                    scan_pending_cancel_reg <= scan_capture_cancel_event ||
                                               slot_acked[scan_slot] || slot_busy[scan_slot] ||
                                               (request_load && scan_decision_slot_reg == scan_slot);
                end
            end
            if (!scan_decision_pop) begin
                if (scan_decision_valid_reg && scan_head_cancel_event) begin
                    scan_decision_cancel_reg <= 1'b1;
                end
                if (scan_decision_pending_valid_reg && scan_pending_cancel_event) begin
                    scan_pending_cancel_reg <= 1'b1;
                end
            end
            if (session_resume_reg || payload_abort) begin
                scan_decision_cancel_reg <= 1'b0;
                scan_pending_cancel_reg <= 1'b0;
            end
            if (scan_decision_pop) begin
                if (scan_decision_pending_valid_reg) begin
                    scan_decision_valid_reg <= 1'b1;
                    scan_decision_pending_valid_reg <= 1'b0;
                end else begin
                    scan_decision_valid_reg <= scan_advance && scan_emit && scan_candidate_eligible;
                end
            end else if (scan_advance && scan_emit && scan_candidate_eligible) begin
                if (scan_decision_valid_reg) begin
                    scan_decision_pending_valid_reg <= 1'b1;
                end else begin
                    scan_decision_valid_reg <= 1'b1;
                end
            end
            if (session_resume_reg || payload_abort) begin
                scan_decision_valid_reg <= 1'b0;
                scan_decision_pending_valid_reg <= 1'b0;
            end
            if (scan_advance) begin
                if (resume_reg && (!scan_in_range || scan_sn_reg + 1'b1 == resume_end_reg)) begin
                    resume_reg <= 1'b0;
                end
                if (!scan_in_range) begin
                    scan_sn_reg <= snd_una;
                end else if (scan_sn_reg + 1'b1 == snd_nxt) begin
                    scan_sn_reg <= snd_una;
                end else begin
                    scan_sn_reg <= scan_sn_reg + 1'b1;
                end
            end

            // Cache the cancellation state from protocol events rather than
            // re-reading the complete slot array through the request slot mux.
            if (request_load && !payload_abort) begin
                m_req_cancel_reg <= scan_cancel_event(scan_decision_sn_reg, scan_decision_slot_reg);
            end else if (m_req_valid && m_req_ready) begin
                m_req_cancel_reg <= 1'b0;
            end else if (m_req_valid && scan_cancel_event(m_req_sn, m_req_slot)) begin
                m_req_cancel_reg <= 1'b1;
            end else if (!m_req_valid) begin
                m_req_cancel_reg <= 1'b0;
            end

            // Load the revalidated snapshot into the queued request and mark
            // the slot busy so ACKs and scans skip it until completion.
            if (request_load && !payload_abort) begin
                m_req_valid <= 1'b1;
                m_req_sn <= scan_decision_sn_reg;
                m_req_frg <= scan_decision_frg_reg;
                m_req_len <= scan_decision_len_reg;
                m_req_slot <= scan_decision_slot_reg;
                m_req_ts <= scan_decision_ts_reg;
                m_req_una <= scan_decision_una_reg;
                m_req_wnd <= scan_decision_wnd_reg;
                m_req_reason <= scan_decision_reason_reg;
                m_req_resume_reg <= scan_decision_resume_reg;
            end
        end
    end

    // Inflight = slots in [snd_una, snd_nxt); feeds the fast-resend ssthresh.
    always_ff @(posedge clk) begin
        if (rst) begin
            inflight_count <= 0;
        end else if (segment_accept && !una_advance) begin
            inflight_count <= inflight_count + 1'b1;
        end else if (una_advance && !segment_accept) begin
            inflight_count <= inflight_count - 1'b1;
        end
    end

    // Window credit = effective window - inflight, maintained incrementally
    // per admission/retirement; any window input change forces a reload from
    // the registered effective window two cycles later (the delay shift
    // register lets window_effective_reg catch up).
    always_ff @(posedge clk) begin
        if (rst) begin
            window_cfg_snd_wnd_reg <= 0;
            window_cfg_nocwnd_reg <= 0;
            window_rmt_wnd_reg <= 0;
            window_cwnd_reg <= 0;
            window_effective_reg <= 0;
            window_credit_reg <= 0;
            window_reload_delay_reg <= 2'd0;
        end else begin
            window_cfg_snd_wnd_reg <= cfg_snd_wnd;
            window_cfg_nocwnd_reg <= cfg_nocwnd;
            window_rmt_wnd_reg <= rmt_wnd;
            window_cwnd_reg <= cwnd;
            window_effective_reg <= effective_window;
            window_reload_delay_reg <= {window_reload_delay_reg[0], window_change};
            if (window_reload_delay_reg[1]) begin
                window_credit_reg <= $signed({1'b0, window_effective_reg}) -
                                     $signed({1'b0, inflight_count});
            end else if (segment_accept) begin
                window_credit_reg <= window_credit_reg - 33'sd1;
            end else if (una_advance) begin
                window_credit_reg <= window_credit_reg + 33'sd1;
            end
        end
    end

    // Per-slot metadata writeback: allocation commit has priority. A pending
    // request_start snapshot is held and commits after that allocation.
    always_ff @(posedge clk) begin
        if (admit_pending_reg) begin
            slot_ts[admit_slot_reg] <= admit_timestamp_reg;
        end else if (start_pending_reg && slot_valid[start_slot_reg] &&
            slot_sn[start_slot_reg][31:SLOT_W] == start_sn_reg[31:SLOT_W]) begin
            slot_ts[start_slot_reg] <= start_timestamp_reg;
        end
    end

    always_ff @(posedge clk) begin
        if (admit_pending_reg) begin
            slot_xmit[admit_slot_reg] <= 0;
        end else if (start_pending_reg && slot_valid[start_slot_reg] &&
            slot_sn[start_slot_reg][31:SLOT_W] == start_sn_reg[31:SLOT_W]) begin
            slot_xmit[start_slot_reg] <= start_xmit_reg;
        end
    end

    // slot_rto: current estimate on first send, backed-off value on timeout,
    // unchanged on fast resend (ikcp_flush per-segment rto updates).
    always_ff @(posedge clk) begin
        if (admit_pending_reg) begin
            slot_rto[admit_slot_reg] <= admit_rx_rto_reg;
        end else if (start_pending_reg && slot_valid[start_slot_reg] &&
            slot_sn[start_slot_reg][31:SLOT_W] == start_sn_reg[31:SLOT_W]) begin
            if (start_reason_reg == 0) begin
                slot_rto[start_slot_reg] <= start_rx_rto_reg;
            end else if (start_reason_reg == 1) begin
                slot_rto[start_slot_reg] <= start_timeout_rto_reg;
            end
        end
    end

    // slot_resendts: first send adds the rtomin grace (ts + rto + rtomin),
    // timeout re-arms from the backed-off rto, fast resend from the slot rto.
    always_ff @(posedge clk) begin
        if (admit_pending_reg) begin
            slot_resendts[admit_slot_reg] <= admit_timestamp_reg;
        end else if (start_pending_reg && slot_valid[start_slot_reg] &&
            slot_sn[start_slot_reg][31:SLOT_W] == start_sn_reg[31:SLOT_W]) begin
            if (start_reason_reg == 0) begin
                slot_resendts[start_slot_reg] <= start_timestamp_reg + start_rx_rto_reg + start_rtomin_reg;
            end else if (start_reason_reg == 1) begin
                slot_resendts[start_slot_reg] <= start_timestamp_reg + start_timeout_rto_reg;
            end else begin
                slot_resendts[start_slot_reg] <= start_timestamp_reg + start_slot_rto_reg;
            end
        end
    end

    // slot_fastack: cleared at allocation, on fast resend and on resume; the
    // STATE_FAST sweep increments it for segments older than the maxack whose
    // ts is not newer than the ack ts (IKCP_FASTACK_CONSERVE).
    always_ff @(posedge clk) begin
        if (admit_pending_reg) begin
            slot_fastack[admit_slot_reg] <= 0;
        end else if (start_pending_reg && start_resume_reg) begin
            slot_fastack[start_slot_reg] <= 0;
        end else if (state_reg == STATE_FAST &&
                     kcp_lt(fast_scan_sn_reg, fast_maxack_reg) &&
            kcp_lt(fast_scan_sn_reg, snd_nxt) &&
            slot_valid[fast_scan_sn_reg[SLOT_W-1:0]] &&
            slot_sn[fast_scan_sn_reg[SLOT_W-1:0]][31:SLOT_W] == fast_scan_sn_reg[31:SLOT_W] &&
            kcp_ge(fast_ts_reg, slot_ts[fast_scan_sn_reg[SLOT_W-1:0]])) begin
            slot_fastack[fast_scan_sn_reg[SLOT_W-1:0]] <=
                slot_fastack[fast_scan_sn_reg[SLOT_W-1:0]] + 1'b1;
        end else if (request_start_event && active_req_reason_reg == 2 &&
                     slot_valid[active_slot] && slot_sn[active_slot][31:SLOT_W] == active_req_sn[31:SLOT_W]) begin
            slot_fastack[active_slot] <= 0;
        end
    end

    function automatic [3:0] keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_count = keep_count + keep[lane];
            end
        end
    endfunction
endmodule

`default_nettype wire
