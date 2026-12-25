import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from kcp_reference import Session, decode_segments, load_library


class ChainHarness:
    def __init__(self, dut):
        self.dut = dut
        self.memory = {}
        self.acks = []
        self.descriptors = []
        self.messages = []
        self.errors = []
        self.active_length = None
        self.current_message = bytearray()
        self.last_seen = False
        self.tasks = []

    async def reset(self):
        dut = self.dut
        dut.cfg_rcv_wnd.value = 128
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
        dut.m_msg_ready.value = 1
        dut.m_axis_tready.value = 1
        dut.mem_read_data.value = 0
        dut.rst.value = 1
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        dut.rst.value = 0
        await FallingEdge(dut.clk)

    def start(self, rng):
        self.tasks.append(cocotb.start_soon(self._monitor()))
        self.tasks.append(cocotb.start_soon(self._memory()))
        self.tasks.append(cocotb.start_soon(self._ready_driver(rng)))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    async def _wait(self, predicate, limit=30000):
        for _ in range(limit):
            if predicate():
                await FallingEdge(self.dut.clk)
                return
            await RisingEdge(self.dut.clk)
        raise TimeoutError("RX chain timeout")

    async def _ready_driver(self, rng):
        while True:
            await FallingEdge(self.dut.clk)
            self.dut.m_ack_ready.value = rng.randrange(4) != 0
            self.dut.m_msg_ready.value = rng.randrange(4) != 0
            self.dut.m_axis_tready.value = rng.randrange(4) != 0

    async def _memory(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if dut.mem_write_valid.value:
                slot = dut.mem_write_slot.value.integer
                offset = dut.mem_write_offset.value.integer
                keep = dut.mem_write_keep.value.integer
                data = dut.mem_write_data.value.integer.to_bytes(8, "little")
                payload = self.memory.setdefault(slot, bytearray(1376))
                payload[offset:offset + keep.bit_count()] = data[:keep.bit_count()]
            if dut.mem_read_valid.value:
                slot = dut.mem_read_slot.value.integer
                offset = dut.mem_read_offset.value.integer
                count = dut.mem_read_bytes.value.integer
                data = bytes(self.memory[slot][offset:offset + count])
                assert len(data) == count
            else:
                data = None
            await FallingEdge(dut.clk)
            if data is not None:
                dut.mem_read_data.value = int.from_bytes(data.ljust(8, b"\0"), "little")

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if dut.m_ack_valid.value and dut.m_ack_ready.value:
                self.acks.append((dut.m_ack_sn.value.integer, dut.m_ack_ts.value.integer))

            if dut.msg_done.value:
                assert self.active_length is not None
                assert len(self.current_message) == self.active_length
                assert self.last_seen == (self.active_length != 0)
                self.messages.append(bytes(self.current_message))
                self.active_length = None

            if dut.m_msg_valid.value and dut.m_msg_ready.value:
                assert self.active_length is None
                self.active_length = dut.m_msg_length.value.integer
                self.current_message = bytearray()
                self.last_seen = False
                self.descriptors.append((self.active_length, dut.m_msg_fragments.value.integer))

            if dut.m_axis_tvalid.value and dut.m_axis_tready.value:
                assert self.active_length is not None
                keep = dut.m_axis_tkeep.value.integer
                data = dut.m_axis_tdata.value.integer.to_bytes(8, "little")
                self.current_message.extend(data[:keep.bit_count()])
                if dut.m_axis_tlast.value:
                    self.last_seen = True

            if dut.reorder_error_valid.value:
                self.errors.append(("reorder", dut.reorder_error_code.value.integer))
            if dut.message_error_valid.value:
                self.errors.append(("message", dut.message_error_code.value.integer))

    async def send_segment(self, segment, rng):
        sn, frg, ts, payload = segment
        dut = self.dut
        dut.s_seg_sn.value = sn
        dut.s_seg_frg.value = frg
        dut.s_seg_ts.value = ts
        dut.s_seg_len.value = len(payload)
        await FallingEdge(dut.clk)
        dut.s_seg_valid.value = 1
        for _ in range(30000):
            await RisingEdge(dut.clk)
            if dut.s_seg_overflow.value:
                raise RuntimeError(
                    f"unexpected segment overflow sn={sn} ack_count={dut.ack_count.value.integer} "
                    f"alloc={dut.reorder.ack_alloc_ptr.value.integer} "
                    f"commit={dut.reorder.ack_commit_ptr.value.integer} "
                    f"read={dut.reorder.ack_read_ptr.value.integer} "
                    f"prefetch={dut.reorder.ack_prefetch_ptr.value.integer} "
                    f"after_read={dut.reorder.ack_occupancy_after_read.value.integer} "
                    f"ack_blocked={dut.reorder.input_ack_blocked.value} "
                    f"pending_blocked={dut.reorder.input_pending_blocked.value} "
                    f"errors={self.errors}"
                )
            if dut.s_seg_ready.value:
                break
        else:
            raise TimeoutError(
                f"segment header timeout sn={sn} state={dut.reorder.state_reg.value} "
                f"queued={dut.queued_count.value} slots={dut.slot_count.value} "
                f"ack_count={dut.ack_count.value} "
                f"ack_blocked={dut.reorder.input_ack_blocked.value} "
                f"pending_blocked={dut.reorder.input_pending_blocked.value} "
                f"overflow={dut.reorder.s_seg_overflow.value} "
                f"message_state={dut.message.state_reg.value} errors={self.errors}"
            )
        await FallingEdge(dut.clk)
        dut.s_seg_valid.value = 0

        offset = 0
        while offset < len(payload):
            if rng.randrange(6) == 0:
                dut.s_payload_axis_tvalid.value = 0
                await FallingEdge(dut.clk)
                continue
            chunk = payload[offset:offset + 8]
            dut.s_payload_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            dut.s_payload_axis_tkeep.value = (1 << len(chunk)) - 1
            dut.s_payload_axis_tlast.value = offset + len(chunk) == len(payload)
            dut.s_payload_axis_tvalid.value = 1
            for _ in range(30000):
                await RisingEdge(dut.clk)
                if dut.s_payload_axis_tready.value:
                    break
            else:
                raise TimeoutError(
                    f"segment payload timeout sn={sn} offset={offset} "
                    f"state={dut.reorder.state_reg.value} "
                    f"queued={dut.queued_count.value} slots={dut.slot_count.value} "
                    f"errors={self.errors}"
                )
            offset += len(chunk)
            await FallingEdge(dut.clk)
        dut.s_payload_axis_tvalid.value = 0
        dut.s_payload_axis_tlast.value = 0
        dut.s_payload_axis_tkeep.value = 0

    async def send_packet(self, segments, rng):
        for segment in segments:
            await self.send_segment(segment, rng)
        dut = self.dut
        await FallingEdge(dut.clk)
        assert dut.packet_ready.value
        dut.packet_done.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.packet_done.value = 0
        await self._wait(lambda: dut.packet_ready.value)


@cocotb.test()
async def rx_chain_official_c_random_order_and_backpressure(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = ChainHarness(dut)
    await harness.reset()
    rng = random.Random(0x43484149)
    harness.start(rng)
    output = []
    session = Session(load_library(), 0x11223344, output.append)
    expected_messages = [
        b"", b"x", b"abc" * 1000, bytes(range(256)) * 30,
        b"final", b"", b"last" * 700,
    ]
    try:
        session.configure(snd_wnd=128, rcv_wnd=128)
        for message in expected_messages:
            assert session.send(message) == len(message)
        session.update(0)
        source = []
        for datagram in output:
            for fields in decode_segments(datagram):
                if fields[1] == 81:
                    source.append((fields[5], fields[2], fields[4], fields[8]))
        assert [segment[0] for segment in source] == list(range(len(source)))
        expected_descriptors = []
        count = 0
        message_index = 0
        for segment in source:
            count += 1
            if segment[1] == 0:
                expected_descriptors.append((len(expected_messages[message_index]), count))
                message_index += 1
                count = 0
        assert message_index == len(expected_messages)

        inserted = set()
        expected_acks = []
        for _ in range(200):
            if len(inserted) == len(source):
                break
            base = dut.rcv_nxt.value.integer
            candidates = [
                sn for sn in range(base, min(base + 4, len(source)))
                if sn not in inserted
            ]
            rng.shuffle(candidates)
            chosen = candidates[:rng.randrange(1, 4)]
            if not chosen:
                await RisingEdge(dut.clk)
                continue
            packet = [source[sn] for sn in chosen]
            duplicate_candidates = tuple(inserted)
            inserted.update(chosen)
            if duplicate_candidates and rng.randrange(2) == 0:
                duplicate = rng.choice(duplicate_candidates)
                packet.insert(rng.randrange(len(packet) + 1), source[duplicate])
            for sn, _frg, ts, _payload in packet:
                if sn < base + 4:
                    expected_acks.append((sn, ts))
            await harness.send_packet(packet, rng)
        assert len(inserted) == len(source), (
            base, sorted(inserted), len(source), len(harness.messages),
            harness.descriptors, harness.errors, len(harness.acks),
            dut.queued_count.value.integer, dut.slot_count.value.integer,
            dut.reorder.state_reg.value.integer, dut.message.state_reg.value.integer,
            dut.message.error_sticky.value.integer,
        )

        await harness._wait(lambda: len(harness.messages) == len(expected_messages))
        assert harness.messages == expected_messages
        assert harness.descriptors == expected_descriptors
        await harness._wait(lambda: len(harness.acks) == len(expected_acks))
        assert harness.acks == expected_acks
        await harness._wait(lambda: not dut.busy.value)
        assert dut.slot_count.value.integer == 0
        assert dut.queued_count.value.integer == 0
        assert dut.rcv_wnd.value.integer == 128
        assert not harness.errors
    finally:
        session.close()
        harness.close()
