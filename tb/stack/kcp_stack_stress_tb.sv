`timescale 1ns / 1ps
`default_nettype none

`ifdef KCP_STACK_N1
module kcp_stack_stress_n1_tb;
    localparam int unsigned N = 1;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_N2
module kcp_stack_stress_n2_tb;
    localparam int unsigned N = 2;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_N3
module kcp_stack_stress_n3_tb;
    localparam int unsigned N = 3;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_N3_LARGE
module kcp_stack_stress_n3_large_tb;
    localparam int unsigned N = 3;
    localparam int unsigned RCV_SLOTS = 256;
    localparam int unsigned SND_SLOTS = 128;
    localparam int unsigned RX_POOL_SLOTS = 768;
    localparam int unsigned TX_POOL_SLOTS = 384;
    localparam int unsigned SND_WND = 64;
    localparam int unsigned RCV_WND = 128;
    localparam int unsigned MAX_BYTES = 88064;
`elsif KCP_STACK_N3_BANKS_2
module kcp_stack_stress_n3_b2_tb;
    localparam int unsigned N = 3;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_N3_BANKS_8
module kcp_stack_stress_n3_b8_tb;
    localparam int unsigned N = 3;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_BANKS_2
module kcp_stack_stress_b2_tb;
    localparam int unsigned N = 4;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_BANKS_8
module kcp_stack_stress_b8_tb;
    localparam int unsigned N = 4;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`elsif KCP_STACK_STRESS_LARGE
module kcp_stack_stress_large_tb;
    localparam int unsigned N = 4;
    localparam int unsigned RCV_SLOTS = 256;
    localparam int unsigned SND_SLOTS = 128;
    localparam int unsigned RX_POOL_SLOTS = 1024;
    localparam int unsigned TX_POOL_SLOTS = 512;
    localparam int unsigned SND_WND = 64;
    localparam int unsigned RCV_WND = 128;
    localparam int unsigned MAX_BYTES = 88064;
`else
module kcp_stack_stress_tb;
    localparam int unsigned N = 4;
    localparam int unsigned RCV_SLOTS = 8;
    localparam int unsigned SND_SLOTS = 8;
    localparam int unsigned RX_POOL_SLOTS = 32;
    localparam int unsigned TX_POOL_SLOTS = 16;
    localparam int unsigned SND_WND = 4;
    localparam int unsigned RCV_WND = 4;
    localparam int unsigned MAX_BYTES = 8192;
`endif
    localparam int unsigned MSS = 1376;
`ifdef KCP_STACK_BANKS_2
    localparam int unsigned BANKS = 2;
`elsif KCP_STACK_N3_BANKS_2
    localparam int unsigned BANKS = 2;
`elsif KCP_STACK_BANKS_8
    localparam int unsigned BANKS = 8;
`elsif KCP_STACK_N3_BANKS_8
    localparam int unsigned BANKS = 8;
`else
    localparam int unsigned BANKS = 4;
