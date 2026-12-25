import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge


CONV = 0x11223344
MAX_PAYLOAD = 1376


def encode_segment(cmd, ts, sn, una, wnd, payload=b"", length=None, frg=0):
    if length is None:
        length = len(payload)
    header = struct.pack(
        "<IBBHIIII", CONV, cmd, frg, wnd, ts, sn, una, length
    )
    return header + payload


def tx_fields(cmd, ts, sn, una, wnd):
    return cmd, ts, sn, una, wnd


class CoreHarness:
    def __init__(self, dut):
        self.dut = dut
        self.max_payload = int(dut.MAX_PAYLOAD_BYTES.value)
        self.memory = {}
        self.tx_events = []
        self.tx_done = []
        self.acks = []
        self.messages = []
        self.errors = []
        self.done = []
        self.active_length = None
        self.current_message = bytearray()
        self.last_seen = False
        self.tasks = []

    async def reset(self):
        dut = self.dut
        dut.cfg_conv.value = CONV
        dut.cfg_rcv_wnd.value = 128
        dut.cfg_stream.value = 0
        dut.cfg_rcv_nxt_valid.value = 0
        dut.cfg_rcv_nxt.value = 0
        dut.s_udp_axis_tdata.value = 0
        dut.s_udp_axis_tkeep.value = 0
        dut.s_udp_axis_tvalid.value = 0
        dut.s_udp_axis_tlast.value = 0
        dut.s_udp_axis_tuser.value = 0
        dut.m_msg_ready.value = 1
        dut.m_axis_tready.value = 1
        dut.s_mem_read_data.value = 0
        dut.m_ack_ready.value = 1
        dut.m_payload_write_ready.value = 1
        dut.m_mem_read_ready.value = 1
        dut.m_input_ready.value = 1
        dut.m_packet_ready.value = 1
        dut.rst.value = 1
        await ClockCycles(dut.clk, 3)
        dut.rst.value = 0
        await FallingEdge(dut.clk)
        self.memory.clear()
        self.clear_observations()

    def start(self):
        self.tasks.append(cocotb.start_soon(self._monitor()))
        self.tasks.append(cocotb.start_soon(self._memory()))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    def clear_observations(self):
        self.tx_events.clear()
        self.tx_done.clear()
        self.acks.clear()
        self.messages.clear()
        self.errors.clear()
        self.done.clear()
        self.active_length = None
        self.current_message = bytearray()
        self.last_seen = False

    async def _memory(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if dut.m_payload_write.value:
                slot = dut.m_payload_slot.value.integer
                offset = dut.m_payload_offset.value.integer
                keep = dut.m_payload_keep.value.integer
                data = dut.m_payload_data.value.integer.to_bytes(8, "little")
                payload = self.memory.setdefault(slot, bytearray(self.max_payload))
                assert offset + keep.bit_count() <= self.max_payload
                payload[offset:offset + keep.bit_count()] = data[:keep.bit_count()]
            if dut.m_mem_read_valid.value:
                slot = dut.m_mem_read_slot.value.integer
                offset = dut.m_mem_read_offset.value.integer
                count = dut.m_mem_read_bytes.value.integer
                data = bytes(self.memory[slot][offset:offset + count])
                assert len(data) == count
            else:
                data = None
            await FallingEdge(dut.clk)
            if data is not None:
                dut.s_mem_read_data.value = int.from_bytes(data.ljust(8, b"\0"), "little")

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if dut.m_input_valid.value and dut.m_input_ready.value:
                self.tx_events.append((
                    dut.m_input_cmd.value.integer,
                    dut.m_input_ts.value.integer,
                    dut.m_input_sn.value.integer,
                    dut.m_input_una.value.integer,
                    dut.m_input_wnd.value.integer,
                ))
            if dut.m_packet_done.value and dut.m_packet_ready.value:
                self.tx_done.append(1)
            if dut.m_ack_valid.value and dut.m_ack_ready.value:
                self.acks.append((
                    dut.m_ack_sn.value.integer,
                    dut.m_ack_ts.value.integer,
                ))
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
            if dut.m_axis_tvalid.value and dut.m_axis_tready.value:
                assert self.active_length is not None
                keep = dut.m_axis_tkeep.value.integer
                data = dut.m_axis_tdata.value.integer.to_bytes(8, "little")
                self.current_message.extend(data[:keep.bit_count()])
                if dut.m_axis_tlast.value:
                    self.last_seen = True
            if dut.error_valid.value:
                self.errors.append(dut.error_code.value.integer)
            if dut.parser_done.value:
                self.done.append((
                    dut.parser_error.value.integer,
                    dut.parser_error_code.value.integer,
                    dut.packet_error.value.integer,
                ))

    async def send(self, datagram):
        dut = self.dut
        offset = 0
        while offset < len(datagram):
            chunk = datagram[offset:offset + 8]
            await FallingEdge(dut.clk)
            dut.s_udp_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            dut.s_udp_axis_tkeep.value = (1 << len(chunk)) - 1
            dut.s_udp_axis_tlast.value = offset + len(chunk) == len(datagram)
            dut.s_udp_axis_tvalid.value = 1
            for _ in range(100):
                await RisingEdge(dut.clk)
                if dut.s_udp_axis_tready.value:
                    break
            else:
                raise TimeoutError(f"UDP input stalled at byte {offset}")
            offset += len(chunk)
        await FallingEdge(dut.clk)
        dut.s_udp_axis_tvalid.value = 0
        dut.s_udp_axis_tlast.value = 0
        dut.s_udp_axis_tkeep.value = 0
        dut.s_udp_axis_tdata.value = 0

    async def finish(self, limit=20000):
        for _ in range(limit):
            if self.done:
                await RisingEdge(self.dut.clk)
                return self.done.pop(0)
            await RisingEdge(self.dut.clk)
        raise TimeoutError("RX parser packet_done timeout")

    async def wait_for(self, predicate, limit=5000):
        for _ in range(limit):
            if predicate():
                await FallingEdge(self.dut.clk)
                return
            await RisingEdge(self.dut.clk)
        raise TimeoutError("RX core condition timeout")

    async def check_good_control(self, cmd=82, ts=900, sn=55, una=66, wnd=77):
        self.clear_observations()
        expected = tx_fields(cmd, ts, sn, una, wnd)
        await self.send(encode_segment(cmd, ts, sn, una, wnd))
        assert await self.finish() == (0, 0, 0)
        await self.wait_for(lambda: len(self.tx_done) == 1)
        assert self.tx_events == [expected]
        assert not self.errors


async def start_harness(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = CoreHarness(dut)
    await harness.reset()
    harness.start()
    return harness


@cocotb.test()
async def rx_core_push_common_fields_replay_in_order(dut):
    harness = await start_harness(dut)
    payload = b"PUSH payload stays in reorder"
    fields = [
        tx_fields(82, 0x10, 7, 0x11111111, 201),
        tx_fields(81, 0x20, 0, 0x22222222, 202),
        tx_fields(83, 0x30, 8, 0x33333333, 203),
        tx_fields(84, 0x40, 9, 0x44444444, 204),
    ]
    datagram = b"".join([
        encode_segment(82, 0x10, 7, 0x11111111, 201),
        encode_segment(81, 0x20, 0, 0x22222222, 202, payload),
        encode_segment(83, 0x30, 8, 0x33333333, 203),
        encode_segment(84, 0x40, 9, 0x44444444, 204),
    ])
    try:
        await harness.send(datagram)
        assert await harness.finish() == (0, 0, 0)
        await harness.wait_for(lambda: len(harness.tx_done) == 1)
        await harness.wait_for(lambda: len(harness.messages) == 1)
        assert harness.tx_events == fields
        assert harness.acks == [(0, 0x20)]
        assert harness.messages == [payload]
        assert not harness.errors
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
    finally:
        harness.close()


@cocotb.test()
async def rx_core_32_bit_oversize_length_drains_and_recovers(dut):
    harness = await start_harness(dut)
    payload = bytes(range(256)) * 256
    assert len(payload) == 0x10000
    try:
        await harness.send(encode_segment(
            81, 0x500, 0, 0x12345678, 321, payload, length=0x10000
        ))
        assert await harness.finish() == (0, 0, 1)
        await ClockCycles(dut.clk, 4)
        assert harness.errors == [1]
        assert not harness.tx_events
        assert not harness.tx_done
        assert not harness.acks
        assert not harness.messages
        assert not harness.memory
        assert dut.stat_packet_error_count.value.integer == 1
        await harness.check_good_control(ts=0x501, sn=1, una=0x87654321, wnd=123)
        assert dut.stat_packet_error_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def rx_core_event_queue_overflow_aborts_and_recovers(dut):
    harness = await start_harness(dut)
    datagram = b"".join(
        encode_segment(82, 1000 + index, index, index + 100, index + 1)
        for index in range(65)
    )
    try:
        await harness.send(datagram)
        assert await harness.finish() == (1, 6, 1)
        await ClockCycles(dut.clk, 4)
        assert harness.errors == [6]
        assert not harness.tx_events
        assert not harness.tx_done
        assert dut.stat_packet_error_count.value.integer == 1
        await harness.check_good_control(ts=2000, sn=65, una=165, wnd=66)
        assert dut.stat_packet_error_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def rx_core_reorder_fault_rolls_back_same_packet_controls(dut):
    harness = await start_harness(dut)
    before = tx_fields(82, 3000, 30, 300, 40)
    after = tx_fields(84, 3002, 32, 302, 42)
    datagram = b"".join([
        encode_segment(*before),
        encode_segment(81, 3001, 0, 301, 41, b"x" * (MAX_PAYLOAD + 1)),
        encode_segment(*after),
    ])
    try:
        await harness.send(datagram)
        assert await harness.finish() == (0, 0, 1)
        await ClockCycles(dut.clk, 4)
        assert harness.errors == [1]
        assert not harness.tx_events
        assert not harness.tx_done
        assert not harness.acks
        assert not harness.messages
        assert dut.stat_packet_error_count.value.integer == 1
        await harness.check_good_control(cmd=83, ts=4000, sn=40, una=400, wnd=50)
        assert dut.stat_packet_error_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def rx_core_busy_covers_acks_waiting_for_output(dut):
    harness = await start_harness(dut)
    try:
        dut.m_ack_ready.value = 0
        await harness.send(encode_segment(81, 0x600, 0, 0, 128, b"held ack"))
        assert await harness.finish() == (0, 0, 0)
        await harness.wait_for(lambda: len(harness.messages) == 1)
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
        assert dut.busy.value.integer == 1

        await FallingEdge(dut.clk)
        dut.cfg_rcv_nxt.value = 0x12345678
        dut.cfg_rcv_nxt_valid.value = 1
        await ClockCycles(dut.clk, 2)
        await FallingEdge(dut.clk)
        dut.cfg_rcv_nxt_valid.value = 0
        assert dut.rcv_nxt.value.integer == 1

        dut.m_ack_ready.value = 1
        await harness.wait_for(lambda: dut.busy.value.integer == 0)
        await FallingEdge(dut.clk)
        dut.cfg_rcv_nxt_valid.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.cfg_rcv_nxt_valid.value = 0
        assert dut.rcv_nxt.value.integer == 0x12345678
    finally:
        harness.close()


@cocotb.test()
async def rx_core_push_resource_overflow_aborts_and_recovers(dut):
    harness = await start_harness(dut)
    datagram = b"".join(
        encode_segment(81, 5000 + index, index, index + 200, index + 2)
        for index in range(65)
    )
    try:
        await harness.send(datagram)
        assert await harness.finish() == (1, 6, 1)
        await ClockCycles(dut.clk, 4)
        assert harness.errors == [6]
        assert not harness.tx_events
        assert not harness.tx_done
        assert not harness.acks
        assert not harness.messages
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
        assert dut.slot_count.value.integer == 0
        assert dut.stat_packet_error_count.value.integer == 1
        await harness.check_good_control(ts=6000, sn=65, una=265, wnd=66)
        assert dut.stat_packet_error_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def rx_core_back_to_back_good_and_short_packets_keep_good_events(dut):
    harness = await start_harness(dut)
    good = encode_segment(81, 0x700, 0, 0x12345678, 100)
    try:
        await harness.send(good)
        await harness.send(b"\x00")
        assert await harness.finish() == (0, 0, 0)
        assert await harness.finish() == (1, 1, 1)
        await harness.wait_for(lambda: len(harness.tx_done) == 1)
        await harness.wait_for(lambda: len(harness.messages) == 1)
        assert harness.tx_events == [tx_fields(81, 0x700, 0, 0x12345678, 100)]
        assert harness.acks == [(0, 0x700)]
        assert harness.messages == [b""]
        assert harness.errors == [1]
        assert dut.stat_packet_error_count.value.integer == 1, dut.stat_packet_error_count.value.integer
        await harness.check_good_control(cmd=84, ts=0x701, sn=1, una=2, wnd=128)
        assert dut.stat_packet_error_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def rx_core_full_ack_queue_uses_current_segment_for_abort(dut):
    harness = await start_harness(dut)
    try:
        dut.m_ack_ready.value = 0
        for sn in range(64):
            await harness.send(encode_segment(81, 1000 + sn, sn, sn, 128))
            assert await harness.finish() == (0, 0, 0)
            await harness.wait_for(lambda: len(harness.tx_done) == sn + 1)
        await harness.wait_for(lambda: len(harness.messages) == 64)
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
        assert dut.reorder.ack_count.value.integer == 64
        assert not harness.acks

        await harness.send(encode_segment(81, 2000, 192, 192, 128))
        assert await harness.finish() == (0, 0, 0)
        await harness.wait_for(lambda: len(harness.tx_done) == 65)
        assert not harness.errors
        assert not harness.acks
        assert len(harness.messages) == 64

        await harness.send(encode_segment(81, 2001, 64, 64, 128))
        assert await harness.finish() == (0, 0, 0)
        assert await harness.finish() == (1, 6, 1)
        await ClockCycles(dut.clk, 4)
        assert harness.errors == [6], (harness.errors, harness.tx_done, harness.messages)
        assert len(harness.tx_done) == 65
        assert len(harness.messages) == 64
        assert dut.stat_packet_error_count.value.integer == 1, dut.stat_packet_error_count.value.integer

        dut.m_ack_ready.value = 1
        await harness.wait_for(lambda: len(harness.acks) == 64)
        await harness.check_good_control(cmd=84, ts=2002, sn=65, una=65, wnd=128)
        assert dut.stat_packet_error_count.value.integer == 1
    finally:
        harness.close()
