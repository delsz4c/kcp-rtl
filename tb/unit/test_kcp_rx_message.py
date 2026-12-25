import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

from kcp_reference import Session, decode_segments, load_library


MAX_PAYLOAD = 1376


class Harness:
    def __init__(self, dut):
        self.dut = dut
        self.memory = {}
        self.descriptors = []
        self.frames = []
        self.releases = []
        self.errors = []
        self.current_frame = bytearray()
        self.done_count = 0
        self.receive_completions = 0
        self.receive_releases = 0
        self.cycles = 0
        self.read_count = 0
        self.output_beats = []
        self.tasks = []
        self.stalled_descriptor = None
        self.stalled_beat = None

    async def reset(self):
        dut = self.dut
        dut.s_seg_valid.value = 0
        dut.s_seg_frg.value = 0
        dut.s_seg_slot.value = 0
        dut.s_seg_len.value = 0
        dut.m_msg_ready.value = 1
        dut.s_mem_read_data.value = 0
        dut.m_mem_read_ready.value = 1
        dut.m_axis_tready.value = 1
        dut.rst.value = 1
        await ClockCycles(dut.clk, 3)
        dut.rst.value = 0
        await FallingEdge(dut.clk)
        self.memory.clear()
        self.descriptors.clear()
        self.frames.clear()
        self.releases.clear()
        self.errors.clear()
        self.current_frame = bytearray()
        self.done_count = 0
        self.receive_completions = 0
        self.receive_releases = 0
        self.read_count = 0
        self.output_beats.clear()
        self.stalled_descriptor = None
        self.stalled_beat = None

    def start(self, rng=None):
        self.tasks.append(cocotb.start_soon(self._monitor()))
        self.tasks.append(cocotb.start_soon(self._memory()))
        if rng is not None:
            self.tasks.append(cocotb.start_soon(self._ready_driver(rng)))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    async def _wait(self, predicate, limit=10000):
        for _ in range(limit):
            if predicate():
                await FallingEdge(self.dut.clk)
                return
            await RisingEdge(self.dut.clk)
        raise TimeoutError("condition timeout")

    async def _ready_driver(self, rng):
        while True:
            await FallingEdge(self.dut.clk)
            self.dut.m_msg_ready.value = rng.randrange(4) != 0
            self.dut.m_axis_tready.value = rng.randrange(4) != 0

    async def _memory(self):
        while True:
            await RisingEdge(self.dut.clk)
            if self.dut.m_mem_read_valid.value:
                slot = self.dut.m_mem_read_slot.value.integer
                offset = self.dut.m_mem_read_offset.value.integer
                count = self.dut.m_mem_read_bytes.value.integer
                assert 1 <= count <= 8
                assert offset + count <= MAX_PAYLOAD
                data = bytes(self.memory[slot][offset:offset + count])
                assert len(data) == count
                self.read_count += 1
            else:
                data = None
            await FallingEdge(self.dut.clk)
            if data is not None:
                self.dut.s_mem_read_data.value = int.from_bytes(data.ljust(8, b"\0"), "little")

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            self.cycles += 1
            if dut.m_msg_valid.value or self.stalled_descriptor is not None:
                descriptor = (dut.m_msg_length.value.integer, dut.m_msg_fragments.value.integer)
                if self.stalled_descriptor is not None:
                    assert dut.m_msg_valid.value
                    assert descriptor == self.stalled_descriptor
                self.stalled_descriptor = descriptor if not dut.m_msg_ready.value else None
                if dut.m_msg_ready.value:
                    self.descriptors.append(descriptor)
            else:
                self.stalled_descriptor = None

            if dut.m_axis_tvalid.value or self.stalled_beat is not None:
                keep = dut.m_axis_tkeep.value.integer
                assert keep != 0 and keep & (keep + 1) == 0
                data = dut.m_axis_tdata.value.integer.to_bytes(8, "little")
                beat = (data, keep, dut.m_axis_tlast.value.integer)
                if self.stalled_beat is not None:
                    assert dut.m_axis_tvalid.value
                    assert beat == self.stalled_beat
                self.stalled_beat = beat if not dut.m_axis_tready.value else None
                if dut.m_axis_tready.value:
                    self.current_frame.extend(data[:keep.bit_count()])
                    self.output_beats.append(self.cycles)
                    if dut.m_axis_tlast.value:
                        self.frames.append(bytes(self.current_frame))
                        self.current_frame = bytearray()
            else:
                self.stalled_beat = None

            if dut.release_valid.value:
                self.releases.append(dut.release_slot.value.integer)
            if dut.msg_done.value:
                self.done_count += 1
            if dut.error_valid.value:
                self.errors.append(dut.error_code.value.integer)

    async def send(self, segments, rng=None):
        for _sn, frg, slot, payload in segments:
            self.memory[slot] = bytearray(payload[:MAX_PAYLOAD].ljust(MAX_PAYLOAD, b"\0"))
            dut = self.dut
            dut.s_seg_frg.value = frg
            dut.s_seg_slot.value = slot
            dut.s_seg_len.value = len(payload)
            await FallingEdge(dut.clk)
            dut.s_seg_valid.value = 1
            while True:
                await RisingEdge(dut.clk)
                if dut.s_seg_ready.value:
                    break
            await FallingEdge(dut.clk)
            dut.s_seg_valid.value = 0
            if rng is not None and rng.randrange(3) == 0:
                await ClockCycles(dut.clk, rng.randrange(1, 3))

    async def receive(self, expected, fragments):
        completion_target = self.receive_completions + 1
        release_target = self.receive_releases + fragments
        await self._wait(lambda: len(self.descriptors) > 0)
        descriptor = self.descriptors.pop(0)
        assert descriptor == (len(expected), fragments), descriptor
        await self._wait(lambda: self.done_count >= completion_target)
        self.receive_completions = completion_target
        if expected:
            await self._wait(lambda: len(self.frames) > 0)
            actual = self.frames.pop(0)
            assert actual == expected, (len(actual), len(expected), actual, expected)
        await self._wait(lambda: len(self.releases) >= release_target)
        self.receive_releases = release_target


