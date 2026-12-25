`timescale 1ns / 1ps
`default_nettype none

module kcp_duplex_network_channel #(
    parameter int unsigned CHANNEL_ID = 0,
    parameter logic [31:0] SEED = 32'h1badf00d,
    parameter int unsigned MAX_FRAME_BYTES = 1400,
    parameter int unsigned QUEUE_DEPTH = 12,
    parameter int unsigned MAX_DELAY_CYCLES = 31,
    parameter int unsigned HOLD_TIMEOUT_CYCLES = 2000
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
    output wire logic [15:0] m_frame_len,
    output wire logic        idle,
    output logic [31:0]      drops,
    output logic [31:0]      dups,
    output logic [31:0]      reorders,
    output logic [31:0]      source_backpressure,
    output logic [31:0]      sink_backpressure,
    output logic [31:0]      frames_in,
    output logic [31:0]      frames_out,
    output logic [31:0]      beats_in,
    output logic [31:0]      beats_out,
    output logic [31:0]      bytes_in,
    output logic [31:0]      bytes_out,
    output logic [31:0]      max_queue_occupancy,
    output logic [31:0]      delay_sum_cycles,
    output logic [31:0]      delayed_frames,
    output logic [31:0]      max_delay_cycles
);
    localparam int unsigned MAX_BEATS = (MAX_FRAME_BYTES + 7) / 8;

    logic [63:0] data_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    logic [7:0] keep_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    logic last_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    logic user_mem [0:QUEUE_DEPTH-1][0:MAX_BEATS-1];
    logic [15:0] length_mem [0:QUEUE_DEPTH-1];
    logic [31:0] conv_mem [0:QUEUE_DEPTH-1];
    logic [31:0] sn_mem [0:QUEUE_DEPTH-1];
    logic [7:0] cmd_mem [0:QUEUE_DEPTH-1];
    integer beats_mem [0:QUEUE_DEPTH-1];
    integer sequence_mem [0:QUEUE_DEPTH-1];
    integer age_mem [0:QUEUE_DEPTH-1];
    logic [63:0] enqueue_cycle_mem [0:QUEUE_DEPTH-1];
    logic [63:0] ready_cycle_mem [0:QUEUE_DEPTH-1];

    logic [QUEUE_DEPTH-1:0] frame_valid;
    logic [QUEUE_DEPTH-1:0] frame_drop;
    logic [QUEUE_DEPTH-1:0] frame_duplicate;
    logic [QUEUE_DEPTH-1:0] frame_hold;
    integer write_ptr;
    integer write_beat;
    integer capture_bytes;
    integer capture_frame_len;
    logic [31:0] capture_conv;
    logic [31:0] capture_sn;
    logic [7:0] capture_cmd;
    integer push_ordinal;
    integer next_sequence;
    logic repro_drop_seen;
    longint unsigned cycle_counter;
    logic [31:0] lfsr;

    integer output_index;
    integer output_beat;
    logic output_active;
    logic output_copy;
    integer output_reorder_target;

    integer drop_pick;
    integer reorder_pick;
    integer reorder_hold_pick;
    integer normal_pick;

    wire logic source_transfer = s_valid && s_ready;
    wire logic sink_transfer = m_valid && m_ready;
    wire logic source_allow = lfsr[0] || lfsr[3] || lfsr[7];
    wire logic [7:0] ending_cmd = write_beat == 0 ? s_data[39:32] : capture_cmd;
    wire logic [31:0] ending_conv = write_beat == 0 ? s_data[31:0] : capture_conv;
    wire logic [31:0] ending_sn = write_beat == 1 ? s_data[63:32] : capture_sn;

    assign s_ready = !rst && source_allow && !frame_valid[write_ptr];
    assign m_data = data_mem[output_index][output_beat];
    assign m_keep = keep_mem[output_index][output_beat];
    assign m_valid = !rst && output_active;
    assign m_last = last_mem[output_index][output_beat];
    assign m_user = user_mem[output_index][output_beat];
    assign m_frame_len = length_mem[output_index];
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

    always_comb begin : select_next_frame
        integer i;
        integer j;
        drop_pick = -1;
        reorder_pick = -1;
        reorder_hold_pick = -1;
        normal_pick = -1;
        if (!output_active) begin
            for (i = 0; i < QUEUE_DEPTH; i = i + 1) begin
                if (frame_valid[i] && frame_drop[i] &&
                    cycle_counter >= ready_cycle_mem[i]) begin
                    if (drop_pick < 0) begin
                        drop_pick = i;
                    end else if (sequence_mem[i] < sequence_mem[drop_pick]) begin
                        drop_pick = i;
                    end
                end
            end
            if (drop_pick < 0) begin
                for (i = 0; i < QUEUE_DEPTH; i = i + 1) begin
                    if (frame_valid[i] && frame_hold[i] &&
                        cycle_counter >= ready_cycle_mem[i]) begin
                        for (j = 0; j < QUEUE_DEPTH; j = j + 1) begin
                            if (frame_valid[j] && !frame_hold[j] && !frame_drop[j] &&
                                conv_mem[j] == conv_mem[i] && sn_mem[j] != sn_mem[i] &&
                                sequence_mem[j] > sequence_mem[i] &&
                                cycle_counter >= ready_cycle_mem[j]) begin
                                if (reorder_pick < 0) begin
                                    reorder_pick = j;
                                    reorder_hold_pick = i;
                                end else if (sequence_mem[j] < sequence_mem[reorder_pick]) begin
                                    reorder_pick = j;
                                    reorder_hold_pick = i;
                                end
                            end
                        end
                    end
                end
            end
            if (drop_pick < 0 && reorder_pick < 0) begin
                for (i = 0; i < QUEUE_DEPTH; i = i + 1) begin
                    if (frame_valid[i] && !frame_hold[i] && !frame_drop[i] &&
                        cycle_counter >= ready_cycle_mem[i]) begin
                        if (normal_pick < 0) begin
                            normal_pick = i;
                        end else if (sequence_mem[i] < sequence_mem[normal_pick]) begin
                            normal_pick = i;
                        end
                    end
                end
            end
        end
    end

    always @(posedge clk) begin : channel_state
        integer i;
        integer picked;
        integer current_delay;
        if (rst) begin
            frame_valid <= 0;
            frame_drop <= 0;
            frame_duplicate <= 0;
            frame_hold <= 0;
            write_ptr <= 0;
            write_beat <= 0;
            capture_bytes <= 0;
            capture_frame_len <= 0;
            capture_conv <= 0;
            capture_sn <= 0;
            capture_cmd <= 0;
            push_ordinal <= 0;
            next_sequence <= 0;
            repro_drop_seen <= 1'b0;
            cycle_counter <= 0;
            lfsr <= SEED;
            output_index <= 0;
            output_beat <= 0;
            output_active <= 0;
            output_copy <= 0;
            output_reorder_target <= -1;
            drops <= 0;
            dups <= 0;
            reorders <= 0;
            source_backpressure <= 0;
            sink_backpressure <= 0;
            frames_in <= 0;
            frames_out <= 0;
            beats_in <= 0;
            beats_out <= 0;
            bytes_in <= 0;
            bytes_out <= 0;
            max_queue_occupancy <= 0;
            delay_sum_cycles <= 0;
            delayed_frames <= 0;
            max_delay_cycles <= 0;
        end else begin
            cycle_counter <= cycle_counter + 1'b1;
            lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
            if ($countones(frame_valid) > max_queue_occupancy) begin
                max_queue_occupancy <= $countones(frame_valid);
            end
            if (s_valid && !s_ready) begin
                source_backpressure <= source_backpressure + 1'b1;
            end
            if (m_valid && !m_ready) begin
                sink_backpressure <= sink_backpressure + 1'b1;
            end
            for (i = 0; i < QUEUE_DEPTH; i = i + 1) begin
                if (frame_valid[i]) begin
                    age_mem[i] <= age_mem[i] + 1;
                    if (frame_hold[i] && age_mem[i] >= HOLD_TIMEOUT_CYCLES) begin
                        frame_hold[i] <= 1'b0;
                    end
                end
            end

            if (source_transfer) begin
                data_mem[write_ptr][write_beat] <= s_data;
                keep_mem[write_ptr][write_beat] <= s_keep;
                last_mem[write_ptr][write_beat] <= s_last;
                user_mem[write_ptr][write_beat] <= s_user;
                beats_in <= beats_in + 1'b1;
                bytes_in <= bytes_in + keep_count(s_keep);
                if (s_user) begin
                    $fatal(1, "channel %0d source asserted tuser", CHANNEL_ID);
                end
                if ((s_keep & (s_keep + 1'b1)) != 0 || (!s_last && s_keep != 8'hff) ||
                    (s_last && s_keep == 0)) begin
                    $fatal(1, "channel %0d invalid source tkeep=%02x last=%0d",
                           CHANNEL_ID, s_keep, s_last);
                end
                if (write_beat == 0) begin
                    if (s_frame_len < 24 || s_frame_len > MAX_FRAME_BYTES) begin
                        $fatal(1, "channel %0d invalid source frame_len=%0d",
                               CHANNEL_ID, s_frame_len);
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
                    if ((write_beat == 0 ? keep_count(s_keep) :
                         capture_bytes + keep_count(s_keep)) !=
                        (write_beat == 0 ? s_frame_len : capture_frame_len)) begin
                        $fatal(1, "channel %0d frame length mismatch actual=%0d sideband=%0d",
                               CHANNEL_ID,
                               write_beat == 0 ? keep_count(s_keep) :
                               capture_bytes + keep_count(s_keep),
                               write_beat == 0 ? s_frame_len : capture_frame_len);
                    end
                    frame_valid[write_ptr] <= 1'b1;
                    if ($test$plusargs("DUPLEX_CREDIT_REPRO")) begin
                        frame_drop[write_ptr] <= ending_cmd == 81 && ending_sn == 5 &&
                                                 !repro_drop_seen;
                        if (ending_cmd == 81 && ending_sn == 5) begin
                            repro_drop_seen <= 1'b1;
                        end
                        frame_duplicate[write_ptr] <= 1'b0;
                        frame_hold[write_ptr] <= 1'b0;
                    end else begin
                        frame_drop[write_ptr] <= ending_cmd == 81 &&
                            (push_ordinal == 5 || push_ordinal == 21);
                        frame_duplicate[write_ptr] <= ending_cmd == 81 &&
                            (push_ordinal == 2 || push_ordinal == 13 || push_ordinal == 27);
                        frame_hold[write_ptr] <= ending_cmd == 81 &&
                            (push_ordinal == 7 || push_ordinal == 17 || push_ordinal == 29);
                    end
                    length_mem[write_ptr] <= write_beat == 0 ? s_frame_len : capture_frame_len;
                    conv_mem[write_ptr] <= ending_conv;
                    sn_mem[write_ptr] <= ending_sn;
                    cmd_mem[write_ptr] <= ending_cmd;
                    beats_mem[write_ptr] <= write_beat + 1;
                    sequence_mem[write_ptr] <= next_sequence;
                    age_mem[write_ptr] <= 0;
                    enqueue_cycle_mem[write_ptr] <= cycle_counter;
                    ready_cycle_mem[write_ptr] <= cycle_counter +
                        (lfsr[12:8] % (MAX_DELAY_CYCLES + 1));
                    next_sequence <= next_sequence + 1;
                    if (ending_cmd == 81) begin
                        push_ordinal <= push_ordinal + 1;
                    end
                    frames_in <= frames_in + 1'b1;
                    write_ptr <= write_ptr == QUEUE_DEPTH-1 ? 0 : write_ptr + 1;
                    write_beat <= 0;
                    capture_bytes <= 0;
                end else begin
                    write_beat <= write_beat + 1;
                    if (write_beat >= MAX_BEATS-1) begin
                        $fatal(1, "channel %0d oversized frame", CHANNEL_ID);
                    end
                end
            end

            if (sink_transfer) begin
                beats_out <= beats_out + 1'b1;
                bytes_out <= bytes_out + keep_count(m_keep);
                if (m_user) begin
                    $fatal(1, "channel %0d delivered tuser", CHANNEL_ID);
                end
                if (m_last) begin
                    frames_out <= frames_out + 1'b1;
                    if (frame_duplicate[output_index] && !output_copy) begin
                        output_copy <= 1'b1;
                        output_beat <= 0;
                    end else begin
                        if (frame_duplicate[output_index] && output_copy) begin
                            dups <= dups + 1'b1;
                            $display("DUPLEX_DUP channel=%0d conv=%08x sn=%0d",
                                     CHANNEL_ID, conv_mem[output_index], sn_mem[output_index]);
                        end
                        if (output_reorder_target >= 0) begin
                            frame_hold[output_reorder_target] <= 1'b0;
                            reorders <= reorders + 1'b1;
                            $display("DUPLEX_REORDER channel=%0d later_sn=%0d earlier_sn=%0d conv=%08x",
                                     CHANNEL_ID, sn_mem[output_index],
                                     sn_mem[output_reorder_target],
                                     conv_mem[output_index]);
                        end
                        frame_valid[output_index] <= 1'b0;
                        frame_drop[output_index] <= 1'b0;
                        frame_duplicate[output_index] <= 1'b0;
                        frame_hold[output_index] <= 1'b0;
                        output_active <= 1'b0;
                        output_copy <= 1'b0;
                        output_beat <= 0;
                        output_reorder_target <= -1;
                    end
                end else begin
                    output_beat <= output_beat + 1;
                end
            end

            if (!output_active) begin
                picked = -1;
                if (drop_pick >= 0) begin
                    drops <= drops + 1'b1;
                    $display("DUPLEX_DROP channel=%0d conv=%08x sn=%0d",
                             CHANNEL_ID, conv_mem[drop_pick], sn_mem[drop_pick]);
                    frame_valid[drop_pick] <= 1'b0;
                    frame_drop[drop_pick] <= 1'b0;
                    frame_duplicate[drop_pick] <= 1'b0;
                    frame_hold[drop_pick] <= 1'b0;
                end else begin
                    if (reorder_pick >= 0) begin
                        picked = reorder_pick;
                        output_reorder_target <= reorder_hold_pick;
                    end else if (normal_pick >= 0) begin
                        picked = normal_pick;
                        output_reorder_target <= -1;
                    end
                    if (picked >= 0) begin
                        output_index <= picked;
                        output_beat <= 0;
                        output_copy <= 1'b0;
                        output_active <= 1'b1;
                        current_delay = cycle_counter - enqueue_cycle_mem[picked];
                        delay_sum_cycles <= delay_sum_cycles + current_delay;
                        delayed_frames <= delayed_frames + 1'b1;
                        if (current_delay > max_delay_cycles) begin
                            max_delay_cycles <= current_delay;
                        end
                    end
                end
            end
        end
    end
endmodule

module kcp_stack_duplex_tb;
    localparam int unsigned N = 4;
    localparam int unsigned MSS = 1376;
    localparam int unsigned MTU = 1400;
    localparam int unsigned BANK_RAM_WORDS = 8 * (MSS / 8);
    localparam int unsigned MSG_ROUNDS = 6;
    localparam int unsigned STREAM_BASE = 5000;
    localparam logic [31:0] CONV_BASE = 32'h24354657;

    logic clk = 0;
    logic rst = 1;
    logic [31:0] current_ms = 0;
    integer ms_divider = 0;
    longint unsigned sim_cycles = 0;
    longint unsigned test_start_cycle = 0;
    always #5 clk = ~clk;

    logic [N-1:0] session_enable [0:1];
    wire logic [N-1:0] session_active [0:1];
    logic [N*32-1:0] cfg_conv [0:1];
    logic [N*16-1:0] cfg_snd_wnd [0:1];
    logic [N*16-1:0] cfg_rcv_wnd [0:1];
    logic [N-1:0] cfg_stream [0:1];
    logic [N-1:0] s_msg_valid [0:1];
    wire logic [N-1:0] s_msg_ready [0:1];
    logic [N*32-1:0] s_msg_length [0:1];
    logic [N*64-1:0] s_tx_axis_tdata [0:1];
    logic [N*8-1:0] s_tx_axis_tkeep [0:1];
    logic [N-1:0] s_tx_axis_tvalid [0:1];
    wire logic [N-1:0] s_tx_axis_tready [0:1];
    logic [N-1:0] s_tx_axis_tlast [0:1];
    wire logic [N-1:0] tx_msg_done [0:1];
    wire logic [N-1:0] m_msg_valid [0:1];
    logic [N-1:0] app_msg_allow [0:1];
    wire logic [N*32-1:0] m_msg_length [0:1];
    wire logic [N*8-1:0] m_msg_fragments [0:1];
    wire logic [N*64-1:0] m_rx_axis_tdata [0:1];
    wire logic [N*8-1:0] m_rx_axis_tkeep [0:1];
    wire logic [N-1:0] m_rx_axis_tvalid [0:1];
    logic [N-1:0] app_data_allow [0:1];
    wire logic [N-1:0] m_rx_axis_tlast [0:1];
    wire logic [N-1:0] rx_msg_done [0:1];
    wire logic [N*32-1:0] snd_una [0:1];
    wire logic [N*32-1:0] snd_nxt [0:1];
    wire logic [N*32-1:0] rcv_nxt [0:1];
    wire logic [N*16-1:0] rmt_wnd [0:1];
    wire logic [N*16-1:0] rcv_wnd [0:1];
    wire logic [N*32-1:0] inflight_count [0:1];
    wire logic [N*16-1:0] queued_count [0:1];
    wire logic [N*16-1:0] slot_count [0:1];
    wire logic [N-1:0] dead_link [0:1];
    wire logic [N-1:0] error_valid [0:1];
    wire logic [N*4-1:0] error_code [0:1];
    wire logic [N-1:0] error_sticky [0:1];
    wire logic [N-1:0] busy [0:1];
    wire logic [31:0] stat_unknown_session_count [0:1];
    wire logic [N-1:0] session_reconnect_ready [0:1];

    wire logic [63:0] stack_net_data [0:1];
    wire logic [7:0] stack_net_keep [0:1];
    wire logic stack_net_valid [0:1];
    wire logic stack_net_ready [0:1];
    wire logic stack_net_last [0:1];
    wire logic stack_net_user [0:1];
    wire logic [15:0] stack_net_frame_len [0:1];
    wire logic [63:0] peer_net_data [0:1];
    wire logic [7:0] peer_net_keep [0:1];
    wire logic peer_net_valid [0:1];
    wire logic peer_net_ready [0:1];
    wire logic peer_net_last [0:1];
    wire logic peer_net_user [0:1];
    wire logic [15:0] peer_net_frame_len [0:1];

    wire logic [31:0] ab_drops;
    wire logic [31:0] ab_dups;
    wire logic [31:0] ab_reorders;
    wire logic [31:0] ab_source_bp;
    wire logic [31:0] ab_sink_bp;
    wire logic [31:0] ab_frames_in;
    wire logic [31:0] ab_frames_out;
    wire logic [31:0] ab_beats_in;
    wire logic [31:0] ab_beats_out;
    wire logic [31:0] ab_bytes_in;
    wire logic [31:0] ab_bytes_out;
    wire logic [31:0] ab_max_queue;
    wire logic [31:0] ab_delay_sum;
    wire logic [31:0] ab_delayed_frames;
    wire logic [31:0] ab_max_delay;
    wire logic ab_idle;
    wire logic [31:0] ba_drops;
    wire logic [31:0] ba_dups;
    wire logic [31:0] ba_reorders;
    wire logic [31:0] ba_source_bp;
    wire logic [31:0] ba_sink_bp;
    wire logic [31:0] ba_frames_in;
    wire logic [31:0] ba_frames_out;
    wire logic [31:0] ba_beats_in;
    wire logic [31:0] ba_beats_out;
    wire logic [31:0] ba_bytes_in;
    wire logic [31:0] ba_bytes_out;
    wire logic [31:0] ba_max_queue;
    wire logic [31:0] ba_delay_sum;
    wire logic [31:0] ba_delayed_frames;
    wire logic [31:0] ba_max_delay;
    wire logic ba_idle;

    integer stream_rx_bytes [0:1][0:N-1];
    integer stream_rx_chunks [0:1][0:N-1];
    logic stream_tx_finished [0:1][0:N-1];
    integer msg_desc_count [0:1][0:N-1];
    integer msg_done_count [0:1][0:N-1];
    integer msg_tx_done_count [0:1][0:N-1];
    integer msg_data_bytes [0:1][0:N-1];
    integer msg_active_index [0:1][0:N-1];
    logic msg_active [0:1][0:N-1];
    logic msg_tx_finished [0:1][0:N-1];
    integer app_backpressure [0:1][0:N-1];
    integer push_frames [0:1][0:N-1];
    integer ack_frames [0:1][0:N-1];
    logic net_in_frame [0:1];
    integer net_session [0:1];
    logic [7:0] net_cmd [0:1];
    logic [31:0] app_lfsr [0:1];
    logic app_backpressure_enable = 1'b1;

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(4), .RCV_SLOTS(8), .SND_SLOTS(8),
        .RX_POOL_SLOTS(32), .TX_POOL_SLOTS(16), .MTU(MTU), .MSS(MSS)
    ) stack_a (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .session_enable(session_enable[0]), .session_active(session_active[0]),
        .session_reconnect_valid({N{1'b0}}),
        .session_reconnect_ready(session_reconnect_ready[0]),
        .cfg_reconnect_mode({N{1'b0}}), .cfg_conv(cfg_conv[0]),
        .cfg_snd_wnd(cfg_snd_wnd[0]), .cfg_rcv_wnd(cfg_rcv_wnd[0]),
        .cfg_stream(cfg_stream[0]),
        .cfg_rcv_nxt_valid({N{1'b0}}), .cfg_rcv_nxt({N*32{1'b0}}),
        .cfg_nocwnd(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0),
        .s_msg_valid(s_msg_valid[0]), .s_msg_ready(s_msg_ready[0]),
        .s_msg_length(s_msg_length[0]),
        .s_tx_axis_tdata(s_tx_axis_tdata[0]), .s_tx_axis_tkeep(s_tx_axis_tkeep[0]),
        .s_tx_axis_tvalid(s_tx_axis_tvalid[0]), .s_tx_axis_tready(s_tx_axis_tready[0]),
        .s_tx_axis_tlast(s_tx_axis_tlast[0]), .tx_msg_done(tx_msg_done[0]),
        .m_msg_valid(m_msg_valid[0]), .m_msg_ready(app_msg_allow[0]),
        .m_msg_length(m_msg_length[0]), .m_msg_fragments(m_msg_fragments[0]),
        .m_rx_axis_tdata(m_rx_axis_tdata[0]), .m_rx_axis_tkeep(m_rx_axis_tkeep[0]),
        .m_rx_axis_tvalid(m_rx_axis_tvalid[0]), .m_rx_axis_tready(app_data_allow[0]),
        .m_rx_axis_tlast(m_rx_axis_tlast[0]), .rx_msg_done(rx_msg_done[0]),
        .s_udp_axis_tdata(peer_net_data[0]), .s_udp_axis_tkeep(peer_net_keep[0]),
        .s_udp_axis_tvalid(peer_net_valid[0]), .s_udp_axis_tready(peer_net_ready[0]),
        .s_udp_axis_tlast(peer_net_last[0]), .s_udp_axis_tuser(peer_net_user[0]),
        .m_udp_axis_tdata(stack_net_data[0]), .m_udp_axis_tkeep(stack_net_keep[0]),
        .m_udp_axis_tvalid(stack_net_valid[0]), .m_udp_axis_tready(stack_net_ready[0]),
        .m_udp_axis_tlast(stack_net_last[0]), .m_udp_axis_tuser(stack_net_user[0]),
        .m_udp_axis_frame_len(stack_net_frame_len[0]),
        .snd_una(snd_una[0]), .snd_nxt(snd_nxt[0]), .rcv_nxt(rcv_nxt[0]),
        .rmt_wnd(rmt_wnd[0]), .rcv_wnd(rcv_wnd[0]),
        .inflight_count(inflight_count[0]), .queued_count(queued_count[0]),
        .slot_count(slot_count[0]), .dead_link(dead_link[0]),
        .error_valid(error_valid[0]), .error_code(error_code[0]),
        .error_sticky(error_sticky[0]), .busy(busy[0]),
        .stat_unknown_session_count(stat_unknown_session_count[0])
    );

    kcp_stack #(
        .NUM_SESSIONS(N), .NUM_BANKS(4), .RCV_SLOTS(8), .SND_SLOTS(8),
        .RX_POOL_SLOTS(32), .TX_POOL_SLOTS(16), .MTU(MTU), .MSS(MSS)
    ) stack_b (
        .clk(clk), .rst(rst), .current_ms(current_ms),
        .session_enable(session_enable[1]), .session_active(session_active[1]),
        .session_reconnect_valid({N{1'b0}}),
        .session_reconnect_ready(session_reconnect_ready[1]),
        .cfg_reconnect_mode({N{1'b0}}), .cfg_conv(cfg_conv[1]),
        .cfg_snd_wnd(cfg_snd_wnd[1]), .cfg_rcv_wnd(cfg_rcv_wnd[1]),
        .cfg_stream(cfg_stream[1]),
        .cfg_rcv_nxt_valid({N{1'b0}}), .cfg_rcv_nxt({N*32{1'b0}}),
        .cfg_nocwnd(1'b1), .cfg_nodelay(2'd1), .cfg_fastresend(32'd2),
        .cfg_fastlimit(32'd5), .cfg_dead_link(32'd20), .cfg_interval_ms(32'd10),
        .cfg_min_rto_ms(32'd30), .cfg_keepalive_interval_ms(32'd0),
        .cfg_keepalive_timeout_ms(32'd0),
        .s_msg_valid(s_msg_valid[1]), .s_msg_ready(s_msg_ready[1]),
        .s_msg_length(s_msg_length[1]),
        .s_tx_axis_tdata(s_tx_axis_tdata[1]), .s_tx_axis_tkeep(s_tx_axis_tkeep[1]),
        .s_tx_axis_tvalid(s_tx_axis_tvalid[1]), .s_tx_axis_tready(s_tx_axis_tready[1]),
        .s_tx_axis_tlast(s_tx_axis_tlast[1]), .tx_msg_done(tx_msg_done[1]),
        .m_msg_valid(m_msg_valid[1]), .m_msg_ready(app_msg_allow[1]),
        .m_msg_length(m_msg_length[1]), .m_msg_fragments(m_msg_fragments[1]),
        .m_rx_axis_tdata(m_rx_axis_tdata[1]), .m_rx_axis_tkeep(m_rx_axis_tkeep[1]),
        .m_rx_axis_tvalid(m_rx_axis_tvalid[1]), .m_rx_axis_tready(app_data_allow[1]),
        .m_rx_axis_tlast(m_rx_axis_tlast[1]), .rx_msg_done(rx_msg_done[1]),
        .s_udp_axis_tdata(peer_net_data[1]), .s_udp_axis_tkeep(peer_net_keep[1]),
        .s_udp_axis_tvalid(peer_net_valid[1]), .s_udp_axis_tready(peer_net_ready[1]),
        .s_udp_axis_tlast(peer_net_last[1]), .s_udp_axis_tuser(peer_net_user[1]),
        .m_udp_axis_tdata(stack_net_data[1]), .m_udp_axis_tkeep(stack_net_keep[1]),
        .m_udp_axis_tvalid(stack_net_valid[1]), .m_udp_axis_tready(stack_net_ready[1]),
        .m_udp_axis_tlast(stack_net_last[1]), .m_udp_axis_tuser(stack_net_user[1]),
        .m_udp_axis_frame_len(stack_net_frame_len[1]),
        .snd_una(snd_una[1]), .snd_nxt(snd_nxt[1]), .rcv_nxt(rcv_nxt[1]),
        .rmt_wnd(rmt_wnd[1]), .rcv_wnd(rcv_wnd[1]),
        .inflight_count(inflight_count[1]), .queued_count(queued_count[1]),
        .slot_count(slot_count[1]), .dead_link(dead_link[1]),
        .error_valid(error_valid[1]), .error_code(error_code[1]),
        .error_sticky(error_sticky[1]), .busy(busy[1]),
        .stat_unknown_session_count(stat_unknown_session_count[1])
    );

    kcp_duplex_network_channel #(
        .CHANNEL_ID(0), .SEED(32'h13579bdf), .MAX_FRAME_BYTES(MTU)
    ) channel_ab (
        .clk(clk), .rst(rst),
        .s_data(stack_net_data[0]), .s_keep(stack_net_keep[0]),
        .s_valid(stack_net_valid[0]), .s_ready(stack_net_ready[0]),
        .s_last(stack_net_last[0]), .s_user(stack_net_user[0]),
        .s_frame_len(stack_net_frame_len[0]),
        .m_data(peer_net_data[1]), .m_keep(peer_net_keep[1]),
        .m_valid(peer_net_valid[1]), .m_ready(peer_net_ready[1]),
        .m_last(peer_net_last[1]), .m_user(peer_net_user[1]),
        .m_frame_len(peer_net_frame_len[1]), .idle(ab_idle),
        .drops(ab_drops), .dups(ab_dups), .reorders(ab_reorders),
        .source_backpressure(ab_source_bp), .sink_backpressure(ab_sink_bp),
        .frames_in(ab_frames_in), .frames_out(ab_frames_out),
        .beats_in(ab_beats_in), .beats_out(ab_beats_out),
        .bytes_in(ab_bytes_in), .bytes_out(ab_bytes_out),
        .max_queue_occupancy(ab_max_queue), .delay_sum_cycles(ab_delay_sum),
        .delayed_frames(ab_delayed_frames), .max_delay_cycles(ab_max_delay)
    );

    kcp_duplex_network_channel #(
        .CHANNEL_ID(1), .SEED(32'h2468ace1), .MAX_FRAME_BYTES(MTU)
    ) channel_ba (
        .clk(clk), .rst(rst),
        .s_data(stack_net_data[1]), .s_keep(stack_net_keep[1]),
        .s_valid(stack_net_valid[1]), .s_ready(stack_net_ready[1]),
        .s_last(stack_net_last[1]), .s_user(stack_net_user[1]),
        .s_frame_len(stack_net_frame_len[1]),
        .m_data(peer_net_data[0]), .m_keep(peer_net_keep[0]),
        .m_valid(peer_net_valid[0]), .m_ready(peer_net_ready[0]),
        .m_last(peer_net_last[0]), .m_user(peer_net_user[0]),
        .m_frame_len(peer_net_frame_len[0]), .idle(ba_idle),
        .drops(ba_drops), .dups(ba_dups), .reorders(ba_reorders),
        .source_backpressure(ba_source_bp), .sink_backpressure(ba_sink_bp),
        .frames_in(ba_frames_in), .frames_out(ba_frames_out),
        .beats_in(ba_beats_in), .beats_out(ba_beats_out),
        .bytes_in(ba_bytes_in), .bytes_out(ba_bytes_out),
        .max_queue_occupancy(ba_max_queue), .delay_sum_cycles(ba_delay_sum),
        .delayed_frames(ba_delayed_frames), .max_delay_cycles(ba_max_delay)
    );

`ifdef KCP_ENABLE_SVA
    generate
        for (genvar side = 0; side < 2; side = side + 1) begin : g_network_sva
            kcp_axis_sva #(.USER_EN(1'b1), .FRAME_LEN_EN(1'b1)) stack_tx_sva (
                .clk(clk), .rst(rst), .data(stack_net_data[side]),
                .keep(stack_net_keep[side]), .valid(stack_net_valid[side]),
                .ready(stack_net_ready[side]), .last(stack_net_last[side]),
                .user(stack_net_user[side]), .frame_len(stack_net_frame_len[side])
            );
            kcp_axis_sva #(.USER_EN(1'b1), .FRAME_LEN_EN(1'b1)) stack_rx_sva (
                .clk(clk), .rst(rst), .data(peer_net_data[side]),
                .keep(peer_net_keep[side]), .valid(peer_net_valid[side]),
                .ready(peer_net_ready[side]), .last(peer_net_last[side]),
                .user(peer_net_user[side]), .frame_len(peer_net_frame_len[side])
            );
        end
    endgenerate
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

    function automatic integer stream_length(input integer source_side, input integer session);
        begin
            stream_length = STREAM_BASE + session * 1000 + source_side * 313;
        end
    endfunction

    function automatic integer message_length(
        input integer source_side,
        input integer session,
        input integer message
    );
        begin
            if (session == 2) begin
                case (message)
                    0: message_length = 0;
                    1: message_length = 1;
                    2: message_length = MSS-1;
                    3: message_length = MSS;
                    4: message_length = MSS+1;
                    default: message_length = 2*MSS+17;
                endcase
            end else begin
                case (message)
                    0: message_length = 8;
                    1: message_length = 9;
                    2: message_length = MSS+3;
                    3: message_length = 2*MSS;
                    4: message_length = 2*MSS+1;
                    default: message_length = 333;
                endcase
            end
            if (source_side == 1 && message == 5) begin
                message_length = message_length + 7;
            end
        end
    endfunction

    function automatic integer expected_fragments(input integer length);
        begin
            expected_fragments = length == 0 ? 1 : (length + MSS - 1) / MSS;
        end
    endfunction

    function automatic logic [7:0] stream_pattern(
        input integer source_side,
        input integer session,
        input integer index
    );
        begin
            stream_pattern = index * 8'h1d + session * 8'h37 + source_side * 8'h91 +
                             (index >> 8) * 8'h0b;
        end
    endfunction

    function automatic logic [7:0] message_pattern(
        input integer source_side,
        input integer session,
        input integer message,
        input integer index
    );
        begin
            message_pattern = index * 8'h2b + session * 8'h49 + message * 8'h65 +
                              source_side * 8'ha3 + (index >> 8) * 8'h13;
        end
    endfunction

    function automatic integer all_app_done();
        integer side;
        integer session;
        begin
            all_app_done = 1;
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    if (session < 2) begin
                        if (!stream_tx_finished[side][session] ||
                            stream_rx_bytes[side][session] != stream_length(1-side, session)) begin
                            all_app_done = 0;
                        end
                    end else begin
                        if (!msg_tx_finished[side][session] ||
                            msg_tx_done_count[side][session] != MSG_ROUNDS ||
                            msg_desc_count[side][session] != MSG_ROUNDS ||
                            msg_done_count[side][session] != MSG_ROUNDS ||
                            msg_active[side][session]) begin
                            all_app_done = 0;
                        end
                    end
                end
            end
        end
    endfunction

    function automatic integer all_acked();
        integer side;
        integer session;
        begin
            all_acked = 1;
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    if (snd_una[side][session*32 +: 32] != snd_nxt[side][session*32 +: 32] ||
                        inflight_count[side][session*32 +: 32] != 0) begin
                        all_acked = 0;
                    end
                end
            end
        end
    endfunction

    function automatic integer all_quiet();
        integer side;
        integer session;
        begin
            all_quiet = all_acked() && ab_idle && ba_idle &&
                stack_a.g_dynamic_ram.rx_pool.pool_used == 0 &&
                stack_a.g_dynamic_ram.tx_pool.pool_used == 0 &&
                stack_b.g_dynamic_ram.rx_pool.pool_used == 0 &&
                stack_b.g_dynamic_ram.tx_pool.pool_used == 0;
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    if (queued_count[side][session*16 +: 16] != 0 ||
                        slot_count[side][session*16 +: 16] != 0 || busy[side][session]) begin
                        all_quiet = 0;
                    end
                end
            end
        end
    endfunction

    function automatic integer total_application_bytes();
        integer side;
        integer session;
        integer message;
        begin
            total_application_bytes = 0;
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < 2; session = session + 1) begin
                    total_application_bytes = total_application_bytes + stream_length(side, session);
                end
                for (session = 2; session < N; session = session + 1) begin
                    for (message = 0; message < MSG_ROUNDS; message = message + 1) begin
                        total_application_bytes = total_application_bytes +
                                                  message_length(side, session, message);
                    end
                end
            end
        end
    endfunction

    task automatic drive_stream_beat(
        input integer side,
        input integer session,
        input integer base_index,
        input integer valid_bytes,
        input logic last
    );
        integer lane;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            beat = 0;
            keep = 0;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                if (lane < valid_bytes) begin
                    beat[lane*8 +: 8] = stream_pattern(side, session, base_index + lane);
                    keep[lane] = 1'b1;
                end
            end
            @(negedge clk);
            s_tx_axis_tdata[side][session*64 +: 64] = beat;
            s_tx_axis_tkeep[side][session*8 +: 8] = keep;
            s_tx_axis_tlast[side][session] = last;
            s_tx_axis_tvalid[side][session] = 1'b1;
            do begin
                @(posedge clk);
            end while (!s_tx_axis_tready[side][session]);
            @(negedge clk);
            s_tx_axis_tvalid[side][session] = 1'b0;
            s_tx_axis_tkeep[side][session*8 +: 8] = 0;
            s_tx_axis_tlast[side][session] = 1'b0;
        end
    endtask

    task automatic send_stream(input integer side, input integer session);
        integer length;
        integer offset;
        integer chunk_offset;
        integer chunk_length;
        integer block_index;
        integer beat_bytes;
        begin
            length = stream_length(side, session);
            offset = 0;
            block_index = 0;
            while (offset < length) begin
                if ((block_index & 1) == 0) begin
                    chunk_length = 2*MSS + 17 + session*29 + side*31;
                end else begin
                    chunk_length = 997 + session*71 + side*43;
                end
                if (chunk_length > length-offset) begin
                    chunk_length = length-offset;
                end
                for (chunk_offset = 0; chunk_offset < chunk_length;
                     chunk_offset = chunk_offset + 8) begin
                    beat_bytes = chunk_length-chunk_offset >= 8 ? 8 : chunk_length-chunk_offset;
                    drive_stream_beat(side, session, offset+chunk_offset, beat_bytes,
                                      chunk_offset+8 >= chunk_length);
                end
                offset = offset + chunk_length;
                block_index = block_index + 1;
            end
            stream_tx_finished[side][session] = 1'b1;
        end
    endtask

    task automatic send_message(
        input integer side,
        input integer session,
        input integer message
    );
        integer length;
        integer offset;
        integer lane;
        integer beat_bytes;
        logic [63:0] beat;
        logic [7:0] keep;
        begin
            length = message_length(side, session, message);
            @(negedge clk);
            s_msg_length[side][session*32 +: 32] = length;
            s_msg_valid[side][session] = 1'b1;
            do begin
                @(posedge clk);
            end while (!s_msg_ready[side][session]);
            @(negedge clk);
            s_msg_valid[side][session] = 1'b0;
            s_msg_length[side][session*32 +: 32] = 0;
            for (offset = 0; offset < length; offset = offset + 8) begin
                beat = 0;
                keep = 0;
                beat_bytes = length-offset >= 8 ? 8 : length-offset;
                for (lane = 0; lane < 8; lane = lane + 1) begin
                    if (lane < beat_bytes) begin
                        beat[lane*8 +: 8] = message_pattern(side, session, message, offset+lane);
                        keep[lane] = 1'b1;
                    end
                end
                s_tx_axis_tdata[side][session*64 +: 64] = beat;
                s_tx_axis_tkeep[side][session*8 +: 8] = keep;
                s_tx_axis_tlast[side][session] = offset+8 >= length;
                s_tx_axis_tvalid[side][session] = 1'b1;
                do begin
                    @(posedge clk);
                end while (!s_tx_axis_tready[side][session]);
                @(negedge clk);
                s_tx_axis_tvalid[side][session] = 1'b0;
                s_tx_axis_tkeep[side][session*8 +: 8] = 0;
                s_tx_axis_tlast[side][session] = 1'b0;
            end
        end
    endtask

    task automatic send_message_sequence(input integer side, input integer session);
        integer message;
        begin
            for (message = 0; message < MSG_ROUNDS; message = message + 1) begin
                send_message(side, session, message);
            end
            msg_tx_finished[side][session] = 1'b1;
        end
    endtask

    always_ff @(posedge clk) begin
        if (rst) begin
            current_ms <= 0;
            ms_divider <= 0;
            sim_cycles <= 0;
        end else begin
            sim_cycles <= sim_cycles + 1'b1;
            if (ms_divider == 9) begin
                current_ms <= current_ms + 1'b1;
                ms_divider <= 0;
            end else begin
                ms_divider <= ms_divider + 1;
            end
        end
    end

    always @(posedge clk) begin : application_backpressure
        integer side;
        integer session;
        if (rst) begin
            app_lfsr[0] <= 32'h4d595df4;
            app_lfsr[1] <= 32'h6c8e9cf5;
            for (side = 0; side < 2; side = side + 1) begin
                app_msg_allow[side] <= {N{1'b1}};
                app_data_allow[side] <= {N{1'b1}};
            end
        end else begin
            for (side = 0; side < 2; side = side + 1) begin
                app_lfsr[side] <= {app_lfsr[side][30:0],
                    app_lfsr[side][31] ^ app_lfsr[side][21] ^
                    app_lfsr[side][1] ^ app_lfsr[side][0]};
                for (session = 0; session < N; session = session + 1) begin
                    if (app_backpressure_enable) begin
                        app_msg_allow[side][session] <= app_lfsr[side][session+2] ||
                                                         app_lfsr[side][session+9];
                        app_data_allow[side][session] <= app_lfsr[side][session+4] ||
                                                          app_lfsr[side][session+13];
                    end else begin
                        app_msg_allow[side][session] <= 1'b1;
                        app_data_allow[side][session] <= 1'b1;
                    end
                end
            end
        end
    end

    always @(posedge clk) begin : application_checker
        integer side;
        integer session;
        integer lane;
        integer count;
        integer source_side;
        integer expected_length;
        integer active_message;
        logic [7:0] expected_byte;
        if (rst) begin
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    stream_rx_bytes[side][session] = 0;
                    stream_rx_chunks[side][session] = 0;
                    stream_tx_finished[side][session] = 1'b0;
                    msg_desc_count[side][session] = 0;
                    msg_done_count[side][session] = 0;
                    msg_tx_done_count[side][session] = 0;
                    msg_data_bytes[side][session] = 0;
                    msg_active_index[side][session] = -1;
                    msg_active[side][session] = 1'b0;
                    msg_tx_finished[side][session] = 1'b0;
                    app_backpressure[side][session] = 0;
                end
            end
        end else begin
            for (side = 0; side < 2; side = side + 1) begin
                source_side = 1-side;
                for (session = 0; session < N; session = session + 1) begin
                    if (m_msg_valid[side][session] && !app_msg_allow[side][session]) begin
                        app_backpressure[side][session] = app_backpressure[side][session] + 1;
                    end
                    if (m_rx_axis_tvalid[side][session] && !app_data_allow[side][session]) begin
                        app_backpressure[side][session] = app_backpressure[side][session] + 1;
                    end
                    if (rx_msg_done[side][session]) begin
                        if (session < 2 || !msg_active[side][session]) begin
                            $fatal(1, "side %0d session %0d unexpected rx_msg_done", side, session);
                        end
                        active_message = msg_active_index[side][session];
                        expected_length = message_length(source_side, session, active_message);
                        if (msg_data_bytes[side][session] != expected_length) begin
                            $fatal(1, "side %0d session %0d message %0d done at %0d/%0d bytes",
                                   side, session, active_message,
                                   msg_data_bytes[side][session], expected_length);
                        end
                        msg_active[side][session] = 1'b0;
                        msg_active_index[side][session] = -1;
                        msg_done_count[side][session] = msg_done_count[side][session] + 1;
                    end
                    if (m_msg_valid[side][session] && app_msg_allow[side][session]) begin
                        if (session < 2) begin
                            $fatal(1, "side %0d stream session %0d emitted message descriptor",
                                   side, session);
                        end
                        if (msg_active[side][session] ||
                            msg_desc_count[side][session] >= MSG_ROUNDS) begin
                            $fatal(1, "side %0d session %0d unexpected/extra message descriptor",
                                   side, session);
                        end
                        active_message = msg_desc_count[side][session];
                        expected_length = message_length(source_side, session, active_message);
                        if (m_msg_length[side][session*32 +: 32] != expected_length ||
                            m_msg_fragments[side][session*8 +: 8] !=
                            expected_fragments(expected_length)) begin
                            $fatal(1, "side %0d session %0d message %0d length/frg=%0d/%0d expected=%0d/%0d",
                                   side, session, active_message,
                                   m_msg_length[side][session*32 +: 32],
                                   m_msg_fragments[side][session*8 +: 8], expected_length,
                                   expected_fragments(expected_length));
                        end
                        msg_active[side][session] = 1'b1;
                        msg_active_index[side][session] = active_message;
                        msg_data_bytes[side][session] = 0;
                        msg_desc_count[side][session] = msg_desc_count[side][session] + 1;
                    end
                    if (m_rx_axis_tvalid[side][session] && app_data_allow[side][session]) begin
                        count = keep_count(m_rx_axis_tkeep[side][session*8 +: 8]);
                        if ((m_rx_axis_tkeep[side][session*8 +: 8] &
                            (m_rx_axis_tkeep[side][session*8 +: 8] + 1'b1)) != 0 ||
                            (!m_rx_axis_tlast[side][session] &&
                             m_rx_axis_tkeep[side][session*8 +: 8] != 8'hff) || count == 0) begin
                            $fatal(1, "side %0d session %0d invalid application tkeep=%02x last=%0d",
                                   side, session, m_rx_axis_tkeep[side][session*8 +: 8],
                                   m_rx_axis_tlast[side][session]);
                        end
                        if (session < 2) begin
                            if (stream_rx_bytes[side][session] + count >
                                stream_length(source_side, session)) begin
                                $fatal(1, "side %0d session %0d duplicate/extra stream bytes",
                                       side, session);
                            end
                            for (lane = 0; lane < 8; lane = lane + 1) begin
                                if (m_rx_axis_tkeep[side][session*8+lane]) begin
                                    expected_byte = stream_pattern(source_side, session,
                                        stream_rx_bytes[side][session] + lane);
                                    if (m_rx_axis_tdata[side][session*64+lane*8 +: 8] !==
                                        expected_byte) begin
                                        $fatal(1, "side %0d stream session %0d byte %0d mismatch %02x != %02x",
                                               side, session, stream_rx_bytes[side][session]+lane,
                                               m_rx_axis_tdata[side][session*64+lane*8 +: 8],
                                               expected_byte);
                                    end
                                end
                            end
                            stream_rx_bytes[side][session] = stream_rx_bytes[side][session] + count;
                            if (m_rx_axis_tlast[side][session]) begin
                                stream_rx_chunks[side][session] =
                                    stream_rx_chunks[side][session] + 1;
                            end
                        end else begin
                            if (!msg_active[side][session]) begin
                                $fatal(1, "side %0d session %0d data without message descriptor",
                                       side, session);
                            end
                            active_message = msg_active_index[side][session];
                            expected_length = message_length(source_side, session, active_message);
                            if (msg_data_bytes[side][session] + count > expected_length) begin
                                $fatal(1, "side %0d session %0d duplicate/extra message bytes",
                                       side, session);
                            end
                            for (lane = 0; lane < 8; lane = lane + 1) begin
                                if (m_rx_axis_tkeep[side][session*8+lane]) begin
                                    expected_byte = message_pattern(source_side, session,
                                        active_message, msg_data_bytes[side][session] + lane);
                                    if (m_rx_axis_tdata[side][session*64+lane*8 +: 8] !==
                                        expected_byte) begin
                                        $fatal(1, "side %0d session %0d message %0d byte %0d mismatch %02x != %02x",
                                               side, session, active_message,
                                               msg_data_bytes[side][session]+lane,
                                               m_rx_axis_tdata[side][session*64+lane*8 +: 8],
                                               expected_byte);
                                    end
                                end
                            end
                            msg_data_bytes[side][session] = msg_data_bytes[side][session] + count;
                            if (m_rx_axis_tlast[side][session] !=
                                (msg_data_bytes[side][session] == expected_length)) begin
                                $fatal(1, "side %0d session %0d message %0d tlast/length mismatch",
                                       side, session, active_message);
                            end
                        end
                    end
                    if (tx_msg_done[side][session]) begin
                        if (session < 2) begin
                            $fatal(1, "side %0d stream session %0d asserted tx_msg_done",
                                   side, session);
                        end
                        msg_tx_done_count[side][session] = msg_tx_done_count[side][session] + 1;
                        if (msg_tx_done_count[side][session] > MSG_ROUNDS) begin
                            $fatal(1, "side %0d session %0d extra tx_msg_done", side, session);
                        end
                    end
                    if (error_valid[side][session] || error_sticky[side][session]) begin
                        $fatal(1, "side %0d session %0d error code %0d",
                               side, session, error_code[side][session*4 +: 4]);
                    end
                    if (dead_link[side][session]) begin
                        $fatal(1, "side %0d session %0d dead_link", side, session);
                    end
                end
            end
        end
    end

    always @(posedge clk) begin : network_frame_counter
        integer side;
        integer session;
        logic [7:0] ending_cmd;
        if (rst) begin
            for (side = 0; side < 2; side = side + 1) begin
                net_in_frame[side] <= 1'b0;
                net_session[side] <= 0;
                net_cmd[side] <= 0;
                for (session = 0; session < N; session = session + 1) begin
                    push_frames[side][session] <= 0;
                    ack_frames[side][session] <= 0;
                end
            end
        end else begin
            for (side = 0; side < 2; side = side + 1) begin
                if (stack_net_valid[side] && stack_net_ready[side]) begin
                    if (!net_in_frame[side]) begin
                        session = stack_net_data[side][31:0] - CONV_BASE;
                        if (session < 0 || session >= N) begin
                            $fatal(1, "side %0d emitted invalid conv=%08x",
                                   side, stack_net_data[side][31:0]);
                        end
                        net_session[side] <= session;
                        net_cmd[side] <= stack_net_data[side][39:32];
                        net_in_frame[side] <= !stack_net_last[side];
                    end else if (stack_net_last[side]) begin
                        net_in_frame[side] <= 1'b0;
                    end
                    ending_cmd = net_in_frame[side] ? net_cmd[side] :
                                                   stack_net_data[side][39:32];
                    if (stack_net_last[side]) begin
                        session = net_in_frame[side] ? net_session[side] :
                                                       stack_net_data[side][31:0] - CONV_BASE;
                        if (ending_cmd == 81) begin
                            push_frames[side][session] <= push_frames[side][session] + 1;
                        end else if (ending_cmd == 82) begin
                            ack_frames[side][session] <= ack_frames[side][session] + 1;
                        end
                    end
                end
            end
        end
    end

    generate
        for (genvar bank = 0; bank < 4; bank = bank + 1) begin : g_ram_init
            for (genvar sub_bank = 0; sub_bank < 4; sub_bank = sub_bank + 1) begin : g_rx_sub_bank_init
                initial begin : initialize_ram
                    integer word;
                    for (word = 0; word < $size(stack_a.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack_a.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                        stack_b.g_dynamic_ram.rx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
            for (genvar sub_bank = 0; sub_bank < 4; sub_bank = sub_bank + 1) begin : g_tx_sub_bank_init
                initial begin : initialize_ram
                    integer word;
                    for (word = 0; word < $size(stack_a.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem); word = word + 1) begin
                        stack_a.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                        stack_b.g_dynamic_ram.tx_pool.g_bank[bank].g_sub_bank[sub_bank].ram.payload_mem[word] = 0;
                    end
                end
            end
        end
    endgenerate

    initial begin : test_sequence
        integer side;
        integer session;
        integer timeout;
        integer app_bytes;
        integer elapsed_cycles;
        integer slot;
        integer credit_repro;
        integer stuck_cycles;
        credit_repro = $test$plusargs("DUPLEX_CREDIT_REPRO");
        for (side = 0; side < 2; side = side + 1) begin
            session_enable[side] = 0;
            cfg_stream[side] = 4'b0011;
            s_msg_valid[side] = 0;
            s_msg_length[side] = 0;
            s_tx_axis_tdata[side] = 0;
            s_tx_axis_tkeep[side] = 0;
            s_tx_axis_tvalid[side] = 0;
            s_tx_axis_tlast[side] = 0;
            for (session = 0; session < N; session = session + 1) begin
                cfg_conv[side][session*32 +: 32] = CONV_BASE + session;
                cfg_snd_wnd[side][session*16 +: 16] = 4;
                cfg_rcv_wnd[side][session*16 +: 16] = 4;
            end
        end
        if (credit_repro) begin
            cfg_snd_wnd[1][2*16 +: 16] = 4;
            app_backpressure_enable = 1'b0;
        end
        repeat (8) @(posedge clk);
        @(negedge clk);
        rst = 0;
        repeat (2) @(posedge clk);
        session_enable[0] = {N{1'b1}};
        session_enable[1] = {N{1'b1}};
        repeat (5) @(posedge clk);
        if (session_active[0] != {N{1'b1}} || session_active[1] != {N{1'b1}}) begin
            $fatal(1, "not all duplex sessions became active");
        end
        if (credit_repro) begin
            send_message_sequence(1, 2);
            stuck_cycles = 0;
            for (timeout = 0;
                 timeout < 300000 &&
                 !(msg_desc_count[0][2] == MSG_ROUNDS &&
                   msg_done_count[0][2] == MSG_ROUNDS &&
                   msg_tx_done_count[1][2] == MSG_ROUNDS && all_quiet());
                 timeout = timeout + 1) begin
                @(posedge clk);
                if (stack_a.g_dynamic_ram.rx_pool.used_count[2] == 2*cfg_rcv_wnd[0][2*16 +: 16] &&
                    stack_a.g_session[2].u_session.rx.reorder.m_payload_write &&
                    !stack_a.g_session[2].u_session.rx.reorder.m_payload_write_ready &&
                    channel_ba.output_active &&
                    channel_ba.sn_mem[channel_ba.output_index] == 5) begin
                    stuck_cycles = stuck_cycles + 1;
                    if (stuck_cycles >= 64) begin
                        $fatal(1, "RX credit recovery stalled for 64 cycles at SN 5");
                    end
                end else begin
                    stuck_cycles = 0;
                end
            end
            if (msg_desc_count[0][2] != MSG_ROUNDS ||
                msg_done_count[0][2] != MSG_ROUNDS ||
                msg_tx_done_count[1][2] != MSG_ROUNDS || !all_quiet()) begin
                for (side = 0; side < 2; side = side + 1) begin
                    for (session = 0; session < N; session = session + 1) begin
                        $display("CREDIT_QUIET_DBG side=%0d session=%0d snd=%0d/%0d rcv=%0d busy=%0d q=%0d slots=%0d",
                                 side, session, snd_una[side][session*32 +: 32],
                                 snd_nxt[side][session*32 +: 32], rcv_nxt[side][session*32 +: 32],
                                 busy[side][session], queued_count[side][session*16 +: 16],
                                 slot_count[side][session*16 +: 16]);
                    end
                end
                $fatal(1, "RX credit recovery timed out desc=%0d done=%0d tx_done=%0d quiet=%0d",
                       msg_desc_count[0][2], msg_done_count[0][2],
                       msg_tx_done_count[1][2], all_quiet());
            end
            if (ba_drops != 1) begin
                $fatal(1, "RX credit recovery did not exercise exactly one SN 5 drop");
            end
            $display("DUPLEX_CREDIT_RECOVERY used=%0d credit=%0d logical_slots=%0d queued=%0d pending=%0d snd_una=%0d snd_nxt=%0d drops=%0d",
                     stack_a.g_dynamic_ram.rx_pool.used_count[2],
                     2*cfg_rcv_wnd[0][2*16 +: 16],
                     stack_a.g_session[2].u_session.rx.reorder.slot_count,
                     stack_a.g_session[2].u_session.rx.reorder.queued_count,
                     stack_a.g_session[2].u_session.rx.reorder.pending_count,
                     snd_una[1][2*32 +: 32], snd_nxt[1][2*32 +: 32], ba_drops);
            $display("KCP_STACK_DUPLEX_CREDIT_RECOVERY_PASS direction=B_to_A session=2 fault=drop_sn_5 result=reliable_recovery");
            $finish;
        end

        test_start_cycle = sim_cycles;
        fork
            send_stream(0, 0);
            send_stream(0, 1);
            send_stream(1, 0);
            send_stream(1, 1);
            send_message_sequence(0, 2);
            send_message_sequence(0, 3);
            send_message_sequence(1, 2);
            send_message_sequence(1, 3);
        join

        for (timeout = 0; timeout < 300000 && !all_app_done(); timeout = timeout + 1) begin
            @(posedge clk);
        end
        if (!all_app_done()) begin
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    $display("DUPLEX_DBG side=%0d session=%0d stream_rx=%0d msg_desc=%0d msg_rx_done=%0d msg_tx_done=%0d snd=%0d/%0d rcv=%0d rwnd=%0d q=%0d slots=%0d",
                             side, session, stream_rx_bytes[side][session],
                             msg_desc_count[side][session], msg_done_count[side][session],
                             msg_tx_done_count[side][session],
                             snd_una[side][session*32 +: 32], snd_nxt[side][session*32 +: 32],
                             rcv_nxt[side][session*32 +: 32], rmt_wnd[side][session*16 +: 16],
                             queued_count[side][session*16 +: 16],
                             slot_count[side][session*16 +: 16]);
                end
            end
            $display("DUPLEX_CH_DBG AB valid=%b hold=%b drop=%b out=%0d/%0d active=%0d BA valid=%b hold=%b drop=%b out=%0d/%0d active=%0d ready=%0d",
                     channel_ab.frame_valid, channel_ab.frame_hold, channel_ab.frame_drop,
                     channel_ab.output_index, channel_ab.output_beat, channel_ab.output_active,
                     channel_ba.frame_valid, channel_ba.frame_hold, channel_ba.frame_drop,
                     channel_ba.output_index, channel_ba.output_beat, channel_ba.output_active,
                     peer_net_ready[0]);
            for (slot = 0; slot < 12; slot = slot + 1) begin
                if (channel_ba.frame_valid[slot]) begin
                    $display("DUPLEX_BA_SLOT slot=%0d seq=%0d conv=%08x cmd=%0d sn=%0d hold=%0d drop=%0d age=%0d ready=%0d now=%0d",
                             slot, channel_ba.sequence_mem[slot], channel_ba.conv_mem[slot],
                             channel_ba.cmd_mem[slot], channel_ba.sn_mem[slot],
                             channel_ba.frame_hold[slot], channel_ba.frame_drop[slot],
                             channel_ba.age_mem[slot], channel_ba.ready_cycle_mem[slot],
                             channel_ba.cycle_counter);
                end
            end
            $display("DUPLEX_ROUTE_DBG A active=%0d drop=%0d session=%0d first=%0d/%0d ready=%b session_ready=%b peer_valid=%0d peer_data=%016x peer_beat=%0d",
                     stack_a.rx_frame_active, stack_a.rx_frame_drop, stack_a.rx_frame_session,
                     stack_a.rx_first_found, stack_a.rx_first_session, stack_a.rx_udp_ready,
                     stack_a.s_udp_axis_tready, peer_net_valid[0], peer_net_data[0],
                     channel_ba.output_beat);
            $display("DUPLEX_CREDIT_DBG A s2 used=%0d credit=%0d pool=%0d map0=%b write=%0d/%0d store=%0d active=%0d q=%0d pending=%0d slots=%0d",
                     stack_a.g_dynamic_ram.rx_pool.used_count[2], cfg_rcv_wnd[0][2*16 +: 16],
                     $countones(stack_a.g_dynamic_ram.rx_pool.pool_used),
                     stack_a.g_dynamic_ram.rx_pool.map_valid[2][0],
                     stack_a.g_session[2].u_session.rx.reorder.m_payload_write,
                     stack_a.g_session[2].u_session.rx.reorder.m_payload_write_ready,
                     stack_a.g_session[2].u_session.rx.reorder.payload_store_reg,
                     stack_a.g_session[2].u_session.rx.reorder.payload_active_reg,
                     stack_a.g_session[2].u_session.rx.reorder.queued_count,
                     stack_a.g_session[2].u_session.rx.reorder.pending_count,
                     stack_a.g_session[2].u_session.rx.reorder.slot_count);
            $display("DUPLEX_RX_DBG A s2 input=%0d/%0d packet=%0d/%0d parser=%0d dispatch=%0d reorder=%0d rx_msg state=%0d fifo=%0d request=%0d/%0d",
                     stack_a.g_session[2].u_session.input_valid,
                     stack_a.g_session[2].u_session.input_ready,
                     stack_a.g_session[2].u_session.packet_done,
                     stack_a.g_session[2].u_session.packet_ready,
                     stack_a.g_session[2].u_session.rx.parser.state_reg,
                     stack_a.g_session[2].u_session.rx.dispatch.state_reg,
                     stack_a.g_session[2].u_session.rx.reorder.state_reg,
                     stack_a.g_session[2].u_session.rx.message.state_reg,
                     stack_a.g_session[2].u_session.rx.message.fifo_count,
                     stack_a.g_session[2].u_session.rx.message.request_valid,
                     stack_a.g_session[2].u_session.rx.message.request_event);
            $display("DUPLEX_TX_DBG B s2 req=%0d/%0d state=%0d scan=%0d packet=%0d/%0d net=%0d/%0d",
                     stack_b.g_session[2].u_session.tx.req_valid,
                     stack_b.g_session[2].u_session.tx.req_ready,
                     stack_b.g_session[2].u_session.tx.window.state_reg,
                     stack_b.g_session[2].u_session.tx.window.scan_sn_reg,
                     stack_b.g_session[2].u_session.packet_done,
                     stack_b.g_session[2].u_session.packet_ready,
                     stack_net_valid[1], stack_net_ready[1]);
            $fatal(1, "duplex application timeout ab_idle=%0d ba_idle=%0d", ab_idle, ba_idle);
        end
        app_backpressure_enable = 1'b0;
        for (timeout = 0; timeout < 200000 && !all_quiet(); timeout = timeout + 1) begin
            @(posedge clk);
        end
        repeat (12) @(posedge clk);
        if (!all_quiet()) begin
            $display("DUPLEX_POOL_DBG A rx=%0d tx=%0d B rx=%0d tx=%0d ab_idle=%0d ba_idle=%0d acked=%0d",
                     $countones(stack_a.g_dynamic_ram.rx_pool.pool_used),
                     $countones(stack_a.g_dynamic_ram.tx_pool.pool_used),
                     $countones(stack_b.g_dynamic_ram.rx_pool.pool_used),
                     $countones(stack_b.g_dynamic_ram.tx_pool.pool_used), ab_idle, ba_idle,
                     all_acked());
            $display("DUPLEX_BUSY_DBG A2 tx=%b/%b/%b/%b/%b/%b/%b/%b rx=%b/%b/%b/%b round=%0d/%0d origin=%0d scan=%0d state=%0d",
                     stack_a.g_session[2].u_session.tx.message_busy,
                     stack_a.g_session[2].u_session.tx.window_busy,
                     stack_a.g_session[2].u_session.tx.payload_busy,
                     stack_a.g_session[2].u_session.tx.data_busy,
                     stack_a.g_session[2].u_session.tx.ack_busy,
                     stack_a.g_session[2].u_session.tx.probe_busy,
                     stack_a.g_session[2].u_session.tx.arbiter_busy,
                     stack_a.g_session[2].u_session.rx.parser_busy,
                     stack_a.g_session[2].u_session.rx.dispatch_busy,
                     stack_a.g_session[2].u_session.rx.reorder_busy,
                     stack_a.g_session[2].u_session.rx.message_busy,
                     stack_a.g_session[2].u_session.rx.stream_busy,
                     stack_a.g_session[2].u_session.tx.window.retrans_round_active_reg,
                     stack_a.g_session[2].u_session.tx.window.retrans_round_boundary_reg,
                     stack_a.g_session[2].u_session.tx.window.retrans_round_origin_reg,
                     stack_a.g_session[2].u_session.tx.window.scan_sn_reg,
                     stack_a.g_session[2].u_session.tx.window.state_reg);
            $display("DUPLEX_BUSY_DBG B2 tx=%b/%b/%b/%b/%b/%b/%b/%b rx=%b/%b/%b/%b round=%0d/%0d origin=%0d scan=%0d state=%0d",
                     stack_b.g_session[2].u_session.tx.message_busy,
                     stack_b.g_session[2].u_session.tx.window_busy,
                     stack_b.g_session[2].u_session.tx.payload_busy,
                     stack_b.g_session[2].u_session.tx.data_busy,
                     stack_b.g_session[2].u_session.tx.ack_busy,
                     stack_b.g_session[2].u_session.tx.probe_busy,
                     stack_b.g_session[2].u_session.tx.arbiter_busy,
                     stack_b.g_session[2].u_session.rx.parser_busy,
                     stack_b.g_session[2].u_session.rx.dispatch_busy,
                     stack_b.g_session[2].u_session.rx.reorder_busy,
                     stack_b.g_session[2].u_session.rx.message_busy,
                     stack_b.g_session[2].u_session.rx.stream_busy,
                     stack_b.g_session[2].u_session.tx.window.retrans_round_active_reg,
                     stack_b.g_session[2].u_session.tx.window.retrans_round_boundary_reg,
                     stack_b.g_session[2].u_session.tx.window.retrans_round_origin_reg,
                     stack_b.g_session[2].u_session.tx.window.scan_sn_reg,
                     stack_b.g_session[2].u_session.tx.window.state_reg);
            for (side = 0; side < 2; side = side + 1) begin
                for (session = 0; session < N; session = session + 1) begin
                    $display("DUPLEX_QUIET_DBG side=%0d session=%0d snd=%0d/%0d rcv=%0d busy=%0d q=%0d slots=%0d",
                             side, session, snd_una[side][session*32 +: 32],
                             snd_nxt[side][session*32 +: 32], rcv_nxt[side][session*32 +: 32],
                             busy[side][session], queued_count[side][session*16 +: 16],
                             slot_count[side][session*16 +: 16]);
                end
            end
            $fatal(1, "duplex ACK/pool convergence timeout");
        end
        if (stat_unknown_session_count[0] != 0 || stat_unknown_session_count[1] != 0) begin
            $fatal(1, "unexpected unknown-session datagrams A=%0d B=%0d",
                   stat_unknown_session_count[0], stat_unknown_session_count[1]);
        end
        if (ab_drops == 0 || ab_dups == 0 || ab_reorders == 0 || ab_source_bp == 0 ||
            ba_drops == 0 || ba_dups == 0 || ba_reorders == 0 || ba_source_bp == 0) begin
            $fatal(1, "network coverage missing AB drop/dup/reorder/bp=%0d/%0d/%0d/%0d BA=%0d/%0d/%0d/%0d",
                   ab_drops, ab_dups, ab_reorders, ab_source_bp,
                   ba_drops, ba_dups, ba_reorders, ba_source_bp);
        end
        for (side = 0; side < 2; side = side + 1) begin
            for (session = 0; session < N; session = session + 1) begin
                if (app_backpressure[side][session] == 0) begin
                    $fatal(1, "side %0d session %0d had no application backpressure",
                           side, session);
                end
                if (push_frames[side][session] == 0) begin
                    $fatal(1, "side %0d session %0d emitted no PUSH frames", side, session);
                end
                if (session < 2 && stream_rx_chunks[side][session] == 0) begin
                    $fatal(1, "side %0d session %0d emitted no stream chunks", side, session);
                end
                $display("DUPLEX_SESSION side=%0d session=%0d mode=%0d stream_bytes=%0d chunks=%0d msg_desc=%0d msg_done=%0d tx_done=%0d push=%0d ack=%0d app_bp=%0d",
                         side, session, session < 2 ? 1 : 0, stream_rx_bytes[side][session],
                         stream_rx_chunks[side][session], msg_desc_count[side][session],
                         msg_done_count[side][session], msg_tx_done_count[side][session],
                         push_frames[side][session], ack_frames[side][session],
                         app_backpressure[side][session]);
            end
        end
        elapsed_cycles = sim_cycles-test_start_cycle;
        app_bytes = total_application_bytes();
        $display("DUPLEX_CHANNEL_AB frames_in=%0d frames_out=%0d drops=%0d dups=%0d reorders=%0d source_bp=%0d sink_bp=%0d beats_in=%0d beats_out=%0d bytes_in=%0d bytes_out=%0d max_queue=%0d avg_delay_cycles=%0d max_delay_cycles=%0d",
                 ab_frames_in, ab_frames_out, ab_drops, ab_dups, ab_reorders,
                 ab_source_bp, ab_sink_bp, ab_beats_in, ab_beats_out,
                 ab_bytes_in, ab_bytes_out, ab_max_queue,
                 ab_delayed_frames == 0 ? 0 : ab_delay_sum/ab_delayed_frames, ab_max_delay);
        $display("DUPLEX_CHANNEL_BA frames_in=%0d frames_out=%0d drops=%0d dups=%0d reorders=%0d source_bp=%0d sink_bp=%0d beats_in=%0d beats_out=%0d bytes_in=%0d bytes_out=%0d max_queue=%0d avg_delay_cycles=%0d max_delay_cycles=%0d",
                 ba_frames_in, ba_frames_out, ba_drops, ba_dups, ba_reorders,
                 ba_source_bp, ba_sink_bp, ba_beats_in, ba_beats_out,
                 ba_bytes_in, ba_bytes_out, ba_max_queue,
                 ba_delayed_frames == 0 ? 0 : ba_delay_sum/ba_delayed_frames, ba_max_delay);
        $display("DUPLEX_PERF cycles=%0d sim_time_us=%0.2f app_bytes=%0d goodput_mbps_at_100mhz=%0.2f total_source_beats=%0d total_sink_beats=%0d",
                 elapsed_cycles, elapsed_cycles/100.0, app_bytes,
                 app_bytes*8*100.0/elapsed_cycles, ab_beats_in+ba_beats_in,
                 ab_beats_out+ba_beats_out);
        $display("KCP_STACK_DUPLEX_PASS sessions_per_stack=4 stream_sessions_per_stack=2 message_sessions_per_stack=2 messages_per_message_session=6 ab_drop_dup_reorder=%0d/%0d/%0d ba_drop_dup_reorder=%0d/%0d/%0d",
                 ab_drops, ab_dups, ab_reorders, ba_drops, ba_dups, ba_reorders);
        repeat (5) @(posedge clk);
        $finish;
    end

    initial begin
        #6000000;
        $fatal(1, "KCP stack duplex simulation timed out");
    end
endmodule

`default_nettype wire
