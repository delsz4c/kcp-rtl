import random
import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

from kcp_reference import Session, decode_segments, load_library


MAX_PAYLOAD = 32


def unsigned(value):
    return value.integer & 0xFFFFFFFF


class Harness:
    def __init__(self, dut):
        self.dut = dut
        self.memory = {}
        self.acks = []
        self.segments = []
        self.errors = []
        self.tasks = []
        self.stalled_ack = None
        self.stalled_segment = None

    async def reset(self):
        dut = self.dut
        dut.cfg_rcv_wnd.value = 4
        dut.cfg_rcv_nxt_valid.value = 0
        dut.cfg_rcv_nxt.value = 0
        dut.s_seg_valid.value = 0
        dut.s_seg_frg.value = 0
        dut.s_seg_ts.value = 0
        dut.s_seg_sn.value = 0
        dut.s_seg_len.value = 0
        dut.s_payload_axis_tdata.value = 0
        dut.s_payload_axis_tkeep.value = 0
        dut.s_payload_axis_tvalid.value = 0
        dut.s_payload_axis_tlast.value = 0
        dut.packet_done.value = 0
        dut.packet_error.value = 0
        dut.m_ack_ready.value = 1
        dut.m_payload_write_ready.value = 1
        dut.m_seg_ready.value = 1
        dut.release_valid.value = 0
        dut.release_slot.value = 0
        dut.rst.value = 1
        await ClockCycles(dut.clk, 3)
        dut.rst.value = 0
        await FallingEdge(dut.clk)
        self.memory.clear()
        self.acks.clear()
        self.segments.clear()
        self.errors.clear()
        self.stalled_ack = None
        self.stalled_segment = None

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
            self.dut.m_ack_ready.value = rng.randrange(4) != 0
            self.dut.m_seg_ready.value = rng.randrange(4) != 0

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if dut.m_payload_write.value:
                slot = dut.m_payload_slot.value.integer
                offset = dut.m_payload_offset.value.integer
                keep = dut.m_payload_keep.value.integer
                assert keep != 0 and keep & (keep + 1) == 0
                assert offset + keep.bit_count() <= MAX_PAYLOAD
                data = dut.m_payload_data.value.integer.to_bytes(8, "little")
                self.memory.setdefault(slot, bytearray(MAX_PAYLOAD))
                payload = self.memory[slot]
                payload[offset:offset + keep.bit_count()] = data[:keep.bit_count()]

            if dut.m_ack_valid.value or self.stalled_ack is not None:
                ack = (unsigned(dut.m_ack_sn.value), unsigned(dut.m_ack_ts.value))
                if self.stalled_ack is not None:
                    assert dut.m_ack_valid.value
                    assert ack == self.stalled_ack
                self.stalled_ack = ack if not dut.m_ack_ready.value else None
                if dut.m_ack_ready.value:
                    self.acks.append(ack)
            else:
                self.stalled_ack = None

            if dut.m_seg_valid.value or self.stalled_segment is not None:
                segment = (
                    unsigned(dut.m_seg_sn.value),
                    dut.m_seg_frg.value.integer,
                    dut.m_seg_slot.value.integer,
                    dut.m_seg_len.value.integer,
                )
                if self.stalled_segment is not None:
                    assert dut.m_seg_valid.value
                    assert segment == self.stalled_segment
                self.stalled_segment = segment if not dut.m_seg_ready.value else None
                if dut.m_seg_ready.value:
                    sn, frg, slot, length = segment
                    assert length <= MAX_PAYLOAD
                    payload = bytes(self.memory.get(slot, bytearray(MAX_PAYLOAD))[:length])
                    self.segments.append((sn, frg, slot, payload))
            else:
                self.stalled_segment = None
            if dut.error_valid.value:
                self.errors.append(dut.error_code.value.integer)

    async def _wait(self, predicate, limit=5000):
        for _ in range(limit):
            if predicate():
                await FallingEdge(self.dut.clk)
                return
            await RisingEdge(self.dut.clk)
        raise TimeoutError("condition timeout")

    async def send_segment(self, segment, rng=None, assert_no_overflow=False):
        sn, frg, ts, payload = segment
        dut = self.dut
        dut.s_seg_sn.value = sn
        dut.s_seg_frg.value = frg
        dut.s_seg_ts.value = ts
        dut.s_seg_len.value = len(payload)
        await FallingEdge(dut.clk)
        dut.s_seg_valid.value = 1
        for _ in range(5000):
            await RisingEdge(dut.clk)
            if assert_no_overflow:
                assert not dut.s_seg_overflow.value
            if dut.s_seg_ready.value:
                break
        else:
            raise TimeoutError(f"segment header timeout sn={sn:#x}")
        await FallingEdge(dut.clk)
        dut.s_seg_valid.value = 0

        offset = 0
        while offset < len(payload):
            if rng is not None and rng.randrange(5) == 0:
                dut.s_payload_axis_tvalid.value = 0
                await FallingEdge(dut.clk)
                continue
            chunk = payload[offset:offset + 8]
            dut.s_payload_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            dut.s_payload_axis_tkeep.value = (1 << len(chunk)) - 1
            dut.s_payload_axis_tlast.value = offset + len(chunk) == len(payload)
            dut.s_payload_axis_tvalid.value = 1
            while True:
                await RisingEdge(dut.clk)
                if dut.s_payload_axis_tready.value:
                    break
            offset += len(chunk)
            await FallingEdge(dut.clk)
        dut.s_payload_axis_tvalid.value = 0
        dut.s_payload_axis_tlast.value = 0
        dut.s_payload_axis_tkeep.value = 0

    async def send_packet(self, segments, error=False, rng=None):
        for segment in segments:
            await self.send_segment(segment, rng=rng)
        dut = self.dut
        await FallingEdge(dut.clk)
        assert dut.packet_ready.value
        dut.packet_done.value = 1
        dut.packet_error.value = int(error)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.packet_done.value = 0
        dut.packet_error.value = 0
        await self._wait(lambda: not dut.busy.value)

    async def take_segments(self, count):
        await self._wait(lambda: len(self.segments) >= count)
        result = self.segments[:count]
        del self.segments[:count]
        return result

    async def take_acks(self, count):
        await self._wait(lambda: len(self.acks) >= count)
        result = self.acks[:count]
        del self.acks[:count]
        return result

    async def release(self, segment):
        dut = self.dut
        await FallingEdge(dut.clk)
        dut.release_slot.value = segment[2]
        dut.release_valid.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.release_valid.value = 0
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)

    async def load_rcv_nxt(self, value):
        await self._wait(lambda: self.dut.config_ready.value)
        await FallingEdge(self.dut.clk)
        self.dut.cfg_rcv_nxt.value = value
        self.dut.cfg_rcv_nxt_valid.value = 1
        await RisingEdge(self.dut.clk)
        await FallingEdge(self.dut.clk)
        self.dut.cfg_rcv_nxt_valid.value = 0
        assert unsigned(self.dut.rcv_nxt.value) == value