@cocotb.test()
async def message_zero_single_and_fragmented(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        await harness.send([(0, 0, 0, b"")])
        await harness.receive(b"", 1)
        assert harness.releases == [0]

        await harness.send([(1, 0, 1, b"x")])
        await harness.receive(b"x", 1)

        parts = [bytes(range(7)), bytes(range(8)), bytes(range(9))]
        await harness.send([
            (2, 2, 2, parts[0]),
            (3, 1, 3, parts[1]),
            (4, 0, 4, parts[2]),
        ])
        await harness.receive(b"".join(parts), 3)
        assert harness.releases[-3:] == [2, 3, 4]

        await harness.send([(5, 1, 5, b""), (6, 0, 6, b"tail")])
        await harness.receive(b"tail", 2)
        assert harness.releases[-2:] == [5, 6]

        await harness.send([(7, 1, 7, b"head"), (8, 0, 0, b"")])
        await harness.receive(b"head", 2)
        assert harness.releases[-2:] == [7, 0]

        await harness.send([(9, 1, 1, b""), (10, 0, 2, b"")])
        await harness.receive(b"", 2)
        assert harness.releases[-2:] == [1, 2]
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def message_backpressure_and_continuous_reads(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_msg_ready.value = 0
        payload = bytes(index & 0xFF for index in range(MAX_PAYLOAD))
        await harness.send([(0, 0, 0, payload)])
        await ClockCycles(dut.clk, 5)
        assert dut.m_msg_valid.value
        assert dut.m_msg_length.value.integer == MAX_PAYLOAD
        assert harness.read_count <= 3
        assert not harness.descriptors
        dut.m_msg_ready.value = 1
        await harness.receive(payload, 1)
        assert len(harness.output_beats) == 172
        assert [b - a for a, b in zip(harness.output_beats, harness.output_beats[1:])] == [1] * 171

        start = len(harness.output_beats)
        second = bytes(255 - (index & 0xFF) for index in range(MAX_PAYLOAD))
        third = bytes((index * 3) & 0xFF for index in range(MAX_PAYLOAD))
        await harness.send([(1, 0, 1, second)])
        await harness.send([(2, 0, 2, third)])
        await harness.receive(second, 1)
        await harness.receive(third, 1)
        sequence = harness.output_beats[start - 1:]
        gaps = [b - a for a, b in zip(sequence, sequence[1:])]
        assert len(gaps) == 344
        for index, gap in enumerate(gaps):
            if index == 172:
                assert gap <= 2, (index, gap)
            elif index != 0:
                assert gap == 1, (index, gap)

        harness.close()
        await harness.reset()
        rng = random.Random(0x52584D53)
        harness.start(rng)
        messages = []
        for index in range(30):
            count = rng.randrange(1, 5)
            parts = [rng.randbytes(rng.randrange(0, 33)) for _ in range(count)]
            messages.append(parts)
        base_sn = 0
        for parts in messages:
            count = len(parts)
            segments = [
                (base_sn + offset, count - offset - 1, base_sn + offset, payload)
                for offset, payload in enumerate(parts)
            ]
            base_sn += count
            await harness.send(segments)
            await harness.receive(b"".join(parts), count)
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def message_fragment_limit_and_error_recovery(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        segments = [
            (sn, 126 - sn, sn, bytes([sn & 0xFF]))
            for sn in range(127)
        ]
        await harness.send(segments)
        await harness.receive(bytes(sn & 0xFF for sn in range(127)), 127)
        assert harness.releases == list(range(127))
        assert dut.stat_message_count.value.integer == 1

        harness.close()
        await harness.reset()
        harness.start()
        await harness.send([(0, 127, 0, b"bad")])
        await harness._wait(lambda: len(harness.errors) == 1)
        assert harness.errors == [2]
        assert dut.error_sticky.value
        assert not dut.s_seg_ready.value
        assert not dut.m_msg_valid.value

        harness.close()
        await harness.reset()
        harness.start()
        await harness.send([(0, 2, 0, b"a"), (1, 0, 1, b"b")])
        await harness._wait(lambda: len(harness.errors) == 1)
        assert harness.errors == [2]

        harness.close()
        await harness.reset()
        harness.start()
        await harness.send([(0, 0, 0, bytes(1377))])
        await harness._wait(lambda: len(harness.errors) == 1)
        assert harness.errors == [1]

        harness.close()
        await harness.reset()
        harness.start()
        await harness.send([(0, 0, 0, b"recovered")])
        await harness.receive(b"recovered", 1)
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def message_matches_official_c_fragmentation(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    rng = random.Random(0x4D534747)
    harness.start(rng)
    output = []
    session = Session(load_library(), 0x11223344, output.append)
    messages = [b"", b"x", b"abc" * 1000, bytes(range(256)) * 30, b"final"]
    try:
        session.configure(snd_wnd=128, rcv_wnd=128)
        for message in messages:
            assert session.send(message) == len(message)
        session.update(0)
        segments = []
        for datagram in output:
            for fields in decode_segments(datagram):
                if fields[1] != 81:
                    continue
                sn, frg, payload = fields[5], fields[2], fields[8]
                segments.append((sn, frg, sn, payload))
        assert segments
        fragment_counts = []
        count = 0
        for _sn, frg, _slot, _payload in segments:
            count += 1
            if frg == 0:
                fragment_counts.append(count)
                count = 0
        assert count == 0
        await harness.send(segments, rng=rng)
        for message, fragments in zip(messages, fragment_counts):
            await harness.receive(message, fragments)
        await harness._wait(lambda: not dut.busy.value)
        assert not harness.errors
    finally:
        session.close()
        harness.close()
