import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

from kcp_reference import Session, decode_segments, load_library


CONV = 0x11223344


def encode_segment(conv=CONV, cmd=81, frg=0, wnd=128, ts=0, sn=0, una=0, payload=b""):
    return struct.pack("<IBBHIIII", conv, cmd, frg, wnd, ts, sn, una, len(payload)) + payload


def expected_segments(datagram):
    return [(segment[:8], segment[8]) for segment in decode_segments(datagram)]


class Harness:
    def __init__(self, dut):
        self.dut = dut
        self.segments = []
        self.done = []
        self.current = None
        self.accepted_input_beats = 0
        self.cycles = 0
        self.tasks = []

    async def reset(self):
        self.dut.cfg_conv.value = CONV
        self.dut.abort_packet.value = 0
        self.dut.pause_input.value = 0
        self.dut.s_axis_tdata.value = 0
        self.dut.s_axis_tkeep.value = 0
        self.dut.s_axis_tvalid.value = 0
        self.dut.s_axis_tlast.value = 0
        self.dut.s_axis_tuser.value = 0
        self.dut.m_hdr_ready.value = 1
        self.dut.m_payload_axis_tready.value = 1
        self.dut.rst.value = 1
        await ClockCycles(self.dut.clk, 3)
        self.dut.rst.value = 0
        await ClockCycles(self.dut.clk, 1)

    def start(self, ready_rng=None):
        self.tasks.append(cocotb.start_soon(self._monitor()))
        if ready_rng is not None:
            self.tasks.append(cocotb.start_soon(self._ready_driver(ready_rng)))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    async def _ready_driver(self, rng):
        while True:
            await FallingEdge(self.dut.clk)
            self.dut.m_hdr_ready.value = rng.randrange(4) != 0
            self.dut.m_payload_axis_tready.value = rng.randrange(4) != 0

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            self.cycles += 1
            if self.dut.s_axis_tvalid.value and self.dut.s_axis_tready.value:
                self.accepted_input_beats += 1
            if self.dut.m_hdr_valid.value and self.dut.m_hdr_ready.value:
                header = (
                    self.dut.m_hdr_conv.value.integer,
                    self.dut.m_hdr_cmd.value.integer,
                    self.dut.m_hdr_frg.value.integer,
                    self.dut.m_hdr_wnd.value.integer,
                    self.dut.m_hdr_ts.value.integer,
                    self.dut.m_hdr_sn.value.integer,
                    self.dut.m_hdr_una.value.integer,
                    self.dut.m_hdr_len.value.integer,
                )
                self.current = [header, bytearray()]
                if header[-1] == 0:
                    self.segments.append((header, b""))
                    self.current = None
            if self.dut.m_payload_axis_tvalid.value and self.dut.m_payload_axis_tready.value:
                assert self.current is not None
                keep = self.dut.m_payload_axis_tkeep.value.integer
                data = self.dut.m_payload_axis_tdata.value.integer.to_bytes(8, "little")
                self.current[1].extend(data[:keep.bit_count()])
                if self.dut.m_payload_axis_tlast.value:
                    self.segments.append((self.current[0], bytes(self.current[1])))
                    self.current = None
            if self.dut.packet_done.value:
                if self.dut.packet_error.value:
                    self.current = None
                self.done.append(
                    (self.dut.packet_error.value.integer, self.dut.packet_error_code.value.integer)
                )

    async def send(self, datagram, rng=None, last_user=0):
        offset = 0
        while offset < len(datagram):
            if rng is not None and rng.randrange(5) == 0:
                await FallingEdge(self.dut.clk)
                self.dut.s_axis_tvalid.value = 0
                continue
            chunk = datagram[offset:offset + 8]
            await FallingEdge(self.dut.clk)
            self.dut.s_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            self.dut.s_axis_tkeep.value = (1 << len(chunk)) - 1
            self.dut.s_axis_tlast.value = offset + len(chunk) == len(datagram)
            self.dut.s_axis_tuser.value = last_user if offset + len(chunk) == len(datagram) else 0
            self.dut.s_axis_tvalid.value = 1
            while True:
                await RisingEdge(self.dut.clk)
                if self.dut.s_axis_tready.value:
                    break
            offset += len(chunk)
        await FallingEdge(self.dut.clk)
        self.dut.s_axis_tvalid.value = 0
        self.dut.s_axis_tlast.value = 0
        self.dut.s_axis_tuser.value = 0
        self.dut.s_axis_tkeep.value = 0

    async def finish(self):
        for _ in range(20000):
            if self.done:
                await RisingEdge(self.dut.clk)
                return self.done.pop(0)
            await RisingEdge(self.dut.clk)
        raise TimeoutError("packet_done timeout")

    async def check(self, datagram, error=0, rng=None, last_user=0, expected=None, max_cycles=None):
        self.segments.clear()
        self.current = None
        self.accepted_input_beats = 0
        start_cycle = self.cycles
        await self.send(datagram, rng=rng, last_user=last_user)
        result = await self.finish()
        assert result == (int(error != 0), error), result
        if error == 0:
            actual = self.segments
            wanted = expected_segments(datagram) if expected is None else expected
            assert actual == wanted, (actual, wanted)
        else:
            assert self.current is None
        if rng is None:
            assert self.accepted_input_beats == (len(datagram) + 7) // 8
        if max_cycles is not None:
            elapsed = self.cycles - start_cycle
            assert elapsed <= max_cycles, (elapsed, max_cycles)


