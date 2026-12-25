import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge


async def reset(dut):
    dut.session_enable.value = 1
    dut.session_reconnect_valid.value = 0
    dut.cfg_reconnect_mode.value = 0
    dut.current_ms.value = 0
    dut.s_msg_valid.value = 0
    dut.s_msg_length.value = 0
    dut.s_tx_axis_tdata.value = 0
    dut.s_tx_axis_tkeep.value = 0
    dut.s_tx_axis_tvalid.value = 0
    dut.s_tx_axis_tlast.value = 0
    dut.m_udp_axis_tready.value = 1
    dut.rst.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await FallingEdge(dut.clk)


@cocotb.test()
async def tx_top_combines_tx_fatal_with_rx_sticky(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset(dut)
    assert dut.error_sticky.value.integer == 0
    assert dut.dbg_rx_error_sticky.value.integer == 0

    await FallingEdge(dut.clk)
    dut.s_msg_length.value = 8
    dut.s_msg_valid.value = 1
    await RisingEdge(dut.clk)
    assert dut.s_msg_ready.value.integer == 1
    await FallingEdge(dut.clk)
    dut.s_msg_valid.value = 0

    await FallingEdge(dut.clk)
    dut.s_tx_axis_tdata.value = int.from_bytes(b"abcdefgh", "little")
    dut.s_tx_axis_tkeep.value = 0xFF
    dut.s_tx_axis_tlast.value = 0
    dut.s_tx_axis_tvalid.value = 1
    while True:
        await RisingEdge(dut.clk)
        if dut.s_tx_axis_tready.value:
            break
        await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.s_tx_axis_tvalid.value = 0
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)

    assert dut.error_valid.value.integer == 1
    assert dut.error_code.value.integer == 2
    assert dut.error_sticky.value.integer == 1
    assert dut.dbg_tx_error_sticky.value.integer == 1
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    assert dut.error_valid.value.integer == 0
    assert dut.error_sticky.value.integer == 1
    assert dut.dbg_rx_error_sticky.value.integer == 0
    assert dut.s_msg_ready.value.integer == 0
    assert dut.snd_nxt.value.integer == 1
    assert dut.m_udp_axis_tvalid.value.integer == 0

    await reset(dut)
    assert dut.error_sticky.value.integer == 0
    assert dut.dbg_tx_error_sticky.value.integer == 0
    assert dut.s_msg_ready.value.integer == 1


async def send_message(dut, payload):
    await FallingEdge(dut.clk)
    dut.s_msg_length.value = len(payload)
    dut.s_msg_valid.value = 1
    while True:
        await RisingEdge(dut.clk)
        if dut.s_msg_ready.value:
            break
        await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.s_msg_valid.value = 0

    for offset in range(0, len(payload), 8):
        chunk = payload[offset:offset + 8]
        await FallingEdge(dut.clk)
        dut.s_tx_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
        dut.s_tx_axis_tkeep.value = (1 << len(chunk)) - 1
        dut.s_tx_axis_tlast.value = offset + len(chunk) == len(payload)
        dut.s_tx_axis_tvalid.value = 1
        while True:
            await RisingEdge(dut.clk)
            if dut.s_tx_axis_tready.value:
                break
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.s_tx_axis_tvalid.value = 0
        dut.s_tx_axis_tlast.value = 0
        dut.s_tx_axis_tkeep.value = 0

    for _ in range(100):
        await RisingEdge(dut.clk)
        if dut.dut.tx_msg_done.value:
            return
    raise TimeoutError("message did not enter the TX window")


@cocotb.test()
async def core_session_close_and_reopen_start_a_fresh_session(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset(dut)
    assert dut.session_active.value.integer == 1
    assert dut.s_msg_ready.value.integer == 1

    await send_message(dut, b"first!!!")
    assert dut.snd_nxt.value.integer == 1
    assert dut.error_sticky.value.integer == 0

    await FallingEdge(dut.clk)
    dut.session_enable.value = 0
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    assert dut.session_active.value.integer == 0
    assert dut.snd_nxt.value.integer == 0
    assert dut.s_msg_ready.value.integer == 0
    assert dut.error_sticky.value.integer == 0

    dut.s_msg_length.value = 8
    dut.s_msg_valid.value = 1
    await RisingEdge(dut.clk)
    assert dut.s_msg_ready.value.integer == 0
    await FallingEdge(dut.clk)
    dut.s_msg_valid.value = 0
    dut.session_enable.value = 1
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    assert dut.session_active.value.integer == 1
    assert dut.s_msg_ready.value.integer == 1

    await send_message(dut, b"second!!")
    assert dut.snd_nxt.value.integer == 1
    assert dut.error_sticky.value.integer == 0


async def reconnect(dut, mode):
    await FallingEdge(dut.clk)
    dut.cfg_reconnect_mode.value = mode
    dut.session_reconnect_valid.value = 1
    for _ in range(1000):
        await RisingEdge(dut.clk)
        if dut.session_reconnect_ready.value:
            break
        await FallingEdge(dut.clk)
    else:
        raise TimeoutError("core reconnect handshake timeout")
    await FallingEdge(dut.clk)
    dut.session_reconnect_valid.value = 0
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)


@cocotb.test()
async def core_reconnect_can_resume_or_discard_buffered_session(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset(dut)
    await send_message(dut, b"resume!!")
    assert dut.snd_nxt.value.integer == 1

    await reconnect(dut, 1)
    assert dut.session_active.value.integer == 1
    assert dut.snd_nxt.value.integer == 1
    for _ in range(1000):
        if dut.session_reconnect_ready.value:
            break
        await RisingEdge(dut.clk)
    else:
        raise TimeoutError("resume transmission did not finish")

    await reconnect(dut, 0)
    assert dut.session_active.value.integer == 1
    assert dut.snd_nxt.value.integer == 0
    for _ in range(10):
        await RisingEdge(dut.clk)
        assert dut.m_udp_axis_tvalid.value.integer == 0

    await send_message(dut, b"fresh!!")
    assert dut.snd_nxt.value.integer == 1
    assert dut.error_sticky.value.integer == 0


@cocotb.test()
async def core_resume_waits_for_active_network_frame(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset(dut)
    await FallingEdge(dut.clk)
    dut.m_udp_axis_tready.value = 0
    await send_message(dut, b"blocked!")
    for _ in range(100):
        await RisingEdge(dut.clk)
        if dut.m_udp_axis_tvalid.value.integer == 1:
            break
        await FallingEdge(dut.clk)
    else:
        raise TimeoutError("message did not produce a network frame")
    await FallingEdge(dut.clk)
    dut.cfg_reconnect_mode.value = 1
    dut.session_reconnect_valid.value = 1
    for _ in range(10):
        await RisingEdge(dut.clk)
        assert dut.session_reconnect_ready.value.integer == 0
        assert dut.snd_nxt.value.integer == 1

    await FallingEdge(dut.clk)
    dut.m_udp_axis_tready.value = 1
    for _ in range(100):
        await RisingEdge(dut.clk)
        if dut.session_reconnect_ready.value:
            break
        await FallingEdge(dut.clk)
    else:
        raise TimeoutError("stalled frame did not reach reconnect boundary")
    await FallingEdge(dut.clk)
    dut.session_reconnect_valid.value = 0
    assert dut.session_active.value.integer == 1
    assert dut.snd_nxt.value.integer == 1
