import struct

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge


CONV = 0x11223344
MSS = 16


class TxHarness:
    def __init__(self, dut):
        self.dut = dut
        self.memory = {}
        self.frames = []
        self.current_frame = None
        self.frame_start = 0
        self.frame_user = 0
        self.cycle = 0
        self.errors = []
        self.request_starts = []
        self.done_transfers = 0
        self.tasks = []

    async def reset(self):
        dut = self.dut
        dut.cfg_conv.value = CONV
        dut.cfg_snd_wnd.value = 128
        dut.cfg_nocwnd.value = 1
        dut.cfg_stream.value = 0
        dut.cfg_nodelay.value = 0
        dut.cfg_fastresend.value = 1000
        dut.cfg_fastlimit.value = 0
        dut.cfg_dead_link.value = 10
        dut.cfg_interval_ms.value = 100
        dut.cfg_min_rto_ms.value = 10
        dut.cfg_keepalive_interval_ms.value = 0
        dut.cfg_keepalive_timeout_ms.value = 0
        dut.current_ms.value = 0
        dut.session_resume.value = 0
        dut.session_flush.value = 0
        dut.rx_nxt.value = 7
        dut.rx_wnd.value = 128
        dut.s_msg_valid.value = 0
        dut.s_msg_length.value = 0
        dut.s_axis_tdata.value = 0
        dut.s_axis_tkeep.value = 0
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tlast.value = 0
        dut.s_input_valid.value = 0
        dut.s_input_cmd.value = 82
        dut.s_input_ts.value = 0
        dut.s_input_sn.value = 0
        dut.s_input_una.value = 0
        dut.s_input_wnd.value = 128
        dut.s_packet_done.value = 0
        dut.s_ack_valid.value = 0
        dut.s_ack_sn.value = 0
        dut.s_ack_ts.value = 0
        dut.s_ack_pending.value = 0
        dut.m_udp_axis_tready.value = 1
        dut.s_mem_read_data.value = 0
        dut.rst.value = 1
        self.memory.clear()
        self.frames.clear()
        self.current_frame = None
        self.errors.clear()
        self.request_starts.clear()
        self.done_transfers = 0
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)
        dut.rst.value = 0
        await FallingEdge(dut.clk)

    def start(self):
        self.tasks.append(cocotb.start_soon(self._memory()))
        self.tasks.append(cocotb.start_soon(self._monitor()))

    def close(self):
        for task in self.tasks:
            task.cancel()
        self.tasks.clear()

    async def _memory(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            if dut.m_payload_write.value:
                slot = dut.m_payload_slot.value.integer
                offset = dut.m_payload_offset.value.integer
                keep = dut.m_payload_keep.value.integer
                data = dut.m_payload_data.value.integer.to_bytes(8, "little")
                payload = self.memory.setdefault(slot, bytearray(MSS))
                payload[offset:offset + keep.bit_count()] = data[:keep.bit_count()]
            read_data = None
            if dut.m_mem_read_valid.value:
                slot = dut.m_mem_read_slot.value.integer
                offset = dut.m_mem_read_offset.value.integer
                count = dut.m_mem_read_bytes.value.integer
                read_data = bytes(self.memory[slot][offset:offset + count])
                assert len(read_data) == count
            await FallingEdge(dut.clk)
            if read_data is not None:
                dut.s_mem_read_data.value = int.from_bytes(read_data.ljust(8, b"\0"), "little")

    async def _monitor(self):
        while True:
            await RisingEdge(self.dut.clk)
            dut = self.dut
            self.cycle += 1
            if dut.error_valid.value:
                self.errors.append(dut.error_code.value.integer)
            if dut.dbg_done_transfer.value:
                self.done_transfers += 1
            if dut.dbg_request_start.value:
                self.request_starts.append((
                    dut.dbg_active_sn.value.integer,
                    dut.dbg_req_sn.value.integer,
                    dut.current_ms.value.integer,
                    self.cycle,
                ))
            if dut.m_udp_axis_tvalid.value and dut.m_udp_axis_tready.value:
                keep = dut.m_udp_axis_tkeep.value.integer
                data = dut.m_udp_axis_tdata.value.integer.to_bytes(8, "little")
                if self.current_frame is None:
                    self.current_frame = bytearray()
                    self.frame_start = self.cycle
                    self.frame_user = 0
                self.current_frame.extend(data[:keep.bit_count()])
                self.frame_user |= dut.m_udp_axis_tuser.value.integer
                if dut.m_udp_axis_tlast.value:
                    self.frames.append({
                        "data": bytes(self.current_frame),
                        "start": self.frame_start,
                        "end": self.cycle,
                        "user": self.frame_user,
                    })
                    self.current_frame = None

    async def wait_until(self, predicate, limit=1000):
        for _ in range(limit):
            await RisingEdge(self.dut.clk)
            if predicate():
                await FallingEdge(self.dut.clk)
                return
        raise TimeoutError(
            f"TX condition timeout frames={len(self.frames)} "
            f"starts={self.request_starts} "
            f"active={self.dut.dbg_active_valid.value.integer}/{self.dut.dbg_active_sn.value.integer} "
            f"queued={self.dut.dbg_req_valid.value.integer}/{self.dut.dbg_req_sn.value.integer}"
        )

    async def wait_frames(self, count, limit=2000):
        await self.wait_until(lambda: len(self.frames) >= count, limit)

    async def descriptor(self, length):
        dut = self.dut
        await FallingEdge(dut.clk)
        dut.s_msg_length.value = length
        dut.s_msg_valid.value = 1
        while True:
            await RisingEdge(dut.clk)
            if dut.s_msg_ready.value:
                break
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.s_msg_valid.value = 0

    async def beat(self, data, keep=None, last=False):
        dut = self.dut
        if keep is None:
            keep = (1 << len(data)) - 1
        await FallingEdge(dut.clk)
        dut.s_axis_tdata.value = int.from_bytes(data.ljust(8, b"\0"), "little")
        dut.s_axis_tkeep.value = keep
        dut.s_axis_tlast.value = last
        dut.s_axis_tvalid.value = 1
        while True:
            await RisingEdge(dut.clk)
            if dut.s_axis_tready.value:
                break
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tlast.value = 0
        dut.s_axis_tkeep.value = 0

    async def send_message(self, payload):
        await self.descriptor(len(payload))
        for offset in range(0, len(payload), 8):
            chunk = payload[offset:offset + 8]
            await self.beat(chunk, last=offset + len(chunk) == len(payload))

    async def send_input(self, sn, ts, una=0, cmd=82):
        dut = self.dut
        await FallingEdge(dut.clk)
        dut.s_input_cmd.value = cmd
        dut.s_input_sn.value = sn
        dut.s_input_ts.value = ts
        dut.s_input_una.value = una
        dut.s_input_wnd.value = 128
        dut.s_input_valid.value = 1
        while True:
            await RisingEdge(dut.clk)
            if dut.s_input_ready.value:
                break
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.s_input_valid.value = 0

    async def packet_done(self):
        dut = self.dut
        await FallingEdge(dut.clk)
        dut.s_packet_done.value = 1
        while True:
            await RisingEdge(dut.clk)
            if dut.s_packet_ready.value:
                break
            await FallingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.s_packet_done.value = 0

    def udp_signature(self):
        dut = self.dut
        return (
            dut.m_udp_axis_tdata.value.integer,
            dut.m_udp_axis_tkeep.value.integer,
            dut.m_udp_axis_tvalid.value.integer,
            dut.m_udp_axis_tlast.value.integer,
            dut.m_udp_axis_tuser.value.integer,
        )


def decode_data_frame(frame):
    assert len(frame["data"]) >= 24
    assert frame["user"] == 0
    header = struct.unpack_from("<IBBHIIII", frame["data"])
    conv, cmd, frg, wnd, ts, sn, una, length = header
    assert conv == CONV
    assert cmd == 81
    assert frg == 0
    assert wnd == 128
    assert una == 7
    assert length == len(frame["data"]) - 24
    return header, frame["data"][24:]


@cocotb.test()
async def tx_core_stream_errors_are_session_fatal(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        cases = ("early_last", "missing_last", "bad_keep")
        for case in cases:
            await harness.reset()
            if case == "early_last":
                await harness.descriptor(10)
                await harness.beat(b"abcdefgh", last=True)
            elif case == "missing_last":
                await harness.descriptor(8)
                await harness.beat(b"abcdefgh", last=False)
            else:
                await harness.descriptor(8)
                await harness.beat(b"abcd", keep=0x0F, last=True)

            await RisingEdge(dut.clk)
            await FallingEdge(dut.clk)
            assert dut.error_sticky.value.integer == 1
            assert dut.dbg_message_error_sticky.value.integer == 1
            assert dut.dbg_window_error_sticky.value.integer == 1
            assert dut.s_msg_ready.value.integer == 0
            assert dut.s_axis_tready.value.integer == 0
            assert dut.dbg_slot0_ready.value.integer == 0
            assert dut.dbg_slot0_xmit.value.integer == 0
            assert dut.snd_nxt.value.integer == 1
            assert harness.errors == [2]

            await FallingEdge(dut.clk)
            dut.s_msg_valid.value = 1
            dut.s_msg_length.value = 1
            for _ in range(4):
                await RisingEdge(dut.clk)
                assert dut.s_msg_ready.value.integer == 0
            await FallingEdge(dut.clk)
            dut.s_msg_valid.value = 0
            for _ in range(20):
                await RisingEdge(dut.clk)
            assert harness.frames == []

            await harness.reset()
            assert dut.error_sticky.value.integer == 0
            await harness.send_message(b"ok")
            await harness.wait_frames(1)
            _, payload = decode_data_frame(harness.frames[0])
            assert payload == b"ok"
    finally:
        harness.close()


@cocotb.test()
async def tx_core_fatal_cancels_queued_request(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_udp_axis_tready.value = 0
        await harness.send_message(b"active!")
        await harness.send_message(b"queued!")
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 0 and
            dut.dbg_req_valid.value.integer == 1 and
            dut.dbg_req_sn.value.integer == 1
        ))
        await harness.descriptor(8)
        await harness.beat(b"bad-data", last=False)
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.error_sticky.value.integer == 1
        assert dut.dbg_req_valid.value.integer == 0
        assert dut.dbg_active_valid.value.integer == 1
        assert dut.dbg_slot1_xmit.value.integer == 0

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_frames(1)
        for _ in range(20):
            await RisingEdge(dut.clk)
        assert len(harness.frames) == 1
        _, payload = decode_data_frame(harness.frames[0])
        assert payload == b"active!"
        assert dut.dbg_slot1_xmit.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_backpressure_does_not_advance_retransmit_clock(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_udp_axis_tready.value = 0
        dut.cfg_dead_link.value = 1
        dut.current_ms.value = 100
        await harness.send_message(b"abcdefgh")
        await harness.wait_until(lambda: dut.m_udp_axis_tvalid.value.integer == 1)
        assert dut.dbg_active_sn.value.integer == 0
        assert dut.dbg_slot0_xmit.value.integer == 0
        assert dut.stat_timeout_count.value.integer == 0
        assert dut.dead_link.value.integer == 0

        signature = harness.udp_signature()
        dut.current_ms.value = 1000
        for _ in range(30):
            await RisingEdge(dut.clk)
            assert harness.udp_signature() == signature
            assert dut.dbg_slot0_xmit.value.integer == 0
            assert dut.stat_timeout_count.value.integer == 0
            assert dut.dead_link.value.integer == 0

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        dut.current_ms.value = 1100
        await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        assert dut.dbg_slot0_xmit.value.integer == 1
        assert dut.dbg_slot0_ts.value.integer == 1000
        assert dut.dbg_slot0_resendts.value.integer == 1225
        assert dut.dbg_data_beat_index.value.integer == 1
        assert dut.dead_link.value.integer == 1

        second_beat = harness.udp_signature()
        assert (second_beat[0] & 0xFFFFFFFF) == 1000
        for _ in range(5):
            await RisingEdge(dut.clk)
            assert harness.udp_signature() == second_beat
        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_frames(1)
        header, payload = decode_data_frame(harness.frames[0])
        assert header[4] == 1000
        assert payload == b"abcdefgh"
        assert harness.request_starts[0][:3] == (0, 0, 1000)
        assert dut.stat_timeout_count.value.integer == 0
        assert dut.dead_link.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def tx_core_retransmission_start_uses_active_reason(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.cfg_dead_link.value = 2
        dut.current_ms.value = 100
        await harness.send_message(b"first!!!")
        await harness.wait_frames(1)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        assert dut.dbg_slot0_xmit.value.integer == 1

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        dut.current_ms.value = 400
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 0 and
            dut.dbg_active_reason.value.integer == 1 and
            dut.m_udp_axis_tvalid.value.integer == 1
        ))
        assert dut.dbg_slot0_xmit.value.integer == 1
        assert dut.stat_timeout_count.value.integer == 0
        assert dut.dead_link.value.integer == 0

        await harness.send_message(b"next!!!")
        await harness.wait_until(lambda: (
            dut.dbg_req_valid.value.integer == 1 and
            dut.dbg_req_sn.value.integer == 1 and
            dut.dbg_req_reason.value.integer == 0
        ))
        for _ in range(10):
            await RisingEdge(dut.clk)
            assert dut.stat_timeout_count.value.integer == 0
            assert dut.dbg_slot0_xmit.value.integer == 1

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_frames(3)
        header, payload = decode_data_frame(harness.frames[1])
        assert header[4] == 400
        assert header[5] == 0
        assert payload == b"first!!!"
        assert dut.dbg_slot0_xmit.value.integer == 2
        assert dut.dbg_slot0_resendts.value.integer == 800, dut.dbg_slot0_resendts.value.integer
        assert dut.stat_timeout_count.value.integer == 1
        assert dut.dead_link.value.integer == 1
        assert [event[0] for event in harness.request_starts] == [0, 0, 1]
    finally:
        harness.close()


@cocotb.test()
async def tx_core_fastack_candidate_is_legal_and_conservative(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.current_ms.value = 100
        await harness.send_message(b"one")
        await harness.wait_frames(1)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        dut.current_ms.value = 200
        await harness.send_input(sn=20, ts=150)
        await harness.packet_done()
        for _ in range(25):
            await RisingEdge(dut.clk)
        assert dut.dbg_slot0_fastack.value.integer == 0
        assert dut.stat_fast_count.value.integer == 0

        await harness.reset()
        dut.current_ms.value = 100
        for payload in (b"zero", b"one!", b"two!"):
            await harness.send_message(payload)
        await harness.wait_frames(3)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        dut.current_ms.value = 200
        await harness.send_input(sn=1, ts=150)
        await harness.send_input(sn=2, ts=140)
        assert dut.dbg_fast_candidate.value.integer == 1
        assert dut.dbg_fast_maxack.value.integer == 1
        await harness.packet_done()
        for _ in range(10):
            await RisingEdge(dut.clk)
        assert dut.dbg_slot0_fastack.value.integer == 1, (
            dut.dbg_window_state.value.integer,
            dut.dbg_fast_candidate.value.integer,
            dut.dbg_fast_maxack.value.integer,
            dut.snd_una.value.integer,
            dut.snd_nxt.value.integer,
            dut.dbg_slot0_valid.value.integer,
            dut.dbg_slot0_ts.value.integer,
        )
        assert dut.dbg_slot1_fastack.value.integer == 0
        assert dut.dbg_slot2_fastack.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_prefetches_and_tracks_active_and_queued_acks(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_udp_axis_tready.value = 0
        dut.current_ms.value = 100
        payloads = [b"A" * 8, b"", b"C" * 8, b""]
        for payload in payloads:
            await harness.send_message(payload)
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 0 and
            dut.dbg_req_valid.value.integer == 1 and
            dut.dbg_req_sn.value.integer == 1
        ))
        assert dut.dbg_slot0_busy.value.integer == 1
        assert dut.dbg_slot1_busy.value.integer == 1

        await harness.send_input(sn=1, ts=100)
        await harness.wait_until(lambda: dut.dbg_slot1_acked.value.integer == 1)
        assert dut.dbg_slot1_valid.value.integer == 1
        await harness.send_input(sn=0, ts=100)
        await harness.wait_until(lambda: dut.dbg_slot0_acked.value.integer == 1)
        assert dut.dbg_slot0_valid.value.integer == 1
        assert dut.dbg_slot0_valid.value.integer == 1

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_frames(3)
        for _ in range(10):
            await RisingEdge(dut.clk)

        assert len(harness.frames) == 3
        expected_sns = [0, 2, 3]
        for frame, expected_sn in zip(harness.frames, expected_sns):
            header, payload = decode_data_frame(frame)
            assert header[5] == expected_sn
            assert payload == payloads[expected_sn]
        assert [event[0] for event in harness.request_starts] == expected_sns
        assert harness.request_starts[0][1] == 1
        assert harness.done_transfers >= 2
        gaps = [later["start"] - earlier["end"] - 1
                for earlier, later in zip(harness.frames, harness.frames[1:])]
        dut._log.info("TX_PREFETCH gaps=%s done_transfers=%d", gaps, harness.done_transfers)
        assert gaps[0] <= 2 and all(gap <= 1 for gap in gaps[1:]), gaps
        assert dut.dbg_slot0_valid.value.integer == 0
        assert dut.dbg_slot1_valid.value.integer == 0
        assert dut.snd_una.value.integer == 2
    finally:
        harness.close()


@cocotb.test()
async def tx_core_allocation_and_request_start_update_both_slots(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.current_ms.value = 100
        payloads = [b"", b"A" * 8, b"B" * 16]
        for payload in payloads:
            await harness.send_message(payload)
        await harness.wait_frames(3)
        for _ in range(30):
            await RisingEdge(dut.clk)

        assert len(harness.frames) == 3, (
            [(len(frame["data"]), frame["data"][12:16].hex()) for frame in harness.frames],
            harness.request_starts,
            dut.dbg_slot0_xmit.value.integer,
            dut.dbg_slot1_xmit.value.integer,
        )
        for index, (frame, expected_payload) in enumerate(zip(harness.frames, payloads)):
            header, payload = decode_data_frame(frame)
            assert header[5] == index
            assert payload == expected_payload
        assert [event[0] for event in harness.request_starts] == [0, 1, 2]
        assert dut.dbg_slot0_xmit.value.integer == 1
        assert dut.dbg_slot1_xmit.value.integer == 1
        assert dut.stat_timeout_count.value.integer == 0
        assert dut.stat_fast_count.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_fatal_blocks_abort_cycle_request_handshake(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.m_udp_axis_tready.value = 0
        await harness.send_message(b"active!")
        await harness.send_message(b"queued!")
        await harness.wait_until(lambda: (
            dut.dbg_active_valid.value.integer == 1 and
            dut.dbg_active_sn.value.integer == 0 and
            dut.dbg_req_valid.value.integer == 1 and
            dut.dbg_req_sn.value.integer == 1
        ))
        await harness.descriptor(8)
        await FallingEdge(dut.clk)
        dut.s_axis_tdata.value = int.from_bytes(b"bad-data", "little")
        dut.s_axis_tkeep.value = 0xFF
        dut.s_axis_tlast.value = 0
        dut.s_axis_tvalid.value = 1
        while not dut.s_axis_tready.value:
            await FallingEdge(dut.clk)
        await RisingEdge(dut.clk)
        assert dut.dbg_req_transfer.value.integer == 0
        await FallingEdge(dut.clk)
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tkeep.value = 0
        assert dut.error_sticky.value.integer == 1
        assert dut.dbg_req_valid.value.integer == 0
        dut.m_udp_axis_tready.value = 1

        await harness.wait_frames(1)
        for _ in range(20):
            await RisingEdge(dut.clk)
        assert len(harness.frames) == 1
        _, payload = decode_data_frame(harness.frames[0])
        assert payload == b"active!"
        assert dut.dbg_slot1_xmit.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_fast_retransmit_clears_fastack_during_fast_scan(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.cfg_fastresend.value = 1
        dut.current_ms.value = 100
        for payload in (b"zero", b"one!", b"two!"):
            await harness.send_message(payload)
        await harness.wait_frames(3)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        dut.current_ms.value = 200
        await harness.send_input(sn=1, ts=150)
        await harness.packet_done()
        await harness.wait_frames(4)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        assert dut.stat_fast_count.value.integer == 1
        assert dut.dbg_slot0_fastack.value.integer == 0
        for _ in range(30):
            await RisingEdge(dut.clk)
        assert len(harness.frames) == 4
        assert dut.stat_fast_count.value.integer == 1
        assert dut.stat_timeout_count.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_window_credit_reload_preserves_exact_capacity(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.current_ms.value = 100
        dut.cfg_snd_wnd.value = 3
        await harness.send_message(b"zero")
        await harness.send_message(b"one!")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)
        assert dut.dut.window.inflight_count.value.integer == 2

        await harness.descriptor(4)
        dut.cfg_snd_wnd.value = 1
        for _ in range(5):
            await RisingEdge(dut.clk)
            assert dut.snd_nxt.value.integer == 2
            assert dut.snd_una.value.integer == 0
            assert len(harness.frames) == 2

        await harness.send_input(sn=0, ts=100, una=1)
        await harness.packet_done()
        assert dut.dut.window.inflight_count.value.integer == 1
        for _ in range(5):
            await RisingEdge(dut.clk)
            assert dut.snd_nxt.value.integer == 2
            assert dut.snd_una.value.integer == 1
            assert len(harness.frames) == 2

        await harness.send_input(sn=1, ts=100, una=2)
        await harness.packet_done()
        await harness.beat(b"two!", last=True)
        await harness.wait_frames(3)
        header, payload = decode_data_frame(harness.frames[2])
        assert header[5] == 2
        assert payload == b"two!"
        assert dut.snd_nxt.value.integer == 3
        assert dut.snd_una.value.integer == 2
        assert dut.dut.window.inflight_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def tx_core_delayed_reload_accounts_for_una(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.current_ms.value = 100
        dut.cfg_snd_wnd.value = 2
        await harness.send_message(b"zero")
        await harness.send_message(b"one!")
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.dbg_active_valid.value.integer == 0)

        await harness.descriptor(4)
        dut.cfg_snd_wnd.value = 1
        await harness.send_input(sn=0, ts=100, una=1)
        await harness.send_input(sn=1, ts=100, una=2)
        await harness.packet_done()
        await harness.beat(b"two!", last=True)
        await harness.wait_frames(3)
        header, payload = decode_data_frame(harness.frames[2])
        assert header[5] == 2
        assert payload == b"two!"
        assert dut.snd_nxt.value.integer == 3
        assert dut.snd_una.value.integer == 2
        assert dut.dut.window.inflight_count.value.integer == 1
    finally:
        harness.close()


@cocotb.test()
async def tx_core_keepalive_uses_wask_and_reports_idle_timeout(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        await FallingEdge(dut.clk)
        dut.current_ms.value = 100
        dut.cfg_keepalive_interval_ms.value = 10
        dut.cfg_keepalive_timeout_ms.value = 35
        for _ in range(2):
            await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.current_ms.value = 110

        await harness.wait_frames(1)
        frame = harness.frames[0]
        assert frame["user"] == 0
        assert len(frame["data"]) == 24
        header = struct.unpack("<IBBHIIII", frame["data"])
        assert header[0] == CONV and header[1] == 83
        assert header[2] == 0 and header[3] == 128
        assert header[6] == 7 and header[7] == 0
        assert dut.stat_keepalive_count.value.integer == 1
        assert dut.peer_seen.value.integer == 0
        assert dut.last_rx_ms.value.integer == 100
        assert dut.dead_link.value.integer == 0

        await FallingEdge(dut.clk)
        dut.current_ms.value = 112
        await harness.send_input(sn=0, ts=110, cmd=84)
        await harness.wait_until(lambda: dut.last_rx_ms.value.integer == 112)
        assert dut.peer_seen.value.integer == 1
        assert dut.keepalive_dead_link.value.integer == 0

        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 0
        dut.current_ms.value = 122
        await harness.wait_until(lambda: dut.stat_keepalive_count.value.integer == 2)
        signature = harness.udp_signature()
        for _ in range(4):
            await RisingEdge(dut.clk)
            assert harness.udp_signature() == signature
        assert len(harness.frames) == 1
        await FallingEdge(dut.clk)
        dut.m_udp_axis_tready.value = 1
        await harness.wait_frames(2)
        assert struct.unpack_from("<IBBH", harness.frames[1]["data"])[1] == 83

        await FallingEdge(dut.clk)
        dut.current_ms.value = 147
        await harness.wait_until(lambda: dut.keepalive_dead_link.value.integer == 1)
        assert dut.dead_link.value.integer == 1

        await FallingEdge(dut.clk)
        dut.current_ms.value = 150
        await harness.send_input(sn=0, ts=147, cmd=84)
        await harness.wait_until(lambda: dut.last_rx_ms.value.integer == 150)
        assert dut.keepalive_dead_link.value.integer == 1
        assert dut.dead_link.value.integer == 1

        await harness.reset()
        assert dut.peer_seen.value.integer == 0
        assert dut.last_rx_ms.value.integer == 0
        assert dut.keepalive_dead_link.value.integer == 0
        assert dut.stat_keepalive_count.value.integer == 0
        assert dut.dead_link.value.integer == 0
    finally:
        dut.m_udp_axis_tready.value = 1
        harness.close()


@cocotb.test()
async def tx_core_keepalive_disabled_is_silent(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.current_ms.value = 1000
        dut.cfg_keepalive_timeout_ms.value = 10
        for _ in range(30):
            await RisingEdge(dut.clk)
        assert len(harness.frames) == 0
        assert dut.stat_keepalive_count.value.integer == 0
        assert dut.peer_seen.value.integer == 0
        assert dut.keepalive_dead_link.value.integer == 0
        assert dut.dead_link.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_keepalive_handles_time_wrap(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        await FallingEdge(dut.clk)
        dut.current_ms.value = 0xFFFFFFFC
        dut.cfg_keepalive_interval_ms.value = 8
        dut.cfg_keepalive_timeout_ms.value = 20
        for _ in range(2):
            await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.current_ms.value = 4
        await harness.wait_frames(1)
        assert dut.stat_keepalive_count.value.integer == 1
        assert dut.last_rx_ms.value.integer == 0xFFFFFFFC

        await FallingEdge(dut.clk)
        dut.current_ms.value = 6
        await harness.send_input(sn=0, ts=4, cmd=84)
        await harness.wait_until(lambda: dut.last_rx_ms.value.integer == 6)

        await FallingEdge(dut.clk)
        dut.current_ms.value = 25
        await harness.wait_frames(2)
        assert dut.keepalive_dead_link.value.integer == 0
        await FallingEdge(dut.clk)
        dut.current_ms.value = 26
        await harness.wait_until(lambda: dut.keepalive_dead_link.value.integer == 1)
    finally:
        harness.close()


async def resume_tx_core(dut):
    for _ in range(1000):
        if dut.reconnect_ready.value:
            break
        await RisingEdge(dut.clk)
    else:
        raise TimeoutError("TX core did not reach reconnect boundary")
    await FallingEdge(dut.clk)
    dut.session_resume.value = 1
    await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.session_resume.value = 0


@cocotb.test()
async def tx_core_resume_replays_unacked_payload_and_resets_retries(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        dut.cfg_dead_link.value = 2
        payloads = (b"old-zero", b"old-one!")
        for payload in payloads:
            await harness.send_message(payload)
        await harness.wait_frames(2)
        await harness.wait_until(lambda: dut.reconnect_ready.value.integer == 1)
        assert dut.snd_una.value.integer == 0
        assert dut.snd_nxt.value.integer == 2
        assert dut.dead_link.value.integer == 0

        await FallingEdge(dut.clk)
        dut.current_ms.value = 1000
        await harness.wait_frames(4)
        await harness.wait_until(lambda: dut.dead_link.value.integer == 1)
        assert dut.stat_timeout_count.value.integer == 2

        await resume_tx_core(dut)
        assert dut.dead_link.value.integer == 0
        assert dut.snd_una.value.integer == 0
        assert dut.snd_nxt.value.integer == 2
        await harness.wait_frames(6)
        await harness.wait_until(lambda: dut.reconnect_ready.value.integer == 1)

        for index, payload in enumerate(payloads):
            header, actual = decode_data_frame(harness.frames[4 + index])
            assert header[5] == index
            assert actual == payload
        assert dut.dbg_slot0_xmit.value.integer == 1
        assert dut.dbg_slot1_xmit.value.integer == 1
        assert dut.stat_timeout_count.value.integer == 2
        assert dut.stat_fast_count.value.integer == 0
        assert dut.dead_link.value.integer == 0

        await harness.send_input(sn=0, ts=1000)
        await harness.packet_done()
        await harness.send_input(sn=1, ts=1000, una=2)
        await harness.packet_done()
        await harness.wait_until(lambda: dut.snd_una.value.integer == 2)
        assert dut.snd_nxt.value.integer == 2
        assert dut.dead_link.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_resume_clears_keepalive_timeout_without_losing_history(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        await FallingEdge(dut.clk)
        dut.cfg_keepalive_interval_ms.value = 5
        dut.cfg_keepalive_timeout_ms.value = 10
        for _ in range(2):
            await RisingEdge(dut.clk)
        await FallingEdge(dut.clk)
        dut.current_ms.value = 10
        await harness.wait_until(lambda: dut.keepalive_dead_link.value.integer == 1)
        await harness.wait_until(lambda: dut.reconnect_ready.value.integer == 1)
        count = dut.stat_keepalive_count.value.integer
        assert count == 1

        await resume_tx_core(dut)
        assert dut.keepalive_dead_link.value.integer == 0
        assert dut.dead_link.value.integer == 0
        assert dut.stat_keepalive_count.value.integer == count
        assert dut.last_rx_ms.value.integer == 10
        assert dut.peer_seen.value.integer == 0
    finally:
        harness.close()


@cocotb.test()
async def tx_core_resume_scan_ignores_already_acked_tail(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    harness = TxHarness(dut)
    await harness.reset()
    harness.start()
    try:
        for payload in (b"hole-zero", b"hole-one!", b"hole-two!"):
            await harness.send_message(payload)
        await harness.wait_frames(3)
        await harness.wait_until(lambda: dut.reconnect_ready.value.integer == 1)

        await harness.send_input(sn=2, ts=0)
        await harness.packet_done()
        await harness.wait_until(lambda: dut.reconnect_ready.value.integer == 1)
        assert dut.dut.window.slot_valid[2].value.integer == 0
        assert dut.snd_una.value.integer == 0
        assert dut.snd_nxt.value.integer == 3

        await resume_tx_core(dut)
        await harness.wait_frames(5)
        await harness.wait_until(lambda: dut.reconnect_ready.value.integer == 1)
        for index in range(2):
            header, payload = decode_data_frame(harness.frames[3 + index])
            assert header[5] == index
            assert payload == (b"hole-zero" if index == 0 else b"hole-one!")
        assert dut.snd_una.value.integer == 0
        assert dut.snd_nxt.value.integer == 3
    finally:
        harness.close()
