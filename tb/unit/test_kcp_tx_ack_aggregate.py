import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge


CONV = 0x11223344


class AckHarness:
    def __init__(self, dut):
        self.dut = dut
        self.frames = []
        self.current = None
        self.tasks = []

    async def reset(self):
        dut = self.dut
        dut.cfg_conv.value = CONV
        dut.rx_nxt.value = 7
        dut.rx_wnd.value = 128
        dut.ack_pending.value = 0
        dut.s_ack_valid.value = 0
        dut.s_ack_sn.value = 0
        dut.s_ack_ts.value = 0
        dut.m_axis_tready.value = 1
        dut.rst.value = 1
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        dut.rst.value = 0
        await FallingEdge(dut.clk)

    def start(self):
        self.tasks.append(cocotb.start_soon(self._monitor()))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            if self.dut.m_axis_tvalid.value and self.dut.m_axis_tready.value:
                data = self.dut.m_axis_tdata.value.integer.to_bytes(8, "little")
                if self.current is None:
                    self.current = bytearray()
                self.current.extend(data)
                if self.dut.m_axis_tlast.value:
                    self.frames.append(bytes(self.current))
                    self.current = None

    def set_pending(self, count):
        # Mirrors the committed-ACK inventory the reorder stage reports; the
        # datagram target is latched from this value when a datagram starts.
        self.dut.ack_pending.value = count

    async def send(self, sn, ts):
        dut = self.dut
        await FallingEdge(dut.clk)
        dut.s_ack_sn.value = sn
        dut.s_ack_ts.value = ts
        dut.s_ack_valid.value = 1
        while True:
            await RisingEdge(dut.clk)
            if dut.s_ack_ready.value:
                break
        await FallingEdge(dut.clk)
        dut.s_ack_valid.value = 0

    async def wait_frames(self, count, limit=500):
        for _ in range(limit):
            if len(self.frames) >= count:
                await FallingEdge(self.dut.clk)
                return
            await RisingEdge(self.dut.clk)
        raise TimeoutError(f"expected {count} ACK frames, got {len(self.frames)}")

    def output_signature(self):
        dut = self.dut
        return (
            dut.m_axis_tdata.value.integer,
            dut.m_axis_tkeep.value.integer,
            dut.m_axis_tvalid.value.integer,
            dut.m_axis_tlast.value.integer,
        )


def decode_frame(frame):
    assert len(frame) % 24 == 0
    result = []
    for offset in range(0, len(frame), 24):
        conv, cmd, frg, wnd, ts, sn, una, length = struct.unpack_from(
            "<IBBHIIII", frame, offset
        )
        assert conv == CONV
        assert cmd == 82
        assert frg == 0
        assert wnd == 128
        assert una == 7
        assert length == 0
        result.append((sn, ts))
    return result


@cocotb.test()
async def tx_ack_datagram_covers_latched_pending(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = AckHarness(dut)
    await harness.reset()
    harness.start()
    try:
        for phase, (first, second) in enumerate(((10, 11), (12, 13))):
            harness.frames.clear()
            dut.m_axis_tready.value = 0
            harness.set_pending(2)
            if phase == 1:
                await harness.send(first, 100 + first)
                await FallingEdge(dut.clk)
                dut.m_axis_tready.value = 1
                await RisingEdge(dut.clk)
                await FallingEdge(dut.clk)
                dut.m_axis_tready.value = 0
                assert dut.header_index_reg.value.integer == 1
            else:
                dut.s_ack_sn.value = first
                dut.s_ack_ts.value = 100 + first
                dut.s_ack_valid.value = 1
                await RisingEdge(dut.clk)
                await FallingEdge(dut.clk)
                dut.s_ack_valid.value = 0
                assert dut.header_index_reg.value.integer == 0

            signature = harness.output_signature()
            assert signature[2] == 1
            await harness.send(second, 100 + second)
            for _ in range(4):
                await RisingEdge(dut.clk)
                assert harness.output_signature() == signature
            assert dut.s_ack_ready.value.integer == 0

            await FallingEdge(dut.clk)
            dut.m_axis_tready.value = 1
            await harness.wait_frames(1)
            assert decode_frame(harness.frames[0]) == [
                (first, 100 + first),
                (second, 100 + second),
            ]
        assert dut.stat_ack_count.value.integer == 4
        assert dut.stat_datagram_count.value.integer == 2
    finally:
        harness.close()


@cocotb.test()
async def tx_ack_surplus_ack_starts_next_datagram(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = AckHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_axis_tready.value = 1
        harness.set_pending(1)
        await harness.send(20, 200)
        for _ in range(20):
            await FallingEdge(dut.clk)
            if dut.header_index_reg.value.integer == 2 and dut.m_axis_tvalid.value:
                break
        else:
            raise TimeoutError("ACK did not reach its last header beat")

        dut.m_axis_tready.value = 0
        dut.s_ack_sn.value = 21
        dut.s_ack_ts.value = 201
        dut.s_ack_valid.value = 1
        signature = harness.output_signature()
        assert signature[3] == 1
        for _ in range(3):
            await RisingEdge(dut.clk)
            assert dut.s_ack_ready.value.integer == 0
            assert harness.output_signature() == signature

        await FallingEdge(dut.clk)
        dut.m_axis_tready.value = 1
        await RisingEdge(dut.clk)
        assert dut.s_ack_ready.value.integer == 0
        await FallingEdge(dut.clk)
        await RisingEdge(dut.clk)
        assert dut.s_ack_ready.value.integer == 1
        await FallingEdge(dut.clk)
        dut.s_ack_valid.value = 0

        await harness.wait_frames(2)
        assert [decode_frame(frame) for frame in harness.frames] == [
            [(20, 200)],
            [(21, 201)],
        ]
    finally:
        harness.close()


@cocotb.test()
async def tx_ack_random_backpressure_preserves_ack_order(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = AckHarness(dut)
    await harness.reset()
    harness.start()
    rng = random.Random(0xACCD)

    async def ready_driver():
        while True:
            await FallingEdge(dut.clk)
            dut.m_axis_tready.value = rng.randrange(4) != 0

    driver = cocotb.start_soon(ready_driver())
    harness.tasks.append(driver)
    try:
        expected = []
        sn = 0
        for _ in range(6):
            harness.set_pending(2)
            burst = [(sn + i, 0x3000 + sn + i) for i in range(2)]
            sn += 2
            for ack in burst:
                await harness.send(*ack)
            expected.extend(burst)
        await harness.wait_frames(6)
        decoded = [ack for frame in harness.frames for ack in decode_frame(frame)]
        assert decoded == expected
        assert dut.stat_ack_count.value.integer == len(expected)
        assert dut.stat_datagram_count.value.integer == len(harness.frames)
    finally:
        harness.close()
