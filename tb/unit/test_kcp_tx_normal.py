import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from test_kcp_tx_core import TxHarness, decode_data_frame


MSS = 16
MASK32 = 0xFFFFFFFF


def official_ca(cwnd, incr, rmt_wnd):
    if cwnd < rmt_wnd:
        base = max(incr, MSS)
        incr = (base + ((MSS * MSS) & MASK32) // base + MSS // 16) & MASK32
        limit = (((cwnd + 1) & MASK32) * MSS) & MASK32
        if limit <= incr:
            cwnd = ((incr + MSS - 1) & MASK32) // MSS
        if cwnd > rmt_wnd:
            cwnd = rmt_wnd
            incr = (rmt_wnd * MSS) & MASK32
    if cwnd < 1:
        cwnd = 1
        incr = MSS
    return cwnd, incr


def next_probe_wait(value):
    value = max(value, 5000)
    return min(value + value // 2, 120000)


def assert_probe_frame(frame, command):
    data = frame["data"]
    assert len(data) == 24
    assert int.from_bytes(data[0:4], "little") == 0x11223344
    assert data[4] == command
    assert data[5] == 0
    assert int.from_bytes(data[6:8], "little") == 128
    assert data[8:16] == bytes(8)
    assert int.from_bytes(data[16:20], "little") == 7
    assert data[20:24] == bytes(4)


async def send_input_with_wnd(harness, sn, ts, una, wnd):
    dut = harness.dut
    await FallingEdge(dut.clk)
    dut.s_input_cmd.value = 82
    dut.s_input_sn.value = sn
    dut.s_input_ts.value = ts
    dut.s_input_una.value = una
    dut.s_input_wnd.value = wnd
    dut.s_input_valid.value = 1
    while True:
        await RisingEdge(dut.clk)
        if dut.s_input_ready.value:
            break
        await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.s_input_valid.value = 0


def deposit_congestion(dut, cwnd, incr, ssthresh=2):
    dut.dut.window.cwnd.value = cwnd
    dut.dut.window.ssthresh.value = ssthresh
    dut.dut.window.incr.value = incr


async def normal_harness(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    dut.cfg_nocwnd.value = 0
    dut.current_ms.value = 100
    return harness


def assert_congestion(dut, cwnd, ssthresh, incr):
    actual = (dut.cwnd.value.integer, dut.ssthresh.value.integer, dut.dbg_incr.value.integer)
    expected = (cwnd, ssthresh, incr)
    assert actual == expected, f"congestion actual={actual}, expected={expected}"


async def wait_ca_complete(harness):
    await harness.wait_until(lambda: harness.dut.dbg_ca_busy.value.integer == 0, limit=200)


async def wait_retrans_round_complete(harness):
    await harness.wait_until(
        lambda: harness.dut.dbg_retrans_round_commit.value.integer == 1,
        limit=1000,
    )


async def complete_pending_ack_before_timeout(harness):
    dut = harness.dut
    await harness.wait_until(lambda: dut.s_packet_ready.value.integer == 1)
    dut.s_packet_done.value = 0
    assert dut.dbg_retrans_round_active.value.integer == 0
    if dut.dbg_ca_busy.value.integer:
        await harness.wait_until(lambda: dut.dbg_retrans_round_active.value.integer == 1)
        assert dut.dbg_ca_busy.value.integer == 1
        await harness.wait_until(lambda: dut.dbg_ca_state.value.integer == 4)
    assert_congestion(dut, cwnd=4, ssthresh=2, incr=69)
    await wait_retrans_round_complete(harness)
    assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
    for _ in range(40):
        await RisingEdge(dut.clk)
        assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
        assert dut.dbg_ca_busy.value.integer == 0


async def send_and_ack(harness):
    dut = harness.dut
    sn = dut.snd_nxt.value.integer
    frame_count = len(harness.frames)
    await harness.send_message(f"segment-{sn}".encode())
    await harness.wait_frames(frame_count + 1)
    await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
    await harness.send_input(sn=sn, ts=dut.current_ms.value.integer, una=sn + 1)
    await harness.packet_done()
    await wait_ca_complete(harness)
    assert dut.snd_una.value.integer == sn + 1


@cocotb.test()
async def tx_normal_cwnd_limits_new_segment_allocation(dut):
    harness = await normal_harness(dut)
    try:
        assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
        await harness.send_message(b"zero")
        await harness.wait_frames(1)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        assert dut.snd_nxt.value.integer == 1
        assert dut.snd_una.value.integer == 0

        await harness.descriptor(4)
        for _ in range(20):
            await RisingEdge(dut.clk)
            assert dut.snd_nxt.value.integer == 1
            assert len(harness.frames) == 1

        await harness.send_input(sn=0, ts=100, una=1)
        await harness.packet_done()
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)
        await harness.beat(b"one!", last=True)
        await harness.wait_frames(2)
        header, payload = decode_data_frame(harness.frames[1])
        assert header[5] == 1
        assert payload == b"one!"
        assert dut.snd_nxt.value.integer == 2
        assert dut.snd_una.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_ack_growth_uses_official_integer_formulas(dut):
    harness = await normal_harness(dut)
    try:
        await send_and_ack(harness)
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)

        await harness.send_message(b"one")
        await harness.send_message(b"two")
        await harness.wait_frames(3)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        await harness.send_input(sn=1, ts=100, una=2)
        await harness.send_input(sn=2, ts=100, una=3)
        await harness.packet_done()
        await wait_ca_complete(harness)
        assert dut.snd_una.value.integer == 3
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=41)

        await send_and_ack(harness)
        assert_congestion(dut, cwnd=3, ssthresh=2, incr=48)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_fast_retransmit_applies_official_backoff(dut):
    harness = await normal_harness(dut)
    try:
        for _ in range(6):
            await send_and_ack(harness)
        assert_congestion(dut, cwnd=4, ssthresh=2, incr=64)
        assert dut.snd_una.value.integer == 6
        assert dut.snd_nxt.value.integer == 6

        dut.cfg_fastresend.value = 1
        frame_count = len(harness.frames)
        for index in range(4):
            await harness.send_message(f"data-{index}".encode())
        await harness.wait_frames(frame_count + 4)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await harness.send_input(sn=9, ts=100, una=6)
        await harness.packet_done()
        await harness.wait_until(lambda: dut.stat_fast_count.value.integer == 1)
        await wait_retrans_round_complete(harness)
        assert dut.snd_una.value.integer == 6
        assert dut.snd_nxt.value.integer == 10
        assert_congestion(dut, cwnd=3, ssthresh=2, incr=48)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_timeout_backs_off_only_when_retransmission_starts(dut):
    harness = await normal_harness(dut)
    try:
        await send_and_ack(harness)
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)

        await harness.send_message(b"timeout")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        dut.current_ms.value = 1000
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_reason.value.integer == 1 and
            dut.m_udp_axis_tvalid.value.integer == 1
        ))
        assert dut.stat_timeout_count.value.integer == 0
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_until(lambda: dut.stat_timeout_count.value.integer == 1)
        await wait_retrans_round_complete(harness)
        assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_ack_growth_precedes_timeout_round(dut):
    harness = await normal_harness(dut)
    try:
        deposit_congestion(dut, cwnd=2, incr=32)
        await harness.send_message(b"zero")
        await harness.send_message(b"one!")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await harness.send_input(sn=0, ts=100, una=1)
        await harness.wait_until(lambda: (
            dut.dbg_window_state.value.integer == 0 and
            dut.snd_una.value.integer == 1
        ))
        assert dut.snd_nxt.value.integer == 2
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)

        await FallingEdge(dut.clk)
        dut.current_ms.value = 1000
        dut.s_packet_done.value = 1
        await harness.wait_until(lambda: dut.s_packet_ready.value.integer == 1)
        dut.s_packet_done.value = 0
        assert dut.dbg_retrans_round_active.value.integer == 0
        assert dut.dbg_ca_busy.value.integer == 1
        await harness.wait_until(
            lambda: dut.dbg_retrans_round_active.value.integer == 1
        )
        assert dut.dbg_ca_busy.value.integer == 1
        assert dut.s_packet_ready.value.integer == 0

        await harness.wait_until(lambda: dut.dbg_ca_state.value.integer == 4)
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=41)
        await wait_retrans_round_complete(harness)
        assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
        for _ in range(40):
            await RisingEdge(dut.clk)
            assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
            assert dut.dbg_ca_busy.value.integer == 0
    finally:
        dut.s_packet_done.value = 0
        harness.close()


