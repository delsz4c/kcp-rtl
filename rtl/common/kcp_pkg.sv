`timescale 1ns / 1ps
`default_nettype none

// Shared constants and comparison helpers for the KCP protocol core, with
// values mirroring reference/kcp/ikcp.c: the 24-byte segment header, default
// MTU/MSS, the four command bytes, and the default/maximum RTO. Also provides
// the modular-2^32 ordering functions used wherever sequence numbers or
// timestamps are compared across wrap-around (the _itimediff() equivalents).
// The package holds only constants and synthesizable functions, no state.
package kcp_pkg;
    // Per-segment KCP header size; MSS = MTU - KCP_OVERHEAD.
    localparam int unsigned KCP_OVERHEAD = 24;
    localparam int unsigned KCP_MTU_DEFAULT = 1400;
    localparam int unsigned KCP_MSS_DEFAULT = KCP_MTU_DEFAULT - KCP_OVERHEAD;

    // Segment command bytes 81..84 (IKCP_CMD_* in ikcp.c): push data, ack,
    // window probe (ask) and window size (tell).
    localparam logic [7:0] KCP_CMD_PUSH = 8'd81;
    localparam logic [7:0] KCP_CMD_ACK  = 8'd82;
    localparam logic [7:0] KCP_CMD_WASK = 8'd83;
    localparam logic [7:0] KCP_CMD_WINS = 8'd84;

    // Initial and hard-maximum RTO in ms (IKCP_RTO_DEF / IKCP_RTO_MAX).
    localparam logic [31:0] KCP_RTO_DEFAULT = 32'd200;
    localparam logic [31:0] KCP_RTO_MAX     = 32'd60000;

    // kcp_session reconnect policies: RESET wipes protocol state and restarts
    // from SN 0, RESUME keeps SN/window state and reschedules unacked segments.
    localparam logic        KCP_RECONNECT_RESET  = 1'b0;
    localparam logic        KCP_RECONNECT_RESUME = 1'b1;

    // Smallest power-of-two depth of at least 64 that holds every segment of a
    // maximum-size datagram (ceil(MTU/24) segments); kcp_session derives its RX
    // ACK/event/pending queue depths from this so one datagram never overflows.
    function automatic int unsigned kcp_mtu_queue_depth(input int unsigned mtu);
        integer segments;
        integer index;
        begin
            segments = (mtu + KCP_OVERHEAD - 1) / KCP_OVERHEAD;
            kcp_mtu_queue_depth = 64;
            for (index = 0; index < 10; index = index + 1) begin
                if (kcp_mtu_queue_depth < segments) begin
                    kcp_mtu_queue_depth = kcp_mtu_queue_depth * 2;
                end
            end
        end
    endfunction

    // True when a precedes b in the wrapping 32-bit sequence: the sign of the
    // modular difference, i.e. _itimediff(a, b) < 0 in ikcp.c. SNs and
    // timestamps must never be compared with plain unsigned operators.
    function automatic logic kcp_lt(
        input logic [31:0] a,
        input logic [31:0] b
    );
        logic signed [31:0] difference;
        begin
            difference = a - b;
            kcp_lt = difference < 0;
        end
    endfunction

    // True when a is at or after b in the wrapping sequence (_itimediff >= 0);
    // used e.g. to reject ACK timestamps from the future and expire timers.
    function automatic logic kcp_ge(
        input logic [31:0] a,
        input logic [31:0] b
    );
        kcp_ge = !kcp_lt(a, b);
    endfunction
endpackage

`default_nettype wire
