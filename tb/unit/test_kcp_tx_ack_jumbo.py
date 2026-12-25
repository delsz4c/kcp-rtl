import cocotb
from cocotb.clock import Clock

from test_kcp_tx_ack_aggregate import AckHarness, decode_frame


@cocotb.test()
async def tx_ack_jumbo_full_datagram_rolls_to_next(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = AckHarness(dut)
    await harness.reset()
    harness.start()
    expected = [(index, 0x9000 + index) for index in range(376)]
    try:
        for index, (sn, ts) in enumerate(expected):
            # One more committed ACK than a full jumbo datagram can carry:
            # the first datagram is capped at 375 segments, the leftover
            # ACK forms the second datagram.
            harness.set_pending(376 if index < 375 else 1)
            await harness.send(sn, ts)
        await harness.wait_frames(2, limit=10000)
        decoded = [ack for frame in harness.frames for ack in decode_frame(frame)]
        assert decoded == expected
        assert [len(frame) for frame in harness.frames] == [9000, 24]
        assert dut.stat_ack_count.value.integer == len(expected)
        assert dut.stat_datagram_count.value.integer == 2
    finally:
        harness.close()
