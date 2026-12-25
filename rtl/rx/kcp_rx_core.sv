`timescale 1ns / 1ps
`default_nettype none

// Receive datapath top level: wires the datagram parser, command
// dispatcher, reorder buffer and selected message/stream application frontend
// into the receive half
// of ikcp_input. PUSH payloads stream into the reorder buffer's external
// slot RAM while every accepted segment is also forwarded to the TX window
// in parse order as a control event (una/wnd, plus sn/ts on ACKs). Each
// datagram commits atomically: parse errors or reorder faults roll back
// that datagram's temporary ACKs and slots, and queue overflow aborts the
// rest of the datagram with a resource error instead of deadlocking.
module kcp_rx_core #(
    // ACK/EVENT/PENDING depths bound one datagram's segment count; kcp_session
    // derives them from MTU (at least ceil(MTU/24), see kcp_pkg).
    parameter int unsigned RCV_SLOTS = 2048,
    parameter int unsigned ACK_DEPTH = 64,
    parameter int unsigned EVENT_DEPTH = 64,
    parameter int unsigned PENDING_DEPTH = 64,
    parameter int unsigned SEG_DEPTH = 128,
    parameter int unsigned MSG_DEPTH = 16,
    parameter int unsigned MAX_PAYLOAD_BYTES = 1376,
    parameter int unsigned MEM_READ_LATENCY = 1
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [31:0]  cfg_conv,
    input  wire logic [15:0]  cfg_rcv_wnd,
    input  wire logic         cfg_stream,
    input  wire logic         cfg_rcv_nxt_valid,
    input  wire logic [31:0]  cfg_rcv_nxt,
    // Network input: one complete UDP payload datagram per frame; tuser
    // marks a peripheral receive error and poisons the whole datagram.
    input  wire logic [63:0]  s_udp_axis_tdata,
    input  wire logic [7:0]   s_udp_axis_tkeep,
    input  wire logic         s_udp_axis_tvalid,
    output logic              s_udp_axis_tready,
    input  wire logic         s_udp_axis_tlast,
    input  wire logic         s_udp_axis_tuser,
    // Application exit: message mode emits a descriptor followed by a complete
    // message. Stream mode emits ordered segment payloads directly; TLAST then
    // marks only the current segment. msg_done is message-mode only.
    output logic              m_msg_valid,
    input  wire logic         m_msg_ready,
    output logic [31:0]       m_msg_length,
    output logic [7:0]        m_msg_fragments,
    output logic [63:0]       m_axis_tdata,
    output logic [7:0]        m_axis_tkeep,
    output logic              m_axis_tvalid,
    input  wire logic         m_axis_tready,
    output logic              m_axis_tlast,
    output logic              msg_done,
    // External RX slot RAM write port; write beats are always accepted.
    output logic              m_payload_write,
    output logic [$clog2(RCV_SLOTS)-1:0] m_payload_slot,
    output logic [15:0]       m_payload_offset,
    output logic [63:0]       m_payload_data,
    output logic [7:0]        m_payload_keep,
    output logic              m_payload_last,
    input  wire logic         m_payload_write_ready,
    // External RX slot RAM read port; fixed-latency mode returns after
    // MEM_READ_LATENCY cycles, while zero selects explicit response valid.
    output logic              m_mem_read_valid,
    input  wire logic         m_mem_read_ready,
    output logic [$clog2(RCV_SLOTS)-1:0] m_mem_read_slot,
    output logic [15:0]       m_mem_read_offset,
    output logic [3:0]        m_mem_read_bytes,
    input  wire logic [63:0]  s_mem_read_data,
    input  wire logic         s_mem_read_response_valid,
    // Committed (sn, ts) ACK pairs toward the TX ACK aggregator;
    // m_ack_pending is the committed-but-unsent ACK count snapshot.
    output logic              m_ack_valid,
    input  wire logic         m_ack_ready,
    output logic [31:0]       m_ack_sn,
    output logic [31:0]       m_ack_ts,
    output logic [15:0]       m_ack_pending,
    // Ordered per-segment control events to the TX window (una/wnd of every
    // segment, sn/ts of ACKs), replayed once the datagram commits;
    // m_packet_done/m_packet_ready completes one datagram at a time.
    output logic              m_input_valid,
    input  wire logic         m_input_ready,
    output logic [7:0]        m_input_cmd,
    output logic [31:0]       m_input_ts,
    output logic [31:0]       m_input_sn,
    output logic [31:0]       m_input_una,
    output logic [15:0]       m_input_wnd,
    output logic              m_packet_done,
    input  wire logic         m_packet_ready,
    output logic [31:0]       rcv_nxt,
    output logic [15:0]       rcv_wnd,
    output logic [15:0]       queued_count,
    output logic [15:0]       slot_count,
    output logic [RCV_SLOTS-1:0] rx_slot_allocated,
    // error_code: parser codes 1..6 outrank reorder codes 1..4; selected
    // application frontend codes are ORed with 4'h8. sticky marks a session error.
    output logic              error_valid,
    output logic [3:0]        error_code,
    output logic              error_sticky,
    output logic [31:0]       stat_packet_error_count,
    output logic              busy,
    // Safe point for a RESUME reconnect: no datagram in flight, no sticky.
    output logic              reconnect_ready
);
    logic hdr_valid;
    logic hdr_ready;
    logic [31:0] hdr_conv;
    logic [7:0] hdr_cmd;
    logic [7:0] hdr_frg;
    logic [15:0] hdr_wnd;
    logic [31:0] hdr_ts;
    logic [31:0] hdr_sn;
    logic [31:0] hdr_una;
    logic [31:0] hdr_len;
    logic [63:0] payload_tdata;
    logic [7:0] payload_tkeep;
    logic payload_tvalid;
    logic payload_tready;
    logic payload_tlast;
    logic [63:0] payload_fifo_data [0:1];
    logic [7:0] payload_fifo_keep [0:1];
    logic payload_fifo_last [0:1];
    logic payload_fifo_read_ptr;
    logic payload_fifo_write_ptr;
    logic [1:0] payload_fifo_count;
    logic payload_fifo_push;
    logic payload_fifo_pop;
    logic payload_fifo_valid;
    logic [63:0] reorder_payload_tdata;
    logic [7:0] reorder_payload_tkeep;
    logic reorder_payload_tvalid;
    logic reorder_payload_tlast;
    logic completion_error_mem [0:1];
    logic completion_read_ptr;
    logic completion_write_ptr;
    logic [1:0] completion_count;
    logic completion_pending_reg;
    logic completion_push;
    logic completion_pop;
    logic completion_head_error;
    logic dispatch_done;
    logic [7:0] current_cmd;
    logic parser_done;
    logic parser_error;
    logic [2:0] parser_error_code;
    logic parser_busy;
    logic push_valid;
    logic dispatch_push_valid;
    wire logic push_ready;
    logic [7:0] push_frg;
    logic [31:0] push_ts;
    logic [31:0] push_sn;
    logic [31:0] push_len;
    logic ordered_valid;
    logic ordered_ready;
    logic [$clog2(RCV_SLOTS)-1:0] ordered_slot;
    logic [7:0] ordered_frg;
    logic [15:0] ordered_len;
    logic message_ordered_ready;
    logic stream_ordered_ready;
    logic release_valid;
    logic [$clog2(RCV_SLOTS)-1:0] release_slot;
    logic release_valid_int;
    logic [$clog2(RCV_SLOTS)-1:0] release_slot_int;
    logic message_release_valid;
    logic [$clog2(RCV_SLOTS)-1:0] message_release_slot;
    logic stream_release_valid;
    logic [$clog2(RCV_SLOTS)-1:0] stream_release_slot;
    logic message_m_msg_valid;
    logic message_msg_done;
    logic [63:0] message_axis_tdata;
    logic [7:0] message_axis_tkeep;
    logic message_axis_tvalid;
    logic message_axis_tlast;
    logic [63:0] stream_axis_tdata;
    logic [7:0] stream_axis_tkeep;
    logic stream_axis_tvalid;
    logic stream_axis_tlast;
    logic message_mem_read_valid;
    logic [$clog2(RCV_SLOTS)-1:0] message_mem_read_slot;
    logic [15:0] message_mem_read_offset;
    logic [3:0] message_mem_read_bytes;
    logic stream_mem_read_valid;
    logic [$clog2(RCV_SLOTS)-1:0] stream_mem_read_slot;
    logic [15:0] stream_mem_read_offset;
    logic [3:0] stream_mem_read_bytes;
    logic reorder_error_valid;
    logic [2:0] reorder_error_code;
    logic message_error_valid;
    logic [2:0] message_error_code;
    logic message_error_sticky;
    logic stream_error_valid;
    logic [2:0] stream_error_code;
    logic stream_error_sticky;
    logic reorder_busy;
    logic message_busy;
    logic stream_busy;
    logic dispatch_busy;
    logic push_payload_ready;
    logic dispatch_event_overflow;
    logic dispatch_packet_commit;
    logic dispatch_packet_commit_error;
    logic dispatch_packet_discard;
    logic dispatch_packet_pause;
    logic reorder_input_overflow;
    logic reorder_packet_fault;
    logic packet_error_seen_reg;
    logic parser_abort_req;
    logic parser_abort;
    logic packet_error;

    // Resource overflow (dispatch event FIFO full at a header, reorder
    // ACK/pending queues full at a PUSH) aborts the whole datagram. The
    // registered pulse reaches parser, dispatch and reorder one cycle
    // after the colliding handshake so all three roll back together.
    assign parser_abort_req = (hdr_valid && dispatch_event_overflow) ||
                              (dispatch_push_valid && reorder_input_overflow);
    assign push_valid = dispatch_push_valid && !parser_abort;
    // A datagram is bad if its parse failed or the reorder buffer faulted.
    assign packet_error = completion_head_error || reorder_packet_fault || parser_error;

    always_ff @(posedge clk) begin
        if (rst) begin
            parser_abort <= 1'b0;
        end else begin
            parser_abort <= parser_abort_req;
        end
    end

    kcp_rx_parser parser (
        .clk(clk), .rst(rst), .cfg_conv(cfg_conv), .abort_packet(parser_abort),
        .pause_input(dispatch_packet_pause || completion_pending_reg ||
                     payload_fifo_count != 0 || parser_done),
        .s_axis_tdata(s_udp_axis_tdata), .s_axis_tkeep(s_udp_axis_tkeep),
        .s_axis_tvalid(s_udp_axis_tvalid), .s_axis_tready(s_udp_axis_tready),
        .s_axis_tlast(s_udp_axis_tlast), .s_axis_tuser(s_udp_axis_tuser),
        .m_hdr_valid(hdr_valid), .m_hdr_ready(hdr_ready),
        .m_hdr_conv(hdr_conv), .m_hdr_cmd(hdr_cmd), .m_hdr_frg(hdr_frg),
        .m_hdr_wnd(hdr_wnd), .m_hdr_ts(hdr_ts), .m_hdr_sn(hdr_sn),
        .m_hdr_una(hdr_una), .m_hdr_len(hdr_len),
        .m_payload_axis_tdata(payload_tdata), .m_payload_axis_tkeep(payload_tkeep),
        .m_payload_axis_tvalid(payload_tvalid), .m_payload_axis_tready(payload_tready),
        .m_payload_axis_tlast(payload_tlast), .busy(parser_busy),
        .packet_done(parser_done), .packet_error(parser_error),
        .packet_error_code(parser_error_code)
    );

    // Control payloads are still skipped locally. PUSH payloads enter a
    // two-entry FIFO whose input ready depends only on registered state, so
    // the external RAM ready path ends at the FIFO output registers.
    assign payload_tready = current_cmd == 81 ?
                            (payload_fifo_count != 2 && !parser_abort) : 1'b1;
    assign payload_fifo_push = payload_tvalid && current_cmd == 81 && payload_tready;
    assign payload_fifo_valid = payload_fifo_count != 0 && !parser_abort;
    assign payload_fifo_pop = payload_fifo_valid && push_payload_ready;
    assign reorder_payload_tdata = payload_fifo_data[payload_fifo_read_ptr];
    assign reorder_payload_tkeep = payload_fifo_keep[payload_fifo_read_ptr];
    assign reorder_payload_tvalid = payload_fifo_valid;
    assign reorder_payload_tlast = payload_fifo_last[payload_fifo_read_ptr];

    always_ff @(posedge clk) begin
        if (rst || parser_abort) begin
            payload_fifo_read_ptr <= 1'b0;
            payload_fifo_write_ptr <= 1'b0;
            payload_fifo_count <= 0;
        end else begin
            if (payload_fifo_push) begin
                payload_fifo_data[payload_fifo_write_ptr] <= payload_tdata;
                payload_fifo_keep[payload_fifo_write_ptr] <= payload_tkeep;
                payload_fifo_last[payload_fifo_write_ptr] <= payload_tlast;
                payload_fifo_write_ptr <= ~payload_fifo_write_ptr;
            end
            if (payload_fifo_pop) begin
                payload_fifo_read_ptr <= ~payload_fifo_read_ptr;
            end
            case ({payload_fifo_push, payload_fifo_pop})
                2'b10: payload_fifo_count <= payload_fifo_count + 1'b1;
                2'b01: payload_fifo_count <= payload_fifo_count - 1'b1;
                default: payload_fifo_count <= payload_fifo_count;
            endcase
        end
    end

    // Parser completion is replayed only after every queued PUSH beat has
    // been accepted by reorder. Two completions cover the parser's normal
    // done followed by its late resource-error correction. If abort arrives
    // before the normal completion reaches dispatch, discard that normal
    // completion and retain only the error completion; this gives exactly
    // one rollback without committing a partially drained payload FIFO.
    assign completion_head_error = completion_pending_reg &&
                                   completion_error_mem[completion_read_ptr];
    assign completion_pop = completion_pending_reg && payload_fifo_count == 0 &&
                            !payload_fifo_push && !parser_abort_req && !parser_abort;
    assign completion_push = parser_done;
    assign dispatch_done = completion_pop;

    always_ff @(posedge clk) begin
        if (rst) begin
            completion_read_ptr <= 1'b0;
            completion_write_ptr <= 1'b0;
            completion_count <= 0;
            completion_pending_reg <= 1'b0;
        end else if (parser_abort) begin
            completion_read_ptr <= 1'b0;
            completion_write_ptr <= 1'b0;
            completion_count <= 0;
            completion_pending_reg <= (parser_done && parser_error) ||
                                      (completion_count == 2 &&
                                       completion_error_mem[completion_read_ptr ^ 1'b1]) ||
                                      (completion_count != 0 && completion_head_error);
            if (parser_done && parser_error) begin
                completion_error_mem[0] <= 1'b1;
                completion_write_ptr <= 1'b1;
                completion_count <= 1;
            end else if (completion_count == 2 &&
                         completion_error_mem[completion_read_ptr ^ 1'b1]) begin
                completion_error_mem[0] <= 1'b1;
                completion_write_ptr <= 1'b1;
                completion_count <= 1;
            end else if (completion_count != 0 && completion_head_error) begin
                completion_error_mem[0] <= 1'b1;
                completion_write_ptr <= 1'b1;
                completion_count <= 1;
            end
        end else begin
            if (completion_push) begin
                completion_pending_reg <= 1'b1;
            end else if (completion_pop) begin
                completion_pending_reg <= 1'b0;
            end
            if (completion_push) begin
                completion_error_mem[completion_write_ptr] <= parser_error;
                completion_write_ptr <= ~completion_write_ptr;
            end
            if (completion_pop) begin
                completion_read_ptr <= ~completion_read_ptr;
            end
            case ({completion_push, completion_pop})
                2'b10: completion_count <= completion_count + 1'b1;
                2'b01: completion_count <= completion_count - 1'b1;
                default: completion_count <= completion_count;
            endcase
        end
    end

    kcp_rx_dispatch #(
        .EVENT_DEPTH(EVENT_DEPTH)
    ) dispatch (
        .clk(clk), .rst(rst),
        .s_hdr_valid(hdr_valid), .s_hdr_ready(hdr_ready),
        .s_hdr_cmd(hdr_cmd), .s_hdr_frg(hdr_frg), .s_hdr_ts(hdr_ts),
        .s_hdr_sn(hdr_sn), .s_hdr_una(hdr_una), .s_hdr_wnd(hdr_wnd),
        .s_hdr_len(hdr_len), .packet_done(dispatch_done), .packet_error(packet_error),
        .abort_packet(parser_abort),
        .completion_pending(completion_pending_reg),
        .m_push_valid(dispatch_push_valid), .m_push_ready(push_ready && !parser_abort),
        .m_push_frg(push_frg), .m_push_ts(push_ts), .m_push_sn(push_sn),
        .m_push_len(push_len),
        .m_input_valid(m_input_valid), .m_input_ready(m_input_ready),
        .m_input_cmd(m_input_cmd), .m_input_ts(m_input_ts), .m_input_sn(m_input_sn),
        .m_input_una(m_input_una), .m_input_wnd(m_input_wnd),
        .m_packet_done(m_packet_done), .m_packet_ready(m_packet_ready),
        .busy(dispatch_busy), .event_count(), .event_overflow(dispatch_event_overflow),
        .packet_pause(dispatch_packet_pause), .packet_commit(dispatch_packet_commit),
        .packet_commit_error(dispatch_packet_commit_error),
        .packet_discard(dispatch_packet_discard)
    );
    kcp_rx_reorder #(
        .RCV_SLOTS(RCV_SLOTS), .ACK_DEPTH(ACK_DEPTH),
        .PENDING_DEPTH(PENDING_DEPTH), .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES)
    ) reorder (
        .clk(clk), .rst(rst), .cfg_rcv_wnd(cfg_rcv_wnd),
        .cfg_rcv_nxt_valid(cfg_rcv_nxt_valid), .cfg_rcv_nxt(cfg_rcv_nxt),
        .config_ready(), .s_seg_valid(push_valid), .s_seg_ready(push_ready),
        .s_seg_overflow(reorder_input_overflow),
        .s_seg_frg(push_frg), .s_seg_ts(push_ts), .s_seg_sn(push_sn),
        .s_seg_len(push_len),
        .s_payload_axis_tdata(reorder_payload_tdata),
        .s_payload_axis_tkeep(reorder_payload_tkeep),
        .s_payload_axis_tvalid(reorder_payload_tvalid),
        .s_payload_axis_tready(push_payload_ready), .s_payload_axis_tlast(reorder_payload_tlast),
        .m_payload_write(m_payload_write), .m_payload_slot(m_payload_slot),
        .m_payload_offset(m_payload_offset), .m_payload_data(m_payload_data),
        .m_payload_keep(m_payload_keep), .m_payload_last(m_payload_last),
        .m_payload_write_ready(m_payload_write_ready),
        .packet_done(dispatch_packet_commit), .packet_error(dispatch_packet_commit_error),
        .packet_ready(),
        .packet_fault(reorder_packet_fault),
        .m_ack_valid(m_ack_valid), .m_ack_ready(m_ack_ready),
        .m_ack_sn(m_ack_sn), .m_ack_ts(m_ack_ts),
        .m_seg_valid(ordered_valid), .m_seg_ready(ordered_ready),
        .m_seg_slot(ordered_slot), .m_seg_sn(), .m_seg_frg(ordered_frg),
        .m_seg_len(ordered_len), .release_valid(release_valid), .release_slot(release_slot),
        .rcv_nxt(rcv_nxt), .rcv_wnd(rcv_wnd), .queued_count(queued_count),
        .slot_count(slot_count), .slot_allocated(rx_slot_allocated), .pending_count(), .ack_count(),
        .ack_committed_count(m_ack_pending), .busy(reorder_busy),
        .error_valid(reorder_error_valid), .error_code(reorder_error_code),
        .stat_duplicate_count(), .stat_old_count(), .stat_outside_count(),
        .stat_commit_count(), .stat_abort_count(), .stat_error_count()
    );

    assign ordered_ready = cfg_stream ? stream_ordered_ready : message_ordered_ready;
    assign release_valid_int = cfg_stream ? stream_release_valid : message_release_valid;
    assign release_slot_int = cfg_stream ? stream_release_slot : message_release_slot;
    always_ff @(posedge clk) begin
        if (rst) begin
            release_valid <= 1'b0;
            release_slot <= 0;
        end else begin
            release_valid <= release_valid_int;
            if (release_valid_int) begin
                release_slot <= release_slot_int;
            end
        end
    end
    assign m_msg_valid = !cfg_stream && message_m_msg_valid;
    assign msg_done = !cfg_stream && message_msg_done;
    assign m_axis_tdata = cfg_stream ? stream_axis_tdata : message_axis_tdata;
    assign m_axis_tkeep = cfg_stream ? stream_axis_tkeep : message_axis_tkeep;
    assign m_axis_tvalid = cfg_stream ? stream_axis_tvalid : message_axis_tvalid;
    assign m_axis_tlast = cfg_stream ? stream_axis_tlast : message_axis_tlast;
    assign m_mem_read_valid = cfg_stream ? stream_mem_read_valid : message_mem_read_valid;
    assign m_mem_read_slot = cfg_stream ? stream_mem_read_slot : message_mem_read_slot;
    assign m_mem_read_offset = cfg_stream ? stream_mem_read_offset : message_mem_read_offset;
    assign m_mem_read_bytes = cfg_stream ? stream_mem_read_bytes : message_mem_read_bytes;

    kcp_rx_message #(
        .RCV_SLOTS(RCV_SLOTS), .SEG_DEPTH(SEG_DEPTH), .MSG_DEPTH(MSG_DEPTH),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES), .MEM_READ_LATENCY(MEM_READ_LATENCY)
    ) message (
        .clk(clk), .rst(rst || cfg_stream),
        .s_seg_valid(ordered_valid && !cfg_stream), .s_seg_ready(message_ordered_ready),
        .s_seg_frg(ordered_frg), .s_seg_slot(ordered_slot), .s_seg_len(ordered_len),
        .m_msg_valid(message_m_msg_valid), .m_msg_ready(m_msg_ready && !cfg_stream),
        .m_msg_length(m_msg_length), .m_msg_fragments(m_msg_fragments),
        .m_mem_read_valid(message_mem_read_valid), .m_mem_read_ready(m_mem_read_ready),
        .m_mem_read_slot(message_mem_read_slot),
        .m_mem_read_offset(message_mem_read_offset), .m_mem_read_bytes(message_mem_read_bytes),
        .s_mem_read_data(s_mem_read_data), .s_mem_read_response_valid(s_mem_read_response_valid),
        .m_axis_tdata(message_axis_tdata), .m_axis_tkeep(message_axis_tkeep),
        .m_axis_tvalid(message_axis_tvalid), .m_axis_tready(m_axis_tready && !cfg_stream),
        .m_axis_tlast(message_axis_tlast), .release_valid(message_release_valid),
        .release_slot(message_release_slot), .msg_done(message_msg_done), .busy(message_busy),
        .segment_count(), .message_count(), .error_valid(message_error_valid),
        .error_code(message_error_code), .error_sticky(message_error_sticky),
        .stat_message_count(), .stat_fragment_count(), .stat_error_count()
    );

    kcp_rx_stream #(
        .RCV_SLOTS(RCV_SLOTS), .SEG_DEPTH(SEG_DEPTH),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD_BYTES), .MEM_READ_LATENCY(MEM_READ_LATENCY)
    ) stream (
        .clk(clk), .rst(rst || !cfg_stream),
        .s_seg_valid(ordered_valid && cfg_stream), .s_seg_ready(stream_ordered_ready),
        .s_seg_slot(ordered_slot), .s_seg_len(ordered_len),
        .m_mem_read_valid(stream_mem_read_valid), .m_mem_read_ready(m_mem_read_ready),
        .m_mem_read_slot(stream_mem_read_slot),
        .m_mem_read_offset(stream_mem_read_offset), .m_mem_read_bytes(stream_mem_read_bytes),
        .s_mem_read_data(s_mem_read_data), .s_mem_read_response_valid(s_mem_read_response_valid),
        .m_axis_tdata(stream_axis_tdata), .m_axis_tkeep(stream_axis_tkeep),
        .m_axis_tvalid(stream_axis_tvalid), .m_axis_tready(m_axis_tready && cfg_stream),
        .m_axis_tlast(stream_axis_tlast), .release_valid(stream_release_valid),
        .release_slot(stream_release_slot), .busy(stream_busy), .segment_count(),
        .error_valid(stream_error_valid), .error_code(stream_error_code),
        .error_sticky(stream_error_sticky), .stat_segment_count(), .stat_error_count()
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            current_cmd <= 0;
            packet_error_seen_reg <= 1'b0;
            stat_packet_error_count <= 0;
        end else begin
            // Command of the segment whose payload is streaming; latched at
            // each header handshake, which always precedes that payload.
            if (hdr_valid && hdr_ready) begin
                current_cmd <= hdr_cmd;
            end
            if (dispatch_packet_commit) begin
                packet_error_seen_reg <= 1'b0;
            end
            // Count at most one packet error per datagram.
            if ((parser_done && parser_error) || reorder_error_valid) begin
                if (!packet_error_seen_reg) begin
                    stat_packet_error_count <= stat_packet_error_count + 1'b1;
                end
                packet_error_seen_reg <= 1'b1;
            end
            if (dispatch_packet_discard) begin
                packet_error_seen_reg <= 1'b0;
            end
        end
    end

    always_comb begin
        error_valid = (parser_done && parser_error) || reorder_error_valid ||
                      (cfg_stream ? stream_error_valid : message_error_valid);
        if (parser_done && parser_error) begin
            error_code = {1'b0, parser_error_code};
        end else if (reorder_error_valid) begin
            error_code = {1'b0, reorder_error_code};
        end else if (cfg_stream) begin
            error_code = {1'b0, stream_error_code} | 4'h8;
        end else begin
            error_code = {1'b0, message_error_code} | 4'h8;
        end
        error_sticky = cfg_stream ? stream_error_sticky : message_error_sticky;
        busy = parser_busy || dispatch_busy || reorder_busy || parser_done ||
               payload_fifo_count != 0 || completion_pending_reg ||
               (cfg_stream ? stream_busy : message_busy);
        reconnect_ready = !parser_busy && !dispatch_busy && !reorder_busy &&
                          !parser_done && payload_fifo_count == 0 &&
                          !completion_pending_reg && !error_sticky;
    end
endmodule

`default_nettype wire