`endif
    localparam int unsigned BANK_RAM_WORDS = 8 * (MSS / 8);
    localparam int unsigned RX_SUB_BANKS = (RX_POOL_SLOTS/BANKS) >= 4 && (RX_POOL_SLOTS/BANKS) % 4 == 0 ? 4 : 1;
    localparam int unsigned TX_SUB_BANKS = (TX_POOL_SLOTS/BANKS) >= 4 && (TX_POOL_SLOTS/BANKS) % 4 == 0 ? 4 : 1;
    localparam int unsigned PERF_STEADY_MIN = N == 1 ? 85 : 95;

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
    logic [N-1:0] cfg_stream = {N{1'b1}};
    logic [N-1:0] app_msg_random_allow = {N{1'b1}};
    logic [N-1:0] app_data_random_allow = {N{1'b1}};
    wire logic [N-1:0] app_msg_ready = app_msg_random_allow;
    wire logic [N-1:0] app_data_ready = app_data_random_allow;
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
    wire logic [N*32-1:0] m_msg_length;
    wire logic [N*8-1:0] m_msg_fragments;
    wire logic [N*64-1:0] m_rx_axis_tdata;
    wire logic [N*8-1:0] m_rx_axis_tkeep;
    wire logic [N-1:0] m_rx_axis_tvalid;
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

    wire logic [63:0] net_tdata;
    wire logic [7:0] net_tkeep;
    wire logic net_tvalid;
    wire logic net_tready;
    wire logic net_tlast;
    wire logic net_tuser;
    wire logic [15:0] net_frame_len;
    integer net_in_frame = 0;
    logic net_pause = 0;
    logic net_random_stall = 0;
    logic random_backpressure_enable = 0;
    logic [31:0] backpressure_lfsr = 32'h4d595df4;
    logic drop_next_push = 0;
    logic drop_active = 0;
    logic corrupt_conv_once = 0;
    logic net_buffer_valid = 0;
    logic [63:0] net_buffer_data = 0;
    logic [7:0] net_buffer_keep = 0;
    logic net_buffer_last = 0;
    logic net_buffer_user = 0;
    logic net_buffer_corrupt = 0;
    wire logic drop_frame = drop_active ||
                            (drop_next_push && !net_in_frame && net_tvalid &&
                             net_tdata[39:32] == 81);
    wire logic net_pause_active = net_pause || net_random_stall;
    wire logic net_buffer_input_ready = !net_buffer_valid || net_tready;
    wire logic net_source_ready = drop_frame ? 1'b1 :
                                  (net_buffer_input_ready && !net_pause_active);
    wire logic net_source_transfer = net_tvalid && net_source_ready;
    wire logic net_sink_valid = net_buffer_valid;
    wire logic [63:0] net_sink_tdata = net_buffer_corrupt ?
        {32'hdeadbeef, net_buffer_data[63:32]} : net_buffer_data;

    logic [7:0] source [0:N-1][0:MAX_BYTES-1];
    logic [7:0] received [0:N-1][0:MAX_BYTES-1];
    integer received_count [0:N-1];
    integer received_chunks [0:N-1];
    integer push_frames [0:N-1];
    integer ack_frames [0:N-1];
    integer net_session = 0;
    logic [7:0] net_cmd = 0;
    integer dropped_frames = 0;
    integer corrupted_frames = 0;
    integer msg_descriptors [0:N-1];
    integer msg_completions [0:N-1];
    integer msg_expected_length [0:N-1];
    integer msg_actual_length [0:N-1];
    integer msg_actual_fragments [0:N-1];
    integer net_perf_cycles = 0;
    integer net_perf_beats = 0;
    integer net_perf_no_valid = 0;
    integer net_perf_backpressure = 0;
    integer net_perf_first_cycle = -1;
    integer net_perf_last_cycle = 0;
    integer net_perf_steady_cycles = 0;
    integer net_frame_bytes = 0;
    integer net_expected_frame_len = 0;
    logic perf_measure = 0;
    logic perf_target_met = 0;
    logic parallel_ram_seen = 0;
    logic [BANKS-1:0] used_bank_mask = 0;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(BANKS), .RCV_SLOTS(RCV_SLOTS), .SND_SLOTS(SND_SLOTS),
        .RX_POOL_SLOTS(RX_POOL_SLOTS), .TX_POOL_SLOTS(TX_POOL_SLOTS), .MTU(1400), .MSS(MSS)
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
        .s_udp_axis_tdata(net_sink_tdata), .s_udp_axis_tkeep(net_buffer_keep),
        .s_udp_axis_tvalid(net_sink_valid), .s_udp_axis_tready(net_tready),
        .s_udp_axis_tlast(net_buffer_last), .s_udp_axis_tuser(net_buffer_user),
        .m_udp_axis_tdata(net_tdata), .m_udp_axis_tkeep(net_tkeep),
        .m_udp_axis_tvalid(net_tvalid), .m_udp_axis_tready(net_source_ready),
        .m_udp_axis_tlast(net_tlast), .m_udp_axis_tuser(net_tuser),
        .m_udp_axis_frame_len(net_frame_len),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rcv_nxt(rcv_nxt),
        .rmt_wnd(rmt_wnd), .rcv_wnd(rcv_wnd), .inflight_count(inflight_count),
        .queued_count(queued_count), .slot_count(slot_count), .dead_link(dead_link),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(busy), .stat_unknown_session_count(stat_unknown_session_count)
    );

`ifdef KCP_ENABLE_SVA
    kcp_axis_sva #(.USER_EN(1'b1), .FRAME_LEN_EN(1'b1)) stack_output_sva (
        .clk(clk), .rst(rst), .data(net_tdata), .keep(net_tkeep),
        .valid(net_tvalid), .ready(net_source_ready), .last(net_tlast),
        .user(net_tuser), .frame_len(net_frame_len)
    );
