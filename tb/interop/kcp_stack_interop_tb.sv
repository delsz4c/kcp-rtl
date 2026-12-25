`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_interop_tb;
    localparam int unsigned N = 4;
    localparam int unsigned MSS = 64;
    localparam int unsigned MTU = MSS + 24;
    localparam int unsigned MAX_MESSAGE = 1024;
    localparam int unsigned MAX_FRAME = 2048;
    localparam logic [31:0] CONV_BASE = 32'h11223344;

    import "DPI-C" function int kcp_stack_dpi_create(
        input int index, input int unsigned conv, input int no_cwnd, input int stream,
        input int mtu, input int snd_wnd, input int rcv_wnd);
    import "DPI-C" function void kcp_stack_dpi_destroy(input int index);
    import "DPI-C" function int kcp_stack_dpi_send(
        input int index, input byte unsigned data[], input int length);
    import "DPI-C" function int kcp_stack_dpi_recv(
        input int index, output byte unsigned data[]);
    import "DPI-C" function int kcp_stack_dpi_input(
        input int index, input byte unsigned data[], input int length);
    import "DPI-C" function void kcp_stack_dpi_update(
        input int index, input int unsigned current_ms);
    import "DPI-C" function void kcp_stack_dpi_flush(input int index);
    import "DPI-C" function int kcp_stack_dpi_output_read(
        input int index, output byte unsigned data[]);
    import "DPI-C" function int kcp_stack_dpi_waitsnd(input int index);
    import "DPI-C" function int kcp_stack_dpi_output_overflow(input int index);

    logic clk = 0;
    logic rst = 1;
    always #5 clk = ~clk;

    logic [31:0] current_ms = 0;
    integer ms_divider = 0;
    logic [N-1:0] session_enable = 0;
    wire logic [N-1:0] session_active;
    wire logic [N-1:0] session_reconnect_ready;
    logic [N*32-1:0] cfg_conv = 0;
    logic [N*16-1:0] cfg_snd_wnd = 0;
    logic [N*16-1:0] cfg_rcv_wnd = 0;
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
    wire logic [N-1:0] error_valid;
    wire logic [N*4-1:0] error_code;
    wire logic [N-1:0] error_sticky;
    wire logic [31:0] stat_unknown_session_count;

    logic [63:0] rx_tdata = 0;
    logic [7:0] rx_tkeep = 0;
    logic rx_tvalid = 0;
    wire logic rx_tready;
    logic rx_tlast = 0;
    logic net_ready = 1;
    wire logic [63:0] net_tdata;
    wire logic [7:0] net_tkeep;
    wire logic net_tvalid;
    wire logic net_tlast;
    wire logic net_tuser;
    wire logic [15:0] net_frame_len;

    byte unsigned rtl_messages [0:N-1][0:MAX_MESSAGE-1];
    byte unsigned c_messages [0:N-1][0:MAX_MESSAGE-1];
    integer rtl_lengths [0:N-1];
    integer c_lengths [0:N-1];
    byte unsigned rtl_received [0:N-1][0:MAX_MESSAGE-1];
    byte unsigned c_received [0:N-1][0:MAX_MESSAGE-1];
    integer rtl_received_length [0:N-1];
    integer c_received_length [0:N-1];
    integer rtl_expected_length [0:N-1];
    integer rtl_message_done [0:N-1];
    integer c_message_done [0:N-1];
    integer rtl_datagram_count [0:N-1];
    integer c_datagram_count [0:N-1];

    byte unsigned io_buffer [0:MAX_FRAME-1];
    byte unsigned recv_buffer [0:MAX_MESSAGE-1];
    byte unsigned tx_frame [0:MAX_FRAME-1];
    integer tx_frame_length = 0;
    integer tx_expected_frame_length = 0;
    integer result;
    integer converged;
    integer total_rtl_datagrams = 0;
    integer total_c_datagrams = 0;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(4), .RCV_SLOTS(32), .SND_SLOTS(32),
        .RX_POOL_SLOTS(128), .TX_POOL_SLOTS(128), .MTU(MTU), .MSS(MSS)
    ) stack (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .session_enable(session_enable), .session_active(session_active),
        .session_reconnect_valid({N{1'b0}}),
        .session_reconnect_ready(session_reconnect_ready),
        .cfg_reconnect_mode({N{1'b0}}), .cfg_conv(cfg_conv),
        .cfg_snd_wnd(cfg_snd_wnd), .cfg_rcv_wnd(cfg_rcv_wnd), .cfg_stream({N{1'b0}}),
        .cfg_rcv_nxt_valid({N{1'b0}}), .cfg_rcv_nxt({N*32{1'b0}}),
        .cfg_nocwnd(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0),
        .s_msg_valid(s_msg_valid), .s_msg_ready(s_msg_ready), .s_msg_length(s_msg_length),
        .s_tx_axis_tdata(s_tx_axis_tdata), .s_tx_axis_tkeep(s_tx_axis_tkeep),
        .s_tx_axis_tvalid(s_tx_axis_tvalid), .s_tx_axis_tready(s_tx_axis_tready),
        .s_tx_axis_tlast(s_tx_axis_tlast), .tx_msg_done(tx_msg_done),
        .m_msg_valid(m_msg_valid), .m_msg_ready({N{1'b1}}),
        .m_msg_length(m_msg_length), .m_msg_fragments(m_msg_fragments),
        .m_rx_axis_tdata(m_rx_axis_tdata), .m_rx_axis_tkeep(m_rx_axis_tkeep),
        .m_rx_axis_tvalid(m_rx_axis_tvalid), .m_rx_axis_tready({N{1'b1}}),
        .m_rx_axis_tlast(m_rx_axis_tlast), .rx_msg_done(rx_msg_done),
        .s_udp_axis_tdata(rx_tdata), .s_udp_axis_tkeep(rx_tkeep),
        .s_udp_axis_tvalid(rx_tvalid), .s_udp_axis_tready(rx_tready),
        .s_udp_axis_tlast(rx_tlast), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(net_tdata), .m_udp_axis_tkeep(net_tkeep),
        .m_udp_axis_tvalid(net_tvalid), .m_udp_axis_tready(net_ready),
        .m_udp_axis_tlast(net_tlast), .m_udp_axis_tuser(net_tuser),
        .m_udp_axis_frame_len(net_frame_len),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rcv_nxt(rcv_nxt),
        .rmt_wnd(), .rcv_wnd(), .inflight_count(), .queued_count(), .slot_count(),
        .dead_link(), .error_valid(error_valid), .error_code(error_code),
        .error_sticky(error_sticky), .busy(),
        .stat_unknown_session_count(stat_unknown_session_count)
    );

    task automatic trace_datagram(
        input logic from_rtl, input integer session,
        input byte unsigned data[], input int length);
        integer offset;
        integer segment_index;
        integer payload_length;
        logic [31:0] conv;
        logic [31:0] timestamp;
        logic [31:0] sn;
        logic [31:0] una;
        logic [15:0] wnd;
        logic [7:0] cmd;
        logic [7:0] frg;
        string cmd_name;
        string direction;
        begin
            if (!$test$plusargs("KCP_PKT_QUIET")) begin
                direction = from_rtl ? "RTL->C" : "C->RTL";
                offset = 0;
                segment_index = 0;
                while (offset < length) begin
                    if (offset + 24 > length) begin
                        $display("KCP_PKT_MALFORMED time=%0t dir=%s session=%0d trailing_bytes=%0d",
                                 $time, direction, session, length - offset);
                        break;
                    end
                    conv = {data[offset+3], data[offset+2], data[offset+1], data[offset]};
                    cmd = data[offset+4];
                    frg = data[offset+5];
                    wnd = {data[offset+7], data[offset+6]};
                    timestamp = {data[offset+11], data[offset+10], data[offset+9], data[offset+8]};
                    sn = {data[offset+15], data[offset+14], data[offset+13], data[offset+12]};
                    una = {data[offset+19], data[offset+18], data[offset+17], data[offset+16]};
                    payload_length = {data[offset+23], data[offset+22],
                                      data[offset+21], data[offset+20]};
                    case (cmd)
                        8'd81: cmd_name = "PUSH";
                        8'd82: cmd_name = "ACK";
                        8'd83: cmd_name = "WASK";
                        8'd84: cmd_name = "WINS";
                        default: cmd_name = "UNKNOWN";
                    endcase
                    $display("KCP_PKT time=%0t dir=%s session=%0d datagram_bytes=%0d segment=%0d conv=0x%08x cmd=%s(%0d) frg=%0d wnd=%0d ts=%0d sn=%0d una=%0d len=%0d",
                             $time, direction, session, length, segment_index, conv,
                             cmd_name, cmd, frg, wnd, timestamp, sn, una, payload_length);
                    if (payload_length > length - offset - 24) begin
                        $display("KCP_PKT_MALFORMED time=%0t dir=%s session=%0d declared_len=%0d remaining=%0d",
                                 $time, direction, session, payload_length,
                                 length - offset - 24);
                        break;
                    end
                    offset = offset + 24 + payload_length;
                    segment_index = segment_index + 1;
                end
            end
        end
    endtask

    always @(posedge clk) begin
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

    always @(posedge clk) begin
        if (rst) begin
            tx_frame_length = 0;
            tx_expected_frame_length = 0;
            for (int session = 0; session < N; session = session + 1) begin
                rtl_datagram_count[session] = 0;
            end
        end else begin
            for (int session = 0; session < N; session = session + 1) begin
                if (error_valid[session] || error_sticky[session]) begin
                    $fatal(1, "session %0d RTL error code %0d", session,
                           error_code[session*4 +: 4]);
                end
            end
            if (net_tvalid && net_ready) begin
                if (tx_frame_length == 0) begin
                    tx_expected_frame_length = net_frame_len;
                end
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (net_tkeep[lane]) begin
                        if (tx_frame_length >= MAX_FRAME) begin
                            $fatal(1, "RTL network frame exceeds capture buffer");
                        end
                        tx_frame[tx_frame_length] = net_tdata[lane*8 +: 8];
                        tx_frame_length = tx_frame_length + 1;
                    end
                end
                if (net_tlast) begin
                    int session;
                    logic [31:0] conv;
                    if (net_tuser) begin
                        $fatal(1, "RTL network output asserted tuser");
                    end
                    if (tx_frame_length < 24 || tx_frame_length != tx_expected_frame_length) begin
                        $fatal(1, "RTL frame length %0d does not match sideband %0d",
                               tx_frame_length, tx_expected_frame_length);
                    end
                    conv = {tx_frame[3], tx_frame[2], tx_frame[1], tx_frame[0]};
                    if (conv < CONV_BASE || conv >= CONV_BASE + N) begin
                        $fatal(1, "RTL emitted unknown conv %08x", conv);
                    end
                    session = conv - CONV_BASE;
                    trace_datagram(1'b1, session, tx_frame, tx_frame_length);
                    result = kcp_stack_dpi_input(session, tx_frame, tx_frame_length);
                    if (result != 0) begin
                        $fatal(1, "golden C session %0d rejected RTL datagram: %0d",
                               session, result);
                    end
                    rtl_datagram_count[session] = rtl_datagram_count[session] + 1;
                    tx_frame_length = 0;
                    tx_expected_frame_length = 0;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            for (int session = 0; session < N; session = session + 1) begin
                rtl_received_length[session] = 0;
                rtl_expected_length[session] = -1;
                rtl_message_done[session] = 0;
            end
        end else begin
            for (int session = 0; session < N; session = session + 1) begin
                if (m_msg_valid[session]) begin
                    $display("INTEROP_RX_DESC time=%0t session=%0d length=%0d fragments=%0d",
                             $time, session, m_msg_length[session*32 +: 32],
                             m_msg_fragments[session*8 +: 8]);
                    if (rtl_expected_length[session] >= 0) begin
                        $fatal(1, "session %0d emitted an overlapping RX descriptor", session);
                    end
                    rtl_expected_length[session] = m_msg_length[session*32 +: 32];
                    rtl_received_length[session] = 0;
                end
                if (m_rx_axis_tvalid[session]) begin
                    if (rtl_expected_length[session] < 0) begin
                        $fatal(1, "session %0d emitted RX data without a descriptor", session);
                    end
                    for (int lane = 0; lane < 8; lane = lane + 1) begin
                        if (m_rx_axis_tkeep[session*8 + lane]) begin
                            if (rtl_received_length[session] >= MAX_MESSAGE) begin
                                $fatal(1, "session %0d RX message exceeds capture buffer", session);
                            end
                            rtl_received[session][rtl_received_length[session]] =
                                m_rx_axis_tdata[session*64 + lane*8 +: 8];
                            rtl_received_length[session] = rtl_received_length[session] + 1;
                        end
                    end
                    if (m_rx_axis_tlast[session]) begin
                        $display("INTEROP_RX_LAST time=%0t session=%0d length=%0d",
                                 $time, session, rtl_received_length[session]);
                        if (rtl_received_length[session] != rtl_expected_length[session]) begin
                            $fatal(1, "session %0d RX length %0d != descriptor %0d",
                                   session, rtl_received_length[session],
                                   rtl_expected_length[session]);
                        end
                        rtl_message_done[session] = 1;
                        rtl_expected_length[session] = -1;
                    end
                end
            end
        end
    end

    task automatic send_datagram(input byte unsigned data[], input int length);
        integer offset;
        integer count;
        begin
            offset = 0;
            while (offset < length) begin
                count = length - offset;
                if (count > 8) count = 8;
                @(negedge clk);
                rx_tdata = 0;
                for (int lane = 0; lane < count; lane = lane + 1) begin
                    rx_tdata[lane*8 +: 8] = data[offset + lane];
                end
                rx_tkeep = (9'h001 << count) - 1'b1;
                rx_tvalid = 1;
                rx_tlast = offset + count == length;
                do begin
                    @(posedge clk);
                end while (!rx_tready);
                offset = offset + count;
            end
            @(negedge clk);
            rx_tvalid = 0;
            rx_tlast = 0;
            rx_tkeep = 0;
        end
    endtask

    task automatic send_rtl_message(
        input integer session, input byte unsigned data[], input int length);
        integer sent;
        integer count;
        begin
            @(negedge clk);
            s_msg_length[session*32 +: 32] = length;
            s_msg_valid[session] = 1;
            do begin
                @(posedge clk);
            end while (!s_msg_ready[session]);
            @(negedge clk);
            s_msg_valid[session] = 0;
            sent = 0;
            while (sent < length) begin
                count = length - sent;
                if (count > 8) count = 8;
                s_tx_axis_tdata[session*64 +: 64] = 0;
                for (int lane = 0; lane < count; lane = lane + 1) begin
                    s_tx_axis_tdata[session*64 + lane*8 +: 8] = data[sent + lane];
                end
                s_tx_axis_tkeep[session*8 +: 8] = (9'h001 << count) - 1'b1;
                s_tx_axis_tlast[session] = sent + count == length;
                s_tx_axis_tvalid[session] = 1;
                do begin
                    @(posedge clk);
                end while (!s_tx_axis_tready[session]);
                sent = sent + count;
                @(negedge clk);
            end
            s_tx_axis_tvalid[session] = 0;
            s_tx_axis_tlast[session] = 0;
            s_tx_axis_tkeep[session*8 +: 8] = 0;
        end
    endtask

    task automatic poll_c_received;
        integer length;
        begin
            for (int session = 0; session < N; session = session + 1) begin
                if (!c_message_done[session]) begin
                    length = kcp_stack_dpi_recv(session, recv_buffer);
                    if (length >= 0) begin
                        c_received_length[session] = length;
                        for (int index = 0; index < length; index = index + 1) begin
                            c_received[session][index] = recv_buffer[index];
                        end
                        c_message_done[session] = 1;
                    end else if (length != -1) begin
                        $fatal(1, "golden C session %0d receive error %0d", session, length);
                    end
                end
            end
        end
    endtask

    initial begin
        integer length;
        wait (!rst);
        forever begin
            @(negedge clk);
            for (int session = 0; session < N; session = session + 1) begin
                kcp_stack_dpi_update(session, current_ms);
                kcp_stack_dpi_flush(session);
                while (1) begin
                    length = kcp_stack_dpi_output_read(session, io_buffer);
                    if (length < 0) break;
                    send_datagram(io_buffer, length);
                    trace_datagram(1'b0, session, io_buffer, length);
                    c_datagram_count[session] = c_datagram_count[session] + 1;
                end
                if (length != -1) begin
                    $fatal(1, "golden C session %0d output error %0d", session, length);
                end
            end
        end
    end

    initial begin
        for (int session = 0; session < N; session = session + 1) begin
            case (session)
                0: begin
                    rtl_lengths[session] = 40;
                    c_lengths[session] = 200;
                end
                1: begin
                    rtl_lengths[session] = 200;
                    c_lengths[session] = 520;
                end
                2: begin
                    rtl_lengths[session] = 520;
                    c_lengths[session] = 1000;
                end
                default: begin
                    rtl_lengths[session] = 1000;
                    c_lengths[session] = 40;
                end
            endcase
            cfg_conv[session*32 +: 32] = CONV_BASE + session;
            cfg_snd_wnd[session*16 +: 16] = 16;
            cfg_rcv_wnd[session*16 +: 16] = 16;
            c_message_done[session] = 0;
            c_received_length[session] = 0;
            c_datagram_count[session] = 0;
            for (int index = 0; index < MAX_MESSAGE; index = index + 1) begin
                rtl_messages[session][index] =
                    (index * 7 + (index >> 8) * 13 + session * 53) & 8'hff;
                c_messages[session][index] =
                    (index * 29 + (index >> 8) * 17 + session * 31) & 8'hff;
            end
            result = kcp_stack_dpi_create(session, CONV_BASE + session, 1, 0,
                                          MTU, 16, 16);
            if (result != 0) begin
                $fatal(1, "failed to create golden C session %0d: %0d", session, result);
            end
            result = kcp_stack_dpi_send(session, c_messages[session], c_lengths[session]);
            if (result != c_lengths[session]) begin
                $fatal(1, "failed to queue golden C session %0d message: %0d",
                       session, result);
            end
        end

        repeat (6) @(posedge clk);
        @(negedge clk);
        rst = 0;
        session_enable = {N{1'b1}};
        repeat (5) @(posedge clk);
        if (session_active != {N{1'b1}}) begin
            $fatal(1, "not all four RTL sessions became active");
        end

        fork
            send_rtl_message(0, rtl_messages[0], rtl_lengths[0]);
            send_rtl_message(1, rtl_messages[1], rtl_lengths[1]);
            send_rtl_message(2, rtl_messages[2], rtl_lengths[2]);
            send_rtl_message(3, rtl_messages[3], rtl_lengths[3]);
        join

        converged = 0;
        for (int timeout = 0; timeout < 20000 && !converged; timeout = timeout + 1) begin
            poll_c_received();
            converged = 1;
            for (int session = 0; session < N; session = session + 1) begin
                if (!rtl_message_done[session] || !c_message_done[session] ||
                    kcp_stack_dpi_waitsnd(session) != 0 ||
                    snd_una[session*32 +: 32] != snd_nxt[session*32 +: 32]) begin
                    converged = 0;
                end
            end
            if (!converged) @(posedge clk);
        end
        if (!converged) begin
            for (int session = 0; session < N; session = session + 1) begin
                $display("INTEROP_DIAG session=%0d rtl_done=%0d c_done=%0d waitsnd=%0d snd=%0d/%0d rtl_len=%0d/%0d c_len=%0d/%0d datagrams=%0d/%0d",
                         session, rtl_message_done[session], c_message_done[session],
                         kcp_stack_dpi_waitsnd(session),
                         snd_una[session*32 +: 32], snd_nxt[session*32 +: 32],
                         rtl_received_length[session], c_lengths[session],
                         c_received_length[session], rtl_lengths[session],
                         rtl_datagram_count[session], c_datagram_count[session]);
            end
            $display("INTEROP_RX_STATE session=1 rcv_nxt=%0d seg=%0d/%0d/%0d msg=%0d/%0d/%0d assembly=%0d expected_frg=%0d fragments=%0d bytes=%0d state=%0d",
                     rcv_nxt[63:32],
                     stack.g_session[1].u_session.rx.message.seg_write_ptr,
                     stack.g_session[1].u_session.rx.message.seg_request_ptr,
                     stack.g_session[1].u_session.rx.message.seg_release_ptr,
                     stack.g_session[1].u_session.rx.message.msg_write_ptr,
                     stack.g_session[1].u_session.rx.message.msg_request_ptr,
                     stack.g_session[1].u_session.rx.message.msg_read_ptr,
                     stack.g_session[1].u_session.rx.message.assembly_active_reg,
                     stack.g_session[1].u_session.rx.message.assembly_expected_frg_reg,
                     stack.g_session[1].u_session.rx.message.assembly_fragments_reg,
                     stack.g_session[1].u_session.rx.message.assembly_bytes_reg,
                     stack.g_session[1].u_session.rx.message.state_reg);
            $display("INTEROP_RX_STATE session=2 rcv_nxt=%0d seg=%0d/%0d/%0d msg=%0d/%0d/%0d assembly=%0d expected_frg=%0d fragments=%0d bytes=%0d state=%0d",
                     rcv_nxt[95:64],
                     stack.g_session[2].u_session.rx.message.seg_write_ptr,
                     stack.g_session[2].u_session.rx.message.seg_request_ptr,
                     stack.g_session[2].u_session.rx.message.seg_release_ptr,
                     stack.g_session[2].u_session.rx.message.msg_write_ptr,
                     stack.g_session[2].u_session.rx.message.msg_request_ptr,
                     stack.g_session[2].u_session.rx.message.msg_read_ptr,
                     stack.g_session[2].u_session.rx.message.assembly_active_reg,
                     stack.g_session[2].u_session.rx.message.assembly_expected_frg_reg,
                     stack.g_session[2].u_session.rx.message.assembly_fragments_reg,
                     stack.g_session[2].u_session.rx.message.assembly_bytes_reg,
                     stack.g_session[2].u_session.rx.message.state_reg);
            $fatal(1, "four-session golden C convergence timeout");
        end

        for (int session = 0; session < N; session = session + 1) begin
            if (rtl_received_length[session] != c_lengths[session]) begin
                $fatal(1, "C-to-RTL session %0d length %0d != %0d", session,
                       rtl_received_length[session], c_lengths[session]);
            end
            if (c_received_length[session] != rtl_lengths[session]) begin
                $fatal(1, "RTL-to-C session %0d length %0d != %0d", session,
                       c_received_length[session], rtl_lengths[session]);
            end
            for (int index = 0; index < c_lengths[session]; index = index + 1) begin
                if (rtl_received[session][index] !== c_messages[session][index]) begin
                    $fatal(1, "C-to-RTL session %0d byte %0d mismatch", session, index);
                end
            end
            for (int index = 0; index < rtl_lengths[session]; index = index + 1) begin
                if (c_received[session][index] !== rtl_messages[session][index]) begin
                    $fatal(1, "RTL-to-C session %0d byte %0d mismatch", session, index);
                end
            end
            if (rtl_datagram_count[session] == 0 || c_datagram_count[session] == 0) begin
                $fatal(1, "session %0d did not exercise both network directions", session);
            end
            if (kcp_stack_dpi_output_overflow(session) != 0) begin
                $fatal(1, "golden C session %0d output overflow", session);
            end
            total_rtl_datagrams = total_rtl_datagrams + rtl_datagram_count[session];
            total_c_datagrams = total_c_datagrams + c_datagram_count[session];
        end
        if (stat_unknown_session_count != 0) begin
            $fatal(1, "unexpected unknown-session datagrams");
        end

        for (int timeout = 0;
             timeout < 10000 && (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
                                 stack.g_dynamic_ram.tx_pool.pool_used != 0);
             timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
            stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
            $fatal(1, "dynamic payload pools did not drain");
        end

        $display("KCP_STACK_INTEROP_PASS sessions=4 gold_c=ikcp rtl_to_c=4 c_to_rtl=4 rtl_datagrams=%0d c_datagrams=%0d",
                 total_rtl_datagrams, total_c_datagrams);
        for (int session = 0; session < N; session = session + 1) begin
            kcp_stack_dpi_destroy(session);
        end
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "four-session stack golden C simulation timed out");
    end
endmodule
