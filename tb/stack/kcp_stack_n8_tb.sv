`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_n8_channel #(
    parameter int unsigned N = 8,
    parameter int unsigned MAX_FRAME_BYTES = 1400,
    parameter int unsigned QUEUE_DEPTH = 24,
    parameter logic [31:0] CONV_BASE = 32'h4e38_1000
) (
    input  wire logic        clk,
    input  wire logic        rst,
    input  wire logic [63:0] s_data,
    input  wire logic [7:0]  s_keep,
    input  wire logic        s_valid,
    output wire logic        s_ready,
    input  wire logic        s_last,
    input  wire logic        s_user,
    input  wire logic [15:0] s_frame_len,
    output wire logic [63:0] m_data,
    output wire logic [7:0]  m_keep,
    output wire logic        m_valid,
    input  wire logic        m_ready,
    output wire logic        m_last,
    output wire logic        m_user,
    output wire logic        idle,
    output logic [31:0]      drops,
    output logic [31:0]      dups,
    output logic [31:0]      reorders,
    output logic [31:0]      source_backpressure,
    output logic [31:0]      sink_backpressure,
    output logic [31:0]      frames_in,
    output logic [31:0]      frames_out
);
    localparam int unsigned MAX_BEATS = (MAX_FRAME_BYTES + 7) / 8;

    logic [63:0] data_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    logic [7:0] keep_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    logic last_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    integer beats_mem [0:QUEUE_DEPTH-1];
    integer sequence_mem [0:QUEUE_DEPTH-1];
    logic [31:0] conv_mem [0:QUEUE_DEPTH-1];
    logic [31:0] sn_mem [0:QUEUE_DEPTH-1];
    logic [7:0] cmd_mem [0:QUEUE_DEPTH-1];
    logic [63:0] ready_cycle_mem [0:QUEUE_DEPTH-1];

    logic [QUEUE_DEPTH-1:0] frame_valid = 0;
    logic [QUEUE_DEPTH-1:0] frame_drop;
    logic [QUEUE_DEPTH-1:0] frame_duplicate;
    logic [QUEUE_DEPTH-1:0] frame_hold;
    logic [N-1:0] drop_scheduled;
    logic [N-1:0] dup_scheduled;
    logic [N-1:0] hold_scheduled;
    integer write_ptr = 0;
    integer write_beat = 0;
    integer capture_bytes;
    integer capture_frame_len;
    logic [31:0] capture_conv;
    logic [31:0] capture_sn;
    logic [7:0] capture_cmd;
    integer next_sequence;
    longint unsigned cycle_counter;
    logic [31:0] lfsr;

    integer output_index = 0;
    integer output_beat = 0;
    logic output_active = 0;
    logic output_copy;
    integer drop_pick;
    integer normal_pick;

    wire logic source_transfer = s_valid && s_ready;
    wire logic sink_transfer = m_valid && m_ready;
    wire logic source_allow = lfsr[0] || lfsr[5];

    assign s_ready = !rst && source_allow && !frame_valid[write_ptr];
    assign m_data = data_mem[output_index][output_beat];
    assign m_keep = keep_mem[output_index][output_beat];
    assign m_valid = !rst && output_active;
    assign m_last = last_mem[output_index][output_beat];
    assign m_user = 1'b0;
    assign idle = frame_valid == 0 && !output_active;

    function automatic integer keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_count = keep_count + keep[lane];
            end
        end
    endfunction

    always_comb begin
        drop_pick = -1;
        normal_pick = -1;
        if (!output_active) begin
            for (int i = 0; i < QUEUE_DEPTH; i = i + 1) begin
                if (frame_valid[i] && frame_drop[i]) begin
                    if (drop_pick < 0 || sequence_mem[i] < sequence_mem[drop_pick]) begin
                        drop_pick = i;
                    end
                end
                if (frame_valid[i] && !frame_drop[i] && !frame_hold[i] &&
                    cycle_counter >= ready_cycle_mem[i]) begin
                    if (normal_pick < 0 || sequence_mem[i] < sequence_mem[normal_pick]) begin
                        normal_pick = i;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin : channel_state
        integer session;
        if (rst) begin
            frame_valid <= 0;
            frame_drop <= 0;
            frame_duplicate <= 0;
            frame_hold <= 0;
            drop_scheduled <= 0;
            dup_scheduled <= 0;
            hold_scheduled <= 0;
            write_ptr <= 0;
            write_beat <= 0;
            capture_bytes <= 0;
            capture_frame_len <= 0;
            capture_conv <= 0;
            capture_sn <= 0;
            capture_cmd <= 0;
            next_sequence <= 0;
            cycle_counter <= 0;
            lfsr <= 32'h6d2b_79f5;
            output_index <= 0;
            output_beat <= 0;
            output_active <= 0;
            output_copy <= 0;
            drops <= 0;
            dups <= 0;
            reorders <= 0;
            source_backpressure <= 0;
            sink_backpressure <= 0;
            frames_in <= 0;
            frames_out <= 0;
        end else begin
            cycle_counter <= cycle_counter + 1'b1;
            lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
            if (s_valid && !s_ready) begin
                source_backpressure <= source_backpressure + 1'b1;
            end
            if (m_valid && !m_ready) begin
                sink_backpressure <= sink_backpressure + 1'b1;
            end
            if (write_beat == 0 && frame_valid[write_ptr]) begin
                write_ptr <= write_ptr == QUEUE_DEPTH-1 ? 0 : write_ptr + 1;
            end

            if (source_transfer) begin
                data_mem[write_ptr][write_beat] <= s_data;
                keep_mem[write_ptr][write_beat] <= s_keep;
                last_mem[write_ptr][write_beat] <= s_last;
                if (s_user || (s_keep & (s_keep + 1'b1)) != 0 ||
                    (!s_last && s_keep != 8'hff) || (s_last && s_keep == 0)) begin
                    $fatal(1, "N8 channel invalid source beat keep=%02x last=%0d user=%0d",
                           s_keep, s_last, s_user);
                end
                if (write_beat == 0) begin
                    if (s_frame_len < 24 || s_frame_len > MAX_FRAME_BYTES) begin
                        $fatal(1, "N8 channel invalid frame length %0d", s_frame_len);
                    end
                    capture_conv <= s_data[31:0];
                    capture_cmd <= s_data[39:32];
                    capture_frame_len <= s_frame_len;
                    capture_bytes <= keep_count(s_keep);
                end else begin
                    capture_bytes <= capture_bytes + keep_count(s_keep);
                end
                if (write_beat == 1) begin
                    capture_sn <= s_data[63:32];
                end
                if (s_last) begin
                    if (capture_bytes + keep_count(s_keep) != capture_frame_len) begin
                        $fatal(1, "N8 channel frame bytes=%0d sideband=%0d",
                               capture_bytes + keep_count(s_keep), capture_frame_len);
                    end
                    frame_valid[write_ptr] <= 1'b1;
                    frame_drop[write_ptr] <= 1'b0;
                    frame_duplicate[write_ptr] <= 1'b0;
                    frame_hold[write_ptr] <= 1'b0;
                    beats_mem[write_ptr] <= write_beat + 1;
                    sequence_mem[write_ptr] <= next_sequence;
                    conv_mem[write_ptr] <= capture_conv;
                    sn_mem[write_ptr] <= capture_sn;
                    cmd_mem[write_ptr] <= capture_cmd;
                    ready_cycle_mem[write_ptr] <= cycle_counter + lfsr[10:8];
                    next_sequence <= next_sequence + 1;
                    if (capture_cmd == 81) begin
                        session = capture_conv - CONV_BASE;
                        if (session < 0 || session >= N) begin
                            $fatal(1, "N8 channel invalid PUSH conv=%08x", capture_conv);
                        end
                        if (capture_sn == 1 && !drop_scheduled[session]) begin
                            frame_drop[write_ptr] <= 1'b1;
                            drop_scheduled[session] <= 1'b1;
                        end
                        if (capture_sn == 2 && !dup_scheduled[session]) begin
                            frame_duplicate[write_ptr] <= 1'b1;
                            dup_scheduled[session] <= 1'b1;
                        end
                        if (capture_sn == 3 && !hold_scheduled[session]) begin
                            frame_hold[write_ptr] <= 1'b1;
                            hold_scheduled[session] <= 1'b1;
                        end
                    end
                    frames_in <= frames_in + 1'b1;
                    write_ptr <= write_ptr == QUEUE_DEPTH-1 ? 0 : write_ptr + 1;
                    write_beat <= 0;
                    capture_bytes <= 0;
                end else begin
                    write_beat <= write_beat + 1;
                    if (write_beat >= MAX_BEATS-1) begin
                        $fatal(1, "N8 channel oversized frame");
                    end
                end
            end

            if (sink_transfer) begin
                if (m_last) begin
                    frames_out <= frames_out + 1'b1;
                    if (frame_duplicate[output_index] && !output_copy) begin
                        output_copy <= 1'b1;
                        output_beat <= 0;
                    end else begin
                        if (frame_duplicate[output_index] && output_copy) begin
                            dups <= dups + 1'b1;
                        end
                        frame_valid[output_index] <= 1'b0;
                        frame_drop[output_index] <= 1'b0;
                        frame_duplicate[output_index] <= 1'b0;
                        frame_hold[output_index] <= 1'b0;
                        output_active <= 1'b0;
                        output_copy <= 1'b0;
                        output_beat <= 0;
                    end
                    if (cmd_mem[output_index] == 81) begin
                        for (int i = 0; i < QUEUE_DEPTH; i = i + 1) begin
                            if (frame_valid[i] && frame_hold[i] &&
                                conv_mem[i] == conv_mem[output_index] &&
                                sn_mem[i] < sn_mem[output_index]) begin
                                frame_hold[i] <= 1'b0;
                                reorders <= reorders + 1'b1;
                            end
                        end
                    end
                end else begin
                    output_beat <= output_beat + 1;
                end
            end

            if (!output_active) begin
                if (drop_pick >= 0) begin
                    drops <= drops + 1'b1;
                    frame_valid[drop_pick] <= 1'b0;
                    frame_drop[drop_pick] <= 1'b0;
                    frame_duplicate[drop_pick] <= 1'b0;
                    frame_hold[drop_pick] <= 1'b0;
                end else if (normal_pick >= 0) begin
                    output_index <= normal_pick;
                    output_beat <= 0;
                    output_copy <= 1'b0;
                    output_active <= 1'b1;
                end
            end
        end
    end
endmodule

module kcp_stack_n8_tb;
    localparam int unsigned N = 8;
    localparam int unsigned BANKS = 4;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 64;
    localparam int unsigned TX_POOL_SLOTS = 32;
    localparam int unsigned MTU = 1400;
    localparam int unsigned MSS = 1376;
    localparam int unsigned MSG_COUNT = 2;
    localparam logic [31:0] CONV_BASE = 32'h4e38_1000;

    logic clk = 0;
    logic rst = 1;
    logic [31:0] current_ms = 0;
    integer ms_divider = 0;
    always #5 clk = ~clk;

    logic [N-1:0] session_enable = 0;
    wire logic [N-1:0] session_active;
    logic [N*32-1:0] cfg_conv = 0;
    logic [N*16-1:0] cfg_snd_wnd = 0;
    logic [N*16-1:0] cfg_rcv_wnd = 0;
    logic [N-1:0] cfg_stream = 8'hf0;
    logic [N-1:0] s_msg_valid = 0;
    wire logic [N-1:0] s_msg_ready;
    logic [N*32-1:0] s_msg_length = 0;
    logic [N*64-1:0] s_tx_axis_tdata = 0;
    logic [N*8-1:0] s_tx_axis_tkeep = 0;
    logic [N-1:0] s_tx_axis_tvalid = 0;
    wire logic [N-1:0] s_tx_axis_tready;
    logic [N-1:0] s_tx_axis_tlast = 0;
    wire logic [N-1:0] tx_msg_done;
    wire logic [N-1:0] m_msg_valid;
    logic [N-1:0] app_msg_ready = {N{1'b1}};
    wire logic [N*32-1:0] m_msg_length;
    wire logic [N*8-1:0] m_msg_fragments;
    wire logic [N*64-1:0] m_rx_axis_tdata;
    wire logic [N*8-1:0] m_rx_axis_tkeep;
    wire logic [N-1:0] m_rx_axis_tvalid;
    logic [N-1:0] app_data_ready = {N{1'b1}};
    wire logic [N-1:0] m_rx_axis_tlast;
    wire logic [N-1:0] rx_msg_done;
    wire logic [N*32-1:0] snd_una;
    wire logic [N*32-1:0] snd_nxt;
    wire logic [N*32-1:0] rcv_nxt;
    wire logic [N*16-1:0] rmt_wnd;
    wire logic [N*16-1:0] rcv_wnd;
    wire logic [N*32-1:0] inflight_count;
    wire logic [N*16-1:0] queued_count;
    wire logic [N*16-1:0] slot_count;
    wire logic [N-1:0] dead_link;
    wire logic [N-1:0] error_valid;
    wire logic [N*4-1:0] error_code;
    wire logic [N-1:0] error_sticky;
    wire logic [N-1:0] busy;
    wire logic [31:0] stat_unknown_session_count;
    wire logic [N-1:0] session_reconnect_ready;

    wire logic [63:0] tx_data;
    wire logic [7:0] tx_keep;
    wire logic tx_valid;
    wire logic tx_ready;
    wire logic tx_last;
    wire logic tx_user;
    wire logic [15:0] tx_frame_len;
    wire logic [63:0] channel_data;
    wire logic [7:0] channel_keep;
    wire logic channel_valid;
    wire logic channel_ready;
    wire logic channel_last;
    wire logic channel_user;
    wire logic channel_idle;
    wire logic [31:0] network_drops;
    wire logic [31:0] network_dups;
    wire logic [31:0] network_reorders;
    wire logic [31:0] network_source_bp;
    wire logic [31:0] network_sink_bp;
    wire logic [31:0] network_frames_in;
    wire logic [31:0] network_frames_out;

    logic inject_active = 0;
    logic inject_valid = 0;
    logic [63:0] inject_data = 0;
    logic [7:0] inject_keep = 0;
    logic inject_last = 0;
    wire logic [63:0] rx_data = inject_active ? inject_data : channel_data;
    wire logic [7:0] rx_keep = inject_active ? inject_keep : channel_keep;
    wire logic rx_valid = inject_active ? inject_valid : channel_valid;
    wire logic rx_ready;
    wire logic rx_last = inject_active ? inject_last : channel_last;
    assign channel_ready = !inject_active && rx_ready;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(BANKS), .RCV_SLOTS(RCV_SLOTS), .SND_SLOTS(SND_SLOTS),
        .RX_POOL_SLOTS(RX_POOL_SLOTS), .TX_POOL_SLOTS(TX_POOL_SLOTS), .MTU(MTU), .MSS(MSS)
    ) stack (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .session_enable(session_enable), .session_active(session_active),
        .session_reconnect_valid({N{1'b0}}),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode({N{1'b0}}), .cfg_conv(cfg_conv),
        .cfg_snd_wnd(cfg_snd_wnd), .cfg_rcv_wnd(cfg_rcv_wnd), .cfg_stream(cfg_stream),
        .cfg_rcv_nxt_valid({N{1'b0}}), .cfg_rcv_nxt({N*32{1'b0}}),
        .cfg_nocwnd(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0),
        .s_msg_valid(s_msg_valid), .s_msg_ready(s_msg_ready), .s_msg_length(s_msg_length),
        .s_tx_axis_tdata(s_tx_axis_tdata), .s_tx_axis_tkeep(s_tx_axis_tkeep),
        .s_tx_axis_tvalid(s_tx_axis_tvalid), .s_tx_axis_tready(s_tx_axis_tready),
        .s_tx_axis_tlast(s_tx_axis_tlast), .tx_msg_done(tx_msg_done),
        .m_msg_valid(m_msg_valid), .m_msg_ready(app_msg_ready),
        .m_msg_length(m_msg_length), .m_msg_fragments(m_msg_fragments),
        .m_rx_axis_tdata(m_rx_axis_tdata), .m_rx_axis_tkeep(m_rx_axis_tkeep),
        .m_rx_axis_tvalid(m_rx_axis_tvalid), .m_rx_axis_tready(app_data_ready),
        .m_rx_axis_tlast(m_rx_axis_tlast), .rx_msg_done(rx_msg_done),
        .s_udp_axis_tdata(rx_data), .s_udp_axis_tkeep(rx_keep),
        .s_udp_axis_tvalid(rx_valid), .s_udp_axis_tready(rx_ready),
        .s_udp_axis_tlast(rx_last), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(tx_data), .m_udp_axis_tkeep(tx_keep),
        .m_udp_axis_tvalid(tx_valid), .m_udp_axis_tready(tx_ready),
        .m_udp_axis_tlast(tx_last), .m_udp_axis_tuser(tx_user),
        .m_udp_axis_frame_len(tx_frame_len),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rcv_nxt(rcv_nxt),
        .rmt_wnd(rmt_wnd), .rcv_wnd(rcv_wnd), .inflight_count(inflight_count),
        .queued_count(queued_count), .slot_count(slot_count), .dead_link(dead_link),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(busy), .stat_unknown_session_count(stat_unknown_session_count)
    );

    kcp_stack_n8_channel #(
        .N(N), .MAX_FRAME_BYTES(MTU), .CONV_BASE(CONV_BASE)
    ) channel (
        .clk(clk), .rst(rst), .s_data(tx_data), .s_keep(tx_keep),
        .s_valid(tx_valid), .s_ready(tx_ready), .s_last(tx_last), .s_user(tx_user),
        .s_frame_len(tx_frame_len), .m_data(channel_data), .m_keep(channel_keep),
        .m_valid(channel_valid), .m_ready(channel_ready), .m_last(channel_last),
        .m_user(channel_user), .idle(channel_idle), .drops(network_drops),
        .dups(network_dups), .reorders(network_reorders),
        .source_backpressure(network_source_bp), .sink_backpressure(network_sink_bp),
        .frames_in(network_frames_in), .frames_out(network_frames_out)
    );

`ifdef KCP_ENABLE_SVA
    kcp_axis_sva #(.USER_EN(1'b1), .FRAME_LEN_EN(1'b1)) n8_tx_sva (
        .clk(clk), .rst(rst), .data(tx_data), .keep(tx_keep), .valid(tx_valid),
        .ready(tx_ready), .last(tx_last), .user(tx_user), .frame_len(tx_frame_len)
    );
    kcp_axis_sva #(.USER_EN(1'b0), .FRAME_LEN_EN(1'b0)) n8_rx_sva (
        .clk(clk), .rst(rst), .data(rx_data), .keep(rx_keep), .valid(rx_valid),
        .ready(rx_ready), .last(rx_last), .user(1'b0), .frame_len(16'd0)
    );
