`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_demo_tb;
    localparam int unsigned N = 4;
    localparam int unsigned MAX_BYTES = 64;
    localparam int unsigned BANK_RAM_WORDS = 8 * (64 / 8);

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

    logic [7:0] source [0:N-1][0:MAX_BYTES-1];
    logic [7:0] received [0:N-1][0:MAX_BYTES-1];
    integer received_count [0:N-1];
    integer received_chunks [0:N-1];
    integer push_frames [0:N-1];
    integer ack_frames [0:N-1];
    integer net_in_frame = 0;
    integer net_session = 0;
    logic [7:0] net_cmd = 0;
    logic parallel_ram_seen = 0;
    logic [3:0] used_bank_mask = 0;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(4), .RCV_SLOTS(8), .SND_SLOTS(8),
        .RX_POOL_SLOTS(32), .TX_POOL_SLOTS(16), .MTU(88), .MSS(64)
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
        .m_msg_valid(m_msg_valid), .m_msg_ready({N{1'b0}}),
        .m_msg_length(m_msg_length), .m_msg_fragments(m_msg_fragments),
        .m_rx_axis_tdata(m_rx_axis_tdata), .m_rx_axis_tkeep(m_rx_axis_tkeep),
        .m_rx_axis_tvalid(m_rx_axis_tvalid), .m_rx_axis_tready({N{1'b1}}),
        .m_rx_axis_tlast(m_rx_axis_tlast), .rx_msg_done(rx_msg_done),
        .s_udp_axis_tdata(net_tdata), .s_udp_axis_tkeep(net_tkeep),
        .s_udp_axis_tvalid(net_tvalid), .s_udp_axis_tready(net_tready),
        .s_udp_axis_tlast(net_tlast), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(net_tdata), .m_udp_axis_tkeep(net_tkeep),
        .m_udp_axis_tvalid(net_tvalid), .m_udp_axis_tready(net_tready),
        .m_udp_axis_tlast(net_tlast), .m_udp_axis_tuser(net_tuser),
        .m_udp_axis_frame_len(net_frame_len),
        .snd_una(snd_una), .snd_nxt(snd_nxt), .rcv_nxt(rcv_nxt),
        .rmt_wnd(rmt_wnd), .rcv_wnd(rcv_wnd), .inflight_count(inflight_count),
        .queued_count(queued_count), .slot_count(slot_count), .dead_link(dead_link),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(busy), .stat_unknown_session_count(stat_unknown_session_count)
    );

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
                        if (m_rx_axis_tkeep[session*8 + lane]) begin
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
                if (error_valid[session] || error_sticky[session]) begin
                    $fatal(1, "session %0d error code %0d", session,
                           error_code[session*4 +: 4]);
                end
                if (m_msg_valid[session] || tx_msg_done[session] || rx_msg_done[session]) begin
                    $fatal(1, "session %0d message interface asserted in stream mode", session);
                end
            end
            if (net_tvalid && net_tuser) begin
                $fatal(1, "network output asserted tuser");
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            net_in_frame = 0;
            for (int session = 0; session < N; session = session + 1) begin
                push_frames[session] = 0;
                ack_frames[session] = 0;
            end
        end else if (net_tvalid && net_tready) begin
            if (!net_in_frame) begin
                net_session = net_tdata[31:0] - 32'h11223344;
                net_cmd = net_tdata[39:32];
                net_in_frame = !net_tlast;
                if (net_tlast && net_cmd == 81) begin
                    push_frames[net_session] = push_frames[net_session] + 1;
                end else if (net_tlast && net_cmd == 82) begin
                    ack_frames[net_session] = ack_frames[net_session] + 1;
                end
            end else if (net_tlast) begin
                net_in_frame = 0;
                if (net_cmd == 81) begin
                    push_frames[net_session] = push_frames[net_session] + 1;
                end else if (net_cmd == 82) begin
                    ack_frames[net_session] = ack_frames[net_session] + 1;
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!rst) begin
            int active_banks;
            active_banks = 0;
            for (int bank = 0; bank < 4; bank = bank + 1) begin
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

    always @(posedge clk) begin
        if ($test$plusargs("STACK_TRACE") && $time < 1000) begin
            $display("TRACE t=%0t wr=%b/%b udp_r=%b alloc=%0d/%0d rx_state=%0d/%0d/%0d slot=%0d stream=%0d/%0d map=%b pend=%b",
                     $time, stack.rx_payload_write[0], stack.rx_payload_write_ready[0],
                     stack.rx_udp_ready[0], stack.g_dynamic_ram.rx_pool.alloc_active,
                     stack.g_dynamic_ram.rx_pool.alloc_commit,
                     stack.g_session[0].u_session.rx.parser.state_reg,
                     stack.g_session[0].u_session.rx.dispatch.state_reg,
                     stack.g_session[0].u_session.rx.reorder.state_reg,
                     stack.g_session[0].u_session.rx.reorder.slot_state[0],
                     stack.g_session[0].u_session.rx.stream.seg_write_ptr,
                     stack.g_session[0].u_session.rx.stream.seg_request_ptr,
                     stack.g_dynamic_ram.rx_pool.map_valid[0][0],
                     stack.g_dynamic_ram.rx_pool.release_pending[0][0]);
        end
    end

    integer cache_trace_cycles = 0;
    always @(posedge clk) begin
        cache_trace_cycles <= cache_trace_cycles + 1;
        if ($test$plusargs("STACK_CACHE_TRACE") && cache_trace_cycles < 160 &&
            (stack.g_dynamic_ram.tx_pool.alloc_commit || stack.tx_payload_write[0] ||
             stack.g_dynamic_ram.tx_pool.map_valid[0][0])) begin
            $display("CACHE_TRACE cycle=%0d write=%b slot=%0d active=%b slotvalid=%b/%b map=%b/%0d cache=%b/%0d/%0d req=%b ready=%b alloc=%b/%0d/%0d/%0d release=%b",
                     cache_trace_cycles, stack.tx_payload_write[0],
                     stack.g_dynamic_ram.tx_pool.payload_slot[0],
                     stack.g_session[0].u_session.tx.window.payload_active_reg,
                     stack.g_session[0].u_session.tx.window.slot_valid[0],
                     stack.tx_slot_valid[0][0],
                     stack.g_dynamic_ram.tx_pool.map_valid[0][0],
                     stack.g_dynamic_ram.tx_pool.physical_map[0][0],
                     stack.g_dynamic_ram.tx_pool.write_cache_valid[0],
                     stack.g_dynamic_ram.tx_pool.write_cache_slot[0],
                     stack.g_dynamic_ram.tx_pool.write_cache_physical[0],
                     stack.g_dynamic_ram.tx_pool.write_req[0],
                     stack.tx_payload_write_ready[0],
                     stack.g_dynamic_ram.tx_pool.alloc_commit,
                     stack.g_dynamic_ram.tx_pool.alloc_session_reg,
                     stack.g_dynamic_ram.tx_pool.alloc_local_slot_reg,
                     stack.g_dynamic_ram.tx_pool.alloc_physical,
                     stack.g_dynamic_ram.tx_pool.release_commit[0]);
            if (cache_trace_cycles >= 25 && cache_trace_cycles < 45) begin
                $display("SCAN_TRACE cycle=%0d state=%0d sn=%0d decision=%b match=%b busy=%b req=%b/%b payload_ready=%b abort=%b slotlen=%0d xmit=%0d",
                         cache_trace_cycles,
                         stack.g_session[0].u_session.tx.window.state_reg,
                         stack.g_session[0].u_session.tx.window.scan_sn_reg,
                         stack.g_session[0].u_session.tx.window.scan_decision_valid_reg,
                         stack.g_session[0].u_session.tx.window.scan_match,
                         stack.g_session[0].u_session.tx.window.slot_busy[0],
                         stack.g_session[0].u_session.tx.req_valid,
                         stack.g_session[0].u_session.tx.req_ready,
                         stack.g_session[0].u_session.tx.payload_req_ready,
                         stack.g_session[0].u_session.tx.payload_abort,
                         stack.g_session[0].u_session.tx.window.slot_len[0],
                         stack.g_session[0].u_session.tx.window.slot_xmit[0]);
                $display("READ_TRACE cycle=%0d active=%b remain=%0d cmd=%0d push=%b mem=%b/%b pipe=%b/%0d/%0d fifo=%0d axis=%b/%b udp=%b/%b",
                         cache_trace_cycles,
                         stack.g_session[0].u_session.tx.payload_reader.active_reg,
                         stack.g_session[0].u_session.tx.payload_reader.remaining_reg,
                         stack.g_session[0].u_session.tx.payload_reader.cmd_count,
                         stack.g_session[0].u_session.tx.payload_reader.cmd_push,
                         stack.tx_mem_read_valid[0],
                         stack.tx_mem_read_ready[0],
                         stack.g_dynamic_ram.tx_pool.read_input_valid[0],
                         stack.g_dynamic_ram.tx_pool.read_input_physical[0],
                         stack.g_dynamic_ram.tx_pool.read_input_offset[0],
                         stack.g_session[0].u_session.tx.payload_reader.fifo_count,
                         stack.g_session[0].u_session.tx.payload_tvalid,
                         stack.g_session[0].u_session.tx.payload_tready,
                         stack.tx_udp_valid[0], stack.tx_udp_ready);
            end
        end
    end

    task automatic drive_beat(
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
            s_tx_axis_tvalid[session] = 1;
            do begin
                @(posedge clk);
            end while (!s_tx_axis_tready[session]);
            @(negedge clk);
            s_tx_axis_tvalid[session] = 0;
            s_tx_axis_tkeep[session*8 +: 8] = 0;
            s_tx_axis_tlast[session] = 0;
        end
    endtask

    task automatic send_session(input integer session, input integer length);
        integer offset;
        integer lane;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (offset + lane < length) begin
                        beat[lane*8 +: 8] = source[session][offset + lane];
                        keep[lane] = 1'b1;
                    end
                end
                drive_beat(session, beat, keep, offset + 8 >= length);
            end
        end
    endtask

    generate
        for (genvar bank = 0; bank < 4; bank = bank + 1) begin : g_ram_init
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
        for (int session = 0; session < N; session = session + 1) begin
            cfg_conv[session*32 +: 32] = 32'h11223344 + session;
            cfg_snd_wnd[session*16 +: 16] = 4;
            cfg_rcv_wnd[session*16 +: 16] = 4;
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

        fork
            send_session(0, 40);
            send_session(1, 40);
            send_session(2, 40);
            send_session(3, 40);
        join

        for (int timeout = 0; timeout < 30000 && !all_received(40); timeout++) begin
            @(posedge clk);
        end
        if (!all_received(40)) begin
            $display("frames s0 push=%0d ack=%0d s1 push=%0d ack=%0d s2 push=%0d ack=%0d s3 push=%0d ack=%0d",
                     push_frames[0], ack_frames[0], push_frames[1], ack_frames[1],
                     push_frames[2], ack_frames[2], push_frames[3], ack_frames[3]);
            $display("arb active=%0d sel=%0d netreq=%b netready=%b wr=%b/%b rd=%b/%b",
                     stack.tx_frame_active, stack.tx_frame_session, stack.tx_udp_valid,
                     stack.tx_udp_ready, stack.rx_payload_write, stack.tx_payload_write,
                     stack.rx_mem_read_valid, stack.tx_mem_read_valid);
            $display("s0 ackpend=%0d valid=%b/%b ready=%b/%b payload=%0d streambusy=%0d ackv=%0d datareq=%0d",
                     stack.g_session[0].u_session.ack_pending,
                     stack.g_session[0].u_session.tx.window.slot_valid[0],
                     stack.g_session[0].u_session.tx.window.slot_valid[1],
                     stack.g_session[0].u_session.tx.window.slot_ready[0],
                     stack.g_session[0].u_session.tx.window.slot_ready[1],
                     stack.g_session[0].u_session.tx.window.payload_active_reg,
                     stack.g_session[0].u_session.tx.stream_busy,
                     stack.g_session[0].u_session.tx.ack_tvalid,
                     stack.g_session[0].u_session.tx.req_valid);
            $display("rx active=%0d drop=%0d sel=%0d ready=%b pdbg=%b%b%b packet=%0d/%0d input=%0d/%0d",
                     stack.rx_frame_active, stack.rx_frame_drop, stack.rx_frame_session,
                     stack.rx_udp_ready,
                     stack.g_session[0].u_session.rx.parser_busy,
                     stack.g_session[0].u_session.rx.dispatch_busy,
                     stack.g_session[0].u_session.rx.reorder_busy,
                     stack.g_session[0].u_session.packet_done,
                     stack.g_session[0].u_session.packet_ready,
                     stack.g_session[0].u_session.input_valid,
                     stack.g_session[0].u_session.input_ready);
            $display("pooldbg active=%0d found=%0d req=%b grant=%b commit=%0d scan=%0d pool=%b used=%0d session=%0d local=%0d",
                     stack.g_dynamic_ram.tx_pool.alloc_active,
                     stack.g_dynamic_ram.tx_pool.alloc_found,
                     stack.g_dynamic_ram.tx_pool.alloc_req,
                     stack.g_dynamic_ram.tx_pool.alloc_grant,
                     stack.g_dynamic_ram.tx_pool.alloc_commit,
                     stack.g_dynamic_ram.tx_pool.alloc_scan_ptr_reg,
                     stack.g_dynamic_ram.tx_pool.pool_used,
                     stack.g_dynamic_ram.tx_pool.used_count[0],
                     stack.g_dynamic_ram.tx_pool.alloc_session_reg,
                     stack.g_dynamic_ram.tx_pool.alloc_local_slot_reg);
            $display("mapdbg rx_map=%b rx_phys=%0d rx_pend=%b rx_wready=%b wreq=%b wgrant=%b tx_map=%b tx_pend=%b tx_wready=%b",
                     stack.g_dynamic_ram.rx_pool.map_valid[0][0],
                     stack.g_dynamic_ram.rx_pool.physical_map[0][0],
                     stack.g_dynamic_ram.rx_pool.release_pending[0][0],
                     stack.rx_payload_write_ready,
                     stack.g_dynamic_ram.rx_pool.write_req[0],
                     stack.g_dynamic_ram.rx_pool.write_grant[0],
                     stack.g_dynamic_ram.tx_pool.map_valid[0][0],
                     stack.g_dynamic_ram.tx_pool.release_pending[0][0],
                     stack.tx_payload_write_ready);
            $fatal(1, "receive timeout counts %0d %0d %0d %0d s0 snd=%0d/%0d rcv=%0d q=%0d slots=%0d rwnd=%0d",
                   received_count[0], received_count[1], received_count[2], received_count[3],
                   snd_nxt[31:0], snd_una[31:0], rcv_nxt[31:0], queued_count[15:0],
                   slot_count[15:0], rmt_wnd[15:0]);
        end
        for (int session = 0; session < N; session = session + 1) begin
            if (received_count[session] != 40) begin
                $fatal(1, "session %0d received %0d bytes", session, received_count[session]);
            end
            for (int index = 0; index < 40; index = index + 1) begin
                if (received[session][index] !== source[session][index]) begin
                    $fatal(1, "session %0d byte %0d mismatch %02x != %02x", session,
                           index, received[session][index], source[session][index]);
                end
            end
            if (received_chunks[session] == 0) begin
                $fatal(1, "session %0d did not emit stream chunks", session);
            end
        end
        for (int timeout = 0; timeout < 30000 && !all_acked(); timeout++) begin
            @(posedge clk);
        end
        if (!all_acked()) begin
            $fatal(1, "not all sessions reached ACK convergence");
        end
        for (int pool_timeout = 0;
             pool_timeout < 30000 &&
             (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
              stack.g_dynamic_ram.tx_pool.pool_used != 0);
             pool_timeout = pool_timeout + 1) begin
            @(posedge clk);
        end
        if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
            stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
            $fatal(1, "dynamic pool leaked slots after round one");
        end

        for (int session = 0; session < N; session = session + 1) begin
            received_count[session] = 0;
            received_chunks[session] = 0;
        end
        fork
            send_session(0, 40);
            send_session(1, 40);
            send_session(2, 40);
            send_session(3, 40);
        join
        for (int timeout = 0; timeout < 30000 && !all_received(40); timeout++) begin
            @(posedge clk);
        end
        if (!all_received(40)) begin
            $fatal(1, "dynamic pool reallocation round timed out");
        end
        for (int session = 0; session < N; session = session + 1) begin
            for (int index = 0; index < 40; index = index + 1) begin
                if (received[session][index] !== source[session][index]) begin
                    $fatal(1, "round two session %0d byte %0d mismatch", session, index);
                end
            end
        end
        for (int timeout = 0; timeout < 30000 && !all_acked(); timeout++) begin
            @(posedge clk);
        end
        if (!all_acked()) begin
            $fatal(1, "round two ACK convergence failed");
        end
        for (int pool_timeout = 0;
             pool_timeout < 30000 &&
             (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
              stack.g_dynamic_ram.tx_pool.pool_used != 0);
             pool_timeout = pool_timeout + 1) begin
            @(posedge clk);
        end
        if (stack.g_dynamic_ram.rx_pool.pool_used != 0 ||
            stack.g_dynamic_ram.tx_pool.pool_used != 0) begin
            $fatal(1, "dynamic pool leaked slots after round two");
        end
        if (!parallel_ram_seen || used_bank_mask != 4'hf) begin
            $fatal(1, "multi-bank parallelism not observed mask=%b", used_bank_mask);
        end
        if (stat_unknown_session_count != 0) begin
            $fatal(1, "unexpected unknown-session datagrams");
        end

        $display("KCP_STACK_SIM_PASS sessions=%0d banks=4 rounds=2 bytes_per_session=40 chunks=%0d/%0d/%0d/%0d",
                 N, received_chunks[0], received_chunks[1], received_chunks[2], received_chunks[3]);
        repeat (5) @(posedge clk);
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "KCP stack simulation timed out");
    end
endmodule

`default_nettype wire