@cocotb.test()
async def tx_normal_input_datagram_precedes_timeout_round(dut):
    harness = await normal_harness(dut)
    try:
        deposit_congestion(dut, cwnd=4, incr=64)
        await harness.send_message(b"zero")
        await harness.send_message(b"one!")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await harness.send_input(sn=0, ts=100, una=1)
        dut.current_ms.value = 1000
        await FallingEdge(dut.clk)
        assert dut.dbg_retrans_round_active.value.integer == 0
        assert dut.dbg_window_state.value.integer != 0
        dut.s_packet_done.value = 1
        await complete_pending_ack_before_timeout(harness)
        assert [event[0] for event in harness.request_starts] == [0, 1, 1]
        assert len(harness.frames) == 3
    finally:
        dut.s_packet_done.value = 0
        harness.close()


@cocotb.test()
async def tx_normal_ack_precedes_rto_with_active_initial_send(dut):
    harness = await normal_harness(dut)
    try:
        deposit_congestion(dut, cwnd=4, incr=64)
        await harness.send_message(b"zero")
        await harness.send_message(b"one!")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        await harness.send_message(b"two")
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 2 and
            dut.dbg_active_reason.value.integer == 0 and
            dut.m_udp_axis_tvalid.value.integer == 1
        ))
        await harness.send_input(sn=0, ts=100, una=1)
        await harness.wait_until(lambda: (
            dut.dbg_window_state.value.integer == 0 and
            dut.snd_una.value.integer == 1
        ))

        await FallingEdge(dut.clk)
        dut.current_ms.value = 1000
        dut.s_packet_done.value = 1
        for _ in range(5):
            await RisingEdge(dut.clk)
            assert dut.dbg_retrans_round_active.value.integer == 0
            assert dut.dbg_active_valid.value.integer == 1
            assert dut.dbg_active_sn.value.integer == 2
            assert_congestion(dut, cwnd=4, ssthresh=2, incr=64)

        scan_sn = dut.dut.window.scan_sn_reg.value.integer
        assert scan_sn == 2, f"scan_sn={scan_sn}"
        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await complete_pending_ack_before_timeout(harness)
        assert [event[0] for event in harness.request_starts] == [0, 1, 2, 1]
        assert len(harness.frames) == 4
    finally:
        dut.s_packet_done.value = 0
        harness.close()