`endif

    integer stream_rx_bytes [0:N-1];
    integer stream_rx_chunks [0:N-1];
    integer msg_desc_count [0:N-1];
    integer msg_done_count [0:N-1];
    integer msg_tx_done_count [0:N-1];
    integer msg_rx_bytes [0:N-1];
    integer msg_total_bytes [0:N-1];
    integer msg_active_index [0:N-1];
    logic msg_active [0:N-1];
    integer app_backpressure [0:N-1];
    integer push_frames [0:N-1];
    integer ack_frames [0:N-1];
    integer retransmitted_pushes [0:N-1];
    logic [63:0] seen_sn [0:N-1];
    logic [N-1:0] sender_active = 0;
    integer max_concurrent_senders = 0;
    integer max_tx_requests = 0;
    integer rx_parallel_cycles = 0;
    integer tx_parallel_cycles = 0;
    integer max_rx_pool_used = 0;
    integer max_tx_pool_used = 0;
    logic [BANKS-1:0] rx_bank_mask = 0;
    logic [BANKS-1:0] tx_bank_mask = 0;
    logic [31:0] app_lfsr = 32'h4d59_5df4;
    logic app_backpressure_enable = 1;

    integer tx_in_frame = 0;
    integer tx_beat = 0;
    integer tx_session = 0;
    logic [7:0] tx_cmd = 0;
    logic [31:0] tx_sn = 0;

    function automatic integer keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_count = keep_count + keep[lane];
            end
        end
    endfunction

    function automatic integer message_length(input integer session, input integer message);
        begin
            if (message == 0) begin
                message_length = 2*MSS + 17 + session*3;
            end else begin
                message_length = MSS + 31 + session*5;
            end
        end
    endfunction

    function automatic integer stream_length(input integer session);
        begin
            stream_length = 4*MSS + 73 + session*19;
        end
    endfunction

    function automatic logic [7:0] data_pattern(
        input integer session,
        input integer message,
        input integer index
    );
        begin
            data_pattern = index*37 + session*53 + message*101 + (index >> 8)*11;
        end
    endfunction

    function automatic integer expected_fragments(input integer length);
        begin
            expected_fragments = (length + MSS - 1) / MSS;
        end
    endfunction

    function automatic integer all_app_done();
        integer session;
        begin
            all_app_done = 1;
            for (session = 0; session < N; session = session + 1) begin
                if (session < 4) begin
                    if (msg_desc_count[session] != MSG_COUNT ||
                        msg_done_count[session] != MSG_COUNT ||
                        msg_tx_done_count[session] != MSG_COUNT || msg_active[session] ||
                        msg_total_bytes[session] != message_length(session, 0) +
                                                     message_length(session, 1)) begin
                        all_app_done = 0;
                    end
                end else if (stream_rx_bytes[session] != stream_length(session) ||
                             stream_rx_chunks[session] == 0) begin
                    all_app_done = 0;
                end
            end
        end
    endfunction

    function automatic integer all_acked();
        integer session;
        begin
            all_acked = 1;
            for (session = 0; session < N; session = session + 1) begin
                if (snd_una[session*32 +: 32] != snd_nxt[session*32 +: 32] ||
                    inflight_count[session*32 +: 32] != 0) begin
                    all_acked = 0;
                end
            end
        end
    endfunction

    function automatic integer all_quiet();
        integer session;
        begin
            all_quiet = all_acked() && channel_idle &&
                        stack.g_dynamic_ram.rx_pool.pool_used == 0 &&
                        stack.g_dynamic_ram.tx_pool.pool_used == 0;
            for (session = 0; session < N; session = session + 1) begin
                if (queued_count[session*16 +: 16] != 0 ||
                    slot_count[session*16 +: 16] != 0 || busy[session]) begin
                    all_quiet = 0;
                end
            end
        end
    endfunction

    task automatic put_beat(
        input integer session,
        input logic [63:0] data,
        input logic [7:0] keep,
        input logic last
    );
        begin
            @(negedge clk);
            s_tx_axis_tdata[session*64 +: 64] = data;
            s_tx_axis_tkeep[session*8 +: 8] = keep;
            s_tx_axis_tlast[session] = last;
            s_tx_axis_tvalid[session] = 1'b1;
            do begin
                @(posedge clk);
            end while (!s_tx_axis_tready[session]);
        end
    endtask

    task automatic send_message(input integer session, input integer message);
        integer length;
        integer offset;
        integer lane;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            length = message_length(session, message);
            @(negedge clk);
            s_msg_length[session*32 +: 32] = length;
            s_msg_valid[session] = 1'b1;
            do begin
                @(posedge clk);
            end while (!s_msg_ready[session]);
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (offset + lane < length) begin
                        beat[lane*8 +: 8] = data_pattern(session, message, offset+lane);
                        keep[lane] = 1'b1;
                    end
                end
                @(negedge clk);
                s_msg_valid[session] = 1'b0;
                s_msg_length[session*32 +: 32] = 0;
                s_tx_axis_tdata[session*64 +: 64] = beat;
                s_tx_axis_tkeep[session*8 +: 8] = keep;
                s_tx_axis_tlast[session] = offset + 8 >= length;
                s_tx_axis_tvalid[session] = 1'b1;
                do begin
                    @(posedge clk);
                end while (!s_tx_axis_tready[session]);
            end
            @(negedge clk);
            s_tx_axis_tvalid[session] = 1'b0;
            s_tx_axis_tkeep[session*8 +: 8] = 0;
            s_tx_axis_tlast[session] = 0;
        end
    endtask

    task automatic send_message_sequence(input integer session);
        begin
            sender_active[session] = 1'b1;
            for (int message = 0; message < MSG_COUNT; message = message + 1) begin
                send_message(session, message);
            end
            sender_active[session] = 1'b0;
        end
    endtask

    task automatic send_stream(input integer session);
        integer length;
        integer offset;
        integer lane;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            sender_active[session] = 1'b1;
            length = stream_length(session);
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (offset + lane < length) begin
                        beat[lane*8 +: 8] = data_pattern(session, 255, offset+lane);
                        keep[lane] = 1'b1;
                    end
                end
                put_beat(session, beat, keep, offset + 8 >= length);
            end
            @(negedge clk);
            s_tx_axis_tvalid[session] = 1'b0;
            s_tx_axis_tkeep[session*8 +: 8] = 0;
            s_tx_axis_tlast[session] = 0;
            sender_active[session] = 1'b0;
        end
    endtask

    task automatic inject_unknown_beat(input logic [63:0] data, input logic last);
        begin
            @(negedge clk);
            inject_active = 1'b1;
            inject_valid = 1'b1;
            inject_data = data;
            inject_keep = 8'hff;
            inject_last = last;
            do begin
                @(posedge clk);
            end while (!rx_ready);
        end
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            current_ms <= 0;
            ms_divider <= 0;
        end else if (ms_divider == 9) begin
            current_ms <= current_ms + 1'b1;
            ms_divider <= 0;
        end else begin
            ms_divider <= ms_divider + 1;
        end
    end

    always @(posedge clk) begin : application_backpressure
        integer session;
        if (rst) begin
            app_lfsr <= 32'h4d59_5df4;
            app_msg_ready <= {N{1'b1}};
            app_data_ready <= {N{1'b1}};
        end else begin
            app_lfsr <= {app_lfsr[30:0],
                         app_lfsr[31] ^ app_lfsr[21] ^ app_lfsr[1] ^ app_lfsr[0]};
            for (session = 0; session < N; session = session + 1) begin
                if (app_backpressure_enable) begin
                    app_msg_ready[session] <= app_lfsr[session] || app_lfsr[session+8];
                    app_data_ready[session] <= app_lfsr[session+4] || app_lfsr[session+16];
                end else begin
                    app_msg_ready[session] <= 1'b1;
                    app_data_ready[session] <= 1'b1;
                end
            end
        end
    end

    always @(posedge clk) begin : application_checker
        integer session;
        integer lane;
        integer count;
        integer expected_length;
        integer active_message;
        if (rst) begin
            for (session = 0; session < N; session = session + 1) begin
                stream_rx_bytes[session] = 0;
                stream_rx_chunks[session] = 0;
                msg_desc_count[session] = 0;
                msg_done_count[session] = 0;
                msg_tx_done_count[session] = 0;
                msg_rx_bytes[session] = 0;
                msg_total_bytes[session] = 0;
                msg_active_index[session] = -1;
                msg_active[session] = 0;
                app_backpressure[session] = 0;
            end
        end else begin
            for (session = 0; session < N; session = session + 1) begin
                if (rx_msg_done[session]) begin
                    if (session >= 4 || !msg_active[session]) begin
                        $fatal(1, "N8 session %0d unexpected rx_msg_done", session);
                    end
                    active_message = msg_active_index[session];
                    if (msg_rx_bytes[session] != message_length(session, active_message)) begin
                        $fatal(1, "N8 session %0d message %0d done at %0d/%0d bytes",
                               session, active_message, msg_rx_bytes[session],
                               message_length(session, active_message));
                    end
                    msg_active[session] = 1'b0;
                    msg_active_index[session] = -1;
                    msg_done_count[session] = msg_done_count[session] + 1;
                end
                if (m_msg_valid[session] && !app_msg_ready[session]) begin
                    app_backpressure[session] = app_backpressure[session] + 1;
                end
                if (m_rx_axis_tvalid[session] && !app_data_ready[session]) begin
                    app_backpressure[session] = app_backpressure[session] + 1;
                end
                if (m_msg_valid[session] && app_msg_ready[session]) begin
                    if (session >= 4 || msg_active[session] ||
                        msg_desc_count[session] >= MSG_COUNT) begin
                        $fatal(1, "N8 session %0d unexpected message descriptor", session);
                    end
                    active_message = msg_desc_count[session];
                    expected_length = message_length(session, active_message);
                    if (m_msg_length[session*32 +: 32] != expected_length ||
                        m_msg_fragments[session*8 +: 8] != expected_fragments(expected_length)) begin
                        $fatal(1, "N8 session %0d message %0d length/frags=%0d/%0d expected=%0d/%0d",
                               session, active_message, m_msg_length[session*32 +: 32],
                               m_msg_fragments[session*8 +: 8], expected_length,
                               expected_fragments(expected_length));
                    end
                    msg_active[session] = 1'b1;
                    msg_active_index[session] = active_message;
                    msg_rx_bytes[session] = 0;
                    msg_desc_count[session] = msg_desc_count[session] + 1;
                end
                if (m_rx_axis_tvalid[session] && app_data_ready[session]) begin
                    count = keep_count(m_rx_axis_tkeep[session*8 +: 8]);
                    if ((m_rx_axis_tkeep[session*8 +: 8] &
                        (m_rx_axis_tkeep[session*8 +: 8] + 1'b1)) != 0 ||
                        (!m_rx_axis_tlast[session] &&
                         m_rx_axis_tkeep[session*8 +: 8] != 8'hff) || count == 0) begin
                        $fatal(1, "N8 session %0d invalid application keep=%02x last=%0d",
                               session, m_rx_axis_tkeep[session*8 +: 8],
                               m_rx_axis_tlast[session]);
                    end
                    if (session >= 4) begin
                        if (stream_rx_bytes[session] + count > stream_length(session)) begin
                            $fatal(1, "N8 stream session %0d duplicate/extra bytes", session);
                        end
                        for (lane = 0; lane < 8; lane = lane + 1) begin
                            if (m_rx_axis_tkeep[session*8+lane] &&
                                m_rx_axis_tdata[session*64+lane*8 +: 8] !==
                                data_pattern(session, 255, stream_rx_bytes[session]+lane)) begin
                                $fatal(1, "N8 stream session %0d byte %0d mismatch got=%02x expected=%02x",
                                       session, stream_rx_bytes[session]+lane,
                                       m_rx_axis_tdata[session*64+lane*8 +: 8],
                                       data_pattern(session, 255, stream_rx_bytes[session]+lane));
                            end
                        end
                        stream_rx_bytes[session] = stream_rx_bytes[session] + count;
                        if (m_rx_axis_tlast[session]) begin
                            stream_rx_chunks[session] = stream_rx_chunks[session] + 1;
                        end
                    end else begin
                        if (!msg_active[session]) begin
                            $fatal(1, "N8 session %0d data without descriptor", session);
                        end
                        active_message = msg_active_index[session];
                        expected_length = message_length(session, active_message);
                        if (msg_rx_bytes[session] + count > expected_length) begin
                            $fatal(1, "N8 session %0d message %0d duplicate/extra bytes",
                                   session, active_message);
                        end
                        for (lane = 0; lane < 8; lane = lane + 1) begin
                            if (m_rx_axis_tkeep[session*8+lane] &&
                                m_rx_axis_tdata[session*64+lane*8 +: 8] !==
                                data_pattern(session, active_message, msg_rx_bytes[session]+lane)) begin
                                $fatal(1, "N8 session %0d message %0d byte %0d mismatch got=%02x expected=%02x",
                                       session, active_message, msg_rx_bytes[session]+lane,
                                       m_rx_axis_tdata[session*64+lane*8 +: 8],
                                       data_pattern(session, active_message,
                                                    msg_rx_bytes[session]+lane));
                            end
                        end
                        msg_rx_bytes[session] = msg_rx_bytes[session] + count;
                        msg_total_bytes[session] = msg_total_bytes[session] + count;
                        if (m_rx_axis_tlast[session] != (msg_rx_bytes[session] == expected_length)) begin
                            $fatal(1, "N8 session %0d message %0d tlast/length mismatch %0d/%0d",
                                   session, active_message, msg_rx_bytes[session], expected_length);
                        end
                    end
                end
                if (tx_msg_done[session]) begin
                    if (session >= 4) begin
                        $fatal(1, "N8 stream session %0d asserted tx_msg_done", session);
                    end
                    msg_tx_done_count[session] = msg_tx_done_count[session] + 1;
                    if (msg_tx_done_count[session] > MSG_COUNT) begin
                        $fatal(1, "N8 session %0d extra tx_msg_done", session);
                    end
                end
                if (error_valid[session] || error_sticky[session]) begin
                    $fatal(1, "N8 session %0d error code %0d", session,
                           error_code[session*4 +: 4]);
                end
                if (dead_link[session]) begin
                    $fatal(1, "N8 session %0d dead_link", session);
                end
            end
        end
    end

    always @(posedge clk) begin : network_counter
        integer session;
        if (rst) begin
            tx_in_frame = 0;
            tx_beat = 0;
            tx_session = 0;
            tx_cmd = 0;
            tx_sn = 0;
            for (session = 0; session < N; session = session + 1) begin
                push_frames[session] = 0;
                ack_frames[session] = 0;
                retransmitted_pushes[session] = 0;
                seen_sn[session] = 0;
            end
        end else if (tx_valid && tx_ready) begin
            if (!tx_in_frame) begin
                tx_session = tx_data[31:0] - CONV_BASE;
                if (tx_session < 0 || tx_session >= N) begin
                    $fatal(1, "N8 TX invalid conv=%08x", tx_data[31:0]);
                end
                tx_cmd = tx_data[39:32];
                tx_beat = 1;
                tx_in_frame = 1;
            end else begin
                if (tx_beat == 1) begin
                    tx_sn = tx_data[63:32];
                end
                tx_beat = tx_beat + 1;
            end
            if (tx_last) begin
                if (tx_cmd == 81) begin
                    push_frames[tx_session] = push_frames[tx_session] + 1;
                    if (tx_sn >= 64) begin
                        $fatal(1, "N8 session %0d unexpected SN %0d", tx_session, tx_sn);
                    end
                    if (seen_sn[tx_session][tx_sn]) begin
                        retransmitted_pushes[tx_session] = retransmitted_pushes[tx_session] + 1;
                    end else begin
                        seen_sn[tx_session][tx_sn] = 1'b1;
                    end
                end else if (tx_cmd == 82) begin
                    ack_frames[tx_session] = ack_frames[tx_session] + 1;
                end
                tx_in_frame = 0;
                tx_beat = 0;
            end
        end
    end

    always @(posedge clk) begin : ram_coverage
        integer bank;
        integer rx_active_banks;
        integer tx_active_banks;
        if (rst) begin
            rx_parallel_cycles = 0;
            tx_parallel_cycles = 0;
            max_rx_pool_used = 0;
            max_tx_pool_used = 0;
            rx_bank_mask = 0;
            tx_bank_mask = 0;
            max_tx_requests = 0;
            max_concurrent_senders = 0;
        end else begin
            rx_active_banks = 0;
            tx_active_banks = 0;
            for (bank = 0; bank < BANKS; bank = bank + 1) begin
                if (|stack.g_dynamic_ram.rx_pool.write_grant[bank] ||
                    |stack.g_dynamic_ram.rx_pool.read_grant[bank]) begin
                    rx_bank_mask[bank] = 1'b1;
                    rx_active_banks = rx_active_banks + 1;
                end
                if (|stack.g_dynamic_ram.tx_pool.write_grant[bank] ||
                    |stack.g_dynamic_ram.tx_pool.read_grant[bank]) begin
                    tx_bank_mask[bank] = 1'b1;
                    tx_active_banks = tx_active_banks + 1;
                end
            end
            if (rx_active_banks >= 2) begin
                rx_parallel_cycles = rx_parallel_cycles + 1;
            end
            if (tx_active_banks >= 2) begin
                tx_parallel_cycles = tx_parallel_cycles + 1;
            end
            if ($countones(stack.g_dynamic_ram.rx_pool.pool_used) > max_rx_pool_used) begin
                max_rx_pool_used = $countones(stack.g_dynamic_ram.rx_pool.pool_used);
            end
            if ($countones(stack.g_dynamic_ram.tx_pool.pool_used) > max_tx_pool_used) begin
                max_tx_pool_used = $countones(stack.g_dynamic_ram.tx_pool.pool_used);
            end
            if ($countones(stack.tx_udp_valid) > max_tx_requests) begin
                max_tx_requests = $countones(stack.tx_udp_valid);
            end
            if ($countones(sender_active) > max_concurrent_senders) begin
                max_concurrent_senders = $countones(sender_active);
            end
        end
    end

    generate
        for (genvar bank = 0; bank < BANKS; bank = bank + 1) begin : g_ram_init
            for (genvar sub_bank = 0; sub_bank < 4; sub_bank = sub_bank + 1) begin : g_rx_sub_bank_init
                initial begin : initialize_ram
                    integer word;
                    for (word = 0; word < $size(stack.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
            for (genvar sub_bank = 0; sub_bank < 4; sub_bank = sub_bank + 1) begin : g_tx_sub_bank_init
                initial begin : initialize_ram
                    integer word;
                    for (word = 0; word < $size(stack.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
        end
    endgenerate

    initial begin : test_sequence
        integer session;
        integer timeout;
        integer total_retrans;
        for (session = 0; session < N; session = session + 1) begin
            cfg_conv[session*32 +: 32] = CONV_BASE + session;
            cfg_snd_wnd[session*16 +: 16] = 4;
            cfg_rcv_wnd[session*16 +: 16] = 4;
        end
        repeat (8) @(posedge clk);
        @(negedge clk);
        rst = 0;
        repeat (2) @(posedge clk);
        @(negedge clk);
        session_enable = {N{1'b1}};
        repeat (5) @(posedge clk);
        if (session_active != {N{1'b1}}) begin
            $fatal(1, "N8 not all sessions became active");
        end

        fork
            send_message_sequence(0);
            send_message_sequence(1);
            send_message_sequence(2);
            send_message_sequence(3);
            send_stream(4);
            send_stream(5);
            send_stream(6);
            send_stream(7);
        join

        for (timeout = 0; timeout < 400000 && !all_app_done(); timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!all_app_done()) begin
            for (session = 0; session < N; session = session + 1) begin
                $display("N8_TIMEOUT session=%0d stream=%0d/%0d desc=%0d done=%0d tx_done=%0d msg_bytes=%0d snd=%0d/%0d rcv=%0d q=%0d slots=%0d busy=%0d",
                         session, stream_rx_bytes[session], stream_length(session),
                         msg_desc_count[session], msg_done_count[session],
                         msg_tx_done_count[session], msg_total_bytes[session],
                         snd_una[session*32 +: 32], snd_nxt[session*32 +: 32],
                         rcv_nxt[session*32 +: 32], queued_count[session*16 +: 16],
                         slot_count[session*16 +: 16], busy[session]);
            end
            $display("N8_NETWORK_TIMEOUT valid=%b drop=%b hold=%b in=%0d out=%0d drop/dup/reorder=%0d/%0d/%0d",
                     channel.frame_valid, channel.frame_drop, channel.frame_hold,
                     network_frames_in, network_frames_out, network_drops,
                     network_dups, network_reorders);
            $fatal(1, "N8 application timeout");
        end

        app_backpressure_enable = 0;
        for (timeout = 0; timeout < 200000 && !all_quiet(); timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!all_quiet()) begin
            $display("N8_QUIET_TIMEOUT rx_pool=%0d tx_pool=%0d idle=%0d acked=%0d",
                     $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                     $countones(stack.g_dynamic_ram.tx_pool.pool_used),
                     channel_idle, all_acked());
            for (session = 0; session < N; session = session + 1) begin
                $display("N8_QUIET_SESSION session=%0d snd=%0d/%0d rcv=%0d inflight=%0d q=%0d slots=%0d busy=%0d",
                         session, snd_una[session*32 +: 32], snd_nxt[session*32 +: 32],
                         rcv_nxt[session*32 +: 32], inflight_count[session*32 +: 32],
                         queued_count[session*16 +: 16], slot_count[session*16 +: 16],
                         busy[session]);
            end
            $fatal(1, "N8 ACK/pool convergence timeout");
        end
        if (stat_unknown_session_count != 0) begin
            $fatal(1, "N8 unexpected unknown conv count %0d", stat_unknown_session_count);
        end

        inject_unknown_beat({16'd4, 8'd0, 8'd82, 32'hdead_beef}, 1'b0);
        inject_unknown_beat({32'd0, current_ms}, 1'b0);
        inject_unknown_beat(64'd0, 1'b1);
        @(negedge clk);
        inject_valid = 0;
        inject_active = 0;
        inject_keep = 0;
        inject_last = 0;
        repeat (30) @(posedge clk);
        if (stat_unknown_session_count != 1 || !all_quiet()) begin
            $fatal(1, "N8 unknown conv/drain mismatch count=%0d quiet=%0d",
                   stat_unknown_session_count, all_quiet());
        end

        if (network_drops != N || network_dups != N || network_reorders != N) begin
            $fatal(1, "N8 disturbance coverage drop/dup/reorder=%0d/%0d/%0d expected=%0d each",
                   network_drops, network_dups, network_reorders, N);
        end
        if (network_source_bp == 0 || network_sink_bp == 0) begin
            $fatal(1, "N8 network backpressure missing source=%0d sink=%0d",
                   network_source_bp, network_sink_bp);
        end
        if (max_concurrent_senders != N || max_tx_requests < 2) begin
            $fatal(1, "N8 concurrency missing senders=%0d max_tx_requests=%0d",
                   max_concurrent_senders, max_tx_requests);
        end
        if (rx_bank_mask != 4'hf || tx_bank_mask != 4'hf ||
            rx_parallel_cycles == 0 || tx_parallel_cycles == 0) begin
            $fatal(1, "N8 RAM coverage rx_mask=%b tx_mask=%b rx_parallel=%0d tx_parallel=%0d",
                   rx_bank_mask, tx_bank_mask, rx_parallel_cycles, tx_parallel_cycles);
        end
        total_retrans = 0;
        for (session = 0; session < N; session = session + 1) begin
            total_retrans = total_retrans + retransmitted_pushes[session];
            if (push_frames[session] == 0 || ack_frames[session] == 0 ||
                retransmitted_pushes[session] == 0 || app_backpressure[session] == 0) begin
                $fatal(1, "N8 session %0d coverage push=%0d ack=%0d retrans=%0d app_bp=%0d",
                       session, push_frames[session], ack_frames[session],
                       retransmitted_pushes[session], app_backpressure[session]);
            end
            $display("N8_SESSION session=%0d mode=%0d stream_bytes=%0d chunks=%0d msg_desc=%0d msg_done=%0d tx_done=%0d msg_bytes=%0d push=%0d ack=%0d retrans=%0d app_bp=%0d",
                     session, session >= 4, stream_rx_bytes[session], stream_rx_chunks[session],
                     msg_desc_count[session], msg_done_count[session],
                     msg_tx_done_count[session], msg_total_bytes[session],
                     push_frames[session], ack_frames[session],
                     retransmitted_pushes[session], app_backpressure[session]);
        end
        $display("N8_COVERAGE senders_max=%0d tx_requests_max=%0d net_frames_in=%0d net_frames_out=%0d net_bp_source=%0d net_bp_sink=%0d drops=%0d dups=%0d reorders=%0d retrans=%0d",
                 max_concurrent_senders, max_tx_requests, network_frames_in,
                 network_frames_out, network_source_bp, network_sink_bp,
                 network_drops, network_dups, network_reorders, total_retrans);
        $display("N8_RAM_COVERAGE rx_bank_mask=%b tx_bank_mask=%b rx_parallel_cycles=%0d tx_parallel_cycles=%0d rx_pool_max=%0d tx_pool_max=%0d rx_pool_final=%0d tx_pool_final=%0d unknown_conv=%0d",
                 rx_bank_mask, tx_bank_mask, rx_parallel_cycles, tx_parallel_cycles,
                 max_rx_pool_used, max_tx_pool_used,
                 $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                 $countones(stack.g_dynamic_ram.tx_pool.pool_used),
                 stat_unknown_session_count);
        $display("KCP_STACK_N8_PASS sessions=8 banks=4 drops=%0d dups=%0d reorders=%0d retrans=%0d",
                 network_drops, network_dups, network_reorders, total_retrans);
        repeat (5) @(posedge clk);
        $finish;
    end

    initial begin
        #12000000;
        $fatal(1, "N8 global simulation timeout");
    end
endmodule

`default_nettype wire