def random_datagram(rng):
    parts = []
    total = 0
    for index in range(rng.randrange(1, 12)):
        length = rng.choice([0, 1, 2, 7, 8, 9, 23, 24, 25, 63, 127])
        if total + 24 + length > 1400:
            break
        payload = rng.randbytes(length)
        cmd = rng.choice([81, 82, 83, 84])
        parts.append(encode_segment(
            cmd=cmd,
            frg=rng.getrandbits(8),
            wnd=rng.getrandbits(16),
            ts=rng.getrandbits(32),
            sn=rng.getrandbits(32),
            una=rng.getrandbits(32),
            payload=payload,
        ))
        total += 24 + length
    return b"".join(parts)


@cocotb.test()
async def parser_directed_random_and_backpressure(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()

    try:
        header = struct.pack("<IBBHIIII", CONV, 81, 0, 128, 0x01020304, 5, 3, 8)
        payload = bytes(range(8))
        await harness.check(header + payload)

        acks = b"".join(encode_segment(cmd=82, sn=index, ts=1000 + index) for index in range(58))
        assert len(acks) == 1392
        await harness.check(acks)

        mixed = b"".join([
            encode_segment(cmd=81, sn=0, frg=1, payload=b"a"),
            encode_segment(cmd=81, sn=1, frg=0, payload=b"1234567"),
            encode_segment(cmd=82, sn=1, ts=20),
            encode_segment(cmd=83, payload=b"wask!"),
            encode_segment(cmd=84, wnd=0),
            encode_segment(cmd=81, sn=2, payload=bytes(range(25))),
        ])
        await harness.check(mixed)

        trailing = encode_segment(cmd=81, payload=b"abc") + b"\x55\xaa"
        await harness.check(trailing, expected=expected_segments(trailing[:-2]))

        full = encode_segment(cmd=81, payload=bytes(index & 0xFF for index in range(1376)))
        assert len(full) == 1400
        await harness.check(full, max_cycles=185)

        rng = random.Random(0x525850)
        for _ in range(50):
            await harness.check(random_datagram(rng), rng=rng)

        for datagram, error in [
            (b"short", 1),
            (encode_segment(conv=CONV + 1), 2),
            (encode_segment(cmd=99), 3),
            (encode_segment(cmd=81, payload=b"abc")[:-1], 4),
        ]:
            await harness.check(datagram, error=error)
            await harness.check(encode_segment(cmd=82, sn=99))

        await harness.check(encode_segment(cmd=81, payload=b"bad frame"), last_user=1, error=5)
        await harness.check(encode_segment(cmd=82, sn=100))
    finally:
        harness.close()


@cocotb.test()
async def official_c_output_matches_parser(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()

    output = []
    session = Session(load_library(), CONV, output.append)
    try:
        session.configure(snd_wnd=128, rcv_wnd=128)
        for index in range(30):
            message = bytes([index]) * (index % 11 + 1)
            assert session.send(message) == len(message)
        session.update(0)
        assert output
        for datagram in output:
            await harness.check(datagram)
    finally:
        session.close()
        harness.close()