@cocotb.test()
async def tx_normal_ack_precedes_rto_with_queued_initial_send(dut):
    harness = await normal_harness(dut)
    try:
        deposit_congestion(dut, cwnd=4, incr=64)
        await harness.send_message(b"zero")
        await harness.wait_frames(1)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await harness.send_message(b"")
        await harness.wait_until(lambda: len(harness.request_starts) == 2)
        dut.m_udp_axis_tready.value = 0
        await harness.send_message(b"two")
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 1 and
            dut.dbg_active_reason.value.integer == 0 and
            dut.dbg_req_valid.value.integer == 1 and
            dut.dbg_req_sn.value.integer == 2 and
            dut.dbg_req_reason.value.integer == 0 and
            dut.dbg_slot1_xmit.value.integer == 1
        ))
        await harness.send_input(sn=0, ts=100, una=1)
        await harness.wait_until(lambda: (
            dut.dbg_window_state.value.integer == 0 and
            dut.snd_una.value.integer == 1
        ))

        await FallingEdge(dut.clk)
        dut.current_ms.value = 1000
        dut.s_packet_done.value = 1
        dut.m_udp_axis_tready.value = 1
        for _ in range(16):
            await FallingEdge(dut.clk)
            if dut.m_udp_axis_tvalid.value.integer and dut.m_udp_axis_tlast.value.integer:
                break
        else:
            assert False, "SN1 did not reach its final UDP beat"
        dut.m_udp_axis_tready.value = 0
        assert dut.dbg_active_valid.value.integer == 1
        assert dut.dbg_req_valid.value.integer == 1

        for _ in range(16):
            if dut.dut.window.scan_sn_reg.value.integer == 2:
                break
            await FallingEdge(dut.clk)
        else:
            assert False, "scanner did not reach the send-window wrap point"
        dut.m_udp_axis_tready.value = 1
        await FallingEdge(dut.clk)
        assert dut.dbg_active_valid.value.integer == 1
        assert dut.dbg_active_sn.value.integer == 1
        assert dut.dbg_request_done.value.integer == 1
        assert dut.dbg_req_valid.value.integer == 1
        assert dut.dbg_req_sn.value.integer == 2
        assert dut.dbg_req_reason.value.integer == 0
        assert dut.dut.window.scan_sn_reg.value.integer == 1

        await FallingEdge(dut.clk)
        assert dut.dbg_retrans_round_active.value.integer == 0
        assert dut.dbg_active_valid.value.integer == 1
        assert dut.dbg_active_sn.value.integer == 2
        assert dut.dbg_active_reason.value.integer == 0
        assert dut.dbg_req_valid.value.integer == 0
        assert_congestion(dut, cwnd=4, ssthresh=2, incr=64)
        await complete_pending_ack_before_timeout(harness)
        assert [event[0] for event in harness.request_starts] == [0, 1, 2, 1]
        assert len(harness.frames) == 4
    finally:
        dut.s_packet_done.value = 0
        harness.close()


