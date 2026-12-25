`timescale 1ns / 1ps
`default_nettype none

// Multi-session KCP stack with per-session protocol state and global dynamic
// multi-bank payload RAM pools. Slots are allocated independently of session
// ID and reclaimed when the owning session's metadata becomes invalid.
module kcp_stack #(
    parameter int unsigned NUM_SESSIONS = 4,
    parameter int unsigned NUM_BANKS = 4,
    parameter int unsigned RCV_SLOTS = 256,
    parameter int unsigned SND_SLOTS = 128,
    parameter int unsigned RX_POOL_SLOTS = NUM_SESSIONS * RCV_SLOTS,
    parameter int unsigned TX_POOL_SLOTS = NUM_SESSIONS * SND_SLOTS,
    parameter int unsigned MTU = 1400,
    parameter int unsigned MSS = MTU - kcp_pkg::KCP_OVERHEAD,
    parameter int unsigned RX_ACK_DEPTH = kcp_pkg::kcp_mtu_queue_depth(MTU),
    parameter int unsigned RX_EVENT_DEPTH = kcp_pkg::kcp_mtu_queue_depth(MTU),
    parameter int unsigned RX_PENDING_DEPTH = kcp_pkg::kcp_mtu_queue_depth(MTU)
) (
    input  wire logic         clk,
    input  wire logic         rst,
    input  wire logic [31:0]  current_ms,

    input  wire logic [NUM_SESSIONS-1:0] session_enable,
    output logic [NUM_SESSIONS-1:0] session_active,
    input  wire logic [NUM_SESSIONS-1:0] session_reconnect_valid,
    output logic [NUM_SESSIONS-1:0] session_reconnect_ready,
    input  wire logic [NUM_SESSIONS-1:0] cfg_reconnect_mode,
    input  wire logic [NUM_SESSIONS*32-1:0] cfg_conv,
    input  wire logic [NUM_SESSIONS*16-1:0] cfg_snd_wnd,
    input  wire logic [NUM_SESSIONS*16-1:0] cfg_rcv_wnd,
    input  wire logic [NUM_SESSIONS-1:0] cfg_stream,
    input  wire logic [NUM_SESSIONS-1:0] cfg_rcv_nxt_valid,
    input  wire logic [NUM_SESSIONS*32-1:0] cfg_rcv_nxt,
    input  wire logic         cfg_nocwnd,
    input  wire logic [1:0]   cfg_nodelay,
    input  wire logic [31:0]  cfg_fastresend,
    input  wire logic [31:0]  cfg_fastlimit,
    input  wire logic [31:0]  cfg_dead_link,
    input  wire logic [31:0]  cfg_interval_ms,
    input  wire logic [31:0]  cfg_min_rto_ms,
    input  wire logic [31:0]  cfg_keepalive_interval_ms,
    input  wire logic [31:0]  cfg_keepalive_timeout_ms,

    input  wire logic [NUM_SESSIONS-1:0] s_msg_valid,
    output logic [NUM_SESSIONS-1:0] s_msg_ready,
    input  wire logic [NUM_SESSIONS*32-1:0] s_msg_length,
    input  wire logic [NUM_SESSIONS*64-1:0] s_tx_axis_tdata,
    input  wire logic [NUM_SESSIONS*8-1:0] s_tx_axis_tkeep,
    input  wire logic [NUM_SESSIONS-1:0] s_tx_axis_tvalid,
    output logic [NUM_SESSIONS-1:0] s_tx_axis_tready,
    input  wire logic [NUM_SESSIONS-1:0] s_tx_axis_tlast,
    output logic [NUM_SESSIONS-1:0] tx_msg_done,
    output logic [NUM_SESSIONS-1:0] m_msg_valid,
    input  wire logic [NUM_SESSIONS-1:0] m_msg_ready,
    output logic [NUM_SESSIONS*32-1:0] m_msg_length,
    output logic [NUM_SESSIONS*8-1:0] m_msg_fragments,
    output logic [NUM_SESSIONS*64-1:0] m_rx_axis_tdata,
    output logic [NUM_SESSIONS*8-1:0] m_rx_axis_tkeep,
    output logic [NUM_SESSIONS-1:0] m_rx_axis_tvalid,
    input  wire logic [NUM_SESSIONS-1:0] m_rx_axis_tready,
    output logic [NUM_SESSIONS-1:0] m_rx_axis_tlast,
    output logic [NUM_SESSIONS-1:0] rx_msg_done,

    input  wire logic [63:0]  s_udp_axis_tdata,
    input  wire logic [7:0]   s_udp_axis_tkeep,
    input  wire logic         s_udp_axis_tvalid,
    output logic              s_udp_axis_tready,
    input  wire logic         s_udp_axis_tlast,
    input  wire logic         s_udp_axis_tuser,
    output logic [63:0]       m_udp_axis_tdata,
    output logic [7:0]        m_udp_axis_tkeep,
    output logic              m_udp_axis_tvalid,
    input  wire logic         m_udp_axis_tready,
    output logic              m_udp_axis_tlast,
    output logic              m_udp_axis_tuser,
    output logic [15:0]       m_udp_axis_frame_len,

    output logic [NUM_SESSIONS*32-1:0] snd_una,
    output logic [NUM_SESSIONS*32-1:0] snd_nxt,
    output logic [NUM_SESSIONS*32-1:0] rcv_nxt,
    output logic [NUM_SESSIONS*16-1:0] rmt_wnd,
    output logic [NUM_SESSIONS*16-1:0] rcv_wnd,
    output logic [NUM_SESSIONS*32-1:0] inflight_count,
    output logic [NUM_SESSIONS*16-1:0] queued_count,
    output logic [NUM_SESSIONS*16-1:0] slot_count,
    output logic [NUM_SESSIONS-1:0] dead_link,
    output logic [NUM_SESSIONS-1:0] error_valid,
    output logic [NUM_SESSIONS*4-1:0] error_code,
    output logic [NUM_SESSIONS-1:0] error_sticky,
    output logic [NUM_SESSIONS-1:0] busy,
    output logic [31:0]       stat_unknown_session_count
);
    localparam int unsigned SESSION_W = NUM_SESSIONS > 1 ? $clog2(NUM_SESSIONS) : 1;
    localparam int unsigned RCV_SLOT_W = $clog2(RCV_SLOTS);
    localparam int unsigned SND_SLOT_W = $clog2(SND_SLOTS);
    localparam int unsigned RX_TOTAL_SLOTS = NUM_SESSIONS * RCV_SLOTS;
    localparam int unsigned TX_TOTAL_SLOTS = NUM_SESSIONS * SND_SLOTS;
    localparam int unsigned RX_ADDR_W = $clog2(RX_TOTAL_SLOTS);
    localparam int unsigned TX_ADDR_W = $clog2(TX_TOTAL_SLOTS);

    logic [NUM_SESSIONS-1:0] rx_udp_valid;
    logic [NUM_SESSIONS-1:0] rx_udp_ready;
    logic [NUM_SESSIONS-1:0] session_reset_request;
    logic [NUM_SESSIONS-1:0] session_reconnect_allow;
    logic [NUM_SESSIONS-1:0] session_reconnect_ready_int;
    logic [63:0] tx_udp_data [0:NUM_SESSIONS-1];
    logic [7:0] tx_udp_keep [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] tx_udp_valid;
    logic tx_udp_read_ptr_reg [0:NUM_SESSIONS-1];
    logic tx_udp_write_ptr_reg [0:NUM_SESSIONS-1];
    logic [1:0] tx_udp_count_reg [0:NUM_SESSIONS-1];
    logic [63:0] tx_udp_data_fifo [0:NUM_SESSIONS-1][0:1];
    logic [7:0] tx_udp_keep_fifo [0:NUM_SESSIONS-1][0:1];
    logic tx_udp_last_fifo [0:NUM_SESSIONS-1][0:1];
    logic tx_udp_user_fifo [0:NUM_SESSIONS-1][0:1];
    logic tx_udp_in_frame_reg [0:NUM_SESSIONS-1];
    logic [15:0] tx_udp_frame_len_reg [0:NUM_SESSIONS-1];
    logic [15:0] tx_udp_frame_len_fifo [0:NUM_SESSIONS-1][0:1];
    logic [NUM_SESSIONS-1:0] tx_udp_ready;
    logic [NUM_SESSIONS-1:0] tx_udp_next_valid;
    logic tx_udp_last [0:NUM_SESSIONS-1];
    logic tx_udp_user [0:NUM_SESSIONS-1];
    logic [15:0] tx_udp_frame_len [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] core_tx_udp_valid;
    logic [NUM_SESSIONS-1:0] core_tx_udp_ready;
    logic [63:0] core_tx_udp_data [0:NUM_SESSIONS-1];
    logic [7:0] core_tx_udp_keep [0:NUM_SESSIONS-1];
    logic core_tx_udp_last [0:NUM_SESSIONS-1];
    logic core_tx_udp_user [0:NUM_SESSIONS-1];
    logic [15:0] core_tx_udp_frame_len [0:NUM_SESSIONS-1];

    logic [NUM_SESSIONS-1:0] rx_payload_write;
    logic [RCV_SLOT_W-1:0] rx_payload_slot [0:NUM_SESSIONS-1];
    logic [15:0] rx_payload_offset [0:NUM_SESSIONS-1];
    logic [63:0] rx_payload_data [0:NUM_SESSIONS-1];
    logic [7:0] rx_payload_keep [0:NUM_SESSIONS-1];
    logic rx_payload_last [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] rx_payload_write_ready;
    logic [NUM_SESSIONS-1:0] rx_mem_read_valid;
    logic [RCV_SLOT_W-1:0] rx_mem_read_slot [0:NUM_SESSIONS-1];
    logic [15:0] rx_mem_read_offset [0:NUM_SESSIONS-1];
    logic [3:0] rx_mem_read_bytes [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] rx_mem_read_ready;
    logic [NUM_SESSIONS-1:0] rx_mem_read_response_valid;
    logic [63:0] shared_rx_mem_read_data;
    logic [NUM_SESSIONS*64-1:0] dynamic_rx_mem_read_data;
    logic [RCV_SLOTS-1:0] rx_slot_allocated [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS*RCV_SLOTS-1:0] rx_slot_valid_packed;
    logic [NUM_SESSIONS*16-1:0] rx_session_credit;
    wire logic [NUM_SESSIONS*RCV_SLOT_W-1:0] rx_pool_payload_slot;
    wire logic [NUM_SESSIONS*16-1:0] rx_pool_payload_offset;
    wire logic [NUM_SESSIONS*64-1:0] rx_pool_payload_data;
    wire logic [NUM_SESSIONS*8-1:0] rx_pool_payload_keep;
    wire logic [NUM_SESSIONS-1:0] rx_pool_payload_last;
    wire logic [NUM_SESSIONS*RCV_SLOT_W-1:0] rx_pool_mem_read_slot;
    wire logic [NUM_SESSIONS*16-1:0] rx_pool_mem_read_offset;
    wire logic [NUM_SESSIONS*4-1:0] rx_pool_mem_read_bytes;

    logic [NUM_SESSIONS-1:0] tx_payload_write;
    logic [SND_SLOT_W-1:0] tx_payload_slot [0:NUM_SESSIONS-1];
    logic [15:0] tx_payload_offset [0:NUM_SESSIONS-1];
    logic [63:0] tx_payload_data [0:NUM_SESSIONS-1];
    logic [7:0] tx_payload_keep [0:NUM_SESSIONS-1];
    logic tx_payload_last [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] tx_payload_write_ready;
    logic [NUM_SESSIONS-1:0] tx_mem_read_valid;
    logic [SND_SLOT_W-1:0] tx_mem_read_slot [0:NUM_SESSIONS-1];
    logic [15:0] tx_mem_read_offset [0:NUM_SESSIONS-1];
    logic [3:0] tx_mem_read_bytes [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS-1:0] tx_mem_read_ready;
    logic [NUM_SESSIONS-1:0] tx_mem_read_response_valid;
    logic [63:0] shared_tx_mem_read_data;
    logic [NUM_SESSIONS*64-1:0] dynamic_tx_mem_read_data;
    logic [SND_SLOTS-1:0] tx_slot_valid [0:NUM_SESSIONS-1];
    logic [NUM_SESSIONS*SND_SLOTS-1:0] tx_slot_valid_packed;
    wire logic [NUM_SESSIONS*SND_SLOT_W-1:0] tx_pool_payload_slot;
    wire logic [NUM_SESSIONS*16-1:0] tx_pool_payload_offset;
    wire logic [NUM_SESSIONS*64-1:0] tx_pool_payload_data;
    wire logic [NUM_SESSIONS*8-1:0] tx_pool_payload_keep;
    wire logic [NUM_SESSIONS-1:0] tx_pool_payload_last;
    wire logic [NUM_SESSIONS*SND_SLOT_W-1:0] tx_pool_mem_read_slot;
    wire logic [NUM_SESSIONS*16-1:0] tx_pool_mem_read_offset;
    wire logic [NUM_SESSIONS*4-1:0] tx_pool_mem_read_bytes;

    logic [NUM_SESSIONS-1:0] rx_write_grant;
    logic [NUM_SESSIONS-1:0] rx_read_grant;
    logic [NUM_SESSIONS-1:0] tx_write_grant;
    logic [NUM_SESSIONS-1:0] tx_read_grant;
    logic shared_rx_payload_write;
    logic [RX_ADDR_W-1:0] shared_rx_payload_slot;
    logic [15:0] shared_rx_payload_offset;
    logic [63:0] shared_rx_payload_data;
    logic [7:0] shared_rx_payload_keep;
    logic shared_rx_payload_last;
    logic shared_rx_mem_read_valid;
    logic [RX_ADDR_W-1:0] shared_rx_mem_read_slot;
    logic [15:0] shared_rx_mem_read_offset;
    logic [3:0] shared_rx_mem_read_bytes;
    logic shared_tx_payload_write;
    logic [TX_ADDR_W-1:0] shared_tx_payload_slot;
    logic [15:0] shared_tx_payload_offset;
    logic [63:0] shared_tx_payload_data;
    logic [7:0] shared_tx_payload_keep;
    logic shared_tx_payload_last;
    logic shared_tx_mem_read_valid;
    logic [TX_ADDR_W-1:0] shared_tx_mem_read_slot;
    logic [15:0] shared_tx_mem_read_offset;
    logic [3:0] shared_tx_mem_read_bytes;

    logic rx_frame_active;
    logic rx_frame_drop;
    logic [SESSION_W-1:0] rx_frame_session;
    logic rx_first_found;
    logic [SESSION_W-1:0] rx_first_session;
    logic tx_frame_active;
    logic [SESSION_W-1:0] tx_frame_session;
    logic [SESSION_W-1:0] tx_rr_ptr;
    logic tx_select_valid;
    logic [SESSION_W-1:0] tx_select_session;
    logic tx_select_found;
    logic tx_frame_next_found;
    logic [SESSION_W-1:0] tx_frame_next_session;

    initial begin
        if (NUM_SESSIONS < 1) begin
            $error("NUM_SESSIONS must be at least one");
        end
        if (MSS < 8 || (MSS % 8) != 0) begin
            $error("kcp_stack shared payload RAM requires MSS to be a multiple of 8");
        end
    end

    generate
        if (NUM_BANKS == 0) begin : g_static_ram
            assign rx_mem_read_response_valid = 0;
            assign tx_mem_read_response_valid = 0;
    kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) rx_write_arbiter (
        .clk(clk), .rst(rst), .req(rx_payload_write), .grant(rx_write_grant)
    );
    kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) rx_read_arbiter (
        .clk(clk), .rst(rst), .req(rx_mem_read_valid), .grant(rx_read_grant)
    );
    kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) tx_write_arbiter (
        .clk(clk), .rst(rst), .req(tx_payload_write), .grant(tx_write_grant)
    );
    kcp_stack_rr_arbiter #(.N(NUM_SESSIONS)) tx_read_arbiter (
        .clk(clk), .rst(rst), .req(tx_mem_read_valid), .grant(tx_read_grant)
    );
    assign rx_payload_write_ready = rx_write_grant;
    assign rx_mem_read_ready = rx_read_grant;
    assign tx_payload_write_ready = tx_write_grant;
    assign tx_mem_read_ready = tx_read_grant;

    always_comb begin
        shared_rx_payload_write = |rx_write_grant;
        shared_rx_payload_slot = 0;
        shared_rx_payload_offset = 0;
        shared_rx_payload_data = 0;
        shared_rx_payload_keep = 0;
        shared_rx_payload_last = 0;
        shared_rx_mem_read_valid = |rx_read_grant;
        shared_rx_mem_read_slot = 0;
        shared_rx_mem_read_offset = 0;
        shared_rx_mem_read_bytes = 0;
        shared_tx_payload_write = |tx_write_grant;
        shared_tx_payload_slot = 0;
        shared_tx_payload_offset = 0;
        shared_tx_payload_data = 0;
        shared_tx_payload_keep = 0;
        shared_tx_payload_last = 0;
        shared_tx_mem_read_valid = |tx_read_grant;
        shared_tx_mem_read_slot = 0;
        shared_tx_mem_read_offset = 0;
        shared_tx_mem_read_bytes = 0;
        for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
            if (rx_write_grant[session]) begin
                shared_rx_payload_slot = session * RCV_SLOTS + rx_payload_slot[session];
                shared_rx_payload_offset = rx_payload_offset[session];
                shared_rx_payload_data = rx_payload_data[session];
                shared_rx_payload_keep = rx_payload_keep[session];
                shared_rx_payload_last = rx_payload_last[session];
            end
            if (rx_read_grant[session]) begin
                shared_rx_mem_read_slot = session * RCV_SLOTS + rx_mem_read_slot[session];
                shared_rx_mem_read_offset = rx_mem_read_offset[session];
                shared_rx_mem_read_bytes = rx_mem_read_bytes[session];
            end
            if (tx_write_grant[session]) begin
                shared_tx_payload_slot = session * SND_SLOTS + tx_payload_slot[session];
                shared_tx_payload_offset = tx_payload_offset[session];
                shared_tx_payload_data = tx_payload_data[session];
                shared_tx_payload_keep = tx_payload_keep[session];
                shared_tx_payload_last = tx_payload_last[session];
            end
            if (tx_read_grant[session]) begin
                shared_tx_mem_read_slot = session * SND_SLOTS + tx_mem_read_slot[session];
                shared_tx_mem_read_offset = tx_mem_read_offset[session];
                shared_tx_mem_read_bytes = tx_mem_read_bytes[session];
            end
        end
    end

    kcp_payload_ram #(
        .SLOTS(RX_TOTAL_SLOTS), .SLOT_BYTES(MSS)
    ) rx_ram (
        .clk(clk), .payload_write(shared_rx_payload_write),
        .payload_slot(shared_rx_payload_slot), .payload_offset(shared_rx_payload_offset),
        .payload_data(shared_rx_payload_data), .payload_keep(shared_rx_payload_keep),
        .payload_last(shared_rx_payload_last), .mem_read_valid(shared_rx_mem_read_valid),
        .mem_read_slot(shared_rx_mem_read_slot), .mem_read_offset(shared_rx_mem_read_offset),
        .mem_read_bytes(shared_rx_mem_read_bytes), .mem_read_data(shared_rx_mem_read_data)
    );

    kcp_payload_ram #(
        .SLOTS(TX_TOTAL_SLOTS), .SLOT_BYTES(MSS)
    ) tx_ram (
        .clk(clk), .payload_write(shared_tx_payload_write),
        .payload_slot(shared_tx_payload_slot), .payload_offset(shared_tx_payload_offset),
        .payload_data(shared_tx_payload_data), .payload_keep(shared_tx_payload_keep),
        .payload_last(shared_tx_payload_last), .mem_read_valid(shared_tx_mem_read_valid),
        .mem_read_slot(shared_tx_mem_read_slot), .mem_read_offset(shared_tx_mem_read_offset),
        .mem_read_bytes(shared_tx_mem_read_bytes), .mem_read_data(shared_tx_mem_read_data)
    );

        end else begin : g_dynamic_ram
            kcp_stack_ram_pool #(
                .NUM_SESSIONS(NUM_SESSIONS), .LOCAL_SLOTS(RCV_SLOTS),
                .POOL_SLOTS(RX_POOL_SLOTS), .NUM_BANKS(NUM_BANKS), .SLOT_BYTES(MSS)
            ) rx_pool (
                .clk(clk), .rst(rst),
                .payload_write(rx_payload_write), .payload_slot(rx_pool_payload_slot),
                .payload_offset(rx_pool_payload_offset), .payload_data(rx_pool_payload_data),
                .payload_keep(rx_pool_payload_keep), .payload_last(rx_pool_payload_last),
                .payload_write_ready(rx_payload_write_ready),
                .mem_read_valid(rx_mem_read_valid), .mem_read_slot(rx_pool_mem_read_slot),
                .mem_read_offset(rx_pool_mem_read_offset), .mem_read_bytes(rx_pool_mem_read_bytes),
                .mem_read_ready(rx_mem_read_ready), .mem_read_data(dynamic_rx_mem_read_data),
                .mem_read_response_valid(rx_mem_read_response_valid),
                .session_slot_valid(rx_slot_valid_packed), .session_credit(rx_session_credit)
            );
            kcp_stack_ram_pool #(
                .NUM_SESSIONS(NUM_SESSIONS), .LOCAL_SLOTS(SND_SLOTS),
                .POOL_SLOTS(TX_POOL_SLOTS), .NUM_BANKS(NUM_BANKS), .SLOT_BYTES(MSS)
            ) tx_pool (
                .clk(clk), .rst(rst),
                .payload_write(tx_payload_write), .payload_slot(tx_pool_payload_slot),
                .payload_offset(tx_pool_payload_offset), .payload_data(tx_pool_payload_data),
                .payload_keep(tx_pool_payload_keep), .payload_last(tx_pool_payload_last),
                .payload_write_ready(tx_payload_write_ready),
                .mem_read_valid(tx_mem_read_valid), .mem_read_slot(tx_pool_mem_read_slot),
                .mem_read_offset(tx_pool_mem_read_offset), .mem_read_bytes(tx_pool_mem_read_bytes),
                .mem_read_ready(tx_mem_read_ready), .mem_read_data(dynamic_tx_mem_read_data),
                .mem_read_response_valid(tx_mem_read_response_valid),
                .session_slot_valid(tx_slot_valid_packed), .session_credit(cfg_snd_wnd)
            );
        end
    endgenerate

    always_comb begin
        rx_first_found = 0;
        rx_first_session = 0;
        for (int session = 0; session < NUM_SESSIONS; session = session + 1) begin
            if (!rx_first_found && session_enable[session] &&
                s_udp_axis_tdata[31:0] == cfg_conv[session*32 +: 32]) begin
                rx_first_found = 1'b1;
                rx_first_session = session;
            end
        end
        rx_udp_valid = 0;
        if (rx_frame_active) begin
            if (rx_frame_drop || !session_enable[rx_frame_session] ||
                session_reset_request[rx_frame_session]) begin
                s_udp_axis_tready = 1'b1;
            end else begin
                rx_udp_valid[rx_frame_session] = s_udp_axis_tvalid;
                s_udp_axis_tready = rx_udp_ready[rx_frame_session];
            end
        end else if (rx_first_found) begin
            if (session_reset_request[rx_first_session]) begin
                s_udp_axis_tready = 1'b1;
            end else begin
                rx_udp_valid[rx_first_session] = s_udp_axis_tvalid;
                s_udp_axis_tready = rx_udp_ready[rx_first_session];
            end
        end else begin
            s_udp_axis_tready = 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            rx_frame_active <= 0;
            rx_frame_drop <= 0;
            rx_frame_session <= 0;
            stat_unknown_session_count <= 0;
        end else if (s_udp_axis_tvalid && s_udp_axis_tready) begin
            if (!rx_frame_active) begin
                if (!rx_first_found) begin
                    stat_unknown_session_count <= stat_unknown_session_count + 1'b1;
                end
                if (!s_udp_axis_tlast) begin
                    rx_frame_active <= 1'b1;
                    rx_frame_drop <= !rx_first_found ||
                                     session_reset_request[rx_first_session];
                    rx_frame_session <= rx_first_session;
                end
            end else begin
                if (!session_enable[rx_frame_session] ||
                    session_reset_request[rx_frame_session]) begin
                    rx_frame_drop <= 1'b1;
                end
                if (s_udp_axis_tlast) begin
                    rx_frame_active <= 0;
                    rx_frame_drop <= 0;
                end
            end
        end
    end

    always_comb begin
        tx_select_valid = |tx_udp_valid;
        tx_frame_next_found = 0;
        tx_frame_next_session = tx_frame_session;
        for (int offset = 0; offset < NUM_SESSIONS; offset = offset + 1) begin
            int index;
            index = tx_frame_session + offset + 1;
            if (index >= NUM_SESSIONS) begin
                index = index - NUM_SESSIONS;
            end
            if (!tx_frame_next_found && tx_udp_next_valid[index] &&
                session_enable[index] && !session_reset_request[index]) begin
                tx_frame_next_found = 1'b1;
                tx_frame_next_session = index;
            end
        end
        tx_select_found = 0;
        tx_select_session = 0;
        for (int offset = 0; offset < NUM_SESSIONS; offset = offset + 1) begin
            int index;
            index = tx_rr_ptr + offset;
            if (index >= NUM_SESSIONS) begin
                index = index - NUM_SESSIONS;
            end
            if (!tx_select_found && tx_udp_valid[index]) begin
                tx_select_found = 1'b1;
                tx_select_session = index;
            end
        end

        tx_udp_ready = 0;
        m_udp_axis_tdata = 0;
        m_udp_axis_tkeep = 0;
        m_udp_axis_tvalid = 0;
        m_udp_axis_tlast = 0;
        m_udp_axis_tuser = 0;
        m_udp_axis_frame_len = 0;
        if (tx_frame_active) begin
            m_udp_axis_tdata = tx_udp_data[tx_frame_session];
            m_udp_axis_tkeep = tx_udp_keep[tx_frame_session];
            m_udp_axis_tvalid = tx_udp_valid[tx_frame_session];
            m_udp_axis_tlast = tx_udp_last[tx_frame_session];
            m_udp_axis_tuser = tx_udp_user[tx_frame_session];
            m_udp_axis_frame_len = tx_udp_frame_len[tx_frame_session];
            tx_udp_ready[tx_frame_session] = m_udp_axis_tready;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            tx_frame_active <= 0;
            tx_frame_session <= 0;
            tx_rr_ptr <= 0;
        end else begin
            if (!tx_frame_active && tx_select_valid &&
                !session_reset_request[tx_select_session] &&
                session_enable[tx_select_session]) begin
                tx_frame_active <= 1'b1;
                tx_frame_session <= tx_select_session;
            end
            if (tx_frame_active && !session_enable[tx_frame_session]) begin
                tx_frame_active <= 0;
            end else if (tx_frame_active && m_udp_axis_tvalid && m_udp_axis_tready &&
                         m_udp_axis_tlast) begin
                tx_frame_active <= tx_frame_next_found;
                tx_frame_session <= tx_frame_next_session;
                if (tx_frame_session == NUM_SESSIONS-1) begin
                    tx_rr_ptr <= 0;
                end else begin
                    tx_rr_ptr <= tx_frame_session + 1'b1;
                end
            end
        end
    end

    generate
        for (genvar session = 0; session < NUM_SESSIONS; session = session + 1) begin : g_session
            assign session_reset_request[session] = session_reconnect_valid[session] &&
                                                    !cfg_reconnect_mode[session];
            assign session_reconnect_allow[session] =
                !(tx_frame_active && tx_frame_session == session) && !tx_udp_valid[session];
            assign session_reconnect_ready[session] = session_reconnect_ready_int[session] &&
                                                      session_reconnect_allow[session];
            assign rx_session_credit[session*16 +: 16] =
                cfg_rcv_wnd[session*16 +: 16] > RCV_SLOTS/2 ? RCV_SLOTS :
                (cfg_rcv_wnd[session*16 +: 16] << 1);
            wire logic [63:0] session_rx_mem_read_data;
            wire logic [63:0] session_tx_mem_read_data;
            assign rx_pool_payload_slot[session*RCV_SLOT_W +: RCV_SLOT_W] = rx_payload_slot[session];
            assign rx_pool_payload_offset[session*16 +: 16] = rx_payload_offset[session];
            assign rx_pool_payload_data[session*64 +: 64] = rx_payload_data[session];
            assign rx_pool_payload_keep[session*8 +: 8] = rx_payload_keep[session];
            assign rx_pool_payload_last[session] = rx_payload_last[session];
            assign rx_pool_mem_read_slot[session*RCV_SLOT_W +: RCV_SLOT_W] = rx_mem_read_slot[session];
            assign rx_pool_mem_read_offset[session*16 +: 16] = rx_mem_read_offset[session];
            assign rx_pool_mem_read_bytes[session*4 +: 4] = rx_mem_read_bytes[session];
            assign tx_pool_payload_slot[session*SND_SLOT_W +: SND_SLOT_W] = tx_payload_slot[session];
            assign tx_pool_payload_offset[session*16 +: 16] = tx_payload_offset[session];
            assign tx_pool_payload_data[session*64 +: 64] = tx_payload_data[session];
            assign tx_pool_payload_keep[session*8 +: 8] = tx_payload_keep[session];
            assign tx_pool_payload_last[session] = tx_payload_last[session];
            assign tx_pool_mem_read_slot[session*SND_SLOT_W +: SND_SLOT_W] = tx_mem_read_slot[session];
            assign tx_pool_mem_read_offset[session*16 +: 16] = tx_mem_read_offset[session];
            assign tx_pool_mem_read_bytes[session*4 +: 4] = tx_mem_read_bytes[session];
            if (NUM_BANKS == 0) begin : g_static_read_data
                assign session_rx_mem_read_data = shared_rx_mem_read_data;
                assign session_tx_mem_read_data = shared_tx_mem_read_data;
            end else begin : g_dynamic_read_data
                assign session_rx_mem_read_data = dynamic_rx_mem_read_data[session*64 +: 64];
                assign session_tx_mem_read_data = dynamic_tx_mem_read_data[session*64 +: 64];
            end
            assign core_tx_udp_ready[session] = tx_udp_count_reg[session] != 2;
            always_comb begin
                tx_udp_valid[session] = tx_udp_count_reg[session] != 0;
                tx_udp_next_valid[session] = tx_udp_count_reg[session] > 1 ||
                                             (tx_udp_count_reg[session] == 1 &&
                                              !tx_udp_ready[session]);
                tx_udp_data[session] = tx_udp_data_fifo[session][tx_udp_read_ptr_reg[session]];
                tx_udp_keep[session] = tx_udp_keep_fifo[session][tx_udp_read_ptr_reg[session]];
                tx_udp_last[session] = tx_udp_last_fifo[session][tx_udp_read_ptr_reg[session]];
                tx_udp_user[session] = tx_udp_user_fifo[session][tx_udp_read_ptr_reg[session]];
                tx_udp_frame_len[session] = tx_udp_frame_len_fifo[session][tx_udp_read_ptr_reg[session]];
            end
            always_ff @(posedge clk) begin
                if (rst || !session_enable[session] ||
                    (session_reset_request[session] && session_reconnect_allow[session])) begin
                    tx_udp_read_ptr_reg[session] <= 1'b0;
                    tx_udp_write_ptr_reg[session] <= 1'b0;
                    tx_udp_count_reg[session] <= 0;
                    tx_udp_in_frame_reg[session] <= 1'b0;
                    tx_udp_frame_len_reg[session] <= 0;
                    for (int entry = 0; entry < 2; entry = entry + 1) begin
                        tx_udp_data_fifo[session][entry] <= 0;
                        tx_udp_keep_fifo[session][entry] <= 0;
                        tx_udp_last_fifo[session][entry] <= 1'b0;
                        tx_udp_user_fifo[session][entry] <= 1'b0;
                        tx_udp_frame_len_fifo[session][entry] <= 0;
                    end
                end else begin
                    if (core_tx_udp_valid[session] && core_tx_udp_ready[session]) begin
                        tx_udp_data_fifo[session][tx_udp_write_ptr_reg[session]] <= core_tx_udp_data[session];
                        tx_udp_keep_fifo[session][tx_udp_write_ptr_reg[session]] <= core_tx_udp_keep[session];
                        tx_udp_last_fifo[session][tx_udp_write_ptr_reg[session]] <= core_tx_udp_last[session];
                        tx_udp_user_fifo[session][tx_udp_write_ptr_reg[session]] <= core_tx_udp_user[session];
                        tx_udp_frame_len_fifo[session][tx_udp_write_ptr_reg[session]] <=
                            tx_udp_in_frame_reg[session] ? tx_udp_frame_len_reg[session] :
                                                         core_tx_udp_frame_len[session];
                        if (!tx_udp_in_frame_reg[session]) begin
                            tx_udp_frame_len_reg[session] <= core_tx_udp_frame_len[session];
                        end
                        tx_udp_in_frame_reg[session] <= !core_tx_udp_last[session];
                        tx_udp_write_ptr_reg[session] <= ~tx_udp_write_ptr_reg[session];
                    end
                    if (tx_udp_valid[session] && tx_udp_ready[session]) begin
                        tx_udp_read_ptr_reg[session] <= ~tx_udp_read_ptr_reg[session];
                    end
                    case ({core_tx_udp_valid[session] && core_tx_udp_ready[session],
                           tx_udp_valid[session] && tx_udp_ready[session]})
                        2'b10: tx_udp_count_reg[session] <= tx_udp_count_reg[session] + 1'b1;
                        2'b01: tx_udp_count_reg[session] <= tx_udp_count_reg[session] - 1'b1;
                        default: tx_udp_count_reg[session] <= tx_udp_count_reg[session];
                    endcase
                end
            end
            kcp_session #(
                .RCV_SLOTS(RCV_SLOTS), .SND_SLOTS(SND_SLOTS), .MTU(MTU), .MSS(MSS),
                .RX_ACK_DEPTH(RX_ACK_DEPTH), .RX_EVENT_DEPTH(RX_EVENT_DEPTH),
                .RX_PENDING_DEPTH(RX_PENDING_DEPTH),
                .MEM_READ_LATENCY(NUM_BANKS == 0 ? 1 : 0)
            ) u_session (
                .clk(clk), .rst(rst), .session_enable(session_enable[session]),
                .session_reconnect_valid(session_reconnect_valid[session] &&
                                         session_reconnect_allow[session]),
                .session_reconnect_ready(session_reconnect_ready_int[session]),
                .cfg_reconnect_mode(cfg_reconnect_mode[session]),
                .cfg_conv(cfg_conv[session*32 +: 32]),
                .cfg_snd_wnd(cfg_snd_wnd[session*16 +: 16]),
                .cfg_rcv_wnd(cfg_rcv_wnd[session*16 +: 16]),
                .cfg_nocwnd(cfg_nocwnd), .cfg_stream(cfg_stream[session]),
                .cfg_nodelay(cfg_nodelay), .cfg_fastresend(cfg_fastresend),
                .cfg_fastlimit(cfg_fastlimit), .cfg_dead_link(cfg_dead_link),
                .cfg_interval_ms(cfg_interval_ms), .cfg_min_rto_ms(cfg_min_rto_ms),
                .cfg_keepalive_interval_ms(cfg_keepalive_interval_ms),
                .cfg_keepalive_timeout_ms(cfg_keepalive_timeout_ms), .current_ms(current_ms),
                .cfg_rcv_nxt_valid(cfg_rcv_nxt_valid[session]),
                .cfg_rcv_nxt(cfg_rcv_nxt[session*32 +: 32]),
                .s_msg_valid(s_msg_valid[session]), .s_msg_ready(s_msg_ready[session]),
                .s_msg_length(s_msg_length[session*32 +: 32]),
                .s_tx_axis_tdata(s_tx_axis_tdata[session*64 +: 64]),
                .s_tx_axis_tkeep(s_tx_axis_tkeep[session*8 +: 8]),
                .s_tx_axis_tvalid(s_tx_axis_tvalid[session]),
                .s_tx_axis_tready(s_tx_axis_tready[session]),
                .s_tx_axis_tlast(s_tx_axis_tlast[session]), .tx_msg_done(tx_msg_done[session]),
                .m_msg_valid(m_msg_valid[session]), .m_msg_ready(m_msg_ready[session]),
                .m_msg_length(m_msg_length[session*32 +: 32]),
                .m_msg_fragments(m_msg_fragments[session*8 +: 8]),
                .m_rx_axis_tdata(m_rx_axis_tdata[session*64 +: 64]),
                .m_rx_axis_tkeep(m_rx_axis_tkeep[session*8 +: 8]),
                .m_rx_axis_tvalid(m_rx_axis_tvalid[session]),
                .m_rx_axis_tready(m_rx_axis_tready[session]),
                .m_rx_axis_tlast(m_rx_axis_tlast[session]), .rx_msg_done(rx_msg_done[session]),
                .s_udp_axis_tdata(s_udp_axis_tdata), .s_udp_axis_tkeep(s_udp_axis_tkeep),
                .s_udp_axis_tvalid(rx_udp_valid[session]), .s_udp_axis_tready(rx_udp_ready[session]),
                .s_udp_axis_tlast(s_udp_axis_tlast), .s_udp_axis_tuser(s_udp_axis_tuser),
                .m_udp_axis_tdata(core_tx_udp_data[session]), .m_udp_axis_tkeep(core_tx_udp_keep[session]),
                .m_udp_axis_tvalid(core_tx_udp_valid[session]), .m_udp_axis_tready(core_tx_udp_ready[session]),
                .m_udp_axis_tlast(core_tx_udp_last[session]), .m_udp_axis_tuser(core_tx_udp_user[session]),
                .m_udp_axis_frame_len(core_tx_udp_frame_len[session]),
                .rx_payload_write(rx_payload_write[session]), .rx_payload_slot(rx_payload_slot[session]),
                .rx_payload_offset(rx_payload_offset[session]), .rx_payload_data(rx_payload_data[session]),
                .rx_payload_keep(rx_payload_keep[session]), .rx_payload_last(rx_payload_last[session]),
                .rx_payload_write_ready(rx_payload_write_ready[session]),
                .rx_mem_read_valid(rx_mem_read_valid[session]), .rx_mem_read_ready(rx_mem_read_ready[session]),
                .rx_mem_read_slot(rx_mem_read_slot[session]), .rx_mem_read_offset(rx_mem_read_offset[session]),
                .rx_mem_read_bytes(rx_mem_read_bytes[session]),
                .rx_mem_read_data(session_rx_mem_read_data),
                .rx_mem_read_response_valid(rx_mem_read_response_valid[session]),
                .tx_payload_write(tx_payload_write[session]), .tx_payload_slot(tx_payload_slot[session]),
                .tx_payload_offset(tx_payload_offset[session]), .tx_payload_data(tx_payload_data[session]),
                .tx_payload_keep(tx_payload_keep[session]), .tx_payload_last(tx_payload_last[session]),
                .tx_payload_write_ready(tx_payload_write_ready[session]),
                .tx_mem_read_valid(tx_mem_read_valid[session]), .tx_mem_read_ready(tx_mem_read_ready[session]),
                .tx_mem_read_slot(tx_mem_read_slot[session]), .tx_mem_read_offset(tx_mem_read_offset[session]),
                .tx_mem_read_bytes(tx_mem_read_bytes[session]),
                .tx_mem_read_data(session_tx_mem_read_data),
                .tx_mem_read_response_valid(tx_mem_read_response_valid[session]),
                .snd_una(snd_una[session*32 +: 32]), .snd_nxt(snd_nxt[session*32 +: 32]),
                .rcv_nxt(rcv_nxt[session*32 +: 32]), .rmt_wnd(rmt_wnd[session*16 +: 16]),
                .rcv_wnd(rcv_wnd[session*16 +: 16]),
                .inflight_count(inflight_count[session*32 +: 32]),
                .queued_count(queued_count[session*16 +: 16]),
                .slot_count(slot_count[session*16 +: 16]), .rx_slot_allocated(rx_slot_allocated[session]),
                .tx_slot_valid(tx_slot_valid[session]), .srtt_ms(), .rttval_ms(), .rto_ms(),
                .cwnd(), .ssthresh(), .dead_link(dead_link[session]), .peer_seen(), .last_rx_ms(),
                .keepalive_dead_link(), .stat_keepalive_count(), .stat_timeout_count(),
                .stat_fast_count(), .stat_ack_datagram_count(), .stat_ack_segment_count(),
                .stat_packet_error_count(), .error_valid(error_valid[session]),
                .error_code(error_code[session*4 +: 4]), .error_sticky(error_sticky[session]),
                .busy(busy[session]), .session_active(session_active[session])
            );
            assign rx_slot_valid_packed[session*RCV_SLOTS +: RCV_SLOTS] = rx_slot_allocated[session];
            assign tx_slot_valid_packed[session*SND_SLOTS +: SND_SLOTS] = tx_slot_valid[session];
        end
    endgenerate
endmodule

`default_nettype wire
