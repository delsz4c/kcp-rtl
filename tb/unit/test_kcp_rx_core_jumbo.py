import cocotb

from test_kcp_rx_core import encode_segment, start_harness, tx_fields


JUMBO_MTU = 9000
JUMBO_PAYLOAD = JUMBO_MTU - 24


@cocotb.test()
async def rx_core_jumbo_payload_with_backpressure(dut):
    harness = await start_harness(dut)
    payload = bytes(index & 0xFF for index in range(JUMBO_PAYLOAD))
    try:
        dut.m_axis_tready.value = 0
        await harness.send(encode_segment(81, 0x9000, 0, 0, 512, payload))
        assert await harness.finish(limit=20000) == (0, 0, 0)
        await harness.wait_for(lambda: dut.m_axis_tvalid.value.integer == 1)
        for _ in range(20):
            assert dut.m_axis_tvalid.value.integer == 1
            await cocotb.triggers.RisingEdge(dut.clk)
        dut.m_axis_tready.value = 1
        await harness.wait_for(lambda: len(harness.messages) == 1, limit=20000)
        assert harness.messages == [payload]
        assert harness.acks == [(0, 0x9000)]
        assert not harness.errors
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
    finally:
        harness.close()


@cocotb.test()
async def rx_core_jumbo_375_push_segments_do_not_overflow(dut):
    harness = await start_harness(dut)
    dut.cfg_rcv_wnd.value = 512
    datagram = b"".join(
        encode_segment(81, 0xA000 + index, index, 0, 512)
        for index in range(JUMBO_MTU // 24)
    )
    assert len(datagram) == JUMBO_MTU
    try:
        await harness.send(datagram)
        assert await harness.finish(limit=30000) == (0, 0, 0)
        await harness.wait_for(lambda: len(harness.tx_done) == 1, limit=30000)
        await harness.wait_for(lambda: len(harness.messages) == 375, limit=30000)
        expected_events = [
            tx_fields(81, 0xA000 + index, index, 0, 512)
            for index in range(375)
        ]
        assert len(harness.tx_events) == len(expected_events), (
            len(harness.tx_events), len(expected_events)
        )
        for index, (actual, expected) in enumerate(zip(harness.tx_events, expected_events)):
            assert actual == expected, (index, actual, expected)
        assert harness.acks == [(index, 0xA000 + index) for index in range(375)]
        assert harness.messages == [b""] * 375
        assert not harness.errors
        assert not harness.done
        assert dut.stat_packet_error_count.value.integer == 0
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0, limit=30000)
    finally:
        harness.close()