@cocotb.test()
async def tx_normal_iterative_ca_matches_reference_boundary_vectors(dut):
    harness = await normal_harness(dut)
    vectors = [
        (2, 32, 128),
        (2, 41, 128),
        (2, 1, 128),
        (3, 48, 128),
        (2, 100, 4),
        (2, 0xFFFFFFFF, 128),
        (2, 0xFFFFFFF0, 128),
        (2, 32, 0),
    ]
    try:
        for cwnd, incr, rmt_wnd in vectors:
            await harness.reset()
            dut.cfg_nocwnd.value = 0
            dut.current_ms.value = 100
            deposit_congestion(dut, cwnd, incr)
            await harness.send_message(b"vector")
            await harness.wait_frames(1)
            await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
            await send_input_with_wnd(harness, sn=0, ts=100, una=1, wnd=rmt_wnd)
            await harness.packet_done()
            await wait_ca_complete(harness)
            expected_cwnd, expected_incr = official_ca(cwnd, incr, rmt_wnd)
            assert_congestion(dut, expected_cwnd, 2, expected_incr)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_iterative_ca_backpressures_packet_done(dut):
    harness = await normal_harness(dut)
    try:
        await send_and_ack(harness)
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)
        await harness.send_message(b"ca")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        await harness.send_input(sn=1, ts=100, una=2)
        await harness.packet_done()
        assert dut.dbg_ca_busy.value.integer == 1
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)

        await FallingEdge(dut.clk)
        dut.s_packet_done.value = 1
        cycles = 0
        while True:
            await RisingEdge(dut.clk)
            cycles += 1
            if dut.s_packet_ready.value.integer:
                break
            assert dut.s_packet_ready.value.integer == 0
            assert dut.dbg_ca_busy.value.integer == 1
            assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)
        await FallingEdge(dut.clk)
        dut.s_packet_done.value = 0
        assert cycles >= 32
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=41)
        assert dut.dbg_ca_busy.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_retransmission_waits_for_ca_commit_under_backpressure(dut):
    harness = await normal_harness(dut)
    try:
        deposit_congestion(dut, cwnd=2, incr=41)
        await harness.send_message(b"first")
        await harness.send_message(b"second")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        await harness.send_input(sn=0, ts=100, una=1)
        await harness.packet_done()
        assert dut.dbg_ca_busy.value.integer == 1

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        dut.current_ms.value = 1000
        await harness.wait_until(lambda: (
            dut.dbg_ca_busy.value.integer == 1 and
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_reason.value.integer == 1 and
            dut.m_udp_axis_tvalid.value.integer == 1
        ))
        signature = harness.udp_signature()
        assert dut.stat_timeout_count.value.integer == 0
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=41)

        await FallingEdge(dut.clk)
        dut.s_packet_done.value = 1
        for _ in range(5):
            await RisingEdge(dut.clk)
            assert dut.s_packet_ready.value.integer == 0
            assert harness.udp_signature() == signature
            assert dut.stat_timeout_count.value.integer == 0

        await harness.wait_until(lambda: dut.dbg_ca_state.value.integer == 4)
        assert harness.udp_signature() == signature
        assert dut.s_packet_ready.value.integer == 0
        dut.m_udp_axis_tready.value = 1
        await RisingEdge(dut.clk)
        assert dut.dbg_request_start.value.integer == 1
        assert dut.s_packet_ready.value.integer == 0
        await FallingEdge(dut.clk)
        assert dut.stat_timeout_count.value.integer == 1
        assert_congestion(dut, cwnd=3, ssthresh=2, incr=48)
        assert dut.dbg_ca_busy.value.integer == 0
        await wait_retrans_round_complete(harness)
        assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)

        while True:
            await RisingEdge(dut.clk)
            if dut.s_packet_ready.value.integer:
                break
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.s_packet_done.value = 0
        for _ in range(40):
            await RisingEdge(dut.clk)
            assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
            assert dut.dbg_ca_busy.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_nocwnd_does_not_start_iterative_divider(dut):
    harness = await normal_harness(dut)
    try:
        dut.cfg_nocwnd.value = 1
        deposit_congestion(dut, cwnd=2, incr=32)
        await harness.send_message(b"fast")
        await harness.wait_frames(1)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        await harness.send_input(sn=0, ts=100, una=1)
        await harness.packet_done()
        for _ in range(40):
            await RisingEdge(dut.clk)
            assert dut.dbg_ca_busy.value.integer == 0
        assert_congestion(dut, cwnd=2, ssthresh=2, incr=32)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_pending_ca_supplies_rto_prior_cwnd(dut):
    harness = await normal_harness(dut)
    try:
        deposit_congestion(dut, cwnd=4, incr=77)
        await harness.send_message(b"acked")
        await harness.send_message(b"timeout")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        await harness.send_input(sn=0, ts=100, una=1)
        await harness.packet_done()
        assert dut.dbg_ca_busy.value.integer == 1
        assert_congestion(dut, cwnd=4, ssthresh=2, incr=77)
        assert official_ca(4, 77, 128) == (6, 81)

        await FallingEdge(dut.clk)
        dut.current_ms.value = 1000
        await harness.wait_until(lambda: (
            dut.dbg_ca_busy.value.integer == 1 and
            dut.dbg_retrans_round_active.value.integer == 1 and
            dut.dbg_retrans_round_boundary.value.integer == 1 and
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_reason.value.integer == 1
        ))
        assert dut.stat_timeout_count.value.integer == 0
        assert_congestion(dut, cwnd=4, ssthresh=2, incr=77)

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_until(lambda: dut.stat_timeout_count.value.integer == 1)
        assert dut.dbg_retrans_round_lost.value.integer == 1
        await wait_retrans_round_complete(harness)
        assert_congestion(dut, cwnd=1, ssthresh=3, incr=16)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_multiple_timeouts_share_one_round_prior_cwnd(dut):
    harness = await normal_harness(dut)
    vectors = [(2, 2), (6, 2), (8, 3)]
    try:
        for initial_cwnd, timeout_count in vectors:
            await harness.reset()
            dut.cfg_nocwnd.value = 0
            dut.current_ms.value = 100
            deposit_congestion(dut, initial_cwnd, initial_cwnd * MSS)
            for index in range(timeout_count):
                await harness.send_message(f"timeout-{index}".encode())
            await harness.wait_frames(timeout_count)
            await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

            await FallingEdge(dut.clk)
            dut.m_udp_axis_tready.value = 0
            dut.current_ms.value = 1000
            await harness.wait_until(lambda: (
                dut.dbg_retrans_round_active.value.integer == 1 and
                dut.dbg_retrans_round_boundary.value.integer == 1 and
                dut.dbg_active_valid.value.integer == 1 and
                dut.dbg_active_reason.value.integer == 1 and
                dut.m_udp_axis_tvalid.value.integer == 1
            ))
            signature = harness.udp_signature()
            assert dut.stat_timeout_count.value.integer == 0
            assert_congestion(dut, initial_cwnd, 2, initial_cwnd * MSS)
            for _ in range(5):
                await RisingEdge(dut.clk)
                assert harness.udp_signature() == signature
                assert dut.stat_timeout_count.value.integer == 0

            await FallingEdge(dut.clk)
            dut.m_udp_axis_tready.value = 1
            await wait_retrans_round_complete(harness)
            assert dut.stat_timeout_count.value.integer == timeout_count
            assert_congestion(dut, 1, max(initial_cwnd // 2, 2), MSS)
    finally:
        harness.close()


@cocotb.test()
async def tx_normal_fast_and_timeout_same_round_lost_wins(dut):
    harness = await normal_harness(dut)
    try:
        dut.cfg_fastresend.value = 0
        deposit_congestion(dut, cwnd=4, incr=64)
        await harness.send_message(b"zero")
        await harness.wait_frames(1)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        await FallingEdge(dut.clk)
        dut.current_ms.value = 200
        await harness.send_message(b"one")
        await harness.send_message(b"two")
        await harness.wait_frames(3)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await harness.send_input(sn=2, ts=200, una=0)
        await harness.packet_done()
        await harness.wait_until(lambda: (
            dut.dbg_window_state.value.integer == 0 and
            dut.dbg_slot1_fastack.value.integer == 1
        ))
        assert dut.dbg_retrans_round_active.value.integer == 0

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        dut.cfg_fastresend.value = 1
        dut.current_ms.value = 350
        await harness.wait_until(lambda: (
            dut.dbg_retrans_round_active.value.integer == 1 and
            dut.dbg_retrans_round_boundary.value.integer == 1 and
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 0 and
            dut.dbg_active_reason.value.integer == 1 and
            dut.dbg_req_valid.value.integer == 1 and
            dut.dbg_req_sn.value.integer == 1 and
            dut.dbg_req_reason.value.integer == 2
        ))
        assert dut.stat_timeout_count.value.integer == 0
        assert dut.stat_fast_count.value.integer == 0
        assert_congestion(dut, cwnd=4, ssthresh=2, incr=64)

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_until(lambda: (
            dut.stat_timeout_count.value.integer == 1 and
            dut.stat_fast_count.value.integer == 1
        ))
        assert dut.dbg_retrans_round_lost.value.integer == 1
        assert dut.dbg_retrans_round_change.value.integer == 1
        await wait_retrans_round_complete(harness)
        assert_congestion(dut, cwnd=1, ssthresh=2, incr=16)
    finally:
        harness.close()


@cocotb.test()
async def tx_probe_wait_precompute_preserves_official_timeline(dut):
    harness = await normal_harness(dut)
    try:
        dut.m_udp_axis_tready.value = 0
        await FallingEdge(dut.clk)
        dut.dut.window.rmt_wnd.value = 0
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.dut.probe.probe_wait.value.integer == 5000
        assert dut.dut.probe.ts_probe_reg.value.integer == 5100
        assert dut.dut.probe.extended_wait.value.integer == 7500

        for _ in range(20):
            old_wait = dut.dut.probe.probe_wait.value.integer
            deadline = dut.dut.probe.ts_probe_reg.value.integer
            expected_wait = next_probe_wait(old_wait)
            await FallingEdge(dut.clk)
            dut.current_ms.value = deadline
            await RisingEdge(dut.clk)
            await FallingEdge(dut.clk)
            assert dut.dut.probe.probe_wait.value.integer == expected_wait
            assert dut.dut.probe.ts_probe_reg.value.integer == (
                deadline + expected_wait
            ) & MASK32
            assert dut.dut.probe.extended_wait.value.integer == (
                next_probe_wait(expected_wait)
            )

        assert dut.dut.probe.probe_wait.value.integer == 120000
        assert dut.dut.probe.extended_wait.value.integer == 120000
        await harness.wait_until(lambda: dut.m_udp_axis_tvalid.value.integer == 1)
        assert (dut.m_udp_axis_tdata.value.integer >> 32) & 0xFF == 83
        dut.m_udp_axis_tready.value = 1
        await harness.wait_frames(1)
        assert_probe_frame(harness.frames[0], 83)

        await FallingEdge(dut.clk)
        dut.dut.probe.probe_wait_level_reg.value = 0
        dut.dut.probe.ts_probe_reg.value = 0x00000010
        dut.current_ms.value = 0xFFFFFF00
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.dut.probe.probe_wait.value.integer == 5000
        assert dut.dut.probe.ts_probe_reg.value.integer == 0x00000010

        await FallingEdge(dut.clk)
        dut.dut.probe.ts_probe_reg.value = 0xFFFFFFF0
        dut.current_ms.value = 0x00000010
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.dut.probe.probe_wait.value.integer == 7500
        assert dut.dut.probe.ts_probe_reg.value.integer == (0x10 + 7500) & MASK32
    finally:
        dut.m_udp_axis_tready.value = 1
        dut.dut.window.rmt_wnd.value = 128
        harness.close()


@cocotb.test()
async def tx_probe_wins_responds_to_wask_and_window_reopen(dut):
    harness = await normal_harness(dut)
    try:
        await harness.send_input(sn=0, ts=100, cmd=83)
        await harness.wait_frames(1)
        assert_probe_frame(harness.frames[0], 84)

        await FallingEdge(dut.clk)
        dut.rx_wnd.value = 0
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.rx_wnd.value = 128
        await harness.wait_frames(2)
        assert_probe_frame(harness.frames[1], 84)
    finally:
        harness.close()


@cocotb.test()
async def tx_message_preloads_each_segment_length(dut):
    harness = await normal_harness(dut)
    payload = bytes(range(40))
    try:
        dut.cfg_nocwnd.value = 1
        await harness.send_message(payload)
        await harness.wait_frames(3)
        assert len(harness.frames) == 3
        for index, frame in enumerate(harness.frames):
            data = frame["data"]
            expected_length = 16 if index < 2 else 8
            assert data[4] == 81
            assert data[5] == 2 - index
            assert int.from_bytes(data[12:16], "little") == index
            assert int.from_bytes(data[20:24], "little") == expected_length
            assert data[24:] == payload[index * 16:(index + 1) * 16]
    finally:
        harness.close()
