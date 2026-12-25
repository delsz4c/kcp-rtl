`timescale 1ns / 1ps
`default_nettype none

module kcp_tx_ack_wait_tb;
    localparam reg [31:0] CONV = 32'h11223344;

    reg clk = 1'b0;
    reg rst;

    reg [31:0] main_cfg_conv;
    reg [31:0] main_rx_nxt;
    reg [15:0] main_rx_wnd;
    reg [15:0] main_ack_pending;
    reg main_s_ack_valid;
    wire main_s_ack_ready;
    reg [31:0] main_s_ack_sn;
    reg [31:0] main_s_ack_ts;
    wire [63:0] main_tdata;
    wire [7:0] main_tkeep;
    wire main_tvalid;
    reg main_tready;
    wire main_tlast;
    wire [15:0] main_frame_len;
    wire main_busy;
    wire [31:0] main_stat_ack_count;
    wire [31:0] main_stat_datagram_count;

    kcp_tx_ack_aggregate #(
        .MTU(1400)
    ) dut_main (
        .clk(clk),
        .rst(rst),
        .cfg_conv(main_cfg_conv),
        .rx_nxt(main_rx_nxt),
        .rx_wnd(main_rx_wnd),
        .ack_pending(main_ack_pending),
        .s_ack_valid(main_s_ack_valid),
        .s_ack_ready(main_s_ack_ready),
        .s_ack_sn(main_s_ack_sn),
        .s_ack_ts(main_s_ack_ts),
        .m_axis_tdata(main_tdata),
        .m_axis_tkeep(main_tkeep),
        .m_axis_tvalid(main_tvalid),
        .m_axis_tready(main_tready),
        .m_axis_tlast(main_tlast),
        .m_axis_frame_len(main_frame_len),
        .busy(main_busy),
        .stat_ack_count(main_stat_ack_count),
        .stat_datagram_count(main_stat_datagram_count)
    );

    reg [31:0] mtu_cfg_conv;
    reg [31:0] mtu_rx_nxt;
    reg [15:0] mtu_rx_wnd;
    reg [15:0] mtu_ack_pending;
    reg mtu_s_ack_valid;
    wire mtu_s_ack_ready;
    reg [31:0] mtu_s_ack_sn;
    reg [31:0] mtu_s_ack_ts;
    wire [63:0] mtu_tdata;
    wire [7:0] mtu_tkeep;
    wire mtu_tvalid;
    reg mtu_tready;
    wire mtu_tlast;
    wire [15:0] mtu_frame_len;
    wire mtu_busy;
    wire [31:0] mtu_stat_ack_count;
    wire [31:0] mtu_stat_datagram_count;

    kcp_tx_ack_aggregate #(
        .MTU(58)
    ) dut_mtu (
        .clk(clk),
        .rst(rst),
        .cfg_conv(mtu_cfg_conv),
        .rx_nxt(mtu_rx_nxt),
        .rx_wnd(mtu_rx_wnd),
        .ack_pending(mtu_ack_pending),
        .s_ack_valid(mtu_s_ack_valid),
        .s_ack_ready(mtu_s_ack_ready),
        .s_ack_sn(mtu_s_ack_sn),
        .s_ack_ts(mtu_s_ack_ts),
        .m_axis_tdata(mtu_tdata),
        .m_axis_tkeep(mtu_tkeep),
        .m_axis_tvalid(mtu_tvalid),
        .m_axis_tready(mtu_tready),
        .m_axis_tlast(mtu_tlast),
        .m_axis_frame_len(mtu_frame_len),
        .busy(mtu_busy),
        .stat_ack_count(mtu_stat_ack_count),
        .stat_datagram_count(mtu_stat_datagram_count)
    );

    reg [63:0] main_data_log [0:255];
    reg [7:0] main_keep_log [0:255];
    reg main_last_log [0:255];
    reg [15:0] main_len_log [0:255];
    integer main_beat_count;
    integer main_frame_count;

    reg [63:0] mtu_data_log [0:15];
    reg [7:0] mtu_keep_log [0:15];
    reg mtu_last_log [0:15];
    reg [15:0] mtu_len_log [0:15];
    integer mtu_beat_count;
    integer mtu_frame_count;

    integer cov_wait_entry;
    integer cov_wait_resume;
    integer cov_wait_hold;
    integer cov_wait_order;
    integer cov_wait_frame_len;
    integer cov_wait_stats;
    integer cov_same_frame_latch;
    integer cov_next_frame_latch;
    integer cov_mtu_split;
    integer cov_mtu_order;
    integer cov_mtu_stats;
    integer cov_backpressure;
    integer cov_full_mtu_split;
    integer cov_full_mtu_order;
    integer cov_full_mtu_stats;
    integer full_mtu_index;

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (rst) begin
            main_beat_count = 0;
            main_frame_count = 0;
        end else if (main_tvalid && main_tready) begin
            if (main_beat_count >= 256) begin
                $fatal(1, "MAIN output log overflow at beat %0d", main_beat_count);
            end
            main_data_log[main_beat_count] = main_tdata;
            main_keep_log[main_beat_count] = main_tkeep;
            main_last_log[main_beat_count] = main_tlast;
            main_len_log[main_beat_count] = main_frame_len;
            main_beat_count = main_beat_count + 1;
            if (main_tlast) begin
                main_frame_count = main_frame_count + 1;
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            mtu_beat_count = 0;
            mtu_frame_count = 0;
        end else if (mtu_tvalid && mtu_tready) begin
            if (mtu_beat_count >= 16) begin
                $fatal(1, "MTU output log overflow at beat %0d", mtu_beat_count);
            end
            mtu_data_log[mtu_beat_count] = mtu_tdata;
            mtu_keep_log[mtu_beat_count] = mtu_tkeep;
            mtu_last_log[mtu_beat_count] = mtu_tlast;
            mtu_len_log[mtu_beat_count] = mtu_frame_len;
            mtu_beat_count = mtu_beat_count + 1;
            if (mtu_tlast) begin
                mtu_frame_count = mtu_frame_count + 1;
            end
        end
    end

    task automatic send_main_ack(input reg [31:0] sn, input reg [31:0] ts);
        integer timeout;
        reg accepted;
        begin
            @(negedge clk);
            main_s_ack_sn = sn;
            main_s_ack_ts = ts;
            main_s_ack_valid = 1'b1;
            accepted = 1'b0;
            for (timeout = 0; timeout < 200 && !accepted; timeout = timeout + 1) begin
                @(posedge clk);
                if (main_s_ack_ready === 1'b1) begin
                    accepted = 1'b1;
                end else if (main_s_ack_ready !== 1'b0) begin
                    $fatal(1, "MAIN s_ack_ready is unknown while sending SN=%h", sn);
                end
            end
            if (!accepted) begin
                $fatal(1, "MAIN timeout waiting to accept SN=%h TS=%h", sn, ts);
            end
            @(negedge clk);
            main_s_ack_valid = 1'b0;
        end
    endtask

    task automatic send_mtu_ack(input reg [31:0] sn, input reg [31:0] ts);
        integer timeout;
        reg accepted;
        begin
            @(negedge clk);
            mtu_s_ack_sn = sn;
            mtu_s_ack_ts = ts;
            mtu_s_ack_valid = 1'b1;
            accepted = 1'b0;
            for (timeout = 0; timeout < 200 && !accepted; timeout = timeout + 1) begin
                @(posedge clk);
                if (mtu_s_ack_ready === 1'b1) begin
                    accepted = 1'b1;
                end else if (mtu_s_ack_ready !== 1'b0) begin
                    $fatal(1, "MTU s_ack_ready is unknown while sending SN=%h", sn);
                end
            end
            if (!accepted) begin
                $fatal(1, "MTU timeout waiting to accept SN=%h TS=%h", sn, ts);
            end
            @(negedge clk);
            mtu_s_ack_valid = 1'b0;
        end
    endtask

    task automatic wait_main_parked(
        input integer expected_beats,
        input integer expected_acks
    );
        integer timeout;
        reg found;
        begin
            found = 1'b0;
            for (timeout = 0; timeout < 100 && !found; timeout = timeout + 1) begin
                @(posedge clk);
                #1;
                if (dut_main.wait_ack_reg === 1'b1) begin
                    if (main_beat_count != expected_beats) begin
                        $fatal(1, "MAIN WAIT_ACK entered after %0d beats, expected %0d", main_beat_count, expected_beats);
                    end
                    if (main_stat_ack_count !== expected_acks) begin
                        $fatal(1, "MAIN WAIT_ACK stat_ack_count=%0d, expected %0d", main_stat_ack_count, expected_acks);
                    end
                    if (main_frame_count != 0) begin
                        $fatal(1, "MAIN WAIT_ACK frame count=%0d before first frame completed", main_frame_count);
                    end
                    if (main_busy !== 1'b1 || main_tvalid !== 1'b0) begin
                        $fatal(1, "MAIN parked state busy=%b valid=%b, expected busy=1 valid=0", main_busy, main_tvalid);
                    end
                    cov_wait_entry = cov_wait_entry + 1;
                    found = 1'b1;
                end else if (dut_main.wait_ack_reg !== 1'b0) begin
                    $fatal(1, "MAIN wait_ack_reg is unknown");
                end
            end
            if (!found) begin
                $fatal(1, "MAIN timeout waiting for WAIT_ACK after expected beat %0d", expected_beats);
            end
        end
    endtask

    task automatic hold_main_parked(input integer cycles, input integer expected_beats);
        integer index;
        begin
            for (index = 0; index < cycles; index = index + 1) begin
                @(posedge clk);
                #1;
                if (dut_main.wait_ack_reg !== 1'b1 || main_busy !== 1'b1 || main_tvalid !== 1'b0) begin
                    $fatal(1, "MAIN delayed WAIT_ACK changed at cycle %0d: wait=%b busy=%b valid=%b", index, dut_main.wait_ack_reg, main_busy, main_tvalid);
                end
                if (main_beat_count != expected_beats || main_frame_count != 0) begin
                    $fatal(1, "MAIN output advanced while parked: beats=%0d frames=%0d", main_beat_count, main_frame_count);
                end
                cov_wait_hold = cov_wait_hold + 1;
            end
        end
    endtask

    task automatic wait_main_frames(input integer expected_frames);
        integer timeout;
        reg found;
        begin
            found = 1'b0;
            for (timeout = 0; timeout < 1000 && !found; timeout = timeout + 1) begin
                @(posedge clk);
                #1;
                if (main_frame_count == expected_frames) begin
                    found = 1'b1;
                end else if (main_frame_count > expected_frames) begin
                    $fatal(1, "MAIN produced extra frames: count=%0d expected=%0d", main_frame_count, expected_frames);
                end
            end
            if (!found) begin
                $fatal(1, "MAIN timeout waiting for frame %0d; beats=%0d stat_ack=%0d", expected_frames, main_beat_count, main_stat_ack_count);
            end
        end
    endtask

    task automatic wait_mtu_frames(input integer expected_frames);
        integer timeout;
        reg found;
        begin
            found = 1'b0;
            for (timeout = 0; timeout < 200 && !found; timeout = timeout + 1) begin
                @(posedge clk);
                #1;
                if (mtu_frame_count == expected_frames) begin
                    found = 1'b1;
                end else if (mtu_frame_count > expected_frames) begin
                    $fatal(1, "MTU produced extra frames: count=%0d expected=%0d", mtu_frame_count, expected_frames);
                end
            end
            if (!found) begin
                $fatal(1, "MTU timeout waiting for frame %0d; beats=%0d stat_ack=%0d", expected_frames, mtu_beat_count, mtu_stat_ack_count);
            end
        end
    endtask

    task automatic check_main_backpressure(input integer cycles);
        reg [63:0] held_data;
        reg [7:0] held_keep;
        reg held_last;
        reg [15:0] held_len;
        integer index;
        begin
            if (main_tvalid !== 1'b1 || main_tready !== 1'b0 || main_busy !== 1'b1) begin
                $fatal(1, "MAIN backpressure setup invalid: valid=%b ready=%b busy=%b", main_tvalid, main_tready, main_busy);
            end
            held_data = main_tdata;
            held_keep = main_tkeep;
            held_last = main_tlast;
            held_len = main_frame_len;
            for (index = 0; index < cycles; index = index + 1) begin
                @(posedge clk);
                #1;
                if (main_tvalid !== 1'b1 || main_tready !== 1'b0 ||
                    main_tdata !== held_data || main_tkeep !== held_keep ||
                    main_tlast !== held_last || main_frame_len !== held_len ||
                    main_busy !== 1'b1) begin
                    $fatal(1, "MAIN unstable output under backpressure at cycle %0d: data=%h/%h keep=%h/%h valid=%b last=%b/%b len=%0d/%0d", index, main_tdata, held_data, main_tkeep, held_keep, main_tvalid, main_tlast, held_last, main_frame_len, held_len);
                end
                cov_backpressure = cov_backpressure + 1;
            end
        end
    endtask

    task automatic check_main_segment(
        input integer base,
        input reg [31:0] expected_sn,
        input reg [31:0] expected_ts,
        input reg [31:0] expected_una,
        input reg [15:0] expected_wnd,
        input reg expected_last
    );
        begin
            if (main_data_log[base] !== {expected_wnd, 8'd0, 8'd82, CONV}) begin
                $fatal(1, "MAIN beat %0d header mismatch: got=%h expected=%h", base, main_data_log[base], {expected_wnd, 8'd0, 8'd82, CONV});
            end
            if (main_data_log[base + 1] !== {expected_sn, expected_ts}) begin
                $fatal(1, "MAIN beat %0d SN/TS mismatch: got=%h expected=%h", base + 1, main_data_log[base + 1], {expected_sn, expected_ts});
            end
            if (main_data_log[base + 2] !== {32'd0, expected_una}) begin
                $fatal(1, "MAIN beat %0d UNA/len mismatch: got=%h expected=%h", base + 2, main_data_log[base + 2], {32'd0, expected_una});
            end
            if (main_keep_log[base] !== 8'hff || main_keep_log[base + 1] !== 8'hff ||
                main_keep_log[base + 2] !== 8'hff) begin
                $fatal(1, "MAIN segment at beat %0d has invalid tkeep", base);
            end
            if (main_last_log[base] !== 1'b0 || main_last_log[base + 1] !== 1'b0 ||
                main_last_log[base + 2] !== expected_last) begin
                $fatal(1, "MAIN segment at beat %0d has incorrect tlast: %b %b %b expected last=%b", base, main_last_log[base], main_last_log[base + 1], main_last_log[base + 2], expected_last);
            end
        end
    endtask

    task automatic check_mtu_segment(
        input integer base,
        input reg [31:0] expected_sn,
        input reg [31:0] expected_ts,
        input reg expected_last
    );
        begin
            if (mtu_data_log[base] !== {16'h5858, 8'd0, 8'd82, CONV}) begin
                $fatal(1, "MTU beat %0d header mismatch: got=%h", base, mtu_data_log[base]);
            end
            if (mtu_data_log[base + 1] !== {expected_sn, expected_ts}) begin
                $fatal(1, "MTU beat %0d SN/TS mismatch: got=%h expected=%h", base + 1, mtu_data_log[base + 1], {expected_sn, expected_ts});
            end
            if (mtu_data_log[base + 2] !== {32'd0, 32'h00005000}) begin
                $fatal(1, "MTU beat %0d UNA/len mismatch: got=%h", base + 2, mtu_data_log[base + 2]);
            end
            if (mtu_keep_log[base] !== 8'hff || mtu_keep_log[base + 1] !== 8'hff ||
                mtu_keep_log[base + 2] !== 8'hff) begin
                $fatal(1, "MTU segment at beat %0d has invalid tkeep", base);
            end
            if (mtu_last_log[base] !== 1'b0 || mtu_last_log[base + 1] !== 1'b0 ||
                mtu_last_log[base + 2] !== expected_last) begin
                $fatal(1, "MTU segment at beat %0d has incorrect tlast: %b %b %b expected last=%b", base, mtu_last_log[base], mtu_last_log[base + 1], mtu_last_log[base + 2], expected_last);
            end
        end
    endtask

    initial begin
        rst = 1'b1;
        main_cfg_conv = CONV;
        main_rx_nxt = 32'd0;
        main_rx_wnd = 16'd0;
        main_ack_pending = 16'd0;
        main_s_ack_valid = 1'b0;
        main_s_ack_sn = 32'd0;
        main_s_ack_ts = 32'd0;
        main_tready = 1'b0;

        mtu_cfg_conv = CONV;
        mtu_rx_nxt = 32'd0;
        mtu_rx_wnd = 16'd0;
        mtu_ack_pending = 16'd0;
        mtu_s_ack_valid = 1'b0;
        mtu_s_ack_sn = 32'd0;
        mtu_s_ack_ts = 32'd0;
        mtu_tready = 1'b1;

        cov_wait_entry = 0;
        cov_wait_resume = 0;
        cov_wait_hold = 0;
        cov_wait_order = 0;
        cov_wait_frame_len = 0;
        cov_wait_stats = 0;
        cov_same_frame_latch = 0;
        cov_next_frame_latch = 0;
        cov_mtu_split = 0;
        cov_mtu_order = 0;
        cov_mtu_stats = 0;
        cov_backpressure = 0;
        cov_full_mtu_split = 0;
        cov_full_mtu_order = 0;
        cov_full_mtu_stats = 0;

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 1'b0;

        main_rx_nxt = 32'h0a0a0a0a;
        main_rx_wnd = 16'h0101;
        main_ack_pending = 16'd3;
        send_main_ack(32'h00000100, 32'h00001000);
        check_main_backpressure(4);
        @(negedge clk);
        main_tready = 1'b1;

        wait_main_parked(3, 1);
        main_rx_nxt = 32'hdeadbeef;
        main_rx_wnd = 16'hbeef;
        hold_main_parked(4, 3);
        main_ack_pending = 16'd2;
        send_main_ack(32'h00000101, 32'h00001001);
        if (dut_main.wait_ack_reg !== 1'b0 || main_tvalid !== 1'b1) begin
            $fatal(1, "MAIN second ACK did not resume output: wait=%b valid=%b", dut_main.wait_ack_reg, main_tvalid);
        end
        cov_wait_resume = cov_wait_resume + 1;

        wait_main_parked(6, 2);
        hold_main_parked(3, 6);
        main_ack_pending = 16'd1;
        send_main_ack(32'h00000102, 32'h00001002);
        if (dut_main.wait_ack_reg !== 1'b0 || main_tvalid !== 1'b1) begin
            $fatal(1, "MAIN third ACK did not resume output: wait=%b valid=%b", dut_main.wait_ack_reg, main_tvalid);
        end
        cov_wait_resume = cov_wait_resume + 1;

        wait_main_frames(1);
        if (main_beat_count != 9 || main_frame_count != 1) begin
            $fatal(1, "MAIN three-ACK frame shape beats=%0d frames=%0d, expected 9/1", main_beat_count, main_frame_count);
        end
        if (main_len_log[0] !== 16'd72) begin
            $fatal(1, "MAIN first beat frame_len=%0d, expected 72", main_len_log[0]);
        end
        cov_wait_frame_len = cov_wait_frame_len + 1;
        if (main_stat_ack_count !== 32'd3 || main_stat_datagram_count !== 32'd1) begin
            $fatal(1, "MAIN exact stats mismatch: ack=%0d datagram=%0d, expected 3/1", main_stat_ack_count, main_stat_datagram_count);
        end
        cov_wait_stats = cov_wait_stats + 1;

        check_main_segment(0, 32'h00000100, 32'h00001000, 32'h0a0a0a0a, 16'h0101, 1'b0);
        cov_wait_order = cov_wait_order + 1;
        cov_same_frame_latch = cov_same_frame_latch + 1;
        check_main_segment(3, 32'h00000101, 32'h00001001, 32'h0a0a0a0a, 16'h0101, 1'b0);
        cov_wait_order = cov_wait_order + 1;
        cov_same_frame_latch = cov_same_frame_latch + 1;
        check_main_segment(6, 32'h00000102, 32'h00001002, 32'h0a0a0a0a, 16'h0101, 1'b1);
        cov_wait_order = cov_wait_order + 1;
        cov_same_frame_latch = cov_same_frame_latch + 1;
        if (main_busy !== 1'b0) begin
            $fatal(1, "MAIN busy remained set after three-ACK frame");
        end

        main_rx_nxt = 32'h0b0b0b0b;
        main_rx_wnd = 16'h0202;
        main_ack_pending = 16'd2;
        send_main_ack(32'h00000200, 32'h00002000);
        main_rx_nxt = 32'hcafebabe;
        main_rx_wnd = 16'hcafe;
        send_main_ack(32'h00000201, 32'h00002001);
        wait_main_frames(2);
        if (main_len_log[9] !== 16'd48) begin
            $fatal(1, "MAIN same-frame latch frame_len=%0d, expected 48", main_len_log[9]);
        end
        check_main_segment(9, 32'h00000200, 32'h00002000, 32'h0b0b0b0b, 16'h0202, 1'b0);
        cov_same_frame_latch = cov_same_frame_latch + 1;
        check_main_segment(12, 32'h00000201, 32'h00002001, 32'h0b0b0b0b, 16'h0202, 1'b1);
        cov_same_frame_latch = cov_same_frame_latch + 1;
        if (main_stat_ack_count !== 32'd5 || main_stat_datagram_count !== 32'd2) begin
            $fatal(1, "MAIN cumulative stats after latch frame mismatch: ack=%0d datagram=%0d", main_stat_ack_count, main_stat_datagram_count);
        end

        main_rx_nxt = 32'h0c0c0c0c;
        main_rx_wnd = 16'h0303;
        main_ack_pending = 16'd1;
        send_main_ack(32'h00000300, 32'h00003000);
        main_rx_nxt = 32'hfeedface;
        main_rx_wnd = 16'hface;
        wait_main_frames(3);
        if (main_len_log[15] !== 16'd24) begin
            $fatal(1, "MAIN next-frame latch frame_len=%0d, expected 24", main_len_log[15]);
        end
        check_main_segment(15, 32'h00000300, 32'h00003000, 32'h0c0c0c0c, 16'h0303, 1'b1);
        cov_next_frame_latch = cov_next_frame_latch + 1;
        if (main_stat_ack_count !== 32'd6 || main_stat_datagram_count !== 32'd3) begin
            $fatal(1, "MAIN final stats mismatch: ack=%0d datagram=%0d, expected 6/3", main_stat_ack_count, main_stat_datagram_count);
        end

        mtu_rx_nxt = 32'h00005000;
        mtu_rx_wnd = 16'h5858;
        mtu_ack_pending = 16'd3;
        send_mtu_ack(32'h00000500, 32'h00005000);
        send_mtu_ack(32'h00000501, 32'h00005001);
        mtu_ack_pending = 16'd1;
        send_mtu_ack(32'h00000502, 32'h00005002);
        wait_mtu_frames(2);
        if (mtu_beat_count != 9 || mtu_frame_count != 2) begin
            $fatal(1, "MTU 58 split shape beats=%0d frames=%0d, expected 9/2", mtu_beat_count, mtu_frame_count);
        end
        if (mtu_len_log[0] !== 16'd48) begin
            $fatal(1, "MTU first frame_len=%0d, expected 48", mtu_len_log[0]);
        end
        cov_mtu_split = cov_mtu_split + 1;
        if (mtu_len_log[6] !== 16'd24) begin
            $fatal(1, "MTU leftover frame_len=%0d, expected 24", mtu_len_log[6]);
        end
        cov_mtu_split = cov_mtu_split + 1;
        check_mtu_segment(0, 32'h00000500, 32'h00005000, 1'b0);
        cov_mtu_order = cov_mtu_order + 1;
        check_mtu_segment(3, 32'h00000501, 32'h00005001, 1'b1);
        cov_mtu_order = cov_mtu_order + 1;
        check_mtu_segment(6, 32'h00000502, 32'h00005002, 1'b1);
        cov_mtu_order = cov_mtu_order + 1;
        if (mtu_stat_ack_count !== 32'd3 || mtu_stat_datagram_count !== 32'd2) begin
            $fatal(1, "MTU exact stats mismatch: ack=%0d datagram=%0d, expected 3/2", mtu_stat_ack_count, mtu_stat_datagram_count);
        end
        cov_mtu_stats = cov_mtu_stats + 1;
        if (mtu_busy !== 1'b0) begin
            $fatal(1, "MTU busy remained set after leftover frame");
        end

        repeat (4) begin
            @(posedge clk);
            #1;
        end
        if (main_beat_count != 18 || main_frame_count != 3 || mtu_beat_count != 9 || mtu_frame_count != 2) begin
            $fatal(1, "Unexpected trailing output: main beats/frames=%0d/%0d MTU=%0d/%0d", main_beat_count, main_frame_count, mtu_beat_count, mtu_frame_count);
        end

        if (cov_wait_entry != 2) $fatal(1, "Coverage wait_entry=%0d, expected 2", cov_wait_entry);
        if (cov_wait_resume != 2) $fatal(1, "Coverage wait_resume=%0d, expected 2", cov_wait_resume);
        if (cov_wait_hold != 7) $fatal(1, "Coverage wait_hold=%0d, expected 7", cov_wait_hold);
        if (cov_wait_order != 3) $fatal(1, "Coverage wait_order=%0d, expected 3", cov_wait_order);
        if (cov_wait_frame_len != 1) $fatal(1, "Coverage wait_frame_len=%0d, expected 1", cov_wait_frame_len);
        if (cov_wait_stats != 1) $fatal(1, "Coverage wait_stats=%0d, expected 1", cov_wait_stats);
        if (cov_same_frame_latch != 5) $fatal(1, "Coverage same_frame_latch=%0d, expected 5", cov_same_frame_latch);
        if (cov_next_frame_latch != 1) $fatal(1, "Coverage next_frame_latch=%0d, expected 1", cov_next_frame_latch);
        if (cov_mtu_split != 2) $fatal(1, "Coverage mtu_split=%0d, expected 2", cov_mtu_split);
        if (cov_mtu_order != 3) $fatal(1, "Coverage mtu_order=%0d, expected 3", cov_mtu_order);
        if (cov_mtu_stats != 1) $fatal(1, "Coverage mtu_stats=%0d, expected 1", cov_mtu_stats);
        if (cov_backpressure != 4) $fatal(1, "Coverage backpressure=%0d, expected 4", cov_backpressure);

        @(negedge clk);
        rst = 1'b1;
        main_s_ack_valid = 1'b0;
        mtu_s_ack_valid = 1'b0;
        main_ack_pending = 16'd0;
        mtu_ack_pending = 16'd0;
        repeat (2) @(posedge clk);
        #1;
        if (main_beat_count != 0 || main_frame_count != 0 ||
            main_stat_ack_count !== 32'd0 || main_stat_datagram_count !== 32'd0 ||
            mtu_beat_count != 0 || mtu_frame_count != 0 ||
            mtu_stat_ack_count !== 32'd0 || mtu_stat_datagram_count !== 32'd0) begin
            $fatal(1, "Dual-DUT reset did not clear logs/stats: main=%0d/%0d/%0d/%0d MTU=%0d/%0d/%0d/%0d", main_beat_count, main_frame_count, main_stat_ack_count, main_stat_datagram_count, mtu_beat_count, mtu_frame_count, mtu_stat_ack_count, mtu_stat_datagram_count);
        end

        @(negedge clk);
        rst = 1'b0;
        main_rx_nxt = 32'h00007000;
        main_rx_wnd = 16'h0700;
        main_tready = 1'b1;
        for (full_mtu_index = 0; full_mtu_index < 70; full_mtu_index = full_mtu_index + 1) begin
            if (full_mtu_index < 58) begin
                main_ack_pending = 16'd70;
            end else begin
                main_ack_pending = 16'd12;
            end
            send_main_ack(32'h10000000 + full_mtu_index, 32'h20000000 + full_mtu_index);
        end
        wait_main_frames(2);
        if (main_beat_count != 210 || main_frame_count != 2) begin
            $fatal(1, "MTU 1400 70-ACK shape beats=%0d frames=%0d, expected 210/2", main_beat_count, main_frame_count);
        end
        if (main_len_log[0] !== 16'd1392) begin
            $fatal(1, "MTU 1400 first frame_len=%0d, expected 1392 for 58 ACKs", main_len_log[0]);
        end
        cov_full_mtu_split = cov_full_mtu_split + 1;
        if (main_len_log[174] !== 16'd288) begin
            $fatal(1, "MTU 1400 second frame_len=%0d, expected 288 for 12 ACKs", main_len_log[174]);
        end
        cov_full_mtu_split = cov_full_mtu_split + 1;
        for (full_mtu_index = 0; full_mtu_index < 70; full_mtu_index = full_mtu_index + 1) begin
            check_main_segment(full_mtu_index * 3, 32'h10000000 + full_mtu_index, 32'h20000000 + full_mtu_index, 32'h00007000, 16'h0700, (full_mtu_index == 57) || (full_mtu_index == 69));
            cov_full_mtu_order = cov_full_mtu_order + 1;
        end
        if (main_stat_ack_count !== 32'd70 || main_stat_datagram_count !== 32'd2) begin
            $fatal(1, "MTU 1400 exact stats mismatch: ack=%0d datagram=%0d, expected 70/2", main_stat_ack_count, main_stat_datagram_count);
        end
        cov_full_mtu_stats = cov_full_mtu_stats + 1;
        if (main_busy !== 1'b0) begin
            $fatal(1, "MTU 1400 busy remained set after 70-ACK second frame");
        end
        if (mtu_beat_count != 0 || mtu_frame_count != 0) begin
            $fatal(1, "MTU 58 instance produced output after dual-DUT reset: beats=%0d frames=%0d", mtu_beat_count, mtu_frame_count);
        end

        repeat (4) begin
            @(posedge clk);
            #1;
        end
        if (main_beat_count != 210 || main_frame_count != 2 ||
            main_stat_ack_count !== 32'd70 || main_stat_datagram_count !== 32'd2) begin
            $fatal(1, "MTU 1400 unexpected trailing output or stats: beats=%0d frames=%0d ack=%0d datagram=%0d", main_beat_count, main_frame_count, main_stat_ack_count, main_stat_datagram_count);
        end
        if (cov_full_mtu_split != 2) $fatal(1, "Coverage full_mtu_split=%0d, expected 2", cov_full_mtu_split);
        if (cov_full_mtu_order != 70) $fatal(1, "Coverage full_mtu_order=%0d, expected 70", cov_full_mtu_order);
        if (cov_full_mtu_stats != 1) $fatal(1, "Coverage full_mtu_stats=%0d, expected 1", cov_full_mtu_stats);

        $display("COVERAGE wait_entry=%0d wait_resume=%0d wait_hold=%0d wait_order=%0d wait_frame_len=%0d wait_stats=%0d", cov_wait_entry, cov_wait_resume, cov_wait_hold, cov_wait_order, cov_wait_frame_len, cov_wait_stats);
        $display("COVERAGE same_frame_latch=%0d next_frame_latch=%0d mtu_split=%0d mtu_order=%0d mtu_stats=%0d backpressure=%0d", cov_same_frame_latch, cov_next_frame_latch, cov_mtu_split, cov_mtu_order, cov_mtu_stats, cov_backpressure);
        $display("COVERAGE full_mtu_split=%0d full_mtu_order=%0d full_mtu_stats=%0d", cov_full_mtu_split, cov_full_mtu_order, cov_full_mtu_stats);
        $display("KCP_TX_ACK_WAIT_PASS");
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "Global timeout: main beats/frames=%0d/%0d MTU beats/frames=%0d/%0d", main_beat_count, main_frame_count, mtu_beat_count, mtu_frame_count);
    end
endmodule

`default_nettype wire