`endif

    function automatic integer keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_count = keep_count + keep[lane];
            end
        end
    endfunction

    function automatic integer all_received(input integer length);
        integer session;
        begin
            all_received = 1;
            for (session = 0; session < N; session = session + 1) begin
                if (received_count[session] < length) begin
                    all_received = 0;
                end
            end
        end
    endfunction

    function automatic integer all_acked();
        integer session;
        begin
            all_acked = 1;
            for (session = 0; session < N; session = session + 1) begin
                if (snd_una[session*32 +: 32] != snd_nxt[session*32 +: 32]) begin
                    all_acked = 0;
                end
            end
        end
    endfunction

    function automatic integer expected_fragments(input integer length);
        begin
            expected_fragments = length == 0 ? 1 : (length + MSS - 1) / MSS;
        end
    endfunction

    function automatic integer all_messages_done();
        integer session;
        begin
            all_messages_done = 1;
            for (session = 0; session < N; session = session + 1) begin
                if (msg_descriptors[session] != 1 || msg_completions[session] != 1 ||
                    received_count[session] != msg_expected_length[session]) begin
                    all_messages_done = 0;
                end
            end
        end
    endfunction

    task automatic clear_message_tracking(input integer length);
        begin
            for (int session = 0; session < N; session = session + 1) begin
                received_count[session] = 0;
                received_chunks[session] = 0;
                msg_descriptors[session] = 0;
                msg_completions[session] = 0;
                msg_expected_length[session] = length;
                msg_actual_length[session] = -1;
                msg_actual_fragments[session] = -1;
            end
        end
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            current_ms <= 0;
            ms_divider <= 0;
        end else if (ms_divider == 99) begin
            current_ms <= current_ms + 1'b1;
            ms_divider <= 0;
        end else begin
            ms_divider <= ms_divider + 1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            net_buffer_valid <= 0;
            net_buffer_data <= 0;
            net_buffer_keep <= 0;
            net_buffer_last <= 0;
            net_buffer_user <= 0;
            net_buffer_corrupt <= 0;
        end else if (net_buffer_input_ready) begin
            net_buffer_valid <= net_source_transfer && !drop_frame;
            if (net_source_transfer && !drop_frame) begin
                net_buffer_data <= net_tdata;
                net_buffer_keep <= net_tkeep;
                net_buffer_last <= net_tlast;
                net_buffer_user <= net_tuser;
                net_buffer_corrupt <= corrupt_conv_once && !net_in_frame &&
                                      net_tdata[39:32] == 81;
            end else begin
                net_buffer_corrupt <= 0;
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            for (int session = 0; session < N; session = session + 1) begin
                received_count[session] = 0;
                received_chunks[session] = 0;
                msg_descriptors[session] = 0;
                msg_completions[session] = 0;
                msg_actual_length[session] = -1;
                msg_actual_fragments[session] = -1;
            end
        end else begin
            for (int session = 0; session < N; session = session + 1) begin
                if (m_rx_axis_tvalid[session] && app_data_ready[session]) begin
                    if (received_count[session] +
                        keep_count(m_rx_axis_tkeep[session*8 +: 8]) > MAX_BYTES) begin
                        $fatal(1, "session %0d receive buffer overflow", session);
                    end
                    for (int lane = 0; lane < 8; lane = lane + 1) begin
                        if (m_rx_axis_tkeep[session*8 + lane]) begin
                            received[session][received_count[session] + lane] =
                                m_rx_axis_tdata[session*64 + lane*8 +: 8];
                        end else if (m_rx_axis_tdata[session*64 + lane*8 +: 8] !== 0) begin
                            $fatal(1, "session %0d RX unused byte %0d is not zero", session, lane);
                        end
                    end
                    received_count[session] = received_count[session] +
                                              keep_count(m_rx_axis_tkeep[session*8 +: 8]);
                    if (m_rx_axis_tlast[session]) begin
                        received_chunks[session] = received_chunks[session] + 1;
                    end
                end
                if (m_msg_valid[session] && app_msg_ready[session]) begin
                    if (cfg_stream[session] || msg_descriptors[session] != 0) begin
                        $fatal(1, "session %0d unexpected message descriptor", session);
                    end
                    msg_descriptors[session] = msg_descriptors[session] + 1;
                    msg_actual_length[session] = m_msg_length[session*32 +: 32];
                    msg_actual_fragments[session] = m_msg_fragments[session*8 +: 8];
                end
                if (rx_msg_done[session]) begin
                    if (cfg_stream[session]) begin
                        $fatal(1, "session %0d rx_msg_done asserted in stream mode", session);
                    end
                    msg_completions[session] = msg_completions[session] + 1;
                end
                if (cfg_stream[session] && tx_msg_done[session]) begin
                    $fatal(1, "session %0d tx_msg_done asserted in stream mode", session);
                end
                if (error_valid[session] || error_sticky[session]) begin
                    $fatal(1, "session %0d error code %0d", session,
                           error_code[session*4 +: 4]);
                end
            end
            if (net_tvalid && net_tuser) begin
                $fatal(1, "network output asserted tuser");
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            net_in_frame <= 0;
            net_frame_bytes = 0;
            net_expected_frame_len = 0;
            for (int session = 0; session < N; session = session + 1) begin
                push_frames[session] = 0;
                ack_frames[session] = 0;
            end
        end else begin
            if (perf_measure) begin
                net_perf_cycles = net_perf_cycles + 1;
                if (!net_tvalid) begin
                    net_perf_no_valid = net_perf_no_valid + 1;
                end else if (!net_source_ready) begin
                    net_perf_backpressure = net_perf_backpressure + 1;
                end
            end
            if (net_source_transfer) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (!net_tkeep[lane] && net_tdata[lane*8 +: 8] !== 0) begin
                        $fatal(1, "network unused byte %0d is not zero", lane);
                    end
                end
                if (perf_measure) begin
                    net_perf_beats = net_perf_beats + 1;
                    if (net_perf_first_cycle < 0) begin
                        net_perf_first_cycle = net_perf_cycles;
                    end
                    net_perf_last_cycle = net_perf_cycles;
                end
                if (!net_in_frame) begin
                    if (perf_measure && $test$plusargs("STACK_PERF_TRACE")) begin
                        $display("PERF_TRACE begin cycle=%0d session=%0d cmd=%0d",
                                 net_perf_cycles, net_tdata[31:0] - 32'h11223344,
                                 net_tdata[39:32]);
                    end
                    net_session = net_tdata[31:0] - 32'h11223344;
                    if (net_session < 0 || net_session >= N) begin
                        $fatal(1, "invalid source conv %08x", net_tdata[31:0]);
                    end
                    net_cmd = net_tdata[39:32];
                    net_expected_frame_len = net_frame_len;
                    net_frame_bytes = keep_count(net_tkeep);
                    if (net_frame_len == 0 || net_frame_len > 1400) begin
                        $fatal(1, "invalid frame length sideband %0d", net_frame_len);
                    end
                    net_in_frame <= !net_tlast;
                end else begin
                    net_frame_bytes = net_frame_bytes + keep_count(net_tkeep);
                end
                if (net_tlast) begin
                    if (perf_measure && $test$plusargs("STACK_PERF_TRACE")) begin
                        $display("PERF_TRACE end cycle=%0d session=%0d cmd=%0d",
                                 net_perf_cycles, net_session, net_cmd);
                    end
                    net_in_frame <= 0;
                    if (net_frame_bytes != net_expected_frame_len) begin
                        $fatal(1, "frame length mismatch actual=%0d sideband=%0d",
                               net_frame_bytes, net_expected_frame_len);
                    end
                    if (net_cmd == 81) begin
                        push_frames[net_session] = push_frames[net_session] + 1;
                    end else if (net_cmd == 82) begin
                        ack_frames[net_session] = ack_frames[net_session] + 1;
                    end
                end
            end
        end
    end

    for (genvar session = 0; session < N; session = session + 1) begin : g_gap_trace
        always @(posedge clk) begin
            if (perf_measure && $test$plusargs("STACK_GAP_TRACE") && !net_tvalid) begin
                $display("GAP_TRACE cycle=%0d session=%0d net_frame=%b select=%b/%0d udp_count=%0d req=%b/%b/%b enc=%0d data=%b/%b read=%b/%b/%b/%0d/%0d/%0d/%b credit=%b response=%b",
                         net_perf_cycles, session, net_in_frame, stack.tx_frame_active,
                         stack.tx_frame_session, stack.tx_udp_count_reg[session],
                         stack.g_session[session].u_session.tx.window.request_active_reg,
                         stack.g_session[session].u_session.tx.req_valid,
                         stack.g_session[session].u_session.tx.req_ready,
                         stack.g_session[session].u_session.tx.encoder.state_reg,
                         stack.g_session[session].u_session.tx.data_tvalid,
                         stack.g_session[session].u_session.tx.data_tready,
                         stack.g_session[session].u_session.tx.payload_reader.m_axis_tvalid,
                         stack.g_session[session].u_session.tx.payload_reader.m_axis_tready,
                         stack.g_session[session].u_session.tx.payload_reader.active_reg,
                         stack.g_session[session].u_session.tx.payload_reader.fifo_count,
                         stack.g_session[session].u_session.tx.payload_reader.read_pending_count,
                         stack.g_session[session].u_session.tx.payload_reader.cmd_count,
                         stack.tx_mem_read_valid[session],
                         stack.g_session[session].u_session.tx.payload_reader.read_credit_reg,
                         stack.tx_mem_read_response_valid[session]);
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            drop_next_push <= 0;
            drop_active <= 0;
            corrupt_conv_once <= 0;
            dropped_frames = 0;
            corrupted_frames = 0;
            net_random_stall = 0;
            app_msg_random_allow = {N{1'b1}};
            app_data_random_allow = {N{1'b1}};
            backpressure_lfsr = 32'h4d595df4;
        end else begin
            if (random_backpressure_enable) begin
                backpressure_lfsr <= {backpressure_lfsr[30:0],
                    backpressure_lfsr[31] ^ backpressure_lfsr[21] ^
                    backpressure_lfsr[1] ^ backpressure_lfsr[0]};
                net_random_stall <= backpressure_lfsr[1:0] == 0;
                for (int session = 0; session < N; session = session + 1) begin
                    app_msg_random_allow[session] <= backpressure_lfsr[session+3] ||
                                                     backpressure_lfsr[session+8];
                    app_data_random_allow[session] <= backpressure_lfsr[session+5] ||
                                                      backpressure_lfsr[session+12];
                end
            end else begin
                net_random_stall <= 0;
                app_msg_random_allow <= {N{1'b1}};
                app_data_random_allow <= {N{1'b1}};
            end
            if (net_source_transfer && corrupt_conv_once && net_tdata[39:32] == 81) begin
                corrupt_conv_once <= 0;
                corrupted_frames = corrupted_frames + 1;
            end
            if (net_source_transfer && drop_frame) begin
                if (drop_next_push) begin
                    drop_next_push <= 0;
                    dropped_frames = dropped_frames + 1;
                end
                drop_active <= !net_tlast;
            end
        end
    end

    always @(posedge clk) begin
        if (!rst) begin
            int active_banks;
            active_banks = 0;
            for (int bank = 0; bank < BANKS; bank = bank + 1) begin
                if (|stack.g_dynamic_ram.tx_pool.write_grant[bank] ||
                    |stack.g_dynamic_ram.tx_pool.read_grant[bank] ||
                    |stack.g_dynamic_ram.rx_pool.write_grant[bank] ||
                    |stack.g_dynamic_ram.rx_pool.read_grant[bank]) begin
                    used_bank_mask[bank] = 1'b1;
                end
                if (|stack.g_dynamic_ram.tx_pool.write_grant[bank]) begin
                    active_banks = active_banks + 1;
                end
                if (|stack.g_dynamic_ram.tx_pool.read_grant[bank]) begin
                    active_banks = active_banks + 1;
                end
                if (|stack.g_dynamic_ram.rx_pool.write_grant[bank]) begin
                    active_banks = active_banks + 1;
                end
                if (|stack.g_dynamic_ram.rx_pool.read_grant[bank]) begin
                    active_banks = active_banks + 1;
                end
            end
            if (active_banks >= 2) begin
                parallel_ram_seen = 1'b1;
            end
        end
    end

    for (genvar session = 0; session < N; session = session + 1) begin : g_x_trace
        always @(posedge clk) begin
            if (!rst && $test$plusargs("STACK_X_TRACE")) begin
                if (stack.g_session[session].u_session.m_udp_axis_tvalid !== 1'b0 &&
                    $isunknown({stack.g_session[session].u_session.m_udp_axis_tvalid,
                                stack.g_session[session].u_session.m_udp_axis_tdata,
                                stack.g_session[session].u_session.m_udp_axis_tkeep,
                                stack.g_session[session].u_session.m_udp_axis_tlast})) begin
                    $display("X_TRACE t=%0t session=%0d ack/probe/data=%b/%b/%b grant=%0d segstate=%0d hdr=%0d len=%0d req=%b/%b slot=%0d reqlen=%0d fifo=%0d ptr=%0d/%0d valid=%b data=%h keep=%b last=%b",
                        $time, session,
                        stack.g_session[session].u_session.tx.ack_tvalid,
                        stack.g_session[session].u_session.tx.probe_tvalid,
                        stack.g_session[session].u_session.tx.data_tvalid,
                        stack.g_session[session].u_session.tx.arbiter.grant_reg,
                        stack.g_session[session].u_session.tx.encoder.state_reg,
                        stack.g_session[session].u_session.tx.encoder.header_index_reg,
                        stack.g_session[session].u_session.tx.encoder.payload_remaining_reg,
                        stack.g_session[session].u_session.tx.req_valid,
                        stack.g_session[session].u_session.tx.req_ready,
                        stack.g_session[session].u_session.tx.req_slot,
                        stack.g_session[session].u_session.tx.req_len,
                        stack.g_session[session].u_session.tx.payload_reader.fifo_count,
                        stack.g_session[session].u_session.tx.payload_reader.fifo_write_ptr,
                        stack.g_session[session].u_session.tx.payload_reader.fifo_read_ptr,
                        stack.g_session[session].u_session.m_udp_axis_tvalid,
                        stack.g_session[session].u_session.m_udp_axis_tdata,
                        stack.g_session[session].u_session.m_udp_axis_tkeep,
                        stack.g_session[session].u_session.m_udp_axis_tlast);
                end
                if (m_rx_axis_tvalid[session] !== 1'b0 &&
                    $isunknown({m_rx_axis_tvalid[session], m_rx_axis_tdata[session*64 +: 64],
                                m_rx_axis_tkeep[session*8 +: 8], m_rx_axis_tlast[session]})) begin
                    $display("X_TRACE_RX t=%0t session=%0d mode=%b msg_state=%0d msg_fifo=%0d/%0d msg_ptr=%0d/%0d stream_fifo=%0d stream_ptr=%0d/%0d keep=%b last=%b",
                        $time, session, stack.g_session[session].u_session.mode_stream,
                        stack.g_session[session].u_session.rx.message.state_reg,
                        stack.g_session[session].u_session.rx.message.fifo_count,
                        stack.g_session[session].u_session.rx.message.read_pending_reg,
                        stack.g_session[session].u_session.rx.message.fifo_write_ptr,
                        stack.g_session[session].u_session.rx.message.fifo_read_ptr,
                        stack.g_session[session].u_session.rx.stream.fifo_count,
                        stack.g_session[session].u_session.rx.stream.fifo_write_ptr,
                        stack.g_session[session].u_session.rx.stream.fifo_read_ptr,
                        m_rx_axis_tkeep[session*8 +: 8], m_rx_axis_tlast[session]);
                end
            end
        end
        always @(posedge clk) begin
            if (!rst && session == 0 && $test$plusargs("STACK_READ_TRACE")) begin
                if (stack.tx_mem_read_valid[session] && stack.tx_mem_read_ready[session]) begin
                    $display("TXREQ t=%0t slot=%0d off=%0d bytes=%0d phys=%0d count=%0d remaining=%0d req_keep=%h direct=%b",
                             $time, stack.tx_mem_read_slot[session], stack.tx_mem_read_offset[session],
                             stack.tx_mem_read_bytes[session],
                             stack.g_dynamic_ram.tx_pool.read_map_physical[session],
                             stack.g_session[session].u_session.tx.payload_reader.read_pending_count,
                             stack.g_session[session].u_session.tx.payload_reader.remaining_reg,
                             stack.g_session[session].u_session.tx.payload_reader.request_keep_wide,
                             stack.g_session[session].u_session.tx.payload_reader.direct_event);
                end
                if (stack.rx_mem_read_valid[session] && stack.rx_mem_read_ready[session]) begin
                    $display("RXREQ t=%0t slot=%0d off=%0d bytes=%0d phys=%0d count=%0d",
                             $time, stack.rx_mem_read_slot[session], stack.rx_mem_read_offset[session],
                             stack.rx_mem_read_bytes[session],
                             stack.g_dynamic_ram.rx_pool.read_map_physical[session],
                             stack.g_session[session].u_session.rx.message.read_pending_count);
                end
                for (int bank = 0; bank < BANKS; bank = bank + 1) begin
                    if (stack.g_dynamic_ram.tx_pool.read_grant[bank][session]) begin
                        $display("TXGRANT t=%0t bank=%0d phys=%0d off=%0d", $time, bank,
                                 stack.g_dynamic_ram.tx_pool.read_input_physical[session],
                                 stack.g_dynamic_ram.tx_pool.read_input_offset[session]);
                    end
                    if (stack.g_dynamic_ram.rx_pool.read_grant[bank][session]) begin
                        $display("RXGRANT t=%0t bank=%0d phys=%0d off=%0d", $time, bank,
                                 stack.g_dynamic_ram.rx_pool.read_input_physical[session],
                                 stack.g_dynamic_ram.rx_pool.read_input_offset[session]);
                    end
                end
                if (stack.g_session[session].u_session.tx.payload_reader.read_pending_reg) begin
                    $display("TXRET t=%0t data=%h keep=%h last=%b slot=%0d meta_rp=%0d meta_wp=%0d pending=%0d", $time,
                             stack.g_session[session].u_session.tx.payload_reader.s_mem_read_data,
                             stack.g_session[session].u_session.tx.payload_reader.read_pending_keep_reg,
                             stack.g_session[session].u_session.tx.payload_reader.read_pending_last_reg,
                             stack.g_session[session].u_session.tx.payload_reader.slot_reg,
                             stack.g_session[session].u_session.tx.payload_reader.read_meta_read_ptr,
                             stack.g_session[session].u_session.tx.payload_reader.read_meta_write_ptr,
                             stack.g_session[session].u_session.tx.payload_reader.read_pending_count);
                end
                if (stack.g_session[session].u_session.rx.message.read_pending_reg) begin
                    $display("RXRET t=%0t data=%h keep=%h last=%b bank=%0d", $time,
                             stack.g_session[session].u_session.rx.message.s_mem_read_data,
                             stack.g_session[session].u_session.rx.message.read_pending_keep_reg,
                             stack.g_session[session].u_session.rx.message.read_pending_last_reg,
                             stack.g_dynamic_ram.rx_pool.read_response_bank[session]);
                end
            end
        end
    end

    task automatic send_session(input integer session, input integer length);
        integer offset;
        integer lane;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            @(negedge clk);
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (offset + lane < length) begin
                        beat[lane*8 +: 8] = source[session][offset + lane];
                        keep[lane] = 1'b1;
                    end
                end
                s_tx_axis_tdata[session*64 +: 64] = beat;
                s_tx_axis_tkeep[session*8 +: 8] = keep;
                s_tx_axis_tlast[session] = offset + 8 >= length;
                s_tx_axis_tvalid[session] = 1;
                do begin
                    @(posedge clk);
                end while (!s_tx_axis_tready[session]);
                @(negedge clk);
            end
            s_tx_axis_tvalid[session] = 0;
            s_tx_axis_tkeep[session*8 +: 8] = 0;
            s_tx_axis_tlast[session] = 0;
        end
    endtask

    task automatic send_message(input integer session, input integer length);
        begin
            @(negedge clk);
            s_msg_length[session*32 +: 32] = length;
            s_msg_valid[session] = 1;
            do begin
                @(posedge clk);
            end while (!s_msg_ready[session]);
            @(negedge clk);
            s_msg_valid[session] = 0;
            s_msg_length[session*32 +: 32] = 0;
            if (length != 0) begin
                send_session(session, length);
            end
        end
    endtask

    task automatic wait_ack_and_pool(input integer limit);
        integer timeout;
        begin
            for (timeout = 0;
                 timeout < limit && (!all_acked() ||
                     stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                     stack.g_dynamic_ram.tx_pool.pool_used != 0);
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (!all_acked()) begin
                for (int session = 0; session < N; session = session + 1) begin
                    $display("ACKDBG s%0d snd=%0d/%0d rcv=%0d rwnd=%0d/%0d push=%0d ack=%0d",
                        session, snd_una[session*32 +: 32], snd_nxt[session*32 +: 32],
                        rcv_nxt[session*32 +: 32], rmt_wnd[session*16 +: 16],
                        rcv_wnd[session*16 +: 16], push_frames[session], ack_frames[session]);
                end
                $display("ACKDBG s0 pending=%0d ackv/r=%0d/%0d agg=%0d/%0d target=%0d index=%0d wait=%0d req=%0d/%0d scan=%0d packet=%0d/%0d buffer=%0d cmd=%0d",
                    stack.g_session[0].u_session.ack_pending,
                    stack.g_session[0].u_session.tx.ack_tvalid,
                    stack.g_session[0].u_session.tx.ack_tready,
                    stack.g_session[0].u_session.tx.ack_aggregate.state_reg,
                    stack.g_session[0].u_session.tx.ack_aggregate.next_valid_reg,
                    stack.g_session[0].u_session.tx.ack_aggregate.datagram_target_reg,
                    stack.g_session[0].u_session.tx.ack_aggregate.seg_index_reg,
                    stack.g_session[0].u_session.tx.ack_aggregate.wait_ack_reg,
                    stack.g_session[0].u_session.tx.req_valid,
                    stack.g_session[0].u_session.tx.req_ready,
                    stack.g_session[0].u_session.tx.window.scan_sn_reg,
                    stack.g_session[0].u_session.packet_done,
                    stack.g_session[0].u_session.packet_ready,
                    net_buffer_valid, net_buffer_data[39:32]);
                $display("ACKDBG window state=%0d ca=%0d retire=%0d input=%0d/%0d pre=%0d/%0d reload=%0d/%0d ssth=%0d/%0d round=%0d",
                    stack.g_session[0].u_session.tx.window.state_reg,
                    stack.g_session[0].u_session.tx.window.ca_state_reg,
                    stack.g_session[0].u_session.tx.window.retire_pending,
                    stack.g_session[0].u_session.input_valid,
                    stack.g_session[0].u_session.tx.window.input_ready,
                    stack.g_session[0].u_session.tx.window.ack_precompute_ready,
                    stack.g_session[0].u_session.tx.window.ack_precompute_valid_reg,
                    stack.g_session[0].u_session.tx.window.window_reload,
                    stack.g_session[0].u_session.tx.window.window_reload_delay_reg,
                    stack.g_session[0].u_session.tx.window.ssthresh,
                    stack.g_session[0].u_session.tx.window.ack_ssthresh_reg,
                    stack.g_session[0].u_session.tx.window.retrans_round_active_reg);
                $fatal(1, "ACK convergence timeout");
            end
            repeat (4) @(posedge clk);
            if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
                $fatal(1, "dynamic pool leak rx=%0d tx=%0d",
                       $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                       $countones(stack.g_dynamic_ram.tx_pool.pool_used));
            end
        end
    endtask

    function automatic integer message_length(input integer test_index);
        begin
            case (test_index)
                0: message_length = 0;
                1: message_length = 1;
                2: message_length = 7;
                3: message_length = 8;
                4: message_length = 9;
                5: message_length = MSS-1;
                6: message_length = MSS;
                7: message_length = MSS+1;
                8: message_length = 2*MSS;
                9: message_length = 2*MSS+1;
                default: message_length = 40;
            endcase
        end
    endfunction

    task automatic check_received(input integer session, input integer length);
        begin
            if (received_count[session] != length) begin
                $fatal(1, "session %0d received %0d bytes, expected %0d",
                       session, received_count[session], length);
            end
            for (int index = 0; index < length; index = index + 1) begin
                if (received[session][index] !== source[session][index]) begin
                    $fatal(1, "session %0d byte %0d mismatch %02x != %02x",
                           session, index, received[session][index], source[session][index]);
                end
            end
        end
    endtask

    task automatic run_stream_round(input integer length, input logic backpressure);
        begin
            clear_message_tracking(length);
            random_backpressure_enable = backpressure;
            if (N == 1) begin
                send_session(0, length);
            end else if (N == 2) begin
                fork
                    send_session(0, length);
                    send_session(1, length);
                join
            end else if (N == 3) begin
                fork
                    send_session(0, length);
                    send_session(1, length);
                    send_session(2, length);
                join
            end else begin
                fork
                    send_session(0, length);
                    send_session(1, length);
                    send_session(2, length);
                    send_session(3, length);
                join
            end
            for (int timeout = 0; timeout < 100000 && !all_received(length);
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            if (!all_received(length)) begin
                for (int session = 0; session < N; session = session + 1) begin
                    $display("DBG s%0d snd=%0d/%0d rcv=%0d rwnd=%0d/%0d q=%0d slots=%0d push=%0d ack=%0d dead=%0d",
                        session, snd_una[session*32 +: 32], snd_nxt[session*32 +: 32],
                        rcv_nxt[session*32 +: 32], rmt_wnd[session*16 +: 16],
                        rcv_wnd[session*16 +: 16], queued_count[session*16 +: 16],
                        slot_count[session*16 +: 16], push_frames[session],
                        ack_frames[session], dead_link[session]);
                end
                $display("DBG s0 tx banks=%b write_len=%0d drain=%0d scan=%0d state=%0d slots=%0d/%0d/%0d/%0d ready=%0d/%0d xmit=%0d/%0d resend=%0d/%0d now=%0d",
                    stack.g_session[0].u_session.tx.stream.bank_valid,
                    stack.g_session[0].u_session.tx.stream.write_len,
                    stack.g_session[0].u_session.tx.stream.drain_active,
                    stack.g_session[0].u_session.tx.window.scan_sn_reg,
                    stack.g_session[0].u_session.tx.window.state_reg,
                    stack.g_session[0].u_session.tx.window.slot_valid[0],
                    stack.g_session[0].u_session.tx.window.slot_valid[1],
                    stack.g_session[0].u_session.tx.window.slot_valid[2],
                    stack.g_session[0].u_session.tx.window.slot_valid[3],
                    stack.g_session[0].u_session.tx.window.slot_ready[0],
                    stack.g_session[0].u_session.tx.window.slot_ready[1],
                    stack.g_session[0].u_session.tx.window.slot_xmit[0],
                    stack.g_session[0].u_session.tx.window.slot_xmit[1],
                    stack.g_session[0].u_session.tx.window.slot_resendts[0],
                    stack.g_session[0].u_session.tx.window.slot_resendts[1], current_ms);
                $display("DBG s0 rx parser=%0d dispatch=%0d reorder=%0d packet=%0d/%0d pools=%0d/%0d buffer=%0d",
                    stack.g_session[0].u_session.rx.parser.state_reg,
                    stack.g_session[0].u_session.rx.dispatch.state_reg,
                    stack.g_session[0].u_session.rx.reorder.state_reg,
                    stack.g_session[0].u_session.packet_done,
                    stack.g_session[0].u_session.packet_ready,
                    $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                    $countones(stack.g_dynamic_ram.tx_pool.pool_used), net_buffer_valid);
                for (int session = 0; session < N; session = session + 1) begin
                    $display("STREAM_TIMEOUT session=%0d received=%0d", session,
                             received_count[session]);
                end
                $fatal(1, "stream receive timeout length=%0d", length);
            end
            random_backpressure_enable = 0;
            for (int session = 0; session < N; session = session + 1) begin
                check_received(session, length);
                if (received_chunks[session] == 0) begin
                    $fatal(1, "session %0d emitted no stream segment", session);
                end
            end
            wait_ack_and_pool(100000);
        end
    endtask

    task automatic run_message_round(
        input integer length,
        input logic backpressure,
        input integer fault_mode
    );
        begin
            clear_message_tracking(length);
            @(negedge clk);
            drop_next_push = fault_mode == 1;
            corrupt_conv_once = fault_mode == 2;
            random_backpressure_enable = backpressure;
            if (N == 1) begin
                send_message(0, length);
            end else if (N == 2) begin
                fork
                    send_message(0, length);
                    send_message(1, length);
                join
            end else if (N == 3) begin
                fork
                    send_message(0, length);
                    send_message(1, length);
                    send_message(2, length);
                join
            end else begin
                fork
                    send_message(0, length);
                    send_message(1, length);
                    send_message(2, length);
                    send_message(3, length);
                join
            end
            for (int timeout = 0; timeout < 100000 && !all_messages_done();
                 timeout = timeout + 1) begin
                @(posedge clk);
            end
            random_backpressure_enable = 0;
            if (!all_messages_done()) begin
                for (int session = 0; session < N; session = session + 1) begin
                    $display("MESSAGE_TIMEOUT session=%0d received=%0d desc=%0d done=%0d",
                             session, received_count[session], msg_descriptors[session],
                             msg_completions[session]);
                end
                $fatal(1, "message timeout length=%0d fault=%0d", length, fault_mode);
            end
            for (int session = 0; session < N; session = session + 1) begin
                if (msg_actual_length[session] != length ||
                    msg_actual_fragments[session] != expected_fragments(length)) begin
                    $fatal(1, "session %0d descriptor length/frg=%0d/%0d expected=%0d/%0d",
                           session, msg_actual_length[session], msg_actual_fragments[session],
                           length, expected_fragments(length));
                end
                check_received(session, length);
            end
            wait_ack_and_pool(100000);
        end
    endtask

    generate
        for (genvar bank = 0; bank < BANKS; bank = bank + 1) begin : g_ram_init
            for (genvar sub_bank = 0; sub_bank < RX_SUB_BANKS; sub_bank = sub_bank + 1) begin : g_rx_sub_bank_init
                initial begin
                    for (int word = 0; word < $size(stack.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
            for (genvar sub_bank = 0; sub_bank < TX_SUB_BANKS; sub_bank = sub_bank + 1) begin : g_tx_sub_bank_init
                initial begin
                    for (int word = 0; word < $size(stack.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
        end
    endgenerate

    initial begin
        for (int session = 0; session < N; session = session + 1) begin
            cfg_conv[session*32 +: 32] = 32'h11223344 + session;
            cfg_snd_wnd[session*16 +: 16] = SND_WND;
            cfg_rcv_wnd[session*16 +: 16] = RCV_WND;
            for (int index = 0; index < MAX_BYTES; index = index + 1) begin
                source[session][index] = session * 32 + index;
            end
        end
        repeat (6) @(posedge clk);
        @(negedge clk);
        rst = 0;
        repeat (2) @(posedge clk);
        session_enable = {N{1'b1}};
        repeat (5) @(posedge clk);
        if (session_active != {N{1'b1}}) begin
            $fatal(1, "not all sessions became active");
        end

`ifdef KCP_STACK_STRESS_LARGE
        run_stream_round(64*MSS, 0);
