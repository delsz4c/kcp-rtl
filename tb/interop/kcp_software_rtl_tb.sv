`timescale 1ns / 1ps
`default_nettype none

module kcp_software_rtl_tb;
    localparam logic [31:0] CONV = 32'h11223344;
    localparam int unsigned RCV_SLOTS = 256;
    localparam int unsigned MAX_PAYLOAD = 1376;
    localparam int unsigned MAX_MESSAGE = 16384;

    import "DPI-C" function int kcp_dpi_create(input int unsigned conv);
    import "DPI-C" function void kcp_dpi_destroy();
    import "DPI-C" function int kcp_dpi_send(input byte unsigned data[], input int length);
    import "DPI-C" function int kcp_dpi_recv(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_input(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_update(input int unsigned current_ms);
    import "DPI-C" function void kcp_dpi_flush();
    import "DPI-C" function int kcp_dpi_output_read(output byte unsigned data[]);
    import "DPI-C" function int kcp_dpi_waitsnd();
    import "DPI-C" function int kcp_dpi_output_overflow();
    import "DPI-C" function int kcp_dpi_gold_create(input int unsigned conv);
    import "DPI-C" function void kcp_dpi_gold_destroy();
    import "DPI-C" function int kcp_dpi_gold_send(input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_dpi_gold_update(input int unsigned current_ms);
    import "DPI-C" function int kcp_dpi_gold_output_read(output byte unsigned data[]);

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [63:0] parser_tdata;
    logic [7:0] parser_tkeep;
    logic parser_tvalid;
    logic parser_tready;
    logic parser_tlast;
    logic parser_tuser;
    logic parser_hdr_valid;
    logic parser_hdr_ready;
    logic [31:0] parser_hdr_conv;
    logic [7:0] parser_hdr_cmd;
    logic [7:0] parser_hdr_frg;
    logic [15:0] parser_hdr_wnd;
    logic [31:0] parser_hdr_ts;
    logic [31:0] parser_hdr_sn;
    logic [31:0] parser_hdr_una;
    logic [31:0] parser_hdr_len;
    logic [63:0] parser_payload_tdata;
    logic [7:0] parser_payload_tkeep;
    logic parser_payload_tvalid;
    logic parser_payload_tready;
    logic parser_payload_tlast;
    logic parser_packet_done;
    logic parser_packet_error;
    logic [2:0] parser_error_code;
    logic [7:0] parser_current_cmd;

    logic reorder_seg_ready;
    logic [63:0] payload_read_data;
    logic payload_write;
    logic [7:0] payload_write_slot;
    logic [15:0] payload_write_offset;
    logic [63:0] payload_write_data;
    logic [7:0] payload_write_keep;
    logic payload_read_valid;
    logic [7:0] payload_read_slot;
    logic [15:0] payload_read_offset;
    logic [3:0] payload_read_bytes;
    byte unsigned payload_memory [0:RCV_SLOTS-1][0:MAX_PAYLOAD-1];

    logic ack_valid;
    logic ack_ready;
    logic [31:0] ack_sn;
    logic [31:0] ack_ts;
    logic ordered_seg_valid;
    logic ordered_seg_ready;
    logic [7:0] ordered_seg_slot;
    logic [7:0] ordered_seg_frg;
    logic [15:0] ordered_seg_len;
    logic release_valid;
    logic [7:0] release_slot;
    logic [31:0] rcv_nxt;
    logic [15:0] rcv_wnd;
    logic [15:0] queued_count;
    logic [15:0] slot_count;

    logic msg_valid;
    logic [31:0] msg_length;
    logic [7:0] msg_fragments;
    logic [63:0] msg_tdata;
    logic [7:0] msg_tkeep;
    logic msg_tvalid;
    logic msg_tlast;
    logic msg_done;
    logic reorder_error_valid;
    logic [2:0] reorder_error_code;
    logic message_error_valid;
    logic [2:0] message_error_code;
    logic message_error_sticky;
    logic dispatch_event_overflow;
    logic dispatch_packet_commit;
    logic dispatch_packet_commit_error;
    logic dispatch_packet_pause;
    logic reorder_input_overflow;
    logic reorder_packet_fault;
    logic parser_abort_req;
    logic parser_abort;
    logic packet_error;

    logic ack_hdr_valid;
    logic ack_hdr_ready;
    logic [31:0] ack_hdr_una;
    logic [63:0] ack_tx_tdata;
    logic [7:0] ack_tx_tkeep;
    logic ack_tx_tvalid;
    logic ack_tx_tlast;
    logic ack_tx_tuser;
    logic ack_tx_done;
    logic ack_tx_error;

    logic data_hdr_valid;
    logic data_hdr_ready;
    logic [7:0] data_hdr_frg;
    logic [31:0] data_hdr_sn;
    logic [31:0] data_hdr_una;
    logic [31:0] data_hdr_len;
    logic [63:0] data_payload_tdata;
    logic [7:0] data_payload_tkeep;
    logic data_payload_tvalid;
    logic data_payload_tready;
    logic data_payload_tlast;
    logic reorder_payload_tready;
    logic [63:0] data_tx_tdata;
    logic [1:0] data_beat_index_reg;
    logic [31:0] data_ts_reg;
    logic [7:0] data_tx_tkeep;
    logic data_tx_tvalid;
    logic data_tx_tlast;
    logic data_tx_tuser;
    logic data_tx_done;
    logic data_tx_error;
    logic data_tx_busy;
    logic app_msg_valid;
    logic app_msg_ready;
    logic [31:0] app_msg_length;
    logic [63:0] app_payload_tdata;
    logic [7:0] app_payload_tkeep;
    logic app_payload_tvalid;
    logic app_payload_tready;
    logic app_payload_tlast;
    logic frag_seg_valid;
    logic [7:0] frag_seg_frg;
    logic [31:0] frag_seg_len;
    logic [63:0] frag_payload_tdata;
    logic [7:0] frag_payload_tkeep;
    logic frag_payload_tvalid;
    logic frag_payload_tlast;
    logic tx_msg_done;
    logic tx_msg_error;
    logic tx_seg_ready;
    logic tx_window_payload_ready;
    logic tx_req_valid;
    logic tx_req_ready;
    logic [31:0] tx_req_sn;
    logic [7:0] tx_req_frg;
    logic [31:0] tx_req_len;
    logic [6:0] tx_req_slot;
    logic [31:0] tx_req_ts;
    logic [31:0] tx_req_una;
    logic [15:0] tx_req_wnd;
    logic [1:0] tx_req_reason;
    logic tx_req_cancel;
    logic tx_payload_req_ready;
    logic tx_payload_done;
    logic tx_request_done;
    logic tx_request_start;
    logic tx_payload_abort;
    logic [31:0] tx_active_req_sn;
    logic [31:0] tx_active_req_len;
    logic tx_message_error_sticky;
    logic tx_window_error_sticky;
    logic tx_error_sticky;
    logic tx_input_ready;
    logic tx_packet_ready;
    logic tx_mem_write;
    logic [6:0] tx_mem_write_slot;
    logic [15:0] tx_mem_write_offset;
    logic [63:0] tx_mem_write_data;
    logic [7:0] tx_mem_write_keep;
    logic tx_mem_read_valid;
    logic [6:0] tx_mem_read_slot;
    logic [15:0] tx_mem_read_offset;
    logic [3:0] tx_mem_read_bytes;
    logic [63:0] tx_mem_read_data;
    byte unsigned tx_memory [0:127][0:MAX_PAYLOAD-1];
    logic [31:0] tx_snd_una;
    logic [31:0] tx_snd_nxt;
    logic dispatch_push_valid;
    logic reorder_push_valid;
    logic [7:0] dispatch_push_frg;
    logic [31:0] dispatch_push_ts;
    logic [31:0] dispatch_push_sn;
    logic [31:0] dispatch_push_len;
    logic dispatch_tx_valid;
    logic [7:0] dispatch_tx_cmd;
    logic [31:0] dispatch_tx_sn;
    logic [31:0] dispatch_tx_ts;
    logic [31:0] dispatch_tx_una;
    logic [15:0] dispatch_tx_wnd;
    logic dispatch_tx_done;
    logic [31:0] tx_timeout_count;
    logic [31:0] tx_fast_count;
    logic [31:0] sim_ms = 0;
    logic gold_compare_enable = 1;
    logic drop_next_rtl_push = 0;
    logic retrans_compare_pending = 0;
    integer rtl_drop_count = 0;
    byte unsigned dropped_frame [0:2047];
    integer dropped_frame_length = 0;
    logic [31:0] dropped_sn = 0;
    logic rtl_tx_network_pause = 0;
    byte unsigned fast_message [0:2999];
    byte unsigned retrans_message [0:99];

    byte unsigned io_buffer [0:4095];
    byte unsigned app_buffer [0:MAX_MESSAGE-1];
    byte unsigned recv_buffer [0:MAX_MESSAGE-1];
    byte unsigned ack_frame [0:2047];
    byte unsigned data_frame [0:2047];
    byte unsigned gold_buffer [0:4095];
    byte unsigned gold_segments [0:31][0:MAX_PAYLOAD+23];
    integer gold_lengths [0:31];
    integer gold_segment_count = 0;
    integer data_tx_segment_count = 0;
    integer ack_frame_length = 0;
    integer data_frame_length = 0;

    byte unsigned software_messages [0:3][0:MAX_MESSAGE-1];
    integer software_lengths [0:3];
    byte unsigned rtl_messages [0:2][0:MAX_MESSAGE-1];
    integer rtl_lengths [0:2];
    byte unsigned rtl_received [0:3][0:MAX_MESSAGE-1];
    integer rtl_received_length [0:3];
    integer rtl_received_count = 0;
    integer app_active_length = -1;
    integer app_byte_count = 0;
    logic app_last_seen = 0;

    integer rtl_snd_nxt = 0;
    logic [31:0] software_rcv_nxt = 0;
    logic [63:0] rtl_ack_mask = 0;
    integer rtl_ack_count = 0;
    integer protocol_errors = 0;
    integer result;
    integer message_index;
    integer byte_index;
    integer wait_cycles;
    integer beat_count;
    string text;

    assign parser_abort_req = (parser_hdr_valid && dispatch_event_overflow) ||
                              (dispatch_push_valid && reorder_input_overflow);
    assign reorder_push_valid = dispatch_push_valid && !parser_abort;
    assign packet_error = parser_packet_error || reorder_packet_fault;

    always_ff @(posedge clk) begin
        if (rst) begin
            parser_abort <= 1'b0;
        end else begin
            parser_abort <= parser_abort_req;
        end
    end

    kcp_rx_parser parser (
        .clk(clk),
        .rst(rst),
        .cfg_conv(CONV),
        .abort_packet(parser_abort),
        .pause_input(dispatch_packet_pause),
        .s_axis_tdata(parser_tdata),
        .s_axis_tkeep(parser_tkeep),
        .s_axis_tvalid(parser_tvalid),
        .s_axis_tready(parser_tready),
        .s_axis_tlast(parser_tlast),
        .s_axis_tuser(parser_tuser),
        .m_hdr_valid(parser_hdr_valid),
        .m_hdr_ready(parser_hdr_ready),
        .m_hdr_conv(parser_hdr_conv),
        .m_hdr_cmd(parser_hdr_cmd),
        .m_hdr_frg(parser_hdr_frg),
        .m_hdr_wnd(parser_hdr_wnd),
        .m_hdr_ts(parser_hdr_ts),
        .m_hdr_sn(parser_hdr_sn),
        .m_hdr_una(parser_hdr_una),
        .m_hdr_len(parser_hdr_len),
        .m_payload_axis_tdata(parser_payload_tdata),
        .m_payload_axis_tkeep(parser_payload_tkeep),
        .m_payload_axis_tvalid(parser_payload_tvalid),
        .m_payload_axis_tready(parser_payload_tready),
        .m_payload_axis_tlast(parser_payload_tlast),
        .busy(),
        .packet_done(parser_packet_done),
        .packet_error(parser_packet_error),
        .packet_error_code(parser_error_code)
    );

    kcp_rx_dispatch dispatcher (
        .clk(clk),
        .rst(rst),
        .s_hdr_valid(parser_hdr_valid),
        .s_hdr_ready(parser_hdr_ready),
        .s_hdr_cmd(parser_hdr_cmd),
        .s_hdr_frg(parser_hdr_frg),
        .s_hdr_ts(parser_hdr_ts),
        .s_hdr_sn(parser_hdr_sn),
        .s_hdr_una(parser_hdr_una),
        .s_hdr_wnd(parser_hdr_wnd),
        .s_hdr_len(parser_hdr_len),
        .packet_done(parser_packet_done),
        .packet_error(packet_error),
        .abort_packet(parser_abort),
        .completion_pending(parser_packet_done),
        .m_push_valid(dispatch_push_valid),
        .m_push_ready(reorder_seg_ready && !parser_abort),
        .m_push_frg(dispatch_push_frg),
        .m_push_ts(dispatch_push_ts),
        .m_push_sn(dispatch_push_sn),
        .m_push_len(dispatch_push_len),
        .m_input_valid(dispatch_tx_valid),
        .m_input_ready(tx_input_ready),
        .m_input_cmd(dispatch_tx_cmd),
        .m_input_ts(dispatch_tx_ts),
        .m_input_sn(dispatch_tx_sn),
        .m_input_una(dispatch_tx_una),
        .m_input_wnd(dispatch_tx_wnd),
        .m_packet_done(dispatch_tx_done),
        .m_packet_ready(tx_packet_ready),
        .busy(),
        .event_count(),
        .event_overflow(dispatch_event_overflow),
        .packet_pause(dispatch_packet_pause),
        .packet_commit(dispatch_packet_commit),
        .packet_commit_error(dispatch_packet_commit_error)
    );

    assign parser_payload_tready = parser_current_cmd == 81 ? reorder_payload_tready : 1'b1;

    kcp_rx_reorder #(
        .RCV_SLOTS(RCV_SLOTS),
        .ACK_DEPTH(64),
        .PENDING_DEPTH(64),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD)
    ) reorder (
        .clk(clk),
        .rst(rst),
        .cfg_rcv_wnd(16'd128),
        .cfg_rcv_nxt_valid(1'b0),
        .cfg_rcv_nxt(32'd0),
        .config_ready(),
        .s_seg_valid(reorder_push_valid),
        .s_seg_ready(reorder_seg_ready),
        .s_seg_overflow(reorder_input_overflow),
        .s_seg_frg(dispatch_push_frg),
        .s_seg_ts(dispatch_push_ts),
        .s_seg_sn(dispatch_push_sn),
        .s_seg_len(dispatch_push_len),
        .s_payload_axis_tdata(parser_payload_tdata),
        .s_payload_axis_tkeep(parser_payload_tkeep),
        .s_payload_axis_tvalid(parser_payload_tvalid && parser_current_cmd == 81),
        .s_payload_axis_tready(reorder_payload_tready),
        .s_payload_axis_tlast(parser_payload_tlast),
        .m_payload_write(payload_write),
        .m_payload_slot(payload_write_slot),
        .m_payload_offset(payload_write_offset),
        .m_payload_data(payload_write_data),
        .m_payload_keep(payload_write_keep),
        .m_payload_last(), .m_payload_write_ready(1'b1),
        .packet_done(dispatch_packet_commit),
        .packet_error(dispatch_packet_commit_error),
        .packet_ready(),
        .packet_fault(reorder_packet_fault),
        .m_ack_valid(ack_valid),
        .m_ack_ready(ack_ready),
        .m_ack_sn(ack_sn),
        .m_ack_ts(ack_ts),
        .m_seg_valid(ordered_seg_valid),
        .m_seg_ready(ordered_seg_ready),
        .m_seg_slot(ordered_seg_slot),
        .m_seg_sn(),
        .m_seg_frg(ordered_seg_frg),
        .m_seg_len(ordered_seg_len),
        .release_valid(release_valid),
        .release_slot(release_slot),
        .rcv_nxt(rcv_nxt),
        .rcv_wnd(rcv_wnd),
        .queued_count(queued_count),
        .slot_count(slot_count),
        .pending_count(),
        .ack_count(),
        .busy(),
        .error_valid(reorder_error_valid),
        .error_code(reorder_error_code),
        .stat_duplicate_count(),
        .stat_old_count(),
        .stat_outside_count(),
        .stat_commit_count(),
        .stat_abort_count(),
        .stat_error_count()
    );

    kcp_rx_message #(
        .RCV_SLOTS(RCV_SLOTS),
        .SEG_DEPTH(128),
        .MSG_DEPTH(16),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD)
    ) message (
        .clk(clk),
        .rst(rst),
        .s_seg_valid(ordered_seg_valid),
        .s_seg_ready(ordered_seg_ready),
        .s_seg_frg(ordered_seg_frg),
        .s_seg_slot(ordered_seg_slot),
        .s_seg_len(ordered_seg_len),
        .m_msg_valid(msg_valid),
        .m_msg_ready(1'b1),
        .m_msg_length(msg_length),
        .m_msg_fragments(msg_fragments),
        .m_mem_read_valid(payload_read_valid), .m_mem_read_ready(1'b1),
        .m_mem_read_slot(payload_read_slot),
        .m_mem_read_offset(payload_read_offset),
        .m_mem_read_bytes(payload_read_bytes),
        .s_mem_read_data(payload_read_data),
        .m_axis_tdata(msg_tdata),
        .m_axis_tkeep(msg_tkeep),
        .m_axis_tvalid(msg_tvalid),
        .m_axis_tready(1'b1),
        .m_axis_tlast(msg_tlast),
        .release_valid(release_valid),
        .release_slot(release_slot),
        .msg_done(msg_done),
        .busy(),
        .segment_count(),
        .message_count(),
        .error_valid(message_error_valid),
        .error_code(message_error_code),
        .error_sticky(message_error_sticky),
        .stat_message_count(),
        .stat_fragment_count(),
        .stat_error_count()
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            parser_current_cmd <= 0;
        end else if (parser_hdr_valid && parser_hdr_ready) begin
            parser_current_cmd <= parser_hdr_cmd;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            payload_read_data <= 0;
        end else begin
            if (payload_write) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (payload_write_keep[lane]) begin
                        payload_memory[payload_write_slot][payload_write_offset + lane] <=
                            payload_write_data[lane*8 +: 8];
                    end
                end
            end
            if (payload_read_valid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (lane < payload_read_bytes) begin
                        payload_read_data[lane*8 +: 8] <=
                            payload_memory[payload_read_slot][payload_read_offset + lane];
                    end else begin
                        payload_read_data[lane*8 +: 8] <= 0;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            tx_mem_read_data <= 0;
        end else begin
            if (tx_mem_write) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (tx_mem_write_keep[lane]) begin
                        tx_memory[tx_mem_write_slot][tx_mem_write_offset + lane] <=
                            tx_mem_write_data[lane*8 +: 8];
                    end
                end
            end
            if (tx_mem_read_valid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (lane < tx_mem_read_bytes) begin
                        tx_mem_read_data[lane*8 +: 8] <=
                            tx_memory[tx_mem_read_slot][tx_mem_read_offset + lane];
                    end else begin
                        tx_mem_read_data[lane*8 +: 8] <= 0;
                    end
                end
            end
        end
    end

    assign ack_hdr_valid = ack_valid;
    assign ack_ready = ack_hdr_ready;
    assign ack_hdr_una = rcv_nxt;

    kcp_tx_segment ack_encoder (
        .clk(clk),
        .rst(rst),
        .s_hdr_valid(ack_hdr_valid),
        .s_hdr_ready(ack_hdr_ready),
        .s_hdr_conv(CONV),
        .s_hdr_cmd(8'd82),
        .s_hdr_frg(8'd0),
        .s_hdr_wnd(rcv_wnd),
        .s_hdr_ts(ack_ts),
        .s_hdr_sn(ack_sn),
        .s_hdr_una(ack_hdr_una),
        .s_hdr_len(32'd0),
        .s_payload_axis_tdata(64'd0),
        .s_payload_axis_tkeep(8'd0),
        .s_payload_axis_tvalid(1'b0),
        .s_payload_axis_tready(),
        .s_payload_axis_tlast(1'b0),
        .m_axis_tdata(ack_tx_tdata),
        .m_axis_tkeep(ack_tx_tkeep),
        .m_axis_tvalid(ack_tx_tvalid),
        .m_axis_tready(1'b1),
        .m_axis_tlast(ack_tx_tlast),
        .m_axis_tuser(ack_tx_tuser),
        .busy(),
        .frame_done(ack_tx_done),
        .frame_error(ack_tx_error)
    );

    assign tx_error_sticky = tx_message_error_sticky || tx_window_error_sticky;
    assign data_hdr_valid = tx_req_valid && tx_payload_req_ready &&
                            !tx_error_sticky && !tx_payload_abort && !tx_req_cancel;
    assign tx_req_ready = data_hdr_ready && tx_payload_req_ready && !tx_error_sticky;
    assign data_hdr_frg = tx_req_frg;
    assign data_hdr_sn = tx_req_sn;
    assign data_hdr_una = tx_req_una;
    assign data_hdr_len = tx_req_len;
    assign tx_request_done = tx_payload_done ||
                             (tx_active_req_len == 0 && data_tx_done);
    assign tx_request_start = data_tx_tvalid && !rtl_tx_network_pause &&
                              data_beat_index_reg == 0;
    always_ff @(posedge clk) begin
        if (rst) begin
            data_beat_index_reg <= 0;
            data_ts_reg <= 0;
        end else begin
            if (tx_request_start) begin
                data_ts_reg <= sim_ms;
            end
            if (data_tx_tvalid && !rtl_tx_network_pause) begin
                if (data_tx_tlast) begin
                    data_beat_index_reg <= 0;
                end else if (data_beat_index_reg < 2) begin
                    data_beat_index_reg <= data_beat_index_reg + 1'b1;
                end
            end
        end
    end
    kcp_tx_window #(
        .SND_SLOTS(128),
        .MAX_PAYLOAD_BYTES(MAX_PAYLOAD)
    ) tx_window (
        .clk(clk),
        .rst(rst),
        .current_ms(sim_ms),
        .rx_rto(32'd200),
        .cfg_snd_wnd(16'd128),
        .cfg_nocwnd(1'b1),
        .cfg_nodelay(2'd1),
        .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5),
        .cfg_dead_link(32'd20),
        .session_resume(1'b0),
        .rx_nxt(rcv_nxt),
        .rx_wnd(rcv_wnd),
        .s_seg_valid(frag_seg_valid),
        .s_seg_ready(tx_seg_ready),
        .s_seg_frg(frag_seg_frg),
        .s_seg_len(frag_seg_len),
        .s_payload_axis_tdata(frag_payload_tdata),
        .s_payload_axis_tkeep(frag_payload_tkeep),
        .s_payload_axis_tvalid(frag_payload_tvalid),
        .s_payload_axis_tready(tx_window_payload_ready),
        .s_payload_axis_tlast(frag_payload_tlast),
        .payload_abort(tx_payload_abort),
        .m_payload_write(tx_mem_write),
        .m_payload_slot(tx_mem_write_slot),
        .m_payload_offset(tx_mem_write_offset),
        .m_payload_data(tx_mem_write_data),
        .m_payload_keep(tx_mem_write_keep),
        .m_payload_last(), .m_payload_write_ready(1'b1),
        .input_valid(dispatch_tx_valid),
        .input_cmd(dispatch_tx_cmd),
        .input_sn(dispatch_tx_sn),
        .input_ts(dispatch_tx_ts),
        .input_una(dispatch_tx_una),
        .input_wnd(dispatch_tx_wnd),
        .input_ready(tx_input_ready),
        .packet_done(dispatch_tx_done),
        .packet_ready(tx_packet_ready),
        .m_req_valid(tx_req_valid),
        .m_req_ready(tx_req_ready),
        .m_req_sn(tx_req_sn),
        .m_req_frg(tx_req_frg),
        .m_req_len(tx_req_len),
        .m_req_slot(tx_req_slot),
        .m_req_ts(tx_req_ts),
        .m_req_una(tx_req_una),
        .m_req_wnd(tx_req_wnd),
        .m_req_reason(tx_req_reason),
        .m_req_cancel(tx_req_cancel),
        .request_done(tx_request_done),
        .request_done_sn(tx_active_req_sn),
        .request_start(tx_request_start),
        .active_req_sn(tx_active_req_sn),
        .active_req_len(tx_active_req_len),
        .snd_una(tx_snd_una),
        .snd_nxt(tx_snd_nxt),
        .rmt_wnd(),
        .inflight_count(),
        .dead_link(),
        .error_sticky(tx_window_error_sticky),
        .busy(),
        .stat_ack_count(),
        .stat_timeout_count(tx_timeout_count),
        .stat_fast_count(tx_fast_count)
    );

    kcp_tx_payload #(
        .SND_SLOTS(128)
    ) tx_payload (
        .clk(clk),
        .rst(rst),
        .s_req_valid(tx_req_valid && data_hdr_ready && !tx_error_sticky && !tx_payload_abort && !tx_req_cancel),
        .s_req_ready(tx_payload_req_ready),
        .s_req_slot(tx_req_slot),
        .s_req_len(tx_req_len),
        .m_mem_read_valid(tx_mem_read_valid), .m_mem_read_ready(1'b1),
        .m_mem_read_slot(tx_mem_read_slot),
        .m_mem_read_offset(tx_mem_read_offset),
        .m_mem_read_bytes(tx_mem_read_bytes),
        .s_mem_read_data(tx_mem_read_data),
        .m_axis_tdata(data_payload_tdata),
        .m_axis_tkeep(data_payload_tkeep),
        .m_axis_tvalid(data_payload_tvalid),
        .m_axis_tready(data_payload_tready),
        .m_axis_tlast(data_payload_tlast),
        .request_done(tx_payload_done),
        .busy()
    );

    kcp_tx_message fragmenter (
        .clk(clk),
        .rst(rst),
        .s_msg_valid(app_msg_valid),
        .s_msg_ready(app_msg_ready),
        .s_msg_length(app_msg_length),
        .s_axis_tdata(app_payload_tdata),
        .s_axis_tkeep(app_payload_tkeep),
        .s_axis_tvalid(app_payload_tvalid),
        .s_axis_tready(app_payload_tready),
        .s_axis_tlast(app_payload_tlast),
        .m_seg_valid(frag_seg_valid),
        .m_seg_ready(tx_seg_ready),
        .m_seg_frg(frag_seg_frg),
        .m_seg_len(frag_seg_len),
        .m_payload_axis_tdata(frag_payload_tdata),
        .m_payload_axis_tkeep(frag_payload_tkeep),
        .m_payload_axis_tvalid(frag_payload_tvalid),
        .m_payload_axis_tready(tx_window_payload_ready),
        .m_payload_axis_tlast(frag_payload_tlast),
        .payload_abort(tx_payload_abort),
        .msg_done(tx_msg_done),
        .busy(),
        .error_valid(tx_msg_error),
        .error_code(),
        .error_sticky(tx_message_error_sticky)
    );

    kcp_tx_segment data_encoder (
        .clk(clk),
        .rst(rst),
        .s_hdr_valid(data_hdr_valid),
        .s_hdr_ready(data_hdr_ready),
        .s_hdr_conv(CONV),
        .s_hdr_cmd(8'd81),
        .s_hdr_frg(data_hdr_frg),
        .s_hdr_wnd(tx_req_wnd),
        .s_hdr_ts(tx_req_ts),
        .s_hdr_sn(data_hdr_sn),
        .s_hdr_una(data_hdr_una),
        .s_hdr_len(data_hdr_len),
        .s_payload_axis_tdata(data_payload_tdata),
        .s_payload_axis_tkeep(data_payload_tkeep),
        .s_payload_axis_tvalid(data_payload_tvalid),
        .s_payload_axis_tready(data_payload_tready),
        .s_payload_axis_tlast(data_payload_tlast),
        .m_axis_tdata(data_tx_tdata),
        .m_axis_tkeep(data_tx_tkeep),
        .m_axis_tvalid(data_tx_tvalid),
        .m_axis_tready(!rtl_tx_network_pause),
        .m_axis_tlast(data_tx_tlast),
        .m_axis_tuser(data_tx_tuser),
        .busy(data_tx_busy),
        .frame_done(data_tx_done),
        .frame_error(data_tx_error)
    );

    always @(posedge clk) begin
        if (!rst) begin
            if (ack_tx_tvalid) begin
                beat_count = 0;
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (ack_tx_tkeep[lane]) begin
                        ack_frame[ack_frame_length + beat_count] = ack_tx_tdata[lane*8 +: 8];
                        beat_count = beat_count + 1;
                    end
                end
                ack_frame_length = ack_frame_length + beat_count;
                if (ack_tx_tlast) begin
                    result = kcp_dpi_input(ack_frame, ack_frame_length);
                    if (result != 0 || ack_tx_tuser) begin
                        $fatal(1, "software rejected RTL ACK: %0d", result);
                    end
                    ack_frame_length = 0;
                end
            end
            if (data_tx_tvalid && !rtl_tx_network_pause) begin
                beat_count = 0;
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (data_tx_tkeep[lane]) begin
                        if (data_beat_index_reg == 1 && lane < 4) begin
                            data_frame[data_frame_length + beat_count] = data_ts_reg[lane*8 +: 8];
                        end else begin
                            data_frame[data_frame_length + beat_count] = data_tx_tdata[lane*8 +: 8];
                        end
                        beat_count = beat_count + 1;
                    end
                end
                data_frame_length = data_frame_length + beat_count;
                if (data_tx_tlast) begin
                    if (gold_compare_enable) begin
                        if (data_tx_segment_count >= gold_segment_count ||
                            data_frame_length != gold_lengths[data_tx_segment_count]) begin
                            $fatal(1, "RTL TX segment %0d length %0d does not match C gold %0d (SN=%0d cmd=%0d)",
                                   data_tx_segment_count, data_frame_length,
                                   gold_lengths[data_tx_segment_count],
                                   {data_frame[15], data_frame[14], data_frame[13], data_frame[12]},
                                   data_frame[4]);
                        end
                        for (int lane = 0; lane < data_frame_length; lane = lane + 1) begin
                            if (data_frame[lane] != gold_segments[data_tx_segment_count][lane]) begin
                                $fatal(1, "RTL TX segment %0d byte %0d differs from C gold: actual=%02x expected=%02x length=%0d SN=%0d",
                                       data_tx_segment_count, lane, data_frame[lane],
                                       gold_segments[data_tx_segment_count][lane], data_frame_length,
                                       {data_frame[15], data_frame[14], data_frame[13], data_frame[12]});
                            end
                        end
                    end
                    if (retrans_compare_pending &&
                        {data_frame[15], data_frame[14], data_frame[13], data_frame[12]} == dropped_sn) begin
                        if (data_frame_length != dropped_frame_length) begin
                            $fatal(1, "retransmission length mismatch");
                        end
                        for (int lane = 0; lane < data_frame_length; lane = lane + 1) begin
                            if ((lane < 8 || lane > 11) &&
                                data_frame[lane] != dropped_frame[lane]) begin
                                $fatal(1, "retransmission differs at byte %0d", lane);
                            end
                        end
                        retrans_compare_pending = 0;
                    end
                    data_tx_segment_count = data_tx_segment_count + 1;
                    if (drop_next_rtl_push) begin
                        drop_next_rtl_push = 0;
                        rtl_drop_count = rtl_drop_count + 1;
                        dropped_frame_length = data_frame_length;
                        dropped_sn = {data_frame[15], data_frame[14], data_frame[13], data_frame[12]};
                        for (int lane = 0; lane < data_frame_length; lane = lane + 1) begin
                            dropped_frame[lane] = data_frame[lane];
                        end
                        retrans_compare_pending = 1;
                    end else begin
                        result = kcp_dpi_input(data_frame, data_frame_length);
                        if (result != 0) begin
                            $fatal(1, "software rejected RTL PUSH: %0d", result);
                        end
                    end
                    if (data_tx_tuser) begin
                        $fatal(1, "RTL TX framing error");
                    end
                    data_frame_length = 0;
                end
            end
            if (data_hdr_valid && data_hdr_ready) begin
                rtl_snd_nxt = rtl_snd_nxt + 1;
            end
            if (parser_hdr_valid && parser_hdr_ready && parser_hdr_cmd == 82) begin
                rtl_ack_count = rtl_ack_count + 1;
                software_rcv_nxt = parser_hdr_una;
                if (parser_hdr_sn < 64) begin
                    rtl_ack_mask[parser_hdr_sn[5:0]] = 1'b1;
                end
            end
            if (parser_packet_done && parser_packet_error) begin
                protocol_errors = protocol_errors + 1;
            end
            if (reorder_error_valid || message_error_valid || tx_msg_error) begin
                protocol_errors = protocol_errors + 1;
            end

            if (msg_done) begin
                if (app_active_length < 0 || app_byte_count != app_active_length ||
                    app_last_seen != (app_active_length != 0)) begin
                    $fatal(1, "RTL message boundary error length=%0d bytes=%0d",
                           app_active_length, app_byte_count);
                end
                rtl_received_length[rtl_received_count] = app_byte_count;
                for (int lane = 0; lane < app_byte_count; lane = lane + 1) begin
                    rtl_received[rtl_received_count][lane] = app_buffer[lane];
                end
                rtl_received_count = rtl_received_count + 1;
                app_active_length = -1;
            end
            if (msg_valid) begin
                app_active_length = msg_length;
                app_byte_count = 0;
                app_last_seen = 0;
            end
            if (msg_tvalid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (msg_tkeep[lane]) begin
                        app_buffer[app_byte_count] = msg_tdata[lane*8 +: 8];
                        app_byte_count = app_byte_count + 1;
                    end
                end
                if (msg_tlast) begin
                    app_last_seen = 1;
                end
            end
        end
    end

    task automatic load_gold_segments;
        integer length;
        integer offset;
        integer payload_length;
        integer index;
        begin
            while (1) begin
                length = kcp_dpi_gold_output_read(gold_buffer);
                if (length < 0) begin
                    break;
                end
                offset = 0;
                while (offset < length) begin
                    if (offset + 24 > length) begin
                        $fatal(1, "truncated C gold segment");
                    end
                    payload_length = gold_buffer[offset + 20] |
                                     (gold_buffer[offset + 21] << 8) |
                                     (gold_buffer[offset + 22] << 16) |
                                     (gold_buffer[offset + 23] << 24);
                    if (offset + 24 + payload_length > length) begin
                        $fatal(1, "C gold segment length overflow");
                    end
                    gold_lengths[gold_segment_count] = 24 + payload_length;
                    for (index = 0; index < 24 + payload_length; index = index + 1) begin
                        gold_segments[gold_segment_count][index] = gold_buffer[offset + index];
                    end
                    gold_segment_count = gold_segment_count + 1;
                    offset = offset + 24 + payload_length;
                end
            end
        end
    endtask

    task automatic parser_send_datagram(input byte unsigned data[], input int length);
        integer offset;
        integer count;
        begin
            offset = 0;
            while (offset < length) begin
                count = length - offset;
                if (count > 8) begin
                    count = 8;
                end
                @(negedge clk);
                parser_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1) begin
                    parser_tdata[lane*8 +: 8] = data[offset + lane];
                end
                parser_tkeep = (9'h001 << count) - 1'b1;
                parser_tvalid = 1;
                parser_tlast = offset + count == length;
                parser_tuser = 0;
                do begin
                    @(posedge clk);
                end while (!parser_tready);
                offset = offset + count;
            end
            @(negedge clk);
            parser_tvalid = 0;
            parser_tlast = 0;
            parser_tkeep = 0;
            while (!parser_packet_done) begin
                @(posedge clk);
            end
            @(negedge clk);
        end
    endtask

    task automatic drain_software_output;
        integer length;
        begin
            while (1) begin
                length = kcp_dpi_output_read(io_buffer);
                if (length < 0) begin
                    break;
                end
                parser_send_datagram(io_buffer, length);
            end
        end
    endtask

    task automatic send_rtl_message(input byte unsigned data[], input int length);
        integer sent;
        integer count;
        begin
            @(negedge clk);
            app_msg_length = length;
            app_msg_valid = 1;
            do begin
                @(posedge clk);
            end while (!app_msg_ready);
            @(negedge clk);
            app_msg_valid = 0;
            sent = 0;
            while (sent < length) begin
                count = length - sent;
                if (count > 8) begin
                    count = 8;
                end
                app_payload_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1) begin
                    app_payload_tdata[lane*8 +: 8] = data[sent + lane];
                end
                app_payload_tkeep = (9'h001 << count) - 1'b1;
                app_payload_tlast = sent + count == length;
                app_payload_tvalid = 1;
                do begin
                    @(posedge clk);
                end while (!app_payload_tready);
                sent = sent + count;
                @(negedge clk);
            end
            app_payload_tvalid = 0;
            app_payload_tlast = 0;
            app_payload_tkeep = 0;
            while (!tx_msg_done) begin
                @(negedge clk);
            end
        end
    endtask

    task automatic set_rtl_tx_network_pause(input logic pause);
        begin
            @(negedge clk);
            rtl_tx_network_pause = pause;
        end
    endtask

    always @(posedge clk) begin
        if ($test$plusargs("TX_PAYLOAD_TRACE") && fragmenter.state_reg == 2) begin
            $strobe("TX_PAYLOAD_STROBE t=%0t abort=%b transfer=%b error=%b last=%b expected=%b/%b next=%b/%b state=%0d",
                    $time, fragmenter.payload_abort, fragmenter.payload_transfer,
                    fragmenter.payload_error, fragmenter.m_payload_axis_tlast,
                    fragmenter.expected_keep_reg, fragmenter.expected_input_last_reg,
                    fragmenter.next_expected_keep, fragmenter.next_expected_input_last,
                    fragmenter.state_reg);
            $display("TX_PAYLOAD_TRACE t=%0t valid=%b/%b ready=%b transfer=%b error=%b actual=%b/%b expected=%b/%b next=%b/%b remain=%0d/%0d",
                     $time, app_payload_tvalid, frag_payload_tvalid, app_payload_tready,
                     fragmenter.payload_transfer, fragmenter.payload_error,
                     app_payload_tkeep, app_payload_tlast,
                     fragmenter.expected_keep_reg, fragmenter.expected_input_last_reg,
                     fragmenter.next_expected_keep, fragmenter.next_expected_input_last,
                     fragmenter.remaining_reg, fragmenter.segment_remaining_reg);
        end
        if ($test$plusargs("TX_ABORT_TRACE") && (tx_payload_abort || tx_error_sticky)) begin
            $display("TX_ABORT_TRACE t=%0t state=%0d frags=%0d remain=%0d/%0d expected=%b/%b actual=%b/%b ready=%b abort=%b sticky=%b/%b",
                     $time, fragmenter.state_reg, fragmenter.fragments_reg,
                     fragmenter.remaining_reg, fragmenter.segment_remaining_reg,
                     fragmenter.expected_keep_reg, fragmenter.expected_input_last_reg,
                     app_payload_tkeep, app_payload_tlast, app_payload_tready,
                     tx_payload_abort, tx_message_error_sticky, tx_window_error_sticky);
        end
    end

    initial begin
        parser_tdata = 0;
        parser_tkeep = 0;
        parser_tvalid = 0;
        parser_tlast = 0;
        parser_tuser = 0;
        app_msg_valid = 0;
        app_msg_length = 0;
        app_payload_tdata = 0;
        app_payload_tkeep = 0;
        app_payload_tvalid = 0;
        app_payload_tlast = 0;

        software_lengths[0] = 0;
        text = "hello from software";
        software_lengths[1] = text.len();
        for (byte_index = 0; byte_index < software_lengths[1]; byte_index = byte_index + 1) begin
            software_messages[1][byte_index] = text.getc(byte_index);
        end
        software_lengths[2] = 3000;
        software_lengths[3] = 5000;
        for (byte_index = 0; byte_index < software_lengths[2]; byte_index = byte_index + 1) begin
            software_messages[2][byte_index] = byte_index & 8'hff;
        end
        for (byte_index = 0; byte_index < software_lengths[3]; byte_index = byte_index + 1) begin
            software_messages[3][byte_index] = (byte_index * 7) & 8'hff;
        end

        rtl_lengths[0] = 0;
        text = "hello from RTL";
        rtl_lengths[1] = text.len();
        for (byte_index = 0; byte_index < rtl_lengths[1]; byte_index = byte_index + 1) begin
            rtl_messages[1][byte_index] = text.getc(byte_index);
        end
        rtl_lengths[2] = 2000;
        for (byte_index = 0; byte_index < rtl_lengths[2]; byte_index = byte_index + 1) begin
            rtl_messages[2][byte_index] = (byte_index * 3) & 8'hff;
        end
        for (byte_index = 0; byte_index < 100; byte_index = byte_index + 1) begin
            retrans_message[byte_index] = (byte_index * 5) & 8'hff;
        end
        for (byte_index = 0; byte_index < 3000; byte_index = byte_index + 1) begin
            fast_message[byte_index] = (byte_index * 11) & 8'hff;
        end

        if (kcp_dpi_create(CONV) != 0) begin
            $fatal(1, "failed to create software KCP");
        end
        if (kcp_dpi_gold_create(CONV) != 0) begin
            $fatal(1, "failed to create C gold KCP");
        end
        for (message_index = 0; message_index < 3; message_index = message_index + 1) begin
            result = kcp_dpi_gold_send(rtl_messages[message_index], rtl_lengths[message_index]);
            if (result != rtl_lengths[message_index]) begin
                $fatal(1, "C gold send failed: %0d", result);
            end
        end
        kcp_dpi_gold_update(0);
        load_gold_segments();
        if (gold_segment_count != 4) begin
            $fatal(1, "C gold produced %0d segments, expected 4", gold_segment_count);
        end
        repeat (5) @(posedge clk);
        @(negedge clk);
        rst = 0;

        for (message_index = 0; message_index < 4; message_index = message_index + 1) begin
            result = kcp_dpi_send(software_messages[message_index], software_lengths[message_index]);
            if (result != software_lengths[message_index]) begin
                $fatal(1, "software send failed: %0d", result);
            end
        end
        for (message_index = 0; message_index < 3; message_index = message_index + 1) begin
            send_rtl_message(rtl_messages[message_index], rtl_lengths[message_index]);
        end
        wait_cycles = 0;
        while (data_tx_segment_count < gold_segment_count && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (data_tx_segment_count != gold_segment_count) begin
            $fatal(1, "RTL initial TX did not finish");
        end

        kcp_dpi_update(0);
        drain_software_output();
        wait_cycles = 0;
        while ((rtl_received_count < 4 || kcp_dpi_waitsnd() != 0 ||
                rtl_ack_count < 4) && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        kcp_dpi_flush();
        drain_software_output();
        repeat (20) @(posedge clk);

        if (rtl_received_count != 4) begin
            $fatal(1, "RTL received %0d messages, expected 4", rtl_received_count);
        end
        for (message_index = 0; message_index < 4; message_index = message_index + 1) begin
            if (rtl_received_length[message_index] != software_lengths[message_index]) begin
                $fatal(1, "RTL message %0d length mismatch", message_index);
            end
            for (byte_index = 0; byte_index < software_lengths[message_index]; byte_index = byte_index + 1) begin
                if (rtl_received[message_index][byte_index] != software_messages[message_index][byte_index]) begin
                    $fatal(1, "RTL message %0d byte %0d mismatch", message_index, byte_index);
                end
            end
        end

        for (message_index = 0; message_index < 3; message_index = message_index + 1) begin
            result = kcp_dpi_recv(recv_buffer);
            if (result != rtl_lengths[message_index]) begin
                $fatal(1, "software recv %0d returned %0d expected %0d",
                       message_index, result, rtl_lengths[message_index]);
            end
            for (byte_index = 0; byte_index < rtl_lengths[message_index]; byte_index = byte_index + 1) begin
                if (recv_buffer[byte_index] != rtl_messages[message_index][byte_index]) begin
                    $fatal(1, "software message %0d byte %0d mismatch", message_index, byte_index);
                end
            end
        end
        if (kcp_dpi_recv(recv_buffer) != -1) begin
            $fatal(1, "unexpected extra software message");
        end
        if (kcp_dpi_waitsnd() != 0) begin
            $fatal(1, "software send queue did not drain");
        end
        if (data_tx_segment_count != gold_segment_count) begin
            $fatal(1, "RTL TX compared %0d of %0d C gold segments",
                   data_tx_segment_count, gold_segment_count);
        end
        if (tx_snd_una != 4 || tx_snd_nxt != 4) begin
            $fatal(1, "RTL TX window mismatch snd_una=%0d snd_nxt=%0d",
                   tx_snd_una, tx_snd_nxt);
        end
        if ((rtl_ack_mask & 64'hf) != 64'hf) begin
            $fatal(1, "RTL did not receive all PUSH ACKs: %h", rtl_ack_mask);
        end
        if (protocol_errors != 0 || message_error_sticky || queued_count != 0 || slot_count != 0) begin
            $fatal(1, "protocol/resource error errors=%0d queued=%0d slots=%0d",
                   protocol_errors, queued_count, slot_count);
        end
        if (kcp_dpi_output_overflow()) begin
            $fatal(1, "DPI output queue overflow");
        end

        gold_compare_enable = 0;
        drop_next_rtl_push = 1;
        send_rtl_message(retrans_message, 100);
        wait_cycles = 0;
        while (data_tx_segment_count < 5 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (rtl_drop_count != 1 || data_tx_segment_count != 5) begin
            $fatal(1, "failed to drop selected RTL PUSH");
        end
        sim_ms = 199;
        repeat (50) @(posedge clk);
        if (data_tx_segment_count != 5) begin
            $fatal(1, "PUSH retransmitted before RTO");
        end
        sim_ms = 201;
        kcp_dpi_update(201);
        drain_software_output();
        wait_cycles = 0;
        while (data_tx_segment_count < 6 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (data_tx_segment_count != 6 || tx_timeout_count != 1) begin
            $fatal(1, "RTL timeout retransmission missing");
        end
        result = kcp_dpi_recv(recv_buffer);
        if (result != 100) begin
            $fatal(1, "software did not receive retransmitted message: %0d", result);
        end
        for (byte_index = 0; byte_index < 100; byte_index = byte_index + 1) begin
            if (recv_buffer[byte_index] != retrans_message[byte_index]) begin
                $fatal(1, "retransmitted payload mismatch at %0d", byte_index);
            end
        end
        if (kcp_dpi_recv(recv_buffer) != -1) begin
            $fatal(1, "duplicate message after retransmission");
        end
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (tx_snd_una != 5 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (tx_snd_una != 5 || tx_snd_nxt != 5 || (rtl_ack_mask & 64'h1f) != 64'h1f) begin
            $fatal(1, "retransmitted SN was not acknowledged");
        end

        drop_next_rtl_push = 1;
        send_rtl_message(fast_message, 3000);
        wait_cycles = 0;
        while (data_tx_segment_count < 7 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        set_rtl_tx_network_pause(1);
        if (rtl_drop_count != 2 || data_tx_segment_count != 7) begin
            $fatal(1, "failed to drop fast-retransmit SN5");
        end

        sim_ms = 202;
        set_rtl_tx_network_pause(0);
        wait_cycles = 0;
        while (data_tx_segment_count < 8 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        set_rtl_tx_network_pause(1);
        kcp_dpi_update(202);
        kcp_dpi_flush();
        drain_software_output();
        repeat (20) @(posedge clk);

        sim_ms = 203;
        set_rtl_tx_network_pause(0);
        wait_cycles = 0;
        while (data_tx_segment_count < 9 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        set_rtl_tx_network_pause(1);
        kcp_dpi_update(203);
        kcp_dpi_flush();
        drain_software_output();
        set_rtl_tx_network_pause(0);
        wait_cycles = 0;
        while (tx_fast_count != 1 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (tx_fast_count != 1 || tx_timeout_count != 1) begin
            $fatal(1, "fast retransmit was not selected exactly once fast=%0d timeout=%0d segments=%0d",
                   tx_fast_count, tx_timeout_count, data_tx_segment_count);
        end
        set_rtl_tx_network_pause(0);
        wait_cycles = 0;
        while (data_tx_segment_count < 10 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        result = kcp_dpi_recv(recv_buffer);
        if (result != 3000) begin
            $fatal(1, "software did not receive fast-retransmitted message: %0d", result);
        end
        for (byte_index = 0; byte_index < 3000; byte_index = byte_index + 1) begin
            if (recv_buffer[byte_index] != fast_message[byte_index]) begin
                $fatal(1, "fast-retransmitted payload mismatch at %0d", byte_index);
            end
        end
        if (kcp_dpi_recv(recv_buffer) != -1) begin
            $fatal(1, "duplicate message after fast retransmission");
        end
        kcp_dpi_flush();
        drain_software_output();
        wait_cycles = 0;
        while (tx_snd_una != 8 && wait_cycles < 5000) begin
            @(posedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (tx_snd_una != 8 || tx_snd_nxt != 8 || (rtl_ack_mask & 64'hff) != 64'hff) begin
            $fatal(1, "fast-retransmitted SN was not acknowledged");
        end

        $display("KCP_INTEROP_PASS sw_to_rtl=4 rtl_to_sw=5 rtl_acks=%0d waitsnd=%0d gold_segments=%0d timeout_retrans=1 fast_retrans=1",
                 rtl_ack_count, kcp_dpi_waitsnd(), gold_segment_count);
        kcp_dpi_gold_destroy();
        kcp_dpi_destroy();
        $finish;
    end

    initial begin
        #50000000;
        $fatal(1, "KCP interoperability timeout");
    end
endmodule

`default_nettype wire
