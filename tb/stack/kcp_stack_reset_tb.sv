`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_reset_tb;
    localparam int unsigned N = 2;

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [N-1:0] session_enable = 0;
    wire logic [N-1:0] session_active;
    logic [N-1:0] session_reconnect_valid = 0;
    wire logic [N-1:0] session_reconnect_ready;
    logic [N-1:0] cfg_reconnect_mode = 0;
    logic [N*32-1:0] cfg_conv = 0;
    logic [N*16-1:0] cfg_snd_wnd = 0;
    logic [N*16-1:0] cfg_rcv_wnd = 0;
    logic [N-1:0] cfg_stream = {N{1'b1}};
    logic [N*64-1:0] s_tx_axis_tdata = 0;
    logic [N*8-1:0] s_tx_axis_tkeep = 0;
    logic [N-1:0] s_tx_axis_tvalid = 0;
    wire logic [N-1:0] s_tx_axis_tready;
    logic [N-1:0] s_tx_axis_tlast = 0;
    wire logic [N-1:0] error_valid;
    wire logic [N*4-1:0] error_code;
    wire logic [N-1:0] error_sticky;
    logic net_ready = 0;
    wire logic [63:0] net_tdata;
    wire logic [7:0] net_tkeep;
    wire logic net_tvalid;
    wire logic net_tlast;
    wire logic net_tuser;
    wire logic [15:0] net_frame_len;
    wire logic [N*64-1:0] m_rx_axis_tdata;
    wire logic [N*8-1:0] m_rx_axis_tkeep;
    wire logic [N-1:0] m_rx_axis_tvalid;
    wire logic [N-1:0] m_rx_axis_tlast;
    wire logic [N*32-1:0] rcv_nxt;
    wire logic [31:0] stat_unknown_session_count;
    logic [63:0] rx_tdata = 0;
    logic [7:0] rx_tkeep = 0;
    logic rx_tvalid = 0;
    logic rx_tlast = 0;
    wire logic rx_tready;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(2), .RCV_SLOTS(8), .SND_SLOTS(8),
        .RX_POOL_SLOTS(16), .TX_POOL_SLOTS(8), .MTU(88), .MSS(64)
    ) stack (
        .clk(clk), .rst(rst), .current_ms(32'd0),
        .session_enable(session_enable), .session_active(session_active),
        .session_reconnect_valid(session_reconnect_valid),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode(cfg_reconnect_mode), .cfg_conv(cfg_conv),
        .cfg_snd_wnd(cfg_snd_wnd), .cfg_rcv_wnd(cfg_rcv_wnd), .cfg_stream(cfg_stream),
        .cfg_rcv_nxt_valid({N{1'b0}}), .cfg_rcv_nxt({N*32{1'b0}}),
        .cfg_nocwnd(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0),
        .s_msg_valid({N{1'b0}}), .s_msg_ready(), .s_msg_length({N*32{1'b0}}),
        .s_tx_axis_tdata(s_tx_axis_tdata), .s_tx_axis_tkeep(s_tx_axis_tkeep),
        .s_tx_axis_tvalid(s_tx_axis_tvalid), .s_tx_axis_tready(s_tx_axis_tready),
        .s_tx_axis_tlast(s_tx_axis_tlast), .tx_msg_done(),
        .m_msg_valid(), .m_msg_ready({N{1'b0}}), .m_msg_length(), .m_msg_fragments(),
        .m_rx_axis_tdata(m_rx_axis_tdata), .m_rx_axis_tkeep(m_rx_axis_tkeep),
        .m_rx_axis_tvalid(m_rx_axis_tvalid), .m_rx_axis_tready({N{1'b1}}),
        .m_rx_axis_tlast(m_rx_axis_tlast), .rx_msg_done(),
        .s_udp_axis_tdata(rx_tdata), .s_udp_axis_tkeep(rx_tkeep),
        .s_udp_axis_tvalid(rx_tvalid), .s_udp_axis_tready(rx_tready),
        .s_udp_axis_tlast(rx_tlast), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(net_tdata), .m_udp_axis_tkeep(net_tkeep),
        .m_udp_axis_tvalid(net_tvalid), .m_udp_axis_tready(net_ready),
        .m_udp_axis_tlast(net_tlast), .m_udp_axis_tuser(net_tuser),
        .m_udp_axis_frame_len(net_frame_len),
        .snd_una(), .snd_nxt(), .rcv_nxt(rcv_nxt), .rmt_wnd(), .rcv_wnd(),
        .inflight_count(), .queued_count(), .slot_count(), .dead_link(),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(), .stat_unknown_session_count(stat_unknown_session_count)
    );

    logic [7:0] received [0:N-1][0:15];
    integer received_count [0:N-1];
    integer received_chunks [0:N-1];
    integer ack_frames [0:N-1];
    logic [31:0] last_ack_sn [0:N-1];
    integer net_in_frame = 0;
    integer net_session = 0;
    integer net_beat_index = 0;
    logic [7:0] net_cmd = 0;
    integer bad_frame_active = 0;
    integer rx_first_reset_count = 0;
    integer rx_mid_reset_count = 0;
    integer rx_drop_release_count = 0;
    integer rx_bad_core_leak_count = 0;
    integer rx_misroute_count = 0;

    function automatic integer keep_count(input logic [7:0] keep);
        integer lane;
        begin
            keep_count = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                keep_count = keep_count + keep[lane];
            end
        end
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            for (int session = 0; session < N; session = session + 1) begin
                received_count[session] = 0;
                received_chunks[session] = 0;
            end
        end else begin
            for (int session = 0; session < N; session = session + 1) begin
                if (m_rx_axis_tvalid[session]) begin
                    for (int lane = 0; lane < 8; lane = lane + 1) begin
                        if (m_rx_axis_tkeep[session*8 + lane] &&
                            received_count[session] + lane < 16) begin
                            received[session][received_count[session] + lane] =
                                m_rx_axis_tdata[session*64 + lane*8 +: 8];
                        end
                    end
                    received_count[session] = received_count[session] +
                                              keep_count(m_rx_axis_tkeep[session*8 +: 8]);
                    if (m_rx_axis_tlast[session]) begin
                        received_chunks[session] = received_chunks[session] + 1;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            net_in_frame = 0;
            net_beat_index = 0;
            for (int session = 0; session < N; session = session + 1) begin
                ack_frames[session] = 0;
                last_ack_sn[session] = 0;
            end
        end else if (net_tvalid && net_ready) begin
            if (!net_in_frame) begin
                case (net_tdata[31:0])
                    32'h11223344: net_session = 0;
                    32'h11223345: net_session = 1;
                    default: $fatal(1, "stack emitted an unknown conv %08x", net_tdata[31:0]);
                endcase
                net_cmd = net_tdata[39:32];
                net_beat_index = 1;
                net_in_frame = !net_tlast;
                if (net_tlast && net_cmd == 82) begin
                    ack_frames[net_session] = ack_frames[net_session] + 1;
                end
            end else begin
                if (net_beat_index == 1 && net_cmd == 82) begin
                    last_ack_sn[net_session] = net_tdata[63:32];
                end
                net_beat_index = net_beat_index + 1;
                if (net_tlast) begin
                    net_in_frame = 0;
                    if (net_cmd == 82) begin
                        ack_frames[net_session] = ack_frames[net_session] + 1;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!rst && rx_tvalid && rx_tready) begin
            if (!stack.rx_frame_active && stack.rx_first_found &&
                stack.session_reset_request[stack.rx_first_session]) begin
                rx_first_reset_count = rx_first_reset_count + 1;
            end
            if (stack.rx_frame_active &&
                stack.session_reset_request[stack.rx_frame_session]) begin
                rx_mid_reset_count = rx_mid_reset_count + 1;
            end
            if (stack.rx_frame_active && stack.rx_frame_drop && rx_tlast) begin
                rx_drop_release_count = rx_drop_release_count + 1;
            end
        end
        if (!rst && bad_frame_active != 0) begin
            if (stack.rx_udp_valid[1]) begin
                rx_misroute_count = rx_misroute_count + 1;
            end
            if ((stack.rx_frame_drop || stack.session_reset_request[0] ||
                 !session_enable[0]) && |stack.rx_udp_valid) begin
                rx_bad_core_leak_count = rx_bad_core_leak_count + 1;
            end
        end
    end

    task automatic send_beat(input integer session, input logic [63:0] data);
        begin
            @(negedge clk);
            s_tx_axis_tdata[session*64 +: 64] = data;
            s_tx_axis_tkeep[session*8 +: 8] = 8'hff;
            s_tx_axis_tlast[session] = 1'b1;
            s_tx_axis_tvalid[session] = 1'b1;
            do begin
                @(posedge clk);
            end while (!s_tx_axis_tready[session]);
            @(negedge clk);
            s_tx_axis_tvalid[session] = 0;
            s_tx_axis_tkeep[session*8 +: 8] = 0;
            s_tx_axis_tlast[session] = 0;
        end
    endtask

    task automatic drive_rx_beat(
        input logic [63:0] data,
        input logic last
    );
        begin
            @(negedge clk);
            rx_tdata = data;
            rx_tkeep = 8'hff;
            rx_tlast = last;
            rx_tvalid = 1;
            do begin
                @(posedge clk);
            end while (!rx_tready);
            @(negedge clk);
            rx_tvalid = 0;
            rx_tkeep = 0;
            rx_tlast = 0;
        end
    endtask

    task automatic drive_rx_reset_beat(
        input integer session,
        input logic [63:0] data,
        input logic last
    );
        begin
            @(negedge clk);
            session_reconnect_valid[session] = 1'b1;
            rx_tdata = data;
            rx_tkeep = 8'hff;
            rx_tlast = last;
            rx_tvalid = 1;
            do begin
                @(posedge clk);
            end while (!rx_tready);
            @(negedge clk);
            rx_tvalid = 0;
            rx_tkeep = 0;
            rx_tlast = 0;
            session_reconnect_valid[session] = 0;
        end
    endtask

    task automatic reset_idle_session(input integer session);
        begin
            @(negedge clk);
            session_reconnect_valid[session] = 1'b1;
            do begin
                @(posedge clk);
            end while (!session_reconnect_ready[session]);
            @(negedge clk);
            session_reconnect_valid[session] = 0;
            repeat (2) @(posedge clk);
        end
    endtask

    task automatic drive_good_frame(
        input integer session,
        input logic [31:0] sn,
        input logic [63:0] payload
    );
        logic [31:0] conv;
        begin
            conv = 32'h11223344 + session;
            drive_rx_beat({16'd4, 8'd0, 8'd81, conv}, 1'b0);
            drive_rx_beat({sn, 32'd0}, 1'b0);
            drive_rx_beat({32'd8, 32'd0}, 1'b0);
            drive_rx_beat(payload, 1'b1);
        end
    endtask

    task automatic wait_pools_empty;
        integer timeout;
        begin
            for (timeout = 0;
                 timeout < 2000 &&
                 (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                  stack.g_dynamic_ram.tx_pool.pool_used != 0);
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
                $fatal(1, "RX/TX pool leak rx=%0d tx=%0d",
                       $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                       $countones(stack.g_dynamic_ram.tx_pool.pool_used));
            end
        end
    endtask

    task automatic check_bad_frame(input logic [31:0] expected_unknown);
        begin
            if (stack.rx_frame_active || stack.rx_frame_drop) begin
                $fatal(1, "RX router did not clear active/drop after bad-frame TLAST");
            end
            if (received_count[0] != 0 || received_chunks[0] != 0 ||
                ack_frames[0] != 0 || rcv_nxt[31:0] != 0) begin
                $fatal(1, "bad session 0 frame reached KCP bytes=%0d chunks=%0d ack=%0d rcv_nxt=%0d",
                       received_count[0], received_chunks[0], ack_frames[0], rcv_nxt[31:0]);
            end
            if (stat_unknown_session_count != expected_unknown) begin
                $fatal(1, "known bad frame changed unknown conv count %0d != %0d",
                       stat_unknown_session_count, expected_unknown);
            end
            if (rx_bad_core_leak_count != 0 || rx_misroute_count != 0) begin
                $fatal(1, "bad frame leaked to KCP=%0d or another session=%0d",
                       rx_bad_core_leak_count, rx_misroute_count);
            end
        end
    endtask

    task automatic check_good_frame(
        input integer expected_bytes,
        input integer expected_acks,
        input logic [63:0] expected_payload,
        input logic [31:0] expected_unknown
    );
        integer timeout;
        integer base;
        begin
            for (timeout = 0;
                 timeout < 2000 &&
                 (received_count[1] < expected_bytes || ack_frames[1] < expected_acks ||
                  rcv_nxt[63:32] != expected_acks);
                 timeout = timeout + 1) begin
                @(negedge clk);
            end
            if (received_count[1] != expected_bytes || received_chunks[1] != expected_acks ||
                ack_frames[1] != expected_acks || rcv_nxt[63:32] != expected_acks) begin
                $fatal(1, "good session 1 did not converge bytes=%0d/%0d chunks=%0d ack=%0d/%0d rcv_nxt=%0d",
                       received_count[1], expected_bytes, received_chunks[1],
                       ack_frames[1], expected_acks, rcv_nxt[63:32]);
            end
            if (last_ack_sn[1] != expected_acks-1) begin
                $fatal(1, "good session 1 ACK SN %0d != %0d",
                       last_ack_sn[1], expected_acks-1);
            end
            base = (expected_acks-1)*8;
            for (int lane = 0; lane < 8; lane = lane + 1) begin
                if (received[1][base + lane] !== expected_payload[lane*8 +: 8]) begin
                    $fatal(1, "good session 1 payload mismatch byte %0d", base + lane);
                end
            end
            if (received_count[0] != 0 || ack_frames[0] != 0 || rcv_nxt[31:0] != 0) begin
                $fatal(1, "bad session 0 produced data or ACK after the good frame");
            end
            if (stat_unknown_session_count != expected_unknown) begin
                $fatal(1, "unexpected unknown conv count %0d != %0d",
                       stat_unknown_session_count, expected_unknown);
            end
            if (rx_bad_core_leak_count != 0 || rx_misroute_count != 0) begin
                $fatal(1, "directed routing errors core=%0d other_session=%0d",
                       rx_bad_core_leak_count, rx_misroute_count);
            end
            wait_pools_empty();
        end
    endtask

    initial begin
        for (int session = 0; session < N; session = session + 1) begin
            cfg_conv[session*32 +: 32] = 32'h11223344 + session;
            cfg_snd_wnd[session*16 +: 16] = 4;
            cfg_rcv_wnd[session*16 +: 16] = 4;
        end
        repeat (6) @(posedge clk);
        @(negedge clk);
        rst = 0;
        session_enable = {N{1'b1}};
        repeat (4) @(posedge clk);

        send_beat(0, 64'h0706050403020100);
        for (int timeout = 0;
             timeout < 1000 && !(net_tvalid && stack.tx_frame_active &&
                                 stack.tx_frame_session == 0);
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!(net_tvalid && stack.tx_frame_active && stack.tx_frame_session == 0)) begin
            $fatal(1, "session 0 did not reach a stalled stack output frame");
        end
        repeat (3) begin
            @(posedge clk);
            if (!net_tvalid || net_tdata[31:0] != 32'h11223344 || net_frame_len != 32) begin
                $fatal(1, "stalled stack output did not remain stable");
            end
        end

        @(negedge clk);
        session_reconnect_valid[0] = 1'b1;
        @(posedge clk);
        @(negedge clk);
        net_ready = 1'b1;
        for (int timeout = 0; timeout < 100 && !session_reconnect_ready[0];
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!session_reconnect_ready[0]) begin
            $fatal(1, "RESET did not complete after the selected frame drained");
        end
        @(posedge clk);
        @(negedge clk);
        session_reconnect_valid[0] = 0;
        repeat (8) @(posedge clk);
        if (stack.tx_frame_active) begin
            $fatal(1, "stack TX arbiter remained locked after RESET of its selected session");
        end

        send_beat(1, 64'h1716151413121110);
        for (int timeout = 0;
             timeout < 1000 && !(net_tvalid && stack.tx_frame_active &&
                                 stack.tx_frame_session == 1);
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!(net_tvalid && stack.tx_frame_active && stack.tx_frame_session == 1)) begin
            $fatal(1, "session 1 could not transmit after session 0 RESET");
        end
        for (int timeout = 0; timeout < 100 && stack.tx_frame_active;
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (stack.tx_frame_active) begin
            $fatal(1, "session 1 frame did not drain");
        end

        @(negedge clk);
        net_ready = 0;
        send_beat(0, 64'h2726252423222120);
        for (int timeout = 0;
             timeout < 1000 && !(net_tvalid && stack.tx_frame_active &&
                                 stack.tx_frame_session == 0);
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!(net_tvalid && stack.tx_frame_active && stack.tx_frame_session == 0)) begin
            $fatal(1, "session 0 did not reach a second stalled output frame");
        end
        @(negedge clk);
        session_enable[0] = 0;
        repeat (2) @(posedge clk);
        if (stack.tx_frame_active && stack.tx_frame_session == 0) begin
            $fatal(1, "disabling the selected session did not release the stack arbiter");
        end
        @(negedge clk);
        net_ready = 1;
        send_beat(1, 64'h3736353433323130);
        for (int timeout = 0;
             timeout < 1000 && !(net_tvalid && stack.tx_frame_active &&
                                 stack.tx_frame_session == 1);
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!(net_tvalid && stack.tx_frame_active && stack.tx_frame_session == 1)) begin
            $fatal(1, "session 1 could not transmit after session 0 disable");
        end
        for (int timeout = 0; timeout < 100 && stack.tx_frame_active;
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (stack.tx_frame_active) begin
            $fatal(1, "session 1 post-disable frame did not drain");
        end

        reset_idle_session(1);
        wait_pools_empty();
        @(negedge clk);
        session_enable[0] = 1'b1;
        repeat (4) @(posedge clk);

        bad_frame_active = 1;
        drive_rx_reset_beat(0, {16'd4, 8'd0, 8'd81, 32'h11223344}, 1'b0);
        if (rx_first_reset_count != 1) begin
            $fatal(1, "first-beat RESET handshake count %0d != 1", rx_first_reset_count);
        end
        if (!stack.rx_frame_active || !stack.rx_frame_drop || stack.rx_frame_session != 0) begin
            $fatal(1, "first-beat RESET did not select session 0 for draining");
        end
        drive_rx_beat(64'd0, 1'b0);
        drive_rx_beat(64'h0000000800000000, 1'b0);
        drive_rx_beat(64'h0807060504030201, 1'b1);
        bad_frame_active = 0;
        if (rx_drop_release_count != 1) begin
            $fatal(1, "first-beat RESET drop release count %0d != 1", rx_drop_release_count);
        end
        check_bad_frame(0);
        drive_good_frame(1, 0, 64'h0807060504030201);
        check_good_frame(8, 1, 64'h0807060504030201, 0);

        bad_frame_active = 1;
        drive_rx_beat({16'd4, 8'd0, 8'd81, 32'h11223344}, 1'b0);
        if (!stack.rx_frame_active || stack.rx_frame_drop || stack.rx_frame_session != 0) begin
            $fatal(1, "mid-frame RESET test did not start on session 0");
        end
        drive_rx_reset_beat(0, 64'd0, 1'b0);
        if (rx_mid_reset_count != 1) begin
            $fatal(1, "mid-frame RESET handshake count %0d != 1", rx_mid_reset_count);
        end
        if (!stack.rx_frame_active || !stack.rx_frame_drop || stack.rx_frame_session != 0) begin
            $fatal(1, "mid-frame RESET did not set rx_frame_drop");
        end
        drive_rx_beat(64'h0000000800000000, 1'b0);
        if (!stack.rx_frame_active || !stack.rx_frame_drop) begin
            $fatal(1, "rx_frame_drop cleared before TLAST");
        end
        drive_rx_beat(64'h1817161514131210, 1'b1);
        bad_frame_active = 0;
        if (rx_drop_release_count != 2) begin
            $fatal(1, "mid-frame RESET drop release count %0d != 2", rx_drop_release_count);
        end
        if (!session_active[0]) begin
            $fatal(1, "session 0 did not return active after RX RESET");
        end
        check_bad_frame(0);
        drive_good_frame(1, 1, 64'h1817161514131210);
        check_good_frame(16, 2, 64'h1817161514131210, 0);

        if (rx_first_reset_count < 1 || rx_mid_reset_count < 1 ||
            rx_drop_release_count < 2 || received_chunks[1] < 2 || ack_frames[1] < 2) begin
            $fatal(1, "directed RX coverage was not actually exercised");
        end
        if (error_valid != 0 || error_sticky != 0) begin
            $fatal(1, "unexpected session error valid=%b sticky=%b code0=%0d",
                   error_valid, error_sticky, error_code[3:0]);
        end

        $display("KCP_STACK_RESET_PASS stalled_reset=1 disable_release=1 rx_reset_drain=1 following_session_tx=2 first_reset=%0d mid_reset=%0d drop_release=%0d good_frames=%0d good_bytes=%0d good_acks=%0d core_leaks=%0d misroutes=%0d unknown=%0d rx_pool=%0d tx_pool=%0d",
                 rx_first_reset_count, rx_mid_reset_count, rx_drop_release_count,
                 received_chunks[1], received_count[1], ack_frames[1],
                 rx_bad_core_leak_count, rx_misroute_count, stat_unknown_session_count,
                 $countones(stack.g_dynamic_ram.rx_pool.pool_used),
                 $countones(stack.g_dynamic_ram.tx_pool.pool_used));
        repeat (4) @(posedge clk);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "KCP stack RESET test timed out");
    end
endmodule

`default_nettype wire
