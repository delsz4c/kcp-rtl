`timescale 1ns / 1ps
`default_nettype none

module kcp_stack_rr_arbiter #(
    parameter int unsigned N = 4
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [N-1:0] req,
    output wire logic [N-1:0] grant
);
    localparam int unsigned PTR_W = N > 1 ? $clog2(N) : 1;
    logic [PTR_W-1:0] rr_ptr;

    function automatic logic [N-1:0] choose_grant(
        input logic [N-1:0] req_value,
        input logic [PTR_W-1:0] ptr_value
    );
        integer offset;
        integer index;
        logic found;
        begin
            choose_grant = 0;
            found = 0;
            index = 0;
            for (offset = 0; offset < N; offset = offset + 1) begin
                index = ptr_value + offset;
                if (index >= N) begin
                    index = index - N;
                end
                if (!found && req_value[index]) begin
                    choose_grant[index] = 1'b1;
                    found = 1'b1;
                end
            end
        end
    endfunction

    assign grant = choose_grant(req, rr_ptr);

    always_ff @(posedge clk) begin
        if (rst) begin
            rr_ptr <= 0;
        end else begin
            for (int session = 0; session < N; session = session + 1) begin
                if (grant[session]) begin
                    if (session == N-1) begin
                        rr_ptr <= 0;
                    end else begin
                        rr_ptr <= session + 1;
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
