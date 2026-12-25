`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_resume_perf_tb;
    localparam int unsigned N = 1;
    localparam int unsigned MSS = 1376;
    localparam int unsigned MAX_MSG = 64;
    localparam int unsigned MAX_SN = 4096;
    localparam int unsigned PERF_REPS = 32;
    localparam int unsigned MAX_DESC_LATENCY = 2000;
    localparam int unsigned STREAM_ID = 1000;
    localparam logic [31:0] FIXED_SEED = 32'h6d595df4;
    localparam int unsigned BANK_RAM_WORDS = 4 * (MSS / 8);

    logic clk = 0;
    logic rst = 1;
    logic [31:0] current_ms = 0;
    integer ms_divider = 0;
    integer cycle_count = 0;
    always #5 clk = ~clk;

    logic [N-1:0] session_enable = 0;
    wire logic [N-1:0] session_active;
    logic [N-1:0] session_reconnect_valid = 0;
    wire logic [N-1:0] session_reconnect_ready;
    logic [N-1:0] cfg_reconnect_mode = {N{1'b1}};
    logic [N*32-1:0] cfg_conv = 0;
    logic [N*16-1:0] cfg_snd_wnd = 0;
    logic [N*16-1:0] cfg_rcv_wnd = 0;
    logic [N-1:0] cfg_stream = 0;
    logic app_msg_allow = 1;
    logic app_data_allow = 1;
    logic app_msg_random_allow = 1;
    logic app_data_random_allow = 1;
    wire logic app_msg_ready = app_msg_allow && app_msg_random_allow;
    wire logic app_data_ready = app_data_allow && app_data_random_allow;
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

    wire logic [63:0] net_tdata;
    wire logic [7:0] net_tkeep;
    wire logic net_tvalid;
    wire logic net_tready;
    wire logic net_tlast;
    wire logic net_tuser;
    wire logic [15:0] net_frame_len;
    logic net_pause = 0;
    logic net_random_stall = 0;
    logic random_backpressure_enable = 0;
    logic [31:0] backpressure_lfsr = FIXED_SEED;

    integer net_in_frame = 0;
    integer net_beat_index = 0;
    integer net_frame_bytes = 0;
    integer net_expected_frame_len = 0;
    integer net_payload_bytes = 0;
    integer net_cmd = 0;
    integer net_frg = 0;
    integer net_sn = 0;
    integer net_len = 0;
    integer net_frame_first_cycle = 0;
    logic net_buffer_valid = 0;
    logic [63:0] net_buffer_data = 0;
    logic [7:0] net_buffer_keep = 0;
    logic net_buffer_last = 0;
    logic net_buffer_user = 0;

    logic drop_armed = 0;
    logic drop_active = 0;
    logic drop_ack_mode = 0;
    integer drop_ordinal = -1;
    integer push_frames_started = 0;
    integer ack_frames_started = 0;
    integer dropped_frames = 0;
    integer dropped_push_frames = 0;
    integer dropped_ack_frames = 0;
    wire logic drop_frame = drop_active ||
                            (drop_armed && !net_in_frame && net_tvalid &&
                             ((!drop_ack_mode && net_tdata[39:32] == 81 &&
                               push_frames_started == drop_ordinal) ||
                              (drop_ack_mode && net_tdata[39:32] == 82 &&
                               ack_frames_started == drop_ordinal)));
    wire logic net_pause_active = net_pause || net_random_stall;
    wire logic net_buffer_input_ready = !net_buffer_valid || net_tready;
    wire logic net_source_ready = drop_frame ? 1'b1 :
                                  (net_buffer_input_ready && !net_pause_active);
    wire logic net_source_transfer = net_tvalid && net_source_ready;
    wire logic net_sink_valid = net_buffer_valid;

    integer expected_len [0:MAX_MSG-1];
    integer desc_cycle [0:MAX_MSG-1];
    integer desc_start_sn [0:MAX_MSG-1];
    integer desc_latency [0:MAX_MSG-1];
    integer tx_desc_count = 0;
    integer tx_done_count = 0;
    integer msg_desc_count = 0;
    integer msg_done_count = 0;
    integer msg_rx_bytes = 0;
    integer next_msg_sn = 0;
    integer latency_cursor = 0;

    integer sn_len [0:MAX_SN-1];
    integer sn_frg [0:MAX_SN-1];
    integer sn_msg [0:MAX_SN-1];
    integer sn_offset [0:MAX_SN-1];
    integer sn_push_count [0:MAX_SN-1];
    logic sn_valid [0:MAX_SN-1];
    integer wire_check_mode = 0;

    integer stream_tx_bytes = 0;
    integer stream_rx_bytes = 0;
    integer stream_rx_segments = 0;
    integer app_msg_stall_cycles = 0;
    integer app_data_stall_cycles = 0;
    integer resume_handshakes = 0;
    integer resume_blocked_cycles = 0;
    integer resume_flush_seen = 0;
    integer resume_stall_frame_seen = 0;

    integer last_resume_snd_una = 0;
    integer last_resume_snd_nxt = 0;
    integer last_resume_rcv_nxt = 0;
    integer last_resume_srtt = 0;
    integer last_resume_rttval = 0;
    integer last_resume_rto = 0;
    integer last_resume_cycle = 0;

    logic perf_capture = 0;
    integer perf_first_desc_cycle = -1;
    integer perf_last_rx_done_cycle = -1;
    integer perf_first_push_cycle = -1;
    integer perf_last_push_cycle = -1;
    integer perf_push_beats = 0;
    integer perf_wire_beats = 0;
    integer perf_push_frames = 0;
    integer perf_ack_frames = 0;
    integer perf_retrans = 0;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(2), .RCV_SLOTS(8), .SND_SLOTS(8),
        .RX_POOL_SLOTS(8), .TX_POOL_SLOTS(8), .MTU(1400), .MSS(MSS)
    ) stack (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .session_enable(session_enable), .session_active(session_active),
        .session_reconnect_valid(session_reconnect_valid),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode(cfg_reconnect_mode), .cfg_conv(cfg_conv),
        .cfg_snd_wnd(cfg_snd_wnd), .cfg_rcv_wnd(cfg_rcv_wnd), .cfg_stream(cfg_stream),
        .cfg_rcv_nxt_valid({N{1'b0}}), .cfg_rcv_nxt({N*32{1'b0}}),
        .cfg_nocwnd(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd1000), .cfg_keepalive_interval_ms(32'd0),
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
        .s_udp_axis_tdata(net_buffer_data), .s_udp_axis_tkeep(net_buffer_keep),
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

    function automatic integer fragments(input integer length);
        begin
            fragments = length == 0 ? 1 : (length + MSS - 1) / MSS;
        end
    endfunction

    function automatic integer segment_length(input integer length, input integer index);
        begin
            if (length == 0) begin
                segment_length = 0;
            end else if (index == fragments(length) - 1) begin
                segment_length = length - index * MSS;
            end else begin
                segment_length = MSS;
            end
        end
    endfunction

    function automatic integer push_beats(input integer length);
        begin
            push_beats = (24 + length + 7) / 8;
        end
    endfunction

    function automatic [7:0] payload_byte(input integer message, input integer offset);
        integer value;
        begin
            value = message * 53 + offset * 29 + (offset >> 3) * 11 + FIXED_SEED[7:0];
            payload_byte = value[7:0];
        end
    endfunction

    function automatic integer series_length(input integer index);
        begin
            case (index % 16)
                0: series_length = 0;
                1: series_length = 1;
                2: series_length = 7;
                3: series_length = 8;
                4: series_length = 9;
                5: series_length = 2;
                6: series_length = 3;
                7: series_length = 15;
                8: series_length = 16;
                9: series_length = 17;
                10: series_length = 31;
                11: series_length = 32;
                12: series_length = 33;
                13: series_length = 63;
                14: series_length = 64;
                default: series_length = 65;
            endcase
        end
    endfunction

    task automatic clear_sn_metadata;
        begin
            for (int sn = 0; sn < MAX_SN; sn = sn + 1) begin
                sn_valid[sn] = 0;
                sn_len[sn] = 0;
                sn_frg[sn] = 0;
                sn_msg[sn] = 0;
                sn_offset[sn] = 0;
                sn_push_count[sn] = 0;
            end
            push_frames_started = 0;
            ack_frames_started = 0;
        end
    endtask

    task automatic prepare_message_tracking(input integer count);
        begin
            tx_desc_count = 0;
            tx_done_count = 0;
            msg_desc_count = 0;
            msg_done_count = 0;
            msg_rx_bytes = 0;
            next_msg_sn = snd_nxt;
            latency_cursor = 0;
            for (int msg = 0; msg < MAX_MSG; msg = msg + 1) begin
                desc_cycle[msg] = -1;
                desc_start_sn[msg] = -1;
                desc_latency[msg] = -1;
                if (msg >= count) begin
                    expected_len[msg] = 0;
                end
            end
        end
    endtask

    task automatic set_stream_segment(
        input integer sn,
        input integer length,
        input integer offset
    );
        begin
            sn_valid[sn] = 1;
            sn_len[sn] = length;
            sn_frg[sn] = 0;
            sn_msg[sn] = STREAM_ID;
            sn_offset[sn] = offset;
        end
    endtask

    task automatic send_message(input integer message);
        integer length;
        integer offset;
        integer lane;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            length = expected_len[message];
            @(negedge clk);
            s_msg_length = length;
            s_msg_valid = 1;
            do begin
                @(posedge clk);
            end while (!s_msg_ready[0]);
            @(negedge clk);
            s_msg_valid = 0;
            s_msg_length = 0;
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (offset + lane < length) begin
                        beat[lane*8 +: 8] = payload_byte(message, offset + lane);
                        keep[lane] = 1'b1;
                    end
                end
                s_tx_axis_tdata = beat;
                s_tx_axis_tkeep = keep;
                s_tx_axis_tlast = offset + 8 >= length;
                s_tx_axis_tvalid = 1;
                do begin
                    @(posedge clk);
                end while (!s_tx_axis_tready[0]);
                @(negedge clk);
            end
            s_tx_axis_tvalid = 0;
            s_tx_axis_tkeep = 0;
            s_tx_axis_tlast = 0;
        end
    endtask

    task automatic send_stream_chunk(input integer length, input logic last);
        integer offset;
        integer lane;
        integer base;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            base = stream_tx_bytes;
            @(negedge clk);
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (offset + lane < length) begin
                        beat[lane*8 +: 8] = payload_byte(STREAM_ID, base + offset + lane);
                        keep[lane] = 1'b1;
                    end
                end
                s_tx_axis_tdata = beat;
                s_tx_axis_tkeep = keep;
                s_tx_axis_tlast = last && offset + 8 >= length;
                s_tx_axis_tvalid = 1;
                do begin
                    @(posedge clk);
                end while (!s_tx_axis_tready[0]);
                @(negedge clk);
            end
            s_tx_axis_tvalid = 0;
            s_tx_axis_tkeep = 0;
            s_tx_axis_tlast = 0;
            stream_tx_bytes = stream_tx_bytes + length;
        end
    endtask

    task automatic wait_message_completions(input integer target, input integer limit);
        integer timeout;
        begin
            timeout = 0;
            while ((msg_done_count < target || tx_done_count < target) && timeout < limit) begin
                @(posedge clk);
                timeout = timeout + 1;
            end
            if (msg_done_count != target || tx_done_count != target) begin
                $fatal(1, "message completion timeout target=%0d tx=%0d/%0d rx=%0d/%0d snd=%0d/%0d rcv=%0d pools=%0d/%0d",
                       target, tx_desc_count, tx_done_count, msg_desc_count, msg_done_count,
                       snd_una, snd_nxt, rcv_nxt,
                       $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                       $countones(stack.g_dynamic_ram.tx_pool.pool_used));
            end
        end
    endtask

    task automatic wait_ack_and_pool(input integer limit);
        integer timeout;
        logic settled;
        begin
            timeout = 0;
            settled = 0;
            while (!settled && timeout < limit) begin
                if (snd_una == snd_nxt &&
                    stack.g_dynamic_ram.rx_pool.pool_used == 0 &&
                    stack.g_dynamic_ram.tx_pool.pool_used == 0 && !busy[0]) begin
                    settled = 1;
                end else begin
                    @(posedge clk);
                    timeout = timeout + 1;
                end
            end
            if (!settled) begin
                $fatal(1, "ACK/pool convergence timeout snd=%0d/%0d rcv=%0d q=%0d slots=%0d busy=%0d pools=%0d/%0d",
                       snd_una, snd_nxt, rcv_nxt, queued_count, slot_count, busy[0],
                       $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                       $countones(stack.g_dynamic_ram.tx_pool.pool_used));
            end
            repeat (8) @(posedge clk);
            if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                stack.g_dynamic_ram.tx_pool.pool_used != 0 ||
                stack.g_dynamic_ram.rx_pool.used_count[0] != 0 ||
                stack.g_dynamic_ram.tx_pool.used_count[0] != 0) begin
                $fatal(1, "dynamic pool leak rx=%0d tx=%0d used=%0d/%0d",
                       $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                       $countones(stack.g_dynamic_ram.tx_pool.pool_used),
                       stack.g_dynamic_ram.rx_pool.used_count[0],
                       stack.g_dynamic_ram.tx_pool.used_count[0]);
            end
        end
    endtask

    task automatic do_resume(input integer phase);
        integer timeout;
        integer handshakes_before;
        begin
            handshakes_before = resume_handshakes;
            resume_blocked_cycles = 0;
            @(negedge clk);
            session_reconnect_valid = 1;
            timeout = 0;
            while (!session_reconnect_ready[0] && timeout < 20000) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (!session_reconnect_ready[0]) begin
                $fatal(1, "RESUME phase %0d did not reach a safe boundary", phase);
            end
            last_resume_snd_una = snd_una;
            last_resume_snd_nxt = snd_nxt;
            last_resume_rcv_nxt = rcv_nxt;
            last_resume_srtt = stack.g_session[0].u_session.srtt_ms;
            last_resume_rttval = stack.g_session[0].u_session.rttval_ms;
            last_resume_rto = stack.g_session[0].u_session.rto_ms;
            @(posedge clk);
            #1;
            last_resume_cycle = cycle_count;
            if (resume_handshakes != handshakes_before + 1) begin
                $fatal(1, "RESUME phase %0d handshake count %0d != %0d",
                       phase, resume_handshakes, handshakes_before + 1);
            end
            if (!session_active[0] || snd_una !== last_resume_snd_una ||
                snd_nxt !== last_resume_snd_nxt || rcv_nxt !== last_resume_rcv_nxt ||
                stack.g_session[0].u_session.srtt_ms !== last_resume_srtt ||
                stack.g_session[0].u_session.rttval_ms !== last_resume_rttval ||
                stack.g_session[0].u_session.rto_ms !== last_resume_rto) begin
                $fatal(1, "RESUME phase %0d changed protocol state", phase);
            end
            $display("RESUME_STATE phase=%0d cycle=%0d snd_una=%0d snd_nxt=%0d rcv_nxt=%0d srtt_ms=%0d rttval_ms=%0d rto_ms=%0d blocked_cycles=%0d",
                     phase, last_resume_cycle, last_resume_snd_una, last_resume_snd_nxt,
                     last_resume_rcv_nxt, last_resume_srtt, last_resume_rttval,
                     last_resume_rto, resume_blocked_cycles);
            @(negedge clk);
            session_reconnect_valid = 0;
        end
    endtask

    task automatic reset_session(input logic stream_mode);
        begin
            @(negedge clk);
            session_enable = 0;
            session_reconnect_valid = 0;
            s_msg_valid = 0;
            s_tx_axis_tvalid = 0;
            app_msg_allow = 0;
            app_data_allow = 0;
            random_backpressure_enable = 0;
            net_pause = 0;
            drop_armed = 0;
            drop_active = 0;
            drop_ack_mode = 0;
            wire_check_mode = 0;
            cfg_stream = stream_mode;
            repeat (8) @(posedge clk);
            if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
                $fatal(1, "pool did not drain across session close");
            end
            clear_sn_metadata();
            @(negedge clk);
            session_enable = 1;
            app_msg_allow = 1;
            app_data_allow = 1;
            repeat (5) @(posedge clk);
            if (!session_active[0]) begin
                $fatal(1, "session did not reactivate");
            end
        end
    endtask

    task automatic run_perf_case(
        input integer case_id,
        input integer fixed_length,
        input logic series,
        input logic backpressure
    );
        integer expected_segments;
        integer expected_push_beats;
        integer expected_bytes;
        integer timeout;
        integer latency_min;
        integer latency_max;
        integer latency_sum;
        integer sustained_cycles;
        integer app_cycles;
        integer msg;
        real occupancy;
        real wire_occupancy;
        real goodput;
        real message_rate;
        begin
            prepare_message_tracking(PERF_REPS);
            expected_segments = 0;
            expected_push_beats = 0;
            expected_bytes = 0;
            for (msg = 0; msg < PERF_REPS; msg = msg + 1) begin
                expected_len[msg] = series ? series_length(msg) : fixed_length;
                expected_segments = expected_segments + fragments(expected_len[msg]);
                expected_bytes = expected_bytes + expected_len[msg];
                for (int frag = 0; frag < fragments(expected_len[msg]); frag = frag + 1) begin
                    expected_push_beats = expected_push_beats +
                        push_beats(segment_length(expected_len[msg], frag));
                end
            end
            perf_first_desc_cycle = -1;
            perf_last_rx_done_cycle = -1;
            perf_first_push_cycle = -1;
            perf_last_push_cycle = -1;
            perf_push_beats = 0;
            perf_wire_beats = 0;
            perf_push_frames = 0;
            perf_ack_frames = 0;
            perf_retrans = 0;
            backpressure_lfsr = FIXED_SEED ^ case_id;
            app_msg_allow = 1;
            app_data_allow = 1;
            net_pause = 0;
            random_backpressure_enable = backpressure;
            perf_capture = 1;
            for (msg = 0; msg < PERF_REPS; msg = msg + 1) begin
                send_message(msg);
            end
            timeout = 0;
            while ((msg_done_count < PERF_REPS || tx_done_count < PERF_REPS) &&
                   timeout < 200000) begin
                @(posedge clk);
                timeout = timeout + 1;
            end
            @(negedge clk);
            random_backpressure_enable = 0;
            perf_capture = 0;
            if (msg_done_count != PERF_REPS || tx_done_count != PERF_REPS) begin
                $fatal(1, "performance case %0d completion timeout tx=%0d/%0d rx=%0d/%0d",
                       case_id, tx_desc_count, tx_done_count, msg_desc_count, msg_done_count);
            end
            if (msg_desc_count != PERF_REPS || tx_desc_count != PERF_REPS ||
                latency_cursor != PERF_REPS || perf_push_frames != expected_segments ||
                perf_push_beats != expected_push_beats || perf_retrans != 0) begin
                $fatal(1, "performance case %0d protocol mismatch desc=%0d/%0d latency=%0d push=%0d/%0d beats=%0d/%0d retrans=%0d",
                       case_id, tx_desc_count, msg_desc_count, latency_cursor,
                       perf_push_frames, expected_segments, perf_push_beats,
                       expected_push_beats, perf_retrans);
            end
            latency_min = 32'h7fffffff;
            latency_max = -1;
            latency_sum = 0;
            for (msg = 0; msg < PERF_REPS; msg = msg + 1) begin
                if (desc_latency[msg] < 0) begin
                    $fatal(1, "performance case %0d message %0d has no first PUSH latency",
                           case_id, msg);
                end
                latency_sum = latency_sum + desc_latency[msg];
                if (desc_latency[msg] < latency_min) latency_min = desc_latency[msg];
                if (desc_latency[msg] > latency_max) latency_max = desc_latency[msg];
            end
            if (latency_max >= MAX_DESC_LATENCY) begin
                $fatal(1, "performance case %0d descriptor latency %0d exceeds %0d cycles",
                       case_id, latency_max, MAX_DESC_LATENCY);
            end
            sustained_cycles = perf_last_push_cycle - perf_first_push_cycle + 1;
            app_cycles = perf_last_rx_done_cycle - perf_first_desc_cycle + 1;
            if (perf_first_push_cycle < 0 || sustained_cycles <= 0 || app_cycles <= 0) begin
                $fatal(1, "performance case %0d has invalid measurement interval", case_id);
            end
            occupancy = 100.0 * perf_push_beats / sustained_cycles;
            wire_occupancy = 100.0 * perf_wire_beats / app_cycles;
            goodput = expected_bytes * 8 * 0.15625 / app_cycles;
            message_rate = PERF_REPS * 156.25 / app_cycles;
            if (occupancy <= 0.0 || occupancy > 100.0 || message_rate <= 0.0) begin
                $fatal(1, "performance case %0d invalid occupancy or message rate", case_id);
            end
            $display("PERF_CASE id=%0d length=%0d messages=%0d series=%0d backpressure=%0d payload_bytes=%0d segments=%0d desc_to_first_push_avg_cycles=%0.2f min=%0d max=%0d avg_ns_at_156p25MHz=%0.2f push_beats=%0d sustained_cycles=%0d push_occupancy_pct=%0.2f end_to_end_wire_occupancy_pct=%0.2f app_cycles=%0d goodput_gbps_at_156p25MHz=%0.5f messages_per_sec=%0.0f ack_frames=%0d retrans=%0d",
                     case_id, fixed_length, PERF_REPS, series, backpressure, expected_bytes,
                     expected_segments, 1.0 * latency_sum / PERF_REPS, latency_min, latency_max,
                     6.4 * latency_sum / PERF_REPS, perf_push_beats, sustained_cycles,
                     occupancy, wire_occupancy, app_cycles, goodput, message_rate * 1000000.0,
                     perf_ack_frames, perf_retrans);
            wait_ack_and_pool(200000);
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

    always @(posedge clk) begin
        if (rst) begin
            cycle_count = 0;
        end else begin
            cycle_count = cycle_count + 1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            net_buffer_valid <= 0;
            net_buffer_data <= 0;
            net_buffer_keep <= 0;
            net_buffer_last <= 0;
            net_buffer_user <= 0;
        end else if (net_buffer_input_ready) begin
            net_buffer_valid <= net_source_transfer && !drop_frame;
            if (net_source_transfer && !drop_frame) begin
                net_buffer_data <= net_tdata;
                net_buffer_keep <= net_tkeep;
                net_buffer_last <= net_tlast;
                net_buffer_user <= net_tuser;
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            net_random_stall = 0;
            app_msg_random_allow = 1;
            app_data_random_allow = 1;
            backpressure_lfsr = FIXED_SEED;
        end else if (random_backpressure_enable) begin
            backpressure_lfsr <= {backpressure_lfsr[30:0],
                backpressure_lfsr[31] ^ backpressure_lfsr[21] ^
                backpressure_lfsr[1] ^ backpressure_lfsr[0]};
            net_random_stall <= backpressure_lfsr[1:0] == 0;
            app_msg_random_allow <= backpressure_lfsr[3] || backpressure_lfsr[8];
            app_data_random_allow <= backpressure_lfsr[5] || backpressure_lfsr[12];
        end else begin
            net_random_stall <= 0;
            app_msg_random_allow <= 1;
            app_data_random_allow <= 1;
        end
    end

    always @(posedge clk) begin
        if (!rst) begin
            if (error_valid[0] || error_sticky[0]) begin
                $fatal(1, "session error valid=%0d sticky=%0d code=%0d",
                       error_valid[0], error_sticky[0], error_code);
            end
            if (dead_link[0]) begin
                $fatal(1, "unexpected dead link at cycle %0d", cycle_count);
            end
            if (m_msg_valid[0] && !app_msg_ready) begin
                app_msg_stall_cycles = app_msg_stall_cycles + 1;
            end
            if (m_rx_axis_tvalid[0] && !app_data_ready) begin
                app_data_stall_cycles = app_data_stall_cycles + 1;
            end
            if (session_reconnect_valid[0] && !session_reconnect_ready[0]) begin
                resume_blocked_cycles = resume_blocked_cycles + 1;
                if (net_tvalid) resume_stall_frame_seen = 1;
            end
            if (session_reconnect_valid[0] && session_reconnect_ready[0]) begin
                resume_handshakes = resume_handshakes + 1;
            end
        end
    end

    always @(posedge clk) begin
        if (!rst && session_enable[0]) begin
            if (s_msg_valid[0] && s_msg_ready[0]) begin
                integer msg;
                integer count;
                msg = tx_desc_count;
                if (msg >= MAX_MSG) $fatal(1, "too many TX descriptors");
                desc_cycle[msg] = cycle_count;
                desc_start_sn[msg] = next_msg_sn;
                count = fragments(expected_len[msg]);
                for (int frag = 0; frag < count; frag = frag + 1) begin
                    if (next_msg_sn + frag >= MAX_SN) $fatal(1, "SN scoreboard overflow");
                    sn_valid[next_msg_sn + frag] = 1;
                    sn_len[next_msg_sn + frag] = segment_length(expected_len[msg], frag);
                    sn_frg[next_msg_sn + frag] = count - frag - 1;
                    sn_msg[next_msg_sn + frag] = msg;
                    sn_offset[next_msg_sn + frag] = frag * MSS;
                end
                next_msg_sn = next_msg_sn + count;
                tx_desc_count = tx_desc_count + 1;
                if (perf_capture && perf_first_desc_cycle < 0) begin
                    perf_first_desc_cycle = cycle_count;
                end
            end
            if (tx_msg_done[0]) begin
                if (cfg_stream[0]) $fatal(1, "tx_msg_done asserted in stream mode");
                tx_done_count = tx_done_count + 1;
            end
            if (rx_msg_done[0]) begin
                integer msg;
                if (cfg_stream[0]) $fatal(1, "rx_msg_done asserted in stream mode");
                msg = msg_done_count;
                if (msg_rx_bytes != expected_len[msg]) begin
                    $fatal(1, "RX message %0d completed with %0d/%0d bytes",
                           msg, msg_rx_bytes, expected_len[msg]);
                end
                msg_done_count = msg_done_count + 1;
                msg_rx_bytes = 0;
                if (perf_capture) perf_last_rx_done_cycle = cycle_count;
            end
            if (m_msg_valid[0] && app_msg_ready) begin
                integer msg;
                msg = msg_desc_count;
                if (cfg_stream[0] || msg >= MAX_MSG) begin
                    $fatal(1, "unexpected RX message descriptor");
                end
                if (msg != msg_done_count) begin
                    $fatal(1, "overlapping RX descriptors msg=%0d done=%0d", msg, msg_done_count);
                end
                if (m_msg_length != expected_len[msg] ||
                    m_msg_fragments != fragments(expected_len[msg])) begin
                    $fatal(1, "RX descriptor %0d length/frg=%0d/%0d expected=%0d/%0d",
                           msg, m_msg_length, m_msg_fragments,
                           expected_len[msg], fragments(expected_len[msg]));
                end
                msg_desc_count = msg_desc_count + 1;
                msg_rx_bytes = 0;
            end
            if (m_rx_axis_tvalid[0] && app_data_ready) begin
                integer bytes;
                integer msg;
                if (cfg_stream[0]) begin
                    for (int lane = 0; lane < 8; lane = lane + 1) begin
                        if (m_rx_axis_tkeep[lane]) begin
                            if (m_rx_axis_tdata[lane*8 +: 8] !==
                                payload_byte(STREAM_ID, stream_rx_bytes + lane)) begin
                                $fatal(1, "stream duplicate/mismatch at byte %0d got=%02x expected=%02x",
                                       stream_rx_bytes + lane, m_rx_axis_tdata[lane*8 +: 8],
                                       payload_byte(STREAM_ID, stream_rx_bytes + lane));
                            end
                        end
                    end
                    stream_rx_bytes = stream_rx_bytes + keep_count(m_rx_axis_tkeep);
                    if (m_rx_axis_tlast[0]) stream_rx_segments = stream_rx_segments + 1;
                end else begin
                    msg = msg_done_count;
                    bytes = keep_count(m_rx_axis_tkeep);
                    if (msg >= MAX_MSG || msg_desc_count != msg_done_count + 1) begin
                        $fatal(1, "RX payload without exactly one active descriptor");
                    end
                    if (msg_rx_bytes + bytes > expected_len[msg]) begin
                        $fatal(1, "RX message %0d has duplicate/excess bytes %0d > %0d",
                               msg, msg_rx_bytes + bytes, expected_len[msg]);
                    end
                    for (int lane = 0; lane < 8; lane = lane + 1) begin
                        if (m_rx_axis_tkeep[lane] &&
                            m_rx_axis_tdata[lane*8 +: 8] !== payload_byte(msg, msg_rx_bytes + lane)) begin
                            $fatal(1, "RX message %0d byte %0d mismatch got=%02x expected=%02x",
                                   msg, msg_rx_bytes + lane, m_rx_axis_tdata[lane*8 +: 8],
                                   payload_byte(msg, msg_rx_bytes + lane));
                        end
                    end
                    if (m_rx_axis_tlast[0] != (msg_rx_bytes + bytes == expected_len[msg])) begin
                        $fatal(1, "RX message %0d TLAST at %0d of %0d bytes",
                               msg, msg_rx_bytes + bytes, expected_len[msg]);
                    end
                    msg_rx_bytes = msg_rx_bytes + bytes;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            net_in_frame = 0;
            net_beat_index = 0;
            net_frame_bytes = 0;
            net_expected_frame_len = 0;
            net_payload_bytes = 0;
            drop_active = 0;
            dropped_frames = 0;
            dropped_push_frames = 0;
            dropped_ack_frames = 0;
        end else if (net_source_transfer) begin
            integer current_cmd;
            current_cmd = net_in_frame ? net_cmd : net_tdata[39:32];
            if (net_tkeep == 0 || (net_tkeep & (net_tkeep + 1'b1)) != 0) begin
                $fatal(1, "network TLAST/TKEEP shape is not contiguous: %02x", net_tkeep);
            end
            if (net_tuser) $fatal(1, "network output asserted TUSER");
            if (perf_capture) begin
                perf_wire_beats = perf_wire_beats + 1;
                if (current_cmd == 81) begin
                    perf_push_beats = perf_push_beats + 1;
                    perf_last_push_cycle = cycle_count;
                end
            end
            if (!net_in_frame) begin
                net_frame_first_cycle = cycle_count;
                net_expected_frame_len = net_frame_len;
                net_frame_bytes = 0;
                net_payload_bytes = 0;
                net_beat_index = 0;
                net_cmd = net_tdata[39:32];
                net_frg = net_tdata[47:40];
                if (net_tdata[31:0] != cfg_conv[31:0]) begin
                    $fatal(1, "bad network conv %08x", net_tdata[31:0]);
                end
                if (net_frame_len == 0 || net_frame_len > 1400) begin
                    $fatal(1, "bad frame length sideband %0d", net_frame_len);
                end
                if (net_cmd == 81) begin
                    if (perf_capture) begin
                        perf_push_frames = perf_push_frames + 1;
                        if (perf_first_push_cycle < 0) perf_first_push_cycle = cycle_count;
                    end
                    push_frames_started = push_frames_started + 1;
                end else if (net_cmd == 82) begin
                    ack_frames_started = ack_frames_started + 1;
                end else begin
                    $fatal(1, "unexpected network command %0d", net_cmd);
                end
            end
            net_frame_bytes = net_frame_bytes + keep_count(net_tkeep);
            if (net_cmd == 81) begin
                if (net_beat_index < 3 && net_tkeep != 8'hff) begin
                    $fatal(1, "PUSH header beat %0d has keep=%02x", net_beat_index, net_tkeep);
                end
                if (net_beat_index == 1) begin
                    net_sn = net_tdata[63:32];
                    if (net_sn < 0 || net_sn >= MAX_SN) $fatal(1, "invalid PUSH SN %0d", net_sn);
                    if (wire_check_mode != 0 && !sn_valid[net_sn]) begin
                        $fatal(1, "PUSH SN %0d has no expected descriptor", net_sn);
                    end
                    sn_push_count[net_sn] = sn_push_count[net_sn] + 1;
                    if (perf_capture && sn_push_count[net_sn] > 1) begin
                        perf_retrans = perf_retrans + 1;
                    end
                    if (perf_capture && latency_cursor < PERF_REPS &&
                        net_sn == desc_start_sn[latency_cursor] &&
                        desc_latency[latency_cursor] < 0) begin
                        desc_latency[latency_cursor] = net_frame_first_cycle -
                                                       desc_cycle[latency_cursor];
                        latency_cursor = latency_cursor + 1;
                    end
                end
                if (net_beat_index == 2) begin
                    net_len = net_tdata[63:32];
                    if (wire_check_mode != 0) begin
                        if (net_frg != sn_frg[net_sn] || net_len != sn_len[net_sn]) begin
                            $fatal(1, "PUSH SN %0d frg/len=%0d/%0d expected=%0d/%0d",
                                   net_sn, net_frg, net_len, sn_frg[net_sn], sn_len[net_sn]);
                        end
                    end
                    if (net_expected_frame_len != 24 + net_len) begin
                        $fatal(1, "PUSH SN %0d frame_len=%0d header_len=%0d",
                               net_sn, net_expected_frame_len, net_len);
                    end
                end
                if (net_beat_index >= 3) begin
                    for (int lane = 0; lane < 8; lane = lane + 1) begin
                        if (net_tkeep[lane]) begin
                            if (wire_check_mode != 0 &&
                                net_tdata[lane*8 +: 8] !==
                                payload_byte(sn_msg[net_sn], sn_offset[net_sn] +
                                             net_payload_bytes + lane)) begin
                                $fatal(1, "wire PUSH SN %0d byte %0d mismatch",
                                       net_sn, sn_offset[net_sn] + net_payload_bytes + lane);
                            end
                        end
                    end
                    net_payload_bytes = net_payload_bytes + keep_count(net_tkeep);
                end
            end
            if (net_tlast) begin
                if (net_frame_bytes != net_expected_frame_len) begin
                    $fatal(1, "frame length mismatch actual=%0d sideband=%0d cmd=%0d",
                           net_frame_bytes, net_expected_frame_len, net_cmd);
                end
                if (net_cmd == 81 && net_payload_bytes != net_len) begin
                    $fatal(1, "PUSH SN %0d payload bytes=%0d len=%0d",
                           net_sn, net_payload_bytes, net_len);
                end
                if (net_cmd == 82 && net_expected_frame_len % 24 != 0) begin
                    $fatal(1, "ACK datagram length %0d is not a multiple of 24",
                           net_expected_frame_len);
                end
                if (perf_capture && net_cmd == 82) perf_ack_frames = perf_ack_frames + 1;
                net_in_frame = 0;
            end else begin
                net_in_frame = 1;
                net_beat_index = net_beat_index + 1;
            end
            if (drop_frame) begin
                if (drop_armed) begin
                    drop_armed = 0;
                    dropped_frames = dropped_frames + 1;
                    if (drop_ack_mode) begin
                        dropped_ack_frames = dropped_ack_frames + 1;
                    end else begin
                        dropped_push_frames = dropped_push_frames + 1;
                    end
                end
                drop_active = !net_tlast;
            end
        end
    end

    generate
        for (genvar bank = 0; bank < 2; bank = bank + 1) begin : g_ram_init
            for (genvar sub_bank = 0; sub_bank < 4; sub_bank = sub_bank + 1) begin : g_rx_sub_bank_init
                initial begin
                    for (int word = 0; word < $size(stack.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
            for (genvar sub_bank = 0; sub_bank < 4; sub_bank = sub_bank + 1) begin : g_tx_sub_bank_init
                initial begin
                    for (int word = 0; word < $size(stack.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
        end
    endgenerate

    initial begin
        integer timeout;
        integer acked_before;
        integer unacked_before;
        integer older_before;
        integer baseline_msg_stalls;
        integer baseline_data_stalls;

        cfg_conv = 32'h11223344;
        cfg_snd_wnd = 4;
        cfg_rcv_wnd = 4;
        clear_sn_metadata();
        expected_len[0] = 8;
        expected_len[1] = 9;
        expected_len[2] = MSS + 1;
        repeat (6) @(posedge clk);
        @(negedge clk);
        rst = 0;
        repeat (2) @(posedge clk);
        session_enable = 1;
        repeat (5) @(posedge clk);
        if (!session_active[0]) $fatal(1, "session did not become active");
        wire_check_mode = 1;
        prepare_message_tracking(3);
        expected_len[0] = 8;
        expected_len[1] = 9;
        expected_len[2] = MSS + 1;

        send_message(0);
        wait_message_completions(1, 20000);
        wait_ack_and_pool(20000);
        if (stack.g_session[0].u_session.srtt_ms <= 0) begin
            $fatal(1, "baseline ACK did not establish a nonzero RTT sample");
        end

        app_msg_allow = 0;
        app_data_allow = 0;
        send_message(1);
        timeout = 0;
        while ((snd_una != 2 || !m_msg_valid[0]) && timeout < 20000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (snd_una != 2 || !m_msg_valid[0]) begin
            $fatal(1, "failed to establish ACKed receive-backpressured message");
        end

        drop_ordinal = ack_frames_started + 1;
        drop_ack_mode = 1;
        drop_armed = 1;
        send_message(2);
        timeout = 0;
        while ((snd_una != 3 || snd_nxt != 4 || rcv_nxt != 4 || dropped_frames != 1) &&
               timeout < 30000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (snd_una != 3 || snd_nxt != 4 || rcv_nxt != 4 ||
            dropped_frames != 1 || dropped_ack_frames != 1 || drop_armed) begin
            $fatal(1, "failed to create delivered-unACKed SN 3 snd=%0d/%0d rcv=%0d drops=%0d ack_drops=%0d armed=%0d",
                   snd_una, snd_nxt, rcv_nxt, dropped_frames, dropped_ack_frames, drop_armed);
        end
        older_before = sn_push_count[1];
        acked_before = sn_push_count[2];
        unacked_before = sn_push_count[3];
        do_resume(1);
        timeout = 0;
        while ((snd_una != 4 || sn_push_count[3] != unacked_before + 1) && timeout < 30000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (snd_una != 4 || sn_push_count[3] != unacked_before + 1) begin
            $fatal(1, "unACKed SN 3 was not replayed exactly once after RESUME");
        end
        if (sn_push_count[2] != acked_before || sn_push_count[1] != older_before) begin
            $fatal(1, "ACKed PUSH replayed after RESUME sn1=%0d/%0d sn2=%0d/%0d",
                   sn_push_count[1], older_before, sn_push_count[2], acked_before);
        end
        if (msg_done_count != 1 || msg_desc_count != 1 || app_msg_stall_cycles == 0) begin
            $fatal(1, "receive backpressure was not held across message RESUME");
        end
        $display("RESUME_MESSAGE coverage=delivered_unacked_sn3_replayed,acked_sn2_not_replayed,duplicate_suppressed,rx_backpressure dropped_ack=1 pre_push_sn1=%0d pre_push_sn2=%0d pre_push_sn3=%0d post_push_sn1=%0d post_push_sn2=%0d post_push_sn3=%0d msg_stall_cycles=%0d",
                 older_before, acked_before, unacked_before, sn_push_count[1],
                 sn_push_count[2], sn_push_count[3], app_msg_stall_cycles);
        app_msg_allow = 1;
        baseline_data_stalls = app_data_stall_cycles;
        timeout = 0;
        while (app_data_stall_cycles == baseline_data_stalls && timeout < 10000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (app_data_stall_cycles == baseline_data_stalls) begin
            $fatal(1, "message payload backpressure was not observed");
        end
        app_data_allow = 1;
        wait_message_completions(3, 30000);
        wait_ack_and_pool(30000);
        $display("RESUME_MESSAGE_PASS bytes=1394 unique_application_bytes=1394 rx_pool=0 tx_pool=0");

        reset_session(1'b1);
        clear_sn_metadata();
        wire_check_mode = 2;
        stream_tx_bytes = 0;
        stream_rx_bytes = 0;
        stream_rx_segments = 0;
        resume_flush_seen = 0;
        resume_stall_frame_seen = 0;
        set_stream_segment(0, 8, 0);
        set_stream_segment(1, 9, 8);
        set_stream_segment(2, 8, 17);
        set_stream_segment(3, 8, 25);

        send_stream_chunk(8, 1);
        timeout = 0;
        while ((stream_rx_bytes != 8 || snd_una != 1) && timeout < 20000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (stream_rx_bytes != 8 || snd_una != 1) $fatal(1, "stream baseline failed");
        wait_ack_and_pool(20000);
        if (stack.g_session[0].u_session.srtt_ms <= 0) $fatal(1, "stream RTT baseline is zero");

        app_msg_allow = 0;
        app_data_allow = 0;
        send_stream_chunk(9, 1);
        timeout = 0;
        while ((snd_una != 2 || !m_rx_axis_tvalid[0]) && timeout < 20000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (snd_una != 2 || !m_rx_axis_tvalid[0]) begin
            $fatal(1, "stream receive backpressure was not established");
        end

        net_pause = 1;
        send_stream_chunk(8, 1);
        timeout = 0;
        while ((!net_tvalid || snd_nxt != 3) && timeout < 20000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (!net_tvalid || snd_nxt != 3) $fatal(1, "stream output did not stall at SN 2");
        send_stream_chunk(8, 0);
        if (stack.g_session[0].u_session.tx.stream.write_len != 8 || snd_nxt != 3) begin
            $fatal(1, "stream partial segment was not held before RESUME flush");
        end
        resume_blocked_cycles = 0;
        @(negedge clk);
        session_reconnect_valid = 1;
        repeat (20) @(negedge clk);
        if (session_reconnect_ready[0] || snd_nxt != 3 ||
            stack.g_session[0].u_session.tx.stream.write_len != 8 ||
            !resume_stall_frame_seen) begin
            $fatal(1, "stack output backpressure did not block RESUME safely");
        end
        drop_ordinal = push_frames_started;
        drop_ack_mode = 0;
        drop_armed = 1;
        net_pause = 0;
        timeout = 0;
        while (snd_nxt != 4 && resume_handshakes == 1 && timeout < 20000) begin
            @(negedge clk);
            timeout = timeout + 1;
        end
        if (snd_nxt != 4 || resume_handshakes != 1) begin
            $fatal(1, "stream partial flush did not precede RESUME snd_nxt=%0d handshakes=%0d",
                   snd_nxt, resume_handshakes);
        end
        resume_flush_seen = 1;
        timeout = 0;
        while (!session_reconnect_ready[0] && timeout < 20000) begin
            @(negedge clk);
            timeout = timeout + 1;
        end
        if (!session_reconnect_ready[0]) $fatal(1, "stream RESUME did not become ready");
        last_resume_snd_una = snd_una;
        last_resume_snd_nxt = snd_nxt;
        last_resume_rcv_nxt = rcv_nxt;
        last_resume_srtt = stack.g_session[0].u_session.srtt_ms;
        last_resume_rttval = stack.g_session[0].u_session.rttval_ms;
        last_resume_rto = stack.g_session[0].u_session.rto_ms;
        @(posedge clk);
        #1;
        if (!session_active[0] || snd_una !== last_resume_snd_una ||
            snd_nxt !== last_resume_snd_nxt || rcv_nxt !== last_resume_rcv_nxt ||
            stack.g_session[0].u_session.srtt_ms !== last_resume_srtt ||
            stack.g_session[0].u_session.rttval_ms !== last_resume_rttval ||
            stack.g_session[0].u_session.rto_ms !== last_resume_rto) begin
            $fatal(1, "stream RESUME changed SN/RTT state at handshake");
        end
        if (last_resume_snd_una != 2 || last_resume_snd_nxt != 4 ||
            !resume_flush_seen || !resume_stall_frame_seen) begin
            $fatal(1, "stream RESUME coverage missing una/nxt=%0d/%0d flush=%0d stalled=%0d",
                   last_resume_snd_una, last_resume_snd_nxt,
                   resume_flush_seen, resume_stall_frame_seen);
        end
        $display("RESUME_STATE phase=2 cycle=%0d snd_una=%0d snd_nxt=%0d rcv_nxt=%0d srtt_ms=%0d rttval_ms=%0d rto_ms=%0d blocked_cycles=%0d",
                 cycle_count, last_resume_snd_una, last_resume_snd_nxt, last_resume_rcv_nxt,
                 last_resume_srtt, last_resume_rttval, last_resume_rto, resume_blocked_cycles);
        @(negedge clk);
        session_reconnect_valid = 0;
        older_before = sn_push_count[1];
        unacked_before = sn_push_count[2];
        timeout = 0;
        while ((snd_una != 4 || sn_push_count[2] != unacked_before + 1 || !sn_valid[3]) &&
               timeout < 30000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (snd_una != 4 || sn_push_count[2] != unacked_before + 1 ||
            sn_push_count[1] != older_before || sn_push_count[3] == 0) begin
            $fatal(1, "stream RESUME replay/flush mismatch sn1=%0d/%0d sn2=%0d/%0d sn3=%0d snd=%0d/%0d",
                   sn_push_count[1], older_before, sn_push_count[2], unacked_before,
                   sn_push_count[3], snd_una, snd_nxt);
        end
        if (stream_rx_bytes != 8 || app_data_stall_cycles == 0) begin
            $fatal(1, "stream application data escaped receive backpressure");
        end
        $display("RESUME_STREAM coverage=partial_flush,safe_boundary,acked_sn1_not_replayed,unacked_sn2_replayed,rx_backpressure partial_bytes=8 sn1_pushes=%0d sn2_pushes=%0d sn3_pushes=%0d data_stall_cycles=%0d",
                 sn_push_count[1], sn_push_count[2], sn_push_count[3], app_data_stall_cycles);
        app_msg_allow = 1;
        app_data_allow = 1;
        timeout = 0;
        while (stream_rx_bytes != 33 && timeout < 20000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (stream_rx_bytes != 33) $fatal(1, "stream application byte count %0d != 33", stream_rx_bytes);
        if (stream_rx_segments != 4) begin
            $fatal(1, "stream application segment count %0d != 4", stream_rx_segments);
        end
        wait_ack_and_pool(30000);
        $display("RESUME_STREAM_PASS bytes=33 unique_application_bytes=33 segments=4 rx_pool=0 tx_pool=0");

        reset_session(1'b0);
        clear_sn_metadata();
        wire_check_mode = 1;
        $display("PERF_PASS_RULES exact_payload_and_descriptors=1 exact_sn_frg_len=1 expected_push_beats=1 retrans=0 latency_samples=all max_latency_below=%0d occupancy_range=(0,100] pools=0 throughput_minimum=report_only full_mss_95pct_rule=disabled",
                 MAX_DESC_LATENCY);
        run_perf_case(0, 0, 0, 0);
        run_perf_case(1, 1, 0, 0);
        run_perf_case(2, 7, 0, 0);
        run_perf_case(3, 8, 0, 0);
        run_perf_case(4, 9, 0, 0);
        run_perf_case(5, MSS-1, 0, 0);
        run_perf_case(6, MSS, 0, 0);
        run_perf_case(7, MSS+1, 0, 0);
        run_perf_case(8, -1, 1, 1);

        if (resume_handshakes != 2 || dropped_frames != 2 ||
            dropped_ack_frames != 1 || dropped_push_frames != 1 ||
            stat_unknown_session_count != 0) begin
            $fatal(1, "coverage totals resume=%0d drops=%0d ack_drops=%0d push_drops=%0d unknown=%0d",
                   resume_handshakes, dropped_frames, dropped_ack_frames,
                   dropped_push_frames, stat_unknown_session_count);
        end
        if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
            stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
            $fatal(1, "final dynamic pool leak");
        end
        $display("KCP_STACK_RESUME_PERF_PASS seed=%08x resume_handshakes=2 message_resume=1 stream_resume=1 partial_flush=1 dropped_ack=1 dropped_push=1 perf_cases=9 messages_per_case=32 total_perf_messages=288 final_rx_pool=0 final_tx_pool=0",
                 FIXED_SEED);
        repeat (5) @(posedge clk);
        $finish;
    end

    initial begin
        #30000000;
        $fatal(1, "kcp_stack RESUME/performance simulation timed out");
    end
endmodule

`default_nettype wire
