import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from kcp_reference import Session, load_library


class RtoModel:
    def __init__(self, interval=10, minimum=100):
        self.interval = interval
        self.minimum = minimum
        self.srtt = 0
        self.rttval = 0
        self.rto = 200

    @staticmethod
    def difference(later, earlier):
        value = (later - earlier) & 0xFFFFFFFF
        return value - (1 << 32) if value & 0x80000000 else value

    def accept(self, current, timestamp):
        rtt = self.difference(current, timestamp)
        if rtt < 0:
            return False
        if self.srtt == 0:
            self.srtt = rtt
            self.rttval = rtt // 2
        else:
            delta = abs(rtt - self.srtt)
            self.rttval = (3 * self.rttval + delta) // 4
            self.srtt = (7 * self.srtt + rtt) // 8
            self.srtt = max(self.srtt, 1)
        rto = self.srtt + max(self.interval, 4 * self.rttval)
        self.rto = min(60000, max(self.minimum, rto))
        return True


async def drive_sample(dut, model, current, timestamp):
    while not dut.ack_ready.value:
        await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.current_ms.value = current
    dut.ack_ts.value = timestamp
    dut.ack_valid.value = 1
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    expected = model.accept(current, timestamp)
    assert dut.sample_valid.value.integer == expected
    dut.ack_valid.value = 0
    if expected:
        for _ in range(10):
            if dut.update_valid.value:
                break
            await FallingEdge(dut.clk)
        assert dut.update_valid.value.integer == 1
    assert dut.srtt_ms.value.signed_integer == model.srtt
    assert dut.rttval_ms.value.signed_integer == model.rttval
    assert dut.rto_ms.value.signed_integer == model.rto


@cocotb.test()
async def rto_matches_integer_reference(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.interval_ms.value = 10
    dut.min_rto_ms.value = 100
    dut.ack_valid.value = 0
    dut.current_ms.value = 0
    dut.ack_ts.value = 0
    dut.rst.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)

    model = RtoModel()
    assert dut.srtt_ms.value.signed_integer == 0
    assert dut.rttval_ms.value.signed_integer == 0
    assert dut.rto_ms.value.signed_integer == 200

    for current, timestamp in [
        (1000, 900),
        (2000, 1950),
        (3000, 3001),
        (0xFFFFFFFF, 0xFFFFFFFE),
        (1, 0xFFFFFFFE),
        (0xFFFFFFFE, 2),
    ]:
        await drive_sample(dut, model, current, timestamp)

    rng = random.Random(0x525454)
    current = 10000
    for _ in range(1000):
        current = (current + rng.randrange(0, 30)) & 0xFFFFFFFF
        timestamp = (current - rng.randrange(-2, 1500)) & 0xFFFFFFFF
        await drive_sample(dut, model, current, timestamp)


@cocotb.test()
async def rto_honors_min_and_max(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.interval_ms.value = 10
    dut.min_rto_ms.value = 30
    dut.ack_valid.value = 0
    dut.rst.value = 1
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)

    model = RtoModel(minimum=30)
    await drive_sample(dut, model, 100, 100)
    assert model.rto == 30

    dut.rst.value = 1
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    dut.min_rto_ms.value = 100
    await RisingEdge(dut.clk)
    model = RtoModel()
    await drive_sample(dut, model, 20000, 0)
    assert model.rto == 60000


@cocotb.test()
async def rto_matches_official_c_session(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.interval_ms.value = 10
    dut.min_rto_ms.value = 100
    dut.ack_valid.value = 0
    dut.current_ms.value = 0
    dut.ack_ts.value = 0
    dut.rst.value = 1
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)

    output = []
    session = Session(load_library(), 0x11223344, output.append)
    session.configure(nodelay=0, interval=10, fast_resend=0, no_cwnd=0)
    rng = random.Random(0x434B4350)
    current = 1000
    model = RtoModel()

    try:
        for index in range(500):
            current = (current + rng.randrange(0, 25)) & 0xFFFFFFFF
            if index == 250:
                current = 2
            timestamp = (current - rng.randrange(-2, 2000)) & 0xFFFFFFFF
            session.update(current)
            ack = struct.pack("<IBBHIIII", 0x11223344, 82, 0, 128, timestamp, 0, 0, 0)
            assert session.input(ack) == 0
            await drive_sample(dut, model, current, timestamp)
            state = session.state()
            assert dut.srtt_ms.value.signed_integer == state.rx_srtt, index
            assert dut.rttval_ms.value.signed_integer == state.rx_rttval, index
            assert dut.rto_ms.value.signed_integer == state.rx_rto, index
    finally:
        session.close()
