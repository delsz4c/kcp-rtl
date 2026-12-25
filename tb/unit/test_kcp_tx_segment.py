import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge


CONV = 0x11223344


def encode_segment(header, payload):
    return struct.pack("<IBBHIIII", *header, len(payload)) + payload


class Harness:
    def __init__(self, dut):
        self.dut = dut
        self.frames = []
        self.frame_users = []
        self.done = []
        self.current = None
        self.current_user = 0
        self.tasks = []

    async def reset(self):
        self.dut.s_hdr_valid.value = 0
        self.dut.s_hdr_conv.value = CONV
        self.dut.s_hdr_cmd.value = 81
        self.dut.s_hdr_frg.value = 0
        self.dut.s_hdr_wnd.value = 128
        self.dut.s_hdr_ts.value = 0
        self.dut.s_hdr_sn.value = 0
        self.dut.s_hdr_una.value = 0
        self.dut.s_hdr_len.value = 0
        self.dut.s_payload_axis_tdata.value = 0
        self.dut.s_payload_axis_tkeep.value = 0
        self.dut.s_payload_axis_tvalid.value = 0
        self.dut.s_payload_axis_tlast.value = 0
        self.dut.m_axis_tready.value = 1
        self.dut.rst.value = 1
        await RisingEdge(self.dut.clk)
        await RisingEdge(self.dut.clk)
        self.dut.rst.value = 0
        await RisingEdge(self.dut.clk)

    def start(self, rng=None):
        self.tasks.append(cocotb.start_soon(self._monitor()))
        if rng is not None:
            self.tasks.append(cocotb.start_soon(self._ready_driver(rng)))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    async def _ready_driver(self, rng):
        while True:
            await FallingEdge(self.dut.clk)
            self.dut.m_axis_tready.value = rng.randrange(4) != 0

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            if self.dut.m_axis_tvalid.value and self.dut.m_axis_tready.value:
                keep = self.dut.m_axis_tkeep.value.integer
                data = self.dut.m_axis_tdata.value.integer.to_bytes(8, "little")
                if self.current is None:
                    self.current = bytearray()
                    self.current_user = 0
                self.current.extend(data[:keep.bit_count()])
                self.current_user |= self.dut.m_axis_tuser.value.integer
                if self.dut.m_axis_tlast.value:
                    self.frames.append(bytes(self.current))
                    self.frame_users.append(self.current_user)
                    self.current = None
            if self.dut.frame_done.value:
                self.done.append(self.dut.frame_error.value.integer)

    async def send(self, header, payload, rng=None, early_last=False):
        names = ["conv", "cmd", "frg", "wnd", "ts", "sn", "una"]
        for name, value in zip(names, header):
            getattr(self.dut, f"s_hdr_{name}").value = value
        self.dut.s_hdr_len.value = len(payload) if not early_last else 10

        await FallingEdge(self.dut.clk)
        self.dut.s_hdr_valid.value = 1
        while True:
            await RisingEdge(self.dut.clk)
            if self.dut.s_hdr_ready.value:
                break
        await FallingEdge(self.dut.clk)
        self.dut.s_hdr_valid.value = 0

        offset = 0
        while offset < len(payload):
            if rng is not None and rng.randrange(5) == 0:
                await FallingEdge(self.dut.clk)
                self.dut.s_payload_axis_tvalid.value = 0
                continue
            chunk = payload[offset:offset + 8]
            await FallingEdge(self.dut.clk)
            self.dut.s_payload_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            self.dut.s_payload_axis_tkeep.value = (1 << len(chunk)) - 1
            self.dut.s_payload_axis_tlast.value = offset + len(chunk) == len(payload)
            self.dut.s_payload_axis_tvalid.value = 1
            while True:
                await RisingEdge(self.dut.clk)
                if self.dut.s_payload_axis_tready.value:
                    break
            offset += len(chunk)
        await FallingEdge(self.dut.clk)
        self.dut.s_payload_axis_tvalid.value = 0
        self.dut.s_payload_axis_tlast.value = 0
        self.dut.s_payload_axis_tkeep.value = 0

    async def finish(self):
        for _ in range(10000):
            if self.done:
                await RisingEdge(self.dut.clk)
                return self.done.pop(0)
            await RisingEdge(self.dut.clk)
        raise TimeoutError("frame_done timeout")

    async def check(self, header, payload, rng=None):
        self.frames.clear()
        self.frame_users.clear()
        await self.send(header, payload, rng=rng)
        assert await self.finish() == 0
        assert self.frames == [encode_segment(header, payload)]
        assert self.frame_users == [0]


@cocotb.test()
async def tx_segment_matches_reference_format(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()

    try:
        base = (CONV, 81, 0, 128, 0x01020304, 5, 3)
        for length in [0, 1, 7, 8, 9, 23, 24, 25, 1376]:
            await harness.check(base, bytes(index & 0xFF for index in range(length)))

        rng = random.Random(0x545850)
        for _ in range(50):
            header = (
                CONV,
                rng.choice([81, 82, 83, 84]),
                rng.getrandbits(8),
                rng.getrandbits(16),
                rng.getrandbits(32),
                rng.getrandbits(32),
                rng.getrandbits(32),
            )
            await harness.check(header, rng.randbytes(rng.randrange(0, 200)), rng=rng)
    finally:
        harness.close()


@cocotb.test()
async def tx_segment_rejects_early_payload_termination(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()

    try:
        header = (CONV, 81, 0, 128, 100, 9, 0)
        await harness.send(header, b"abc", early_last=True)
        assert await harness.finish() == 1
        assert harness.frame_users == [1]
        await harness.check(header, b"next frame")
    finally:
        harness.close()
