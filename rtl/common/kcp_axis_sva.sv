`timescale 1ns / 1ps
`default_nettype none

`ifdef KCP_ENABLE_SVA
module kcp_handshake_sva #(
    parameter int unsigned PAYLOAD_W = 1
) (
    input wire logic clk,
    input wire logic rst,
    input wire logic valid,
    input wire logic ready,
    input wire logic [PAYLOAD_W-1:0] payload
);
    a_control_known: assert property (
        @(posedge clk) disable iff (rst) !$isunknown({valid, ready})
    );
    a_payload_known: assert property (
        @(posedge clk) disable iff (rst) valid |-> !$isunknown(payload)
    );
    a_stable_when_stalled: assert property (
        @(posedge clk) disable iff (rst)
        valid && !ready |=> valid && $stable(payload)
    );
endmodule

module kcp_axis_sva #(
    parameter int unsigned DATA_W = 64,
    parameter int unsigned KEEP_W = DATA_W / 8,
    parameter bit USER_EN = 1'b0,
    parameter bit FRAME_LEN_EN = 1'b0,
    parameter bit KEEP_CHECK_EN = 1'b1
) (
    input wire logic clk,
    input wire logic rst,
    input wire logic [DATA_W-1:0] data,
    input wire logic [KEEP_W-1:0] keep,
    input wire logic valid,
    input wire logic ready,
    input wire logic last,
    input wire logic user,
    input wire logic [15:0] frame_len
);
    a_control_known: assert property (
        @(posedge clk) disable iff (rst) !$isunknown({valid, ready})
    );
    a_payload_known: assert property (
        @(posedge clk) disable iff (rst)
        valid |-> !$isunknown({keep, last}) && (keep == 0 || !$isunknown(data))
    );
    a_stable_when_stalled: assert property (
        @(posedge clk) disable iff (rst)
        valid && !ready |=> valid && $stable({data, keep, last})
    );

    if (USER_EN) begin : g_user
        a_user_known: assert property (
            @(posedge clk) disable iff (rst) valid |-> !$isunknown(user)
        );
        a_user_stable_when_stalled: assert property (
            @(posedge clk) disable iff (rst)
            valid && !ready |=> $stable(user)
        );
    end

    if (FRAME_LEN_EN) begin : g_frame_len
        a_frame_len_known: assert property (
            @(posedge clk) disable iff (rst) valid |-> !$isunknown(frame_len)
        );
        a_frame_len_stable_when_stalled: assert property (
            @(posedge clk) disable iff (rst)
            valid && !ready |=> $stable(frame_len)
        );
    end

    if (KEEP_CHECK_EN) begin : g_keep
        a_keep_contiguous: assert property (
            @(posedge clk) disable iff (rst)
            valid |-> (keep & (keep + 1'b1)) == 0
        );
        a_keep_full_before_last: assert property (
            @(posedge clk) disable iff (rst)
            valid && !last |-> keep == {KEEP_W{1'b1}}
        );
    end
endmodule
`endif

`default_nettype wire