def assert_segments(actual, expected):
    simplified = [(sn, frg, payload) for sn, frg, _slot, payload in actual]
    assert simplified == expected, (simplified, expected)


@cocotb.test()
async def reorder_commit_delivery_and_release(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_seg_ready.value = 0
        payload = bytes(range(9))
        await harness.send_packet([
            (0, 1, 100, b"abc"),
            (1, 0, 101, payload),
        ])
        assert await harness.take_acks(2) == [(0, 100), (1, 101)]
        await ClockCycles(dut.clk, 5)
        assert not harness.segments
        assert dut.m_seg_valid.value
        assert unsigned(dut.m_seg_sn.value) == 0
        assert unsigned(dut.rcv_nxt.value) == 0
        assert dut.pending_count.value.integer == 0
        assert dut.slot_count.value.integer == 2

        dut.m_seg_ready.value = 1
        delivered = await harness.take_segments(2)
        assert_segments(delivered, [(0, 1, b"abc"), (1, 0, payload)])
        assert [segment[2] for segment in delivered] == [0, 1]
        assert unsigned(dut.rcv_nxt.value) == 2
        assert dut.queued_count.value.integer == 2
        assert dut.rcv_wnd.value.integer == 2
        await harness.release(delivered[0])
        assert dut.queued_count.value.integer == 1
        assert dut.rcv_wnd.value.integer == 3
        assert dut.slot_count.value.integer == 1
        await harness.release(delivered[1])
        assert dut.queued_count.value.integer == 0
        assert dut.rcv_wnd.value.integer == 4
        assert dut.slot_count.value.integer == 0

        await harness.send_packet([(2, 0, 102, b"")])
        delivered = await harness.take_segments(1)
        assert_segments(delivered, [(2, 0, b"")])
        assert delivered[0][2] == 2
        await harness.release(delivered[0])
        await harness.release(delivered[0])
        assert await harness._wait(lambda: len(harness.errors) == 1) is None
        assert harness.errors == [4]
    finally:
        harness.close()


@cocotb.test()
async def reorder_out_of_order_duplicate_window_and_wrap(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        await harness.send_packet([
            (2, 0, 202, b"two"),
            (0, 0, 200, b"zero"),
        ])
        assert await harness.take_acks(2) == [(2, 202), (0, 200)]
        first = await harness.take_segments(1)
        assert_segments(first, [(0, 0, b"zero")])

        await harness.send_packet([
            (1, 0, 201, b"one"),
            (2, 0, 999, b"BAD"),
        ])
        assert await harness.take_acks(2) == [(1, 201), (2, 999)]
        rest = await harness.take_segments(2)
        assert_segments(rest, [(1, 0, b"one"), (2, 0, b"two")])
        assert dut.stat_duplicate_count.value.integer == 1

        ack_count = len(harness.acks)
        await harness.send_packet([(0, 0, 900, b"ignored")])
        assert await harness.take_acks(1) == [(0, 900)]
        assert dut.stat_old_count.value.integer == 1
        assert dut.stat_duplicate_count.value.integer == 2
        assert not harness.segments

        ack_count = len(harness.acks)
        await harness.send_packet([(7, 0, 207, b"future")])
        await ClockCycles(dut.clk, 3)
        assert len(harness.acks) == ack_count
        assert dut.stat_outside_count.value.integer == 1
        assert dut.slot_count.value.integer == 3

        await harness.send_packet([(4, 0, 204, b"four")])
        assert await harness.take_acks(1) == [(4, 204)]
        assert not harness.segments
        await harness.send_packet([(3, 0, 203, b"three")])
        assert await harness.take_acks(1) == [(3, 203)]
        third = await harness.take_segments(1)
        assert_segments(third, [(3, 0, b"three")])
        await harness.release(third[0])
        last = await harness.take_segments(1)
        assert_segments(last, [(4, 0, b"four")])
        for segment in first + rest + last:
            await harness.release(segment)

        harness.close()
        await harness.reset()
        harness.start()
        await harness.load_rcv_nxt(0xFFFFFFFE)
        await harness.send_packet([
            (0xFFFFFFFE, 0, 300, b"wrap0"),
            (0xFFFFFFFF, 0, 301, b"wrap1"),
            (0, 0, 302, b"wrap2"),
        ])
        assert await harness.take_acks(3) == [
            (0xFFFFFFFE, 300), (0xFFFFFFFF, 301), (0, 302)
        ]
        wrapped = await harness.take_segments(3)
        assert_segments(wrapped, [
            (0xFFFFFFFE, 0, b"wrap0"),
            (0xFFFFFFFF, 0, b"wrap1"),
            (0, 0, b"wrap2"),
        ])
        assert [segment[2] for segment in wrapped] == [6, 7, 0]
        assert unsigned(dut.rcv_nxt.value) == 1
        for segment in wrapped:
            await harness.release(segment)
        await harness.send_packet([(0xFFFFFFFF, 0, 303, b"old")])
        assert await harness.take_acks(1) == [(0xFFFFFFFF, 303)]
        assert not harness.segments
    finally:
        harness.close()


@cocotb.test()
async def reorder_bad_packet_rolls_back_all_events(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        await harness.send_packet([(0, 0, 100, b"zero")])
        first = await harness.take_segments(1)
        await harness.release(first[0])
        assert await harness.take_acks(1) == [(0, 100)]

        await harness.send_packet([
            (1, 0, 101, b"bad one"),
            (2, 0, 102, b"bad two"),
        ], error=True)
        await ClockCycles(dut.clk, 4)
        assert not harness.acks
        assert not harness.segments
        assert unsigned(dut.rcv_nxt.value) == 1
        assert dut.slot_count.value.integer == 0
        assert dut.pending_count.value.integer == 0
        assert dut.stat_abort_count.value.integer == 1

        await harness.send_packet([(2, 0, 202, b"good two")])
        assert await harness.take_acks(1) == [(2, 202)]
        assert not harness.segments
        await harness.send_packet([(1, 0, 201, b"good one")])
        assert await harness.take_acks(1) == [(1, 201)]
        recovered = await harness.take_segments(2)
        assert_segments(recovered, [(1, 0, b"good one"), (2, 0, b"good two")])
        for segment in recovered:
            await harness.release(segment)

        await harness.send_packet([(3, 0, 203, bytes(range(33)))])
        assert await harness.take_acks(0) == []
        await ClockCycles(dut.clk, 3)
        assert not harness.segments
        assert 1 in harness.errors
        assert dut.stat_abort_count.value.integer == 2
        assert dut.slot_count.value.integer == 0
        await harness.send_packet([(3, 0, 204, b"valid")])
        assert await harness.take_acks(1) == [(3, 204)]
        valid = await harness.take_segments(1)
        assert_segments(valid, [(3, 0, b"valid")])
        await harness.release(valid[0])

        for sn in range(4, 9):
            payload = f"slot-{sn}".encode()
            await harness.send_packet([(sn, 0, 300 + sn, payload)])
            assert await harness.take_acks(1) == [(sn, 300 + sn)]
            current = await harness.take_segments(1)
            assert_segments(current, [(sn, 0, payload)])
            if sn != 8:
                await harness.release(current[0])
        aborts = dut.stat_abort_count.value.integer
        await harness.send_packet([(0, 0, 900, b"old after reuse")])
        assert await harness.take_acks(1) == [(0, 900)]
        assert not harness.segments
        assert dut.stat_abort_count.value.integer == aborts
        assert 2 not in harness.errors
        await harness.release(current[0])
    finally:
        harness.close()


@cocotb.test()
async def reorder_random_backpressure_preserves_order_and_payload(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    rng = random.Random(0x52584F52)
    harness.start(rng)
    payloads = {sn: f"segment-{sn:02d}-".encode() + bytes([sn]) * (sn % 9) for sn in range(40)}
    inserted = set()
    expected_acks = []
    received = []

    producer_done = False

    async def consume():
        try:
            while len(received) < len(payloads):
                segment = (await harness.take_segments(1))[0]
                expected_sn = len(received)
                assert segment[0] == expected_sn, (segment, expected_sn)
                assert segment[3] == payloads[expected_sn], (
                    segment, expected_sn, payloads[expected_sn]
                )
                received.append(segment[0])
                await ClockCycles(dut.clk, rng.randrange(4))
                await harness.release(segment)
        except Exception:
            dut._log.error(
                "random stop received=%s inserted=%s producer_done=%s rcv_nxt=%s "
                "queue=%s slots=%s pending=%s ack=%s state=%s seg_valid=%s "
                "ack_valid=%s seg_ready=%s input_ready=%s errors=%s",
                received, sorted(inserted), producer_done, unsigned(dut.rcv_nxt.value),
                dut.queued_count.value.integer, dut.slot_count.value.integer,
                dut.pending_count.value.integer, dut.ack_count.value.integer,
                dut.state_reg.value.integer, dut.m_seg_valid.value.integer,
                dut.m_ack_valid.value.integer, dut.m_seg_ready.value.integer,
                dut.s_seg_ready.value.integer, harness.errors,
            )
            raise

    consumer = cocotb.start_soon(consume())
    try:
        for _ in range(200):
            if len(inserted) == len(payloads):
                break
            base = unsigned(dut.rcv_nxt.value)
            candidates = [
                sn for sn in range(base, min(base + 4, len(payloads)))
                if sn not in inserted
            ]
            rng.shuffle(candidates)
            chosen = candidates[:rng.randrange(1, 4)]
            if not chosen:
                await ClockCycles(dut.clk, 2)
                continue
            segments = [(sn, 0, 1000 + sn, payloads[sn]) for sn in chosen]
            duplicate_candidates = tuple(inserted)
            inserted.update(chosen)
            if duplicate_candidates and rng.randrange(2) == 0:
                duplicate = rng.choice(duplicate_candidates)
                segments.insert(rng.randrange(len(segments) + 1),
                                (duplicate, 0, 2000 + duplicate, b"duplicate"))
            for sn, _frg, ts, _payload in segments:
                if sn < base + 4:
                    expected_acks.append((sn, ts))
            await harness.send_packet(segments, rng=rng)

        producer_done = True
        await harness._wait(lambda: len(received) == len(payloads), limit=20000)
        assert received == list(range(len(payloads)))
        await harness._wait(lambda: len(harness.acks) == len(expected_acks))
        assert harness.acks == expected_acks
        await harness._wait(lambda: dut.slot_count.value.integer == 0 and
                            dut.queued_count.value.integer == 0)
        assert dut.slot_count.value.integer == 0
        assert dut.queued_count.value.integer == 0
        assert not harness.errors
    finally:
        consumer.cancel()
        harness.close()


@cocotb.test()
async def reorder_reset_clears_inflight_packet(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        await harness.send_segment((0, 0, 100, b"before reset"))
        assert dut.busy.value
        assert dut.slot_count.value.integer == 1
        harness.close()
        await harness.reset()
        harness.start()
        assert not dut.busy.value
        assert not dut.m_ack_valid.value
        assert not dut.m_seg_valid.value
        assert dut.slot_count.value.integer == 0
        assert dut.queued_count.value.integer == 0
        assert dut.pending_count.value.integer == 0

        await harness.send_packet([(0, 0, 200, b"after reset")])
        assert await harness.take_acks(1) == [(0, 200)]
        delivered = await harness.take_segments(1)
        assert_segments(delivered, [(0, 0, b"after reset")])
        await harness.release(delivered[0])
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def reorder_matches_official_c_ack_and_messages(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    output = []
    session = Session(load_library(), 0x11223344, output.append)
    session.configure(snd_wnd=128, rcv_wnd=128)
    fragments = [
        (2, 1, 202, b"fragment A|"),
        (0, 0, 200, b""),
        (1, 0, 201, b"solo"),
        (3, 0, 203, b"fragment B"),
        (6, 0, 206, b"|fragment C"),
        (4, 2, 204, bytes(range(32))),
        (5, 1, 205, b" middle "),
        (7, 0, 207, b"last message"),
        (0, 0, 900, b"old duplicate"),
    ]
    datagrams = [
        [fragments[0], fragments[1]],
        [fragments[2], fragments[3], fragments[0]],
        [fragments[4]],
        [fragments[5], fragments[6]],
        [fragments[7], fragments[8]],
    ]
    expected_messages = [
        b"", b"solo", b"fragment A|fragment B",
        bytes(range(32)) + b" middle |fragment C", b"last message",
    ]
    actual_messages = []
    reference_received = []
    current_message = []
    current_slots = []

    async def consume():
        while len(actual_messages) < len(expected_messages):
            segment = (await harness.take_segments(1))[0]
            current_message.append(segment[3])
            current_slots.append(segment)
            if segment[1] == 0:
                actual_messages.append(b"".join(current_message))
                current_message.clear()
                for delivered in current_slots:
                    await harness.release(delivered)
                current_slots.clear()

    consumer = cocotb.start_soon(consume())
    try:
        for index, segments in enumerate(datagrams):
            datagram = b"".join(
                struct.pack(
                    "<IBBHIIII", 0x11223344, 81, frg, 128, ts, sn, 0, len(payload)
                ) + payload
                for sn, frg, ts, payload in segments
            )
            assert session.input(datagram) == 0
            session.update(50 + index * 10)
            expected_acks = []
            for frame in output:
                expected_acks.extend(
                    (fields[5], fields[4])
                    for fields in decode_segments(frame)
                    if fields[1] == 82
                )
            output.clear()
            reference_messages = []
            while True:
                message = session.recv()
                if message is None:
                    break
                reference_messages.append(message)
            reference_received.extend(reference_messages)
            assert reference_received == expected_messages[:len(reference_received)]

            await harness.send_packet(segments)
            assert await harness.take_acks(len(expected_acks)) == expected_acks

        await harness._wait(lambda: len(actual_messages) == len(expected_messages))
        await harness._wait(lambda: dut.queued_count.value.integer == 0)
        assert actual_messages == expected_messages
        assert dut.slot_count.value.integer == 0
        assert not harness.errors
    finally:
        consumer.cancel()
        session.close()
        harness.close()


@cocotb.test()
async def reorder_release_during_classify_allows_slot_reuse(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        await harness.send_packet([(0, 0, 100, b"")])
        assert await harness.take_acks(1) == [(0, 100)]
        first = await harness.take_segments(1)
        assert_segments(first, [(0, 0, b"")])
        dut.cfg_rcv_wnd.value = 16

        dut.s_seg_sn.value = 8
        dut.s_seg_frg.value = 0
        dut.s_seg_ts.value = 108
        dut.s_seg_len.value = 0
        await FallingEdge(dut.clk)
        dut.s_seg_valid.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.release_slot.value = first[0][2]
        dut.release_valid.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.release_valid.value = 0
        for _ in range(20):
            await RisingEdge(dut.clk)
            if dut.s_seg_ready.value:
                break
        else:
            raise TimeoutError("reused slot header timeout")
        await FallingEdge(dut.clk)
        dut.s_seg_valid.value = 0
        dut.packet_done.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.packet_done.value = 0
        await harness._wait(lambda: not dut.busy.value)
        assert await harness.take_acks(1) == [(8, 108)]
        assert dut.slot_count.value.integer == 1
        assert dut.pending_count.value.integer == 0
        assert not harness.segments

        await harness.send_packet([
            (sn, 0, 100 + sn, b"") for sn in range(1, 8)
        ])
        assert await harness.take_acks(7) == [(sn, 100 + sn) for sn in range(1, 8)]
        delivered = await harness.take_segments(8)
        assert_segments(delivered, [(sn, 0, b"") for sn in range(1, 9)])
        assert delivered[-1][2] == first[0][2]
        for segment in delivered:
            await harness.release(segment)
        assert dut.slot_count.value.integer == 0
        assert dut.queued_count.value.integer == 0
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def reorder_back_to_back_duplicate_release_is_counted_once(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()
    try:
        await harness.send_packet([(0, 0, 100, b"")])
        assert await harness.take_acks(1) == [(0, 100)]
        delivered = await harness.take_segments(1)
        assert_segments(delivered, [(0, 0, b"")])

        await FallingEdge(dut.clk)
        dut.release_slot.value = delivered[0][2]
        dut.release_valid.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.release_valid.value = 0
        await harness._wait(lambda: len(harness.errors) == 1)
        assert harness.errors == [4]
        assert dut.slot_count.value.integer == 0
        assert dut.queued_count.value.integer == 0
        assert not dut.busy.value
    finally:
        harness.close()


@cocotb.test()
async def reorder_pending_full_special_segments_do_not_overflow(dut):
    if int(dut.ACK_DEPTH.value) <= int(dut.PENDING_DEPTH.value):
        dut._log.warning(
            "SKIP: pending-full duplicate ACK coverage requires ACK_DEPTH > PENDING_DEPTH"
        )
        return

    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = Harness(dut)
    await harness.reset()
    harness.start()

    async def finish_packet():
        await FallingEdge(dut.clk)
        assert dut.packet_ready.value
        dut.packet_done.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.packet_done.value = 0
        await harness._wait(lambda: not dut.busy.value)

    try:
        dut.cfg_rcv_wnd.value = 16
        for sn in range(8):
            await harness.send_segment((sn, 0, 100 + sn, b""))
        assert dut.pending_count.value.integer == 8
        await harness.send_segment((0, 0, 900, b""), assert_no_overflow=True)
        assert dut.pending_count.value.integer == 8
        await finish_packet()
        assert await harness.take_acks(9) == [
            *[(sn, 100 + sn) for sn in range(8)],
            (0, 900),
        ]
        delivered = await harness.take_segments(8)
        assert_segments(delivered, [(sn, 0, b"") for sn in range(8)])
        assert dut.stat_commit_count.value.integer == 1
        assert dut.stat_abort_count.value.integer == 0
        assert not harness.errors
        for segment in delivered:
            await harness.release(segment)

        for sn in range(8, 16):
            await harness.send_segment((sn, 0, 200 + sn, b""))
        assert dut.pending_count.value.integer == 8
        await harness.send_segment((16, 0, 999, b""), assert_no_overflow=True)
        assert dut.pending_count.value.integer == 8
        await finish_packet()
        await ClockCycles(dut.clk, 2)
        assert not harness.acks
        assert not harness.segments
        assert harness.errors == [2]
        assert dut.pending_count.value.integer == 0
        assert dut.slot_count.value.integer == 0
        assert dut.stat_commit_count.value.integer == 1
        assert dut.stat_abort_count.value.integer == 1

        harness.errors.clear()
        for sn in range(8, 16):
            await harness.send_segment((sn, 0, 300 + sn, b""))
        assert dut.pending_count.value.integer == 8
        await harness.send_segment(
            (8, 0, 1000, bytes(range(33))), assert_no_overflow=True
        )
        assert dut.pending_count.value.integer == 8
        await finish_packet()
        await ClockCycles(dut.clk, 2)
        assert not harness.acks
        assert not harness.segments
        assert harness.errors == [1]
        assert dut.pending_count.value.integer == 0
        assert dut.slot_count.value.integer == 0
        assert dut.stat_commit_count.value.integer == 1
        assert dut.stat_abort_count.value.integer == 2
    finally:
        harness.close()