`elsif KCP_STACK_N3_LARGE
        run_stream_round(64*MSS, 0);
`else
        run_stream_round(40, 0);
        run_stream_round(2000, 1);
`endif

        net_perf_cycles = 0;
        net_perf_beats = 0;
        net_perf_no_valid = 0;
        net_perf_backpressure = 0;
        net_perf_first_cycle = -1;
        net_perf_last_cycle = 0;
        net_perf_steady_cycles = 0;
        perf_measure = 1;
        run_stream_round(4*MSS, 0);
        perf_measure = 0;
        net_perf_steady_cycles = net_perf_last_cycle - net_perf_first_cycle + 1;
        perf_target_met = net_perf_first_cycle >= 0 && net_perf_steady_cycles > 0 &&
                          net_perf_beats*100 >= net_perf_steady_cycles*PERF_STEADY_MIN;
        $display("STACK_PERF cycles=%0d beats=%0d no_valid=%0d backpressure=%0d start=%0d drain=%0d full_util=%0.2f steady_cycles=%0d steady_util=%0.2f full_effective=%0.3f steady_effective=%0.3f Gb/s @156.25MHz steady_target=%0d percent",
                 net_perf_cycles, net_perf_beats, net_perf_no_valid, net_perf_backpressure,
                 net_perf_first_cycle, net_perf_cycles-net_perf_last_cycle,
                 100.0 * net_perf_beats / net_perf_cycles, net_perf_steady_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles,
                 N * 4 * MSS * 8 * 0.15625 / net_perf_cycles,
                 N * 4 * MSS * 8 * 0.15625 / net_perf_steady_cycles, PERF_STEADY_MIN);
        if (!parallel_ram_seen || used_bank_mask != {BANKS{1'b1}}) begin
            $fatal(1, "multi-bank parallelism not observed mask=%b", used_bank_mask);
        end
        if (stat_unknown_session_count != 0 || dropped_frames != 0 || corrupted_frames != 0) begin
            $fatal(1, "unexpected faults during stream phases");
        end

        @(negedge clk);
        session_enable = 0;
        cfg_stream = 0;
        repeat (5) @(posedge clk);
        session_enable = {N{1'b1}};
        repeat (5) @(posedge clk);
        for (int test_index = 0; test_index < 10; test_index = test_index + 1) begin
            run_message_round(message_length(test_index), test_index >= 6,
                              test_index == 8 ? 1 : (test_index == 9 ? 2 : 0));
        end
        if (dropped_frames != 1 || corrupted_frames != 1 ||
            stat_unknown_session_count != 1) begin
            $fatal(1, "fault coverage mismatch drops=%0d corrupt=%0d unknown=%0d",
                   dropped_frames, corrupted_frames, stat_unknown_session_count);
        end

        if (!perf_target_met) begin
            $fatal(1, "steady stream network utilization below %0d percent: cycles=%0d beats=%0d",
                   PERF_STEADY_MIN, net_perf_steady_cycles, net_perf_beats);
        end
`ifdef KCP_STACK_N1
        $display("KCP_STACK_STRESS_N1_PASS sessions=1 banks=%0d stream_rounds=3 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`elsif KCP_STACK_N2
        $display("KCP_STACK_STRESS_N2_PASS sessions=2 banks=%0d stream_rounds=3 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`elsif KCP_STACK_N3
        $display("KCP_STACK_STRESS_N3_PASS sessions=3 banks=%0d stream_rounds=3 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`elsif KCP_STACK_N3_LARGE
        $display("KCP_STACK_STRESS_N3_LARGE_PASS sessions=3 banks=%0d rcv_slots=%0d snd_slots=%0d rx_pool=%0d tx_pool=%0d snd_wnd=%0d rcv_wnd=%0d long_stream_bytes_per_session=%0d stream_rounds=2 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, RCV_SLOTS, SND_SLOTS, RX_POOL_SLOTS, TX_POOL_SLOTS, SND_WND, RCV_WND,
                 64*MSS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`elsif KCP_STACK_N3_BANKS_2
        $display("KCP_STACK_STRESS_N3_B2_PASS sessions=3 banks=%0d stream_rounds=3 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`elsif KCP_STACK_N3_BANKS_8
        $display("KCP_STACK_STRESS_N3_B8_PASS sessions=3 banks=%0d stream_rounds=3 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`elsif KCP_STACK_STRESS_LARGE
        $display("KCP_STACK_STRESS_LARGE_PASS sessions=4 banks=%0d rcv_slots=%0d snd_slots=%0d rx_pool=%0d tx_pool=%0d snd_wnd=%0d rcv_wnd=%0d long_stream_bytes_per_session=%0d stream_rounds=2 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, RCV_SLOTS, SND_SLOTS, RX_POOL_SLOTS, TX_POOL_SLOTS, SND_WND, RCV_WND,
                 64*MSS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`else
        $display("KCP_STACK_STRESS_PASS sessions=4 banks=%0d stream_rounds=3 message_rounds=10 drops=%0d corrupt=%0d unknown=%0d full_util=%0.2f steady_util=%0.2f",
                 BANKS, dropped_frames, corrupted_frames, stat_unknown_session_count,
                 100.0 * net_perf_beats / net_perf_cycles,
                 100.0 * net_perf_beats / net_perf_steady_cycles);
`endif
        repeat (5) @(posedge clk);
        $finish;
    end

    initial begin
        #2000000;
        $fatal(1, "KCP stack stress simulation timed out");
    end
endmodule

`default_nettype wire
