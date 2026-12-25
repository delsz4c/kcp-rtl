import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from kcp_reference import Session, decode_segments, load_library


CONV = 0x11223344
MTU = 56
MSS = 32


class StreamHarness:
    def __init__(self, dut):
        self.dut = dut
        self.library = load_library()
        self.c_output = []
        self.session = Session(self.library, CONV, self.c_output.append)
        self.session.configure(
            nodelay=1, interval=10, fast_resend=2, no_cwnd=1,
            snd_wnd=16, rcv_wnd=16,
        )
        self.session.set_mtu(MTU)
        self.session.set_stream()
        self.tasks = []
        self.cycle = 0
        self.now_ms = 0
        self.rtl_frames = []
        self.current_frame = None
        self.rx_data = bytearray()
        self.rx_chunks = []
        self.current_rx_chunk = bytearray()
        self.errors = []
        self.c_network_enable = True
        self.drop_rtl_push = False
        self.drop_c_push = False
        self.dropped_rtl = 0
        self.dropped_c = 0

    async def reset(self):
        dut = self.dut
        dut.session_enable.value = 0
        dut.session_reconnect_valid.value = 0
        dut.cfg_reconnect_mode.value = 0
        dut.cfg_stream.value = 1
        dut.current_ms.value = 0
        dut.s_tx_axis_tdata.value = 0
        dut.s_tx_axis_tkeep.value = 0
        dut.s_tx_axis_tvalid.value = 0
        dut.s_tx_axis_tlast.value = 0
        dut.m_rx_axis_tready.value = 1
        dut.s_udp_axis_tdata.value = 0
        dut.s_udp_axis_tkeep.value = 0
        dut.s_udp_axis_tvalid.value = 0
        dut.s_udp_axis_tlast.value = 0
        dut.m_udp_axis_tready.value = 1
        dut.rst.value = 1
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.rst.value = 0
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.stream_active.value == 1
        dut.session_enable.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.session_active.value == 1
        self.tasks = [
            cocotb.start_soon(self._rtl_network_monitor()),
            cocotb.start_soon(self._c_network_sender()),
            cocotb.start_soon(self._rx_monitor()),
        ]

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()
        self.session.close()

    async def pump(self, cycles=1):
        for _ in range(cycles):
            await RisingEdge(self.dut.clk)
            await FallingEdge(self.dut.clk)
            self.cycle += 1
            if self.cycle % 20 == 0:
                self.now_ms += 1
                self.dut.current_ms.value = self.now_ms
                self.session.update(self.now_ms)

    async def wait_for(self, predicate, limit=10000):
        for _ in range(limit):
            if predicate():
                return
            await self.pump()
        raise TimeoutError("stream core condition timeout")

    async def send_chunk(self, payload, last=True):
        assert payload
        for offset in range(0, len(payload), 8):
            chunk = payload[offset:offset + 8]
            await FallingEdge(self.dut.clk)
            self.dut.s_tx_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            self.dut.s_tx_axis_tkeep.value = (1 << len(chunk)) - 1
            self.dut.s_tx_axis_tlast.value = last and offset + len(chunk) == len(payload)
            self.dut.s_tx_axis_tvalid.value = 1
            for _ in range(1000):
                await RisingEdge(self.dut.clk)
                if self.dut.s_tx_axis_tready.value:
                    break
                await FallingEdge(self.dut.clk)
            else:
                raise TimeoutError("stream application input stalled")
            await FallingEdge(self.dut.clk)
            self.dut.s_tx_axis_tvalid.value = 0
            self.dut.s_tx_axis_tlast.value = 0
            self.dut.s_tx_axis_tkeep.value = 0

    async def send_chunk_contiguous(self, payload):
        assert payload
        await FallingEdge(self.dut.clk)
        for offset in range(0, len(payload), 8):
            chunk = payload[offset:offset + 8]
            self.dut.s_tx_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            self.dut.s_tx_axis_tkeep.value = (1 << len(chunk)) - 1
            self.dut.s_tx_axis_tlast.value = offset + len(chunk) == len(payload)
            self.dut.s_tx_axis_tvalid.value = 1
            for _ in range(2000):
                await RisingEdge(self.dut.clk)
                if self.dut.s_tx_axis_tready.value:
                    break
                await FallingEdge(self.dut.clk)
            else:
                raise TimeoutError("contiguous stream input stalled")
            await FallingEdge(self.dut.clk)
        self.dut.s_tx_axis_tvalid.value = 0
        self.dut.s_tx_axis_tlast.value = 0
        self.dut.s_tx_axis_tkeep.value = 0

    async def send_bad_beat(self):
        await FallingEdge(self.dut.clk)
        self.dut.s_tx_axis_tdata.value = 0x44332211
        self.dut.s_tx_axis_tkeep.value = 0x03
        self.dut.s_tx_axis_tlast.value = 0
        self.dut.s_tx_axis_tvalid.value = 1
        await RisingEdge(self.dut.clk)
        assert self.dut.s_tx_axis_tready.value == 1
        await FallingEdge(self.dut.clk)
        self.dut.s_tx_axis_tvalid.value = 0
        self.dut.s_tx_axis_tkeep.value = 0

    async def send_udp(self, datagram):
        dut = self.dut
        for offset in range(0, len(datagram), 8):
            chunk = datagram[offset:offset + 8]
            await FallingEdge(dut.clk)
            dut.s_udp_axis_tdata.value = int.from_bytes(chunk.ljust(8, b"\0"), "little")
            dut.s_udp_axis_tkeep.value = (1 << len(chunk)) - 1
            dut.s_udp_axis_tlast.value = offset + len(chunk) == len(datagram)
            dut.s_udp_axis_tvalid.value = 1
            for _ in range(2000):
                await RisingEdge(dut.clk)
                if dut.s_udp_axis_tready.value:
                    break
                await FallingEdge(dut.clk)
            else:
                raise TimeoutError("stream UDP input stalled")
            await FallingEdge(dut.clk)
            dut.s_udp_axis_tvalid.value = 0
            dut.s_udp_axis_tlast.value = 0
            dut.s_udp_axis_tkeep.value = 0

    async def _c_network_sender(self):
        while True:
            await RisingEdge(self.dut.clk)
            if self.c_network_enable and self.c_output:
                datagram = self.c_output.pop(0)
                segments = decode_segments(datagram)
                if self.drop_c_push and any(segment[1] == 81 for segment in segments):
                    self.drop_c_push = False
                    self.dropped_c += 1
                else:
                    await self.send_udp(datagram)

    async def _rtl_network_monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if not dut.rst.value and dut.m_udp_axis_tvalid.value and dut.m_udp_axis_tready.value:
                keep = dut.m_udp_axis_tkeep.value.integer
                data = dut.m_udp_axis_tdata.value.integer.to_bytes(8, "little")
                if self.current_frame is None:
                    self.current_frame = bytearray()
                self.current_frame.extend(data[:keep.bit_count()])
                assert dut.m_udp_axis_tuser.value == 0
                if dut.m_udp_axis_tlast.value:
                    frame = bytes(self.current_frame)
                    self.current_frame = None
                    self.rtl_frames.append(frame)
                    segments = decode_segments(frame)
                    for segment in segments:
                        if segment[1] == 81:
                            assert segment[2] == 0
                            assert segment[7] <= MSS
                    if self.drop_rtl_push and any(segment[1] == 81 for segment in segments):
                        self.drop_rtl_push = False
                        self.dropped_rtl += 1
                    else:
                        assert self.session.input(frame) == 0

    async def _rx_monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if not dut.rst.value:
                assert dut.m_msg_valid.value == 0
                assert dut.tx_msg_done.value == 0
                assert dut.rx_msg_done.value == 0
                if dut.error_valid.value:
                    self.errors.append(dut.error_code.value.integer)
                if dut.m_rx_axis_tvalid.value and dut.m_rx_axis_tready.value:
                    keep = dut.m_rx_axis_tkeep.value.integer
                    data = dut.m_rx_axis_tdata.value.integer.to_bytes(8, "little")
                    payload = data[:keep.bit_count()]
                    self.rx_data.extend(payload)
                    self.current_rx_chunk.extend(payload)
                    if dut.m_rx_axis_tlast.value:
                        self.rx_chunks.append(bytes(self.current_rx_chunk))
                        self.current_rx_chunk.clear()

    async def c_receive(self, length, limit=10000):
        received = bytearray()
        for _ in range(limit):
            while True:
                chunk = self.session.recv()
                if chunk is None:
                    break
                received.extend(chunk)
            if len(received) >= length:
                assert len(received) == length
                return bytes(received)
            await self.pump()
        raise TimeoutError(f"official C received {len(received)} of {length} bytes")


