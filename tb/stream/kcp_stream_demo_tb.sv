`timescale 1ns / 1ps
`default_nettype none

module kcp_stream_sim_endpoint #(
    parameter int unsigned RCV_SLOTS = 32,
    parameter int unsigned SND_SLOTS = 32,
    parameter int unsigned MTU = 56,
    parameter int unsigned MSS = 32
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [31:0]  current_ms,
    input  wire logic [63:0]  app_tx_tdata,
    input  wire logic [7:0]   app_tx_tkeep,
    input  wire logic         app_tx_tvalid,
    output wire logic         app_tx_tready,
    input  wire logic         app_tx_tlast,
    output wire logic [63:0]  app_rx_tdata,
    output wire logic [7:0]   app_rx_tkeep,
    output wire logic         app_rx_tvalid,
    input  wire logic         app_rx_tready,
    output wire logic         app_rx_tlast,
    input  wire logic [63:0]  net_rx_tdata,
    input  wire logic [7:0]   net_rx_tkeep,
    input  wire logic         net_rx_tvalid,
    output wire logic         net_rx_tready,
    input  wire logic         net_rx_tlast,
    output wire logic [63:0]  net_tx_tdata,
    output wire logic [7:0]   net_tx_tkeep,
    output wire logic         net_tx_tvalid,
    input  wire logic         net_tx_tready,
    output wire logic         net_tx_tlast,
    output wire logic         net_tx_tuser,
    output wire logic [31:0]  snd_una,
    output wire logic [31:0]  snd_nxt,
    output wire logic         msg_valid,
    output wire logic         tx_msg_done,
    output wire logic         rx_msg_done,
    output wire logic         error_valid,
    output wire logic [3:0]   error_code,
    output wire logic         error_sticky
);
    wire logic rx_payload_write;
    wire logic [$clog2(RCV_SLOTS)-1:0] rx_payload_slot;
    wire logic [15:0] rx_payload_offset;
    wire logic [63:0] rx_payload_data;
    wire logic [7:0] rx_payload_keep;
    wire logic rx_mem_read_valid;
    wire logic [$clog2(RCV_SLOTS)-1:0] rx_mem_read_slot;
    wire logic [15:0] rx_mem_read_offset;
    wire logic [3:0] rx_mem_read_bytes;
    wire logic [63:0] rx_mem_read_data;
    wire logic tx_payload_write;
    wire logic [$clog2(SND_SLOTS)-1:0] tx_payload_slot;
    wire logic [15:0] tx_payload_offset;
    wire logic [63:0] tx_payload_data;
    wire logic [7:0] tx_payload_keep;
    wire logic tx_mem_read_valid;
    wire logic [$clog2(SND_SLOTS)-1:0] tx_mem_read_slot;
    wire logic [15:0] tx_mem_read_offset;
    wire logic [3:0] tx_mem_read_bytes;
    wire logic [63:0] tx_mem_read_data;

    kcp_session #(
        .RCV_SLOTS(RCV_SLOTS), .SND_SLOTS(SND_SLOTS), .MTU(MTU), .MSS(MSS)
    ) session (
        .clk(clk), .rst(rst), .session_enable(1'b1),
        .session_reconnect_valid(1'b0), .session_reconnect_ready(),
        .cfg_reconnect_mode(1'b0), .cfg_conv(32'h11223344),
        .cfg_snd_wnd(16'd16), .cfg_rcv_wnd(16'd16), .cfg_nocwnd(1'b1),
        .cfg_stream(1'b1),
        .rx_payload_write_ready(1'b1), .rx_mem_read_ready(1'b1),
        .tx_payload_write_ready(1'b1), .tx_mem_read_ready(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0), .current_ms(current_ms),
        .cfg_rcv_nxt_valid(1'b0), .cfg_rcv_nxt(32'd0),
        .s_msg_valid(1'b0), .s_msg_ready(), .s_msg_length(32'd0),
        .s_tx_axis_tdata(app_tx_tdata), .s_tx_axis_tkeep(app_tx_tkeep),
        .s_tx_axis_tvalid(app_tx_tvalid), .s_tx_axis_tready(app_tx_tready),
        .s_tx_axis_tlast(app_tx_tlast), .tx_msg_done(tx_msg_done),
        .m_msg_valid(msg_valid), .m_msg_ready(1'b0), .m_msg_length(), .m_msg_fragments(),
        .m_rx_axis_tdata(app_rx_tdata), .m_rx_axis_tkeep(app_rx_tkeep),
        .m_rx_axis_tvalid(app_rx_tvalid), .m_rx_axis_tready(app_rx_tready),
        .m_rx_axis_tlast(app_rx_tlast), .rx_msg_done(rx_msg_done),
        .s_udp_axis_tdata(net_rx_tdata), .s_udp_axis_tkeep(net_rx_tkeep),
        .s_udp_axis_tvalid(net_rx_tvalid), .s_udp_axis_tready(net_rx_tready),
        .s_udp_axis_tlast(net_rx_tlast), .s_udp_axis_tuser(1'b0),
        .m_udp_axis_tdata(net_tx_tdata), .m_udp_axis_tkeep(net_tx_tkeep),
        .m_udp_axis_tvalid(net_tx_tvalid), .m_udp_axis_tready(net_tx_tready),
        .m_udp_axis_tlast(net_tx_tlast), .m_udp_axis_tuser(net_tx_tuser),
        .m_udp_axis_frame_len(),
        .rx_payload_write(rx_payload_write), .rx_payload_slot(rx_payload_slot),
        .rx_payload_offset(rx_payload_offset), .rx_payload_data(rx_payload_data),
        .rx_payload_keep(rx_payload_keep), .rx_payload_last(),
        .rx_mem_read_valid(rx_mem_read_valid), .rx_mem_read_slot(rx_mem_read_slot),
        .rx_mem_read_offset(rx_mem_read_offset), .rx_mem_read_bytes(rx_mem_read_bytes),
        .rx_mem_read_data(rx_mem_read_data),
        .tx_payload_write(tx_payload_write), .tx_payload_slot(tx_payload_slot),
        .tx_payload_offset(tx_payload_offset), .tx_payload_data(tx_payload_data),
        .tx_payload_keep(tx_payload_keep), .tx_payload_last(),
        .tx_mem_read_valid(tx_mem_read_valid), .tx_mem_read_slot(tx_mem_read_slot),
        .tx_mem_read_offset(tx_mem_read_offset), .tx_mem_read_bytes(tx_mem_read_bytes),
        .tx_mem_read_data(tx_mem_read_data), .snd_una(snd_una), .snd_nxt(snd_nxt),
        .rcv_nxt(), .rmt_wnd(), .rcv_wnd(), .inflight_count(), .queued_count(),
        .slot_count(), .srtt_ms(), .rttval_ms(), .rto_ms(), .cwnd(), .ssthresh(),
        .dead_link(), .peer_seen(), .last_rx_ms(), .keepalive_dead_link(),
        .stat_keepalive_count(), .stat_timeout_count(), .stat_fast_count(),
        .stat_ack_datagram_count(), .stat_ack_segment_count(), .stat_packet_error_count(),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky),
        .busy(), .session_active()
    );

    kcp_payload_ram #(.SLOTS(RCV_SLOTS), .SLOT_BYTES(MSS)) rx_ram (
        .clk(clk), .payload_write(rx_payload_write), .payload_slot(rx_payload_slot),
        .payload_offset(rx_payload_offset), .payload_data(rx_payload_data),
        .payload_keep(rx_payload_keep), .payload_last(1'b0),
        .mem_read_valid(rx_mem_read_valid), .mem_read_slot(rx_mem_read_slot),
        .mem_read_offset(rx_mem_read_offset), .mem_read_bytes(rx_mem_read_bytes),
        .mem_read_data(rx_mem_read_data)
    );

    kcp_payload_ram #(.SLOTS(SND_SLOTS), .SLOT_BYTES(MSS)) tx_ram (
        .clk(clk), .payload_write(tx_payload_write), .payload_slot(tx_payload_slot),
        .payload_offset(tx_payload_offset), .payload_data(tx_payload_data),
        .payload_keep(tx_payload_keep), .payload_last(1'b0),
        .mem_read_valid(tx_mem_read_valid), .mem_read_slot(tx_mem_read_slot),
        .mem_read_offset(tx_mem_read_offset), .mem_read_bytes(tx_mem_read_bytes),
        .mem_read_data(tx_mem_read_data)
    );
endmodule

module kcp_stream_demo_tb;
    localparam int unsigned MAX_BYTES = 256;
    localparam int unsigned RAM_WORDS = 32 * (32 / 8);

    logic clk = 0;
    logic rst = 1;
    logic [31:0] current_ms = 0;
    integer ms_divider = 0;
    always #5 clk = ~clk;

    logic [63:0] a_tx_tdata = 0;
    logic [7:0] a_tx_tkeep = 0;
    logic a_tx_tvalid = 0;
    wire logic a_tx_tready;
    logic a_tx_tlast = 0;
    wire logic [63:0] a_rx_tdata;
    wire logic [7:0] a_rx_tkeep;
    wire logic a_rx_tvalid;
    wire logic a_rx_tlast;
    logic [63:0] b_tx_tdata = 0;
    logic [7:0] b_tx_tkeep = 0;
    logic b_tx_tvalid = 0;
    wire logic b_tx_tready;
    logic b_tx_tlast = 0;
    wire logic [63:0] b_rx_tdata;
    wire logic [7:0] b_rx_tkeep;
    wire logic b_rx_tvalid;
    wire logic b_rx_tlast;

    wire logic [63:0] a_net_tx_tdata;
    wire logic [7:0] a_net_tx_tkeep;
    wire logic a_net_tx_tvalid;
    wire logic a_net_tx_tlast;
    wire logic a_net_tx_tuser;
    wire logic a_net_rx_tready;
    wire logic [63:0] b_net_tx_tdata;
    wire logic [7:0] b_net_tx_tkeep;
    wire logic b_net_tx_tvalid;
    wire logic b_net_tx_tlast;
    wire logic b_net_tx_tuser;
    wire logic b_net_rx_tready;

    wire logic [31:0] a_snd_una;
    wire logic [31:0] a_snd_nxt;
    wire logic [31:0] b_snd_una;
    wire logic [31:0] b_snd_nxt;
    wire logic a_msg_valid;
    wire logic b_msg_valid;
    wire logic a_tx_msg_done;
    wire logic b_tx_msg_done;
    wire logic a_rx_msg_done;
    wire logic b_rx_msg_done;
    wire logic a_error_valid;
    wire logic b_error_valid;
    wire logic [3:0] a_error_code;
    wire logic [3:0] b_error_code;
    wire logic a_error_sticky;
    wire logic b_error_sticky;

    logic [7:0] a_source [0:MAX_BYTES-1];
    logic [7:0] b_source [0:MAX_BYTES-1];
    logic [7:0] a_received [0:MAX_BYTES-1];
    logic [7:0] b_received [0:MAX_BYTES-1];
    integer a_received_count = 0;
    integer b_received_count = 0;
    integer a_received_chunks = 0;
    integer b_received_chunks = 0;

    kcp_stream_sim_endpoint endpoint_a (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .app_tx_tdata(a_tx_tdata), .app_tx_tkeep(a_tx_tkeep),
        .app_tx_tvalid(a_tx_tvalid), .app_tx_tready(a_tx_tready),
        .app_tx_tlast(a_tx_tlast), .app_rx_tdata(a_rx_tdata),
        .app_rx_tkeep(a_rx_tkeep), .app_rx_tvalid(a_rx_tvalid),
        .app_rx_tready(1'b1), .app_rx_tlast(a_rx_tlast),
        .net_rx_tdata(b_net_tx_tdata), .net_rx_tkeep(b_net_tx_tkeep),
        .net_rx_tvalid(b_net_tx_tvalid), .net_rx_tready(a_net_rx_tready),
        .net_rx_tlast(b_net_tx_tlast), .net_tx_tdata(a_net_tx_tdata),
        .net_tx_tkeep(a_net_tx_tkeep), .net_tx_tvalid(a_net_tx_tvalid),
        .net_tx_tready(b_net_rx_tready), .net_tx_tlast(a_net_tx_tlast),
        .net_tx_tuser(a_net_tx_tuser), .snd_una(a_snd_una), .snd_nxt(a_snd_nxt),
        .msg_valid(a_msg_valid), .tx_msg_done(a_tx_msg_done),
        .rx_msg_done(a_rx_msg_done), .error_valid(a_error_valid),
        .error_code(a_error_code), .error_sticky(a_error_sticky)
    );

    kcp_stream_sim_endpoint endpoint_b (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .app_tx_tdata(b_tx_tdata), .app_tx_tkeep(b_tx_tkeep),
        .app_tx_tvalid(b_tx_tvalid), .app_tx_tready(b_tx_tready),
        .app_tx_tlast(b_tx_tlast), .app_rx_tdata(b_rx_tdata),
        .app_rx_tkeep(b_rx_tkeep), .app_rx_tvalid(b_rx_tvalid),
        .app_rx_tready(1'b1), .app_rx_tlast(b_rx_tlast),
        .net_rx_tdata(a_net_tx_tdata), .net_rx_tkeep(a_net_tx_tkeep),
        .net_rx_tvalid(a_net_tx_tvalid), .net_rx_tready(b_net_rx_tready),
        .net_rx_tlast(a_net_tx_tlast), .net_tx_tdata(b_net_tx_tdata),
        .net_tx_tkeep(b_net_tx_tkeep), .net_tx_tvalid(b_net_tx_tvalid),
        .net_tx_tready(a_net_rx_tready), .net_tx_tlast(b_net_tx_tlast),
        .net_tx_tuser(b_net_tx_tuser), .snd_una(b_snd_una), .snd_nxt(b_snd_nxt),
        .msg_valid(b_msg_valid), .tx_msg_done(b_tx_msg_done),
        .rx_msg_done(b_rx_msg_done), .error_valid(b_error_valid),
        .error_code(b_error_code), .error_sticky(b_error_sticky)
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
        if (!rst) begin
            if (a_rx_tvalid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (a_rx_tkeep[lane]) begin
                        a_received[a_received_count + lane] = a_rx_tdata[lane*8 +: 8];
                    end
                end
                a_received_count = a_received_count + keep_count(a_rx_tkeep);
                if (a_rx_tlast) begin
                    a_received_chunks = a_received_chunks + 1;
                end
            end
            if (b_rx_tvalid) begin
                for (int lane = 0; lane < 8; lane = lane + 1) begin
                    if (b_rx_tkeep[lane]) begin
                        b_received[b_received_count + lane] = b_rx_tdata[lane*8 +: 8];
                    end
                end
                b_received_count = b_received_count + keep_count(b_rx_tkeep);
                if (b_rx_tlast) begin
                    b_received_chunks = b_received_chunks + 1;
                end
            end
            if (a_error_valid || b_error_valid || a_error_sticky || b_error_sticky) begin
                $fatal(1, "core error A=%0d/%0d B=%0d/%0d", a_error_valid,
                       a_error_code, b_error_valid, b_error_code);
            end
            if (a_msg_valid || b_msg_valid || a_tx_msg_done || b_tx_msg_done ||
                a_rx_msg_done || b_rx_msg_done) begin
                $fatal(1, "message-mode interface asserted while cfg_stream=1");
            end
            if ((a_net_tx_tvalid && a_net_tx_tuser) ||
                (b_net_tx_tvalid && b_net_tx_tuser)) begin
                $fatal(1, "network output asserted tuser");
            end
        end
    end

    task automatic drive_a_beat(
        input logic [63:0] data,
        input logic [7:0] keep,
        input logic last
    );
        begin
            @(negedge clk);
            a_tx_tdata = data;
            a_tx_tkeep = keep;
            a_tx_tlast = last;
            a_tx_tvalid = 1;
            do begin
                @(posedge clk);
            end while (!a_tx_tready);
            @(negedge clk);
            a_tx_tvalid = 0;
            a_tx_tkeep = 0;
            a_tx_tlast = 0;
        end
    endtask

    task automatic drive_b_beat(
        input logic [63:0] data,
        input logic [7:0] keep,
        input logic last
    );
        begin
            @(negedge clk);
            b_tx_tdata = data;
            b_tx_tkeep = keep;
            b_tx_tlast = last;
            b_tx_tvalid = 1;
            do begin
                @(posedge clk);
            end while (!b_tx_tready);
            @(negedge clk);
            b_tx_tvalid = 0;
            b_tx_tkeep = 0;
            b_tx_tlast = 0;
        end
    endtask

    task automatic send_a(input integer length);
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
                        beat[lane*8 +: 8] = a_source[offset + lane];
                        keep[lane] = 1'b1;
                    end
                end
                drive_a_beat(beat, keep, offset + 8 >= length);
            end
        end
    endtask

    task automatic send_b(input integer length);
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
                        beat[lane*8 +: 8] = b_source[offset + lane];
                        keep[lane] = 1'b1;
                    end
                end
                drive_b_beat(beat, keep, offset + 8 >= length);
            end
        end
    endtask

    initial begin
        for (int word = 0; word < RAM_WORDS; word = word + 1) begin
            endpoint_a.rx_ram.payload_mem[word] = 0;
            endpoint_a.tx_ram.payload_mem[word] = 0;
            endpoint_b.rx_ram.payload_mem[word] = 0;
            endpoint_b.tx_ram.payload_mem[word] = 0;
        end
        for (int index = 0; index < MAX_BYTES; index = index + 1) begin
            a_source[index] = index;
            b_source[index] = 255 - index;
        end
        repeat (6) @(posedge clk);
        @(negedge clk);
        rst = 0;
        repeat (5) @(posedge clk);

        send_a(100);
        for (int timeout = 0; timeout < 20000 && b_received_count < 100; timeout++) begin
            @(posedge clk);
        end
        if (b_received_count != 100) begin
            $fatal(1, "A to B timeout: received %0d bytes", b_received_count);
        end
        for (int index = 0; index < 100; index = index + 1) begin
            if (b_received[index] !== a_source[index]) begin
                $fatal(1, "A to B mismatch at %0d: %02x != %02x", index,
                       b_received[index], a_source[index]);
            end
        end
        for (int timeout = 0; timeout < 20000 && a_snd_una != a_snd_nxt; timeout++) begin
            @(posedge clk);
        end
        if (a_snd_una != a_snd_nxt) begin
            $fatal(1, "A TX did not reach ACK convergence");
        end

        send_b(73);
        for (int timeout = 0; timeout < 20000 && a_received_count < 73; timeout++) begin
            @(posedge clk);
        end
        if (a_received_count != 73) begin
            $fatal(1, "B to A timeout: received %0d bytes", a_received_count);
        end
        for (int index = 0; index < 73; index = index + 1) begin
            if (a_received[index] !== b_source[index]) begin
                $fatal(1, "B to A mismatch at %0d: %02x != %02x", index,
                       a_received[index], b_source[index]);
            end
        end
        for (int timeout = 0; timeout < 20000 && b_snd_una != b_snd_nxt; timeout++) begin
            @(posedge clk);
        end
        if (b_snd_una != b_snd_nxt) begin
            $fatal(1, "B TX did not reach ACK convergence");
        end
        if (a_received_chunks == 0 || b_received_chunks == 0) begin
            $fatal(1, "stream segment boundaries were not observed");
        end

        $display("KCP_STREAM_SIM_PASS a_to_b=100 b_to_a=73 a_chunks=%0d b_chunks=%0d",
                 a_received_chunks, b_received_chunks);
        repeat (5) @(posedge clk);
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "KCP stream demo simulation timed out");
    end
endmodule

`default_nettype wire
