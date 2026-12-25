`timescale 1ns / 1ps
`default_nettype none

module kcp_arith_tb (
    input  logic [31:0] a,
    input  logic [31:0] b,
    output logic        a_lt_b,
    output logic        a_ge_b,
    output logic [7:0]  cmd_push,
    output logic [7:0]  cmd_ack,
    output logic [7:0]  cmd_wask,
    output logic [7:0]  cmd_wins,
    output logic [31:0] header_bytes,
    output logic [31:0] default_mss,
    output logic [31:0] jumbo_queue_depth
);
    import kcp_pkg::*;

    always_comb begin
        a_lt_b = kcp_lt(a, b);
        a_ge_b = kcp_ge(a, b);
        cmd_push = KCP_CMD_PUSH;
        cmd_ack = KCP_CMD_ACK;
        cmd_wask = KCP_CMD_WASK;
        cmd_wins = KCP_CMD_WINS;
        header_bytes = KCP_OVERHEAD;
        default_mss = KCP_MSS_DEFAULT;
        jumbo_queue_depth = kcp_mtu_queue_depth(9000);
    end
endmodule

`default_nettype wire