async def start_harness(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = StreamHarness(dut)
    await harness.reset()
    return harness


@cocotb.test()
async def stream_core_bidirectional_official_c_interop(dut):
    harness = await start_harness(dut)
    try:
        dut.cfg_stream.value = 0
        await harness.pump(2)
        assert dut.stream_active.value == 1

        chunks = [
            bytes(range(256)) + b"x",
            b"abc",
            bytes(range(31)),
            bytes(range(32)),
            bytes(range(33)),
        ]
        for chunk in chunks:
            await harness.send_chunk(chunk)
        expected_tx = b"".join(chunks)
        assert await harness.c_receive(len(expected_tx)) == expected_tx

        expected_rx = bytes(range(180)) + bytes(range(70))
        assert harness.session.send(expected_rx) == len(expected_rx)
        await harness.wait_for(lambda: len(harness.rx_data) >= len(expected_rx))
        assert bytes(harness.rx_data) == expected_rx
        assert b"".join(harness.rx_chunks) == expected_rx
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
        assert not harness.errors
        assert harness.rtl_frames

        await FallingEdge(dut.clk)
        dut.session_enable.value = 0
        await harness.pump(2)
        assert dut.stream_active.value == 0
    finally:
        harness.close()


@cocotb.test()
async def stream_core_contiguous_input_with_network_backpressure(dut):
    harness = await start_harness(dut)

    async def network_backpressure():
        cycle = 0
        while True:
            await FallingEdge(dut.clk)
            dut.m_udp_axis_tready.value = cycle % 11 not in (0, 1, 5)
            cycle += 1

    stalls = cocotb.start_soon(network_backpressure())
    try:
        payload = bytes(range(256))
        await harness.send_chunk_contiguous(payload)
        assert await harness.c_receive(len(payload)) == payload
        assert len(harness.rtl_frames) == 8
        assert not harness.errors
    finally:
        stalls.cancel()
        dut.m_udp_axis_tready.value = 1
        harness.close()


@cocotb.test()
async def stream_core_rx_delivers_first_segment_and_zero_length(dut):
    harness = await start_harness(dut)
    try:
        harness.c_network_enable = False
        payload = bytes(range(80))
        assert harness.session.send(payload) == len(payload)
        await harness.wait_for(lambda: len(harness.c_output) >= 3)
        first = harness.c_output.pop(0)
        first_segments = decode_segments(first)
        assert len(first_segments) == 1
        assert first_segments[0][1] == 81
        assert first_segments[0][7] == MSS
        await harness.send_udp(first)
        await harness.wait_for(lambda: len(harness.rx_data) >= MSS)
        assert bytes(harness.rx_data) == payload[:MSS]
        assert len(harness.rx_data) < len(payload)

        harness.c_network_enable = True
        await harness.wait_for(lambda: len(harness.rx_data) >= len(payload))
        assert bytes(harness.rx_data) == payload
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def stream_core_zero_length_segment_releases_slot(dut):
    harness = await start_harness(dut)
    try:
        empty_push = struct.pack(
            "<IBBHIIII", CONV, 81, 0, 16, 0, 0, 0, 0
        )
        await harness.send_udp(empty_push)
        await harness.wait_for(lambda: dut.rcv_nxt.value.integer == 1)
        await harness.wait_for(lambda: dut.slot_count.value.integer == 0)
        assert len(harness.rx_data) == 0
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def stream_core_backpressure_and_timeout_retransmission(dut):
    harness = await start_harness(dut)
    try:
        dut.m_rx_axis_tready.value = 0
        rx_payload = bytes(range(64))
        assert harness.session.send(rx_payload) == len(rx_payload)
        await harness.wait_for(lambda: dut.slot_count.value.integer != 0)
        await harness.pump(20)
        assert len(harness.rx_data) == 0
        dut.m_rx_axis_tready.value = 1
        await harness.wait_for(lambda: len(harness.rx_data) >= len(rx_payload))
        assert bytes(harness.rx_data) == rx_payload

        tx_payload = bytes(range(32))
        harness.drop_rtl_push = True
        await harness.send_chunk(tx_payload)
        assert await harness.c_receive(len(tx_payload)) == tx_payload
        assert harness.dropped_rtl == 1
        assert dut.stat_timeout_count.value.integer > 0
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def stream_core_resume_flushes_partial_segment(dut):
    harness = await start_harness(dut)
    try:
        payload = b"8 bytes!"
        await harness.send_chunk(payload, last=False)
        await harness.pump(5)
        assert not harness.rtl_frames

        dut.cfg_reconnect_mode.value = 1
        dut.session_reconnect_valid.value = 1
        await harness.wait_for(lambda: dut.session_reconnect_ready.value == 1)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.session_reconnect_valid.value = 0
        assert await harness.c_receive(len(payload)) == payload
        assert not harness.errors
    finally:
        harness.close()


@cocotb.test()
async def stream_core_rejects_invalid_nonfinal_keep(dut):
    harness = await start_harness(dut)
    try:
        await harness.send_bad_beat()
        await harness.wait_for(lambda: dut.error_sticky.value == 1)
        await harness.pump(2)
        assert harness.errors == [2], harness.errors
        assert dut.s_tx_axis_tready.value == 0
        assert not harness.rtl_frames
    finally:
        harness.close()
