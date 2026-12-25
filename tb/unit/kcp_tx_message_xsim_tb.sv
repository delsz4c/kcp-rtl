`timescale 1ns / 1ps
`default_nettype none

module kcp_tx_message_xsim_tb;
    logic clk = 0;
    logic rst = 1;
    logic [31:0] s_msg_length = 0;
    logic s_msg_valid = 0;
    wire logic s_msg_ready;
    logic [63:0] s_axis_tdata = 0;
    logic [7:0] s_axis_tkeep = 0;
    logic s_axis_tvalid = 0;
    wire logic s_axis_tready;
    logic s_axis_tlast = 0;
    wire logic m_seg_valid;
    logic m_seg_ready = 1;
    wire logic [7:0] m_seg_frg;
    wire logic [31:0] m_seg_len;
    wire logic [63:0] m_payload_axis_tdata;
    wire logic [7:0] m_payload_axis_tkeep;
    wire logic m_payload_axis_tvalid;
    logic m_payload_axis_tready = 1;
    wire logic m_payload_axis_tlast;
    wire logic payload_abort;
    wire logic msg_done;
    wire logic busy;
    wire logic error_valid;
    wire logic [1:0] error_code;
    wire logic error_sticky;

    localparam logic [2:0] STATE_IDLE = 3'd0;
    localparam logic [2:0] STATE_FRAG1 = 3'd3;
    localparam logic [2:0] STATE_FRAG2 = 3'd4;
    integer frag1_reset_count = 0;
    integer frag2_reset_count = 0;

    always #5 clk = ~clk;

    kcp_tx_message dut (
        .clk(clk), .rst(rst),
        .s_msg_valid(s_msg_valid), .s_msg_ready(s_msg_ready), .s_msg_length(s_msg_length),
        .s_axis_tdata(s_axis_tdata), .s_axis_tkeep(s_axis_tkeep),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready),
        .s_axis_tlast(s_axis_tlast),
        .m_seg_valid(m_seg_valid), .m_seg_ready(m_seg_ready),
        .m_seg_frg(m_seg_frg), .m_seg_len(m_seg_len),
        .m_payload_axis_tdata(m_payload_axis_tdata),
        .m_payload_axis_tkeep(m_payload_axis_tkeep),
        .m_payload_axis_tvalid(m_payload_axis_tvalid),
        .m_payload_axis_tready(m_payload_axis_tready),
        .m_payload_axis_tlast(m_payload_axis_tlast),
        .payload_abort(payload_abort), .msg_done(msg_done), .busy(busy),
        .error_valid(error_valid), .error_code(error_code), .error_sticky(error_sticky)
    );

    task automatic reset_dut;
        begin
            @(negedge clk);
            rst = 1;
            s_msg_valid = 0;
            s_msg_length = 0;
            s_axis_tdata = 0;
            s_axis_tkeep = 0;
            s_axis_tvalid = 0;
            s_axis_tlast = 0;
            m_payload_axis_tready = 1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst = 0;
            @(posedge clk);
            #1;
            if (error_sticky !== 0 || msg_done !== 0) $fatal(1, "reset state mismatch");
        end
    endtask

    task automatic send_descriptor(input integer length);
        begin
            @(negedge clk);
            s_msg_length = length;
            s_msg_valid = 1;
            do @(posedge clk); while (!s_msg_ready);
            @(negedge clk);
            s_msg_valid = 0;
            s_msg_length = 0;
        end
    endtask

    task automatic send_beat(input logic [63:0] data, input logic [7:0] keep,
                             input logic last);
        integer timeout;
        begin
            @(negedge clk);
            s_axis_tdata = data;
            s_axis_tkeep = keep;
            s_axis_tlast = last;
            s_axis_tvalid = 1;
            for (timeout = 0; timeout < 100 &&
                 !(m_payload_axis_tvalid && m_payload_axis_tready); timeout++) begin
                @(posedge clk);
            end
            if (!(m_payload_axis_tvalid && m_payload_axis_tready)) begin
                $fatal(1, "payload beat timeout keep=%b last=%b", keep, last);
            end
            if (payload_abort) $fatal(1, "valid payload was aborted");
            @(negedge clk);
            s_axis_tvalid = 0;
            s_axis_tkeep = 0;
            s_axis_tlast = 0;
            s_axis_tdata = 0;
        end
    endtask

    task automatic wait_zero_message;
        integer timeout;
        begin
            for (timeout = 0; timeout < 100 && !(m_seg_valid && m_seg_ready); timeout++) begin
                @(posedge clk);
            end
            if (!(m_seg_valid && m_seg_ready) || m_seg_len != 0) begin
                $fatal(1, "zero-length descriptor mismatch");
            end
            @(negedge clk);
            if (msg_done !== 1 || error_sticky !== 0) $fatal(1, "zero-length completion mismatch");
            @(posedge clk);
        end
    endtask

    task automatic check_fragment_reset_idle;
        begin
            if (dut.state_reg !== STATE_IDLE || s_msg_ready !== 1 ||
                m_seg_valid !== 0 || m_seg_len !== 0 ||
                m_payload_axis_tvalid !== 0 || m_payload_axis_tlast !== 0 ||
                s_axis_tready !== 0 || payload_abort !== 0 ||
                msg_done !== 0 || busy !== 0 || error_valid !== 0 ||
                error_code !== 0 || error_sticky !== 0) begin
                $fatal(1, "fragmentation reset did not return cleanly to IDLE");
            end
        end
    endtask

    task automatic reset_during_fragmentation(input logic [2:0] reset_state);
        integer timeout;
        integer reset_index;
        begin
            send_descriptor(8 * 1376);
            timeout = 0;
            while (timeout < 20 &&
                   !(dut.state_reg == reset_state &&
                     ((reset_state == STATE_FRAG1 &&
                       dut.fragment_index_reg >= 3 && dut.fragment_index_reg <= 6) ||
                      (reset_state == STATE_FRAG2 && dut.fragment_index_reg <= 2)))) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if (dut.state_reg !== reset_state) begin
                $fatal(1, "did not capture requested fragmentation state %0d", reset_state);
            end
            reset_index = dut.fragment_index_reg;
            if (reset_state == STATE_FRAG1) begin
                if (reset_index < 3 || reset_index > 6) begin
                    $fatal(1, "FRAG1 reset index %0d is outside 6..3", reset_index);
                end
                frag1_reset_count = frag1_reset_count + 1;
            end else if (reset_state == STATE_FRAG2) begin
                if (reset_index > 2) begin
                    $fatal(1, "FRAG2 reset index %0d is outside 2..0", reset_index);
                end
                frag2_reset_count = frag2_reset_count + 1;
            end else begin
                $fatal(1, "invalid fragmentation reset state %0d", reset_state);
            end

            rst = 1;
            #1;
            if (dut.state_reg !== reset_state) begin
                $fatal(1, "fragmentation reset changed state before the clock edge");
            end
            @(posedge clk);
            #1;
            check_fragment_reset_idle();
            @(negedge clk);
            rst = 0;
            repeat (2) begin
                @(posedge clk);
                #1;
                check_fragment_reset_idle();
            end
            $display("TX_MESSAGE_FRAGMENT_RESET state=%0d index=%0d", reset_state, reset_index);

            m_seg_ready = 0;
            send_descriptor(16);
            for (timeout = 0; timeout < 20 && !m_seg_valid; timeout++) begin
                @(posedge clk);
            end
            if (!m_seg_valid || m_seg_frg !== 0 || m_seg_len !== 16 ||
                error_valid !== 0 || error_sticky !== 0 || msg_done !== 0) begin
                $fatal(1, "post-reset recovery produced an incorrect first descriptor");
            end
            @(negedge clk);
            m_seg_ready = 1;
            send_beat(64'h0706050403020100, 8'hff, 0);
            send_beat(64'h0f0e0d0c0b0a0908, 8'hff, 1);
            if (dut.state_reg !== STATE_IDLE || msg_done !== 1 ||
                error_valid !== 0 || error_sticky !== 0) begin
                $fatal(1, "post-reset recovery message did not complete cleanly");
            end
            @(posedge clk);
            #1;
            if (msg_done !== 0 || m_seg_valid !== 0 || error_valid !== 0 || busy !== 0) begin
                $fatal(1, "post-reset recovery left residual outputs");
            end
        end
    endtask

    initial begin
        reset_dut();
        send_descriptor(16);
        send_beat(64'h0706050403020100, 8'hff, 0);
        send_beat(64'h0f0e0d0c0b0a0908, 8'hff, 1);
        if (msg_done !== 1 || error_sticky !== 0) $fatal(1, "16-byte message completion mismatch");
        $display("TX_MESSAGE_CASE normal_short_message PASS");

        send_descriptor(0);
        wait_zero_message();
        $display("TX_MESSAGE_CASE zero_length PASS");

        send_descriptor(16);
        send_beat(64'h0706050403020100, 8'hff, 0);
        @(negedge clk);
        m_payload_axis_tready = 0;
        s_axis_tdata = 64'h0f0e0d0c0b0a0908;
        s_axis_tkeep = 8'hf0;
        s_axis_tlast = 1;
        s_axis_tvalid = 1;
        #1;
        if (payload_abort !== 1 || m_payload_axis_tvalid !== 1 ||
            s_axis_tready !== 0) begin
            $fatal(1, "invalid offered beat did not abort while downstream was stopped");
        end
        @(posedge clk);
        #1;
        if (error_valid !== 1 || error_code !== 2 || error_sticky !== 1 ||
            m_payload_axis_tvalid !== 0 || msg_done !== 0) begin
            $fatal(1, "invalid offered beat did not latch the session error");
        end
        $display("TX_MESSAGE_CASE invalid_while_ready_low PASS");

        reset_dut();
        send_descriptor(0);
        wait_zero_message();
        $display("TX_MESSAGE_CASE reset_recovery PASS");

        reset_during_fragmentation(STATE_FRAG1);
        $display("TX_MESSAGE_CASE frag1_to_idle_sync_reset PASS");

        reset_during_fragmentation(STATE_FRAG2);
        $display("TX_MESSAGE_CASE frag2_to_idle_sync_reset PASS");

        if (frag1_reset_count == 0 || frag2_reset_count == 0) begin
            $fatal(1, "fragmentation reset coverage was not captured");
        end
        $display("TX_MESSAGE_RESET_COUNTS frag1=%0d frag2=%0d",
                 frag1_reset_count, frag2_reset_count);

        m_seg_ready = 0;
        send_descriptor(127 * 1376);
        while (!m_seg_valid) @(posedge clk);
        if (m_seg_frg !== 126 || m_seg_len !== 1376 || error_valid !== 0) begin
            $fatal(1, "127-fragment boundary was not accepted correctly");
        end
        $display("TX_MESSAGE_CASE max_127_fragments PASS");
        reset_dut();
        m_seg_ready = 1;

        send_descriptor(127 * 1376 + 1);
        #1;
        if (error_valid !== 1 || error_code !== 1 || error_sticky !== 0 ||
            m_seg_valid !== 0 || msg_done !== 0 || busy !== 0) begin
            $fatal(1, "128th fragment was not rejected cleanly");
        end
        send_descriptor(0);
        wait_zero_message();
        $display("TX_MESSAGE_CASE reject_128th_fragment PASS");
        $display("KCP_TX_MESSAGE_XSIM_PASS cases=8");
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "TX message XSIM test timed out");
    end
endmodule

`default_nettype wire
