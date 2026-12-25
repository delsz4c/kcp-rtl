from collections import Counter
import random
import struct
import unittest

from kcp_reference import decode_segments, load_library, Session


class ReferenceInteropTest(unittest.TestCase):
    def setUp(self):
        self.library = load_library()
        self.queues = {"a": [], "b": []}
        self.datagram_sizes = []
        self.a = Session(self.library, 0x11223344, self.queues["a"].append)
        self.b = Session(self.library, 0x11223344, self.queues["b"].append)
        self.a.configure()
        self.b.configure()

    def tearDown(self):
        self.a.close()
        self.b.close()

    def pump(self, limit=1000):
        for now in range(limit):
            self.a.update(now)
            self.b.update(now)
            for source, destination in [("a", self.b), ("b", self.a)]:
                pending = self.queues[source]
                self.queues[source] = []
                for datagram in pending:
                    self.datagram_sizes.append(len(datagram))
                    for segment in decode_segments(datagram):
                        assert segment[0] == 0x11223344
                        assert segment[1] in {81, 82, 83, 84}
                    self.assertEqual(destination.input(datagram), 0)

    def test_bidirectional_fragmented_messages(self):
        messages_a = [b"hello", bytes(range(256)) * 20, b""]
        messages_b = [b"response" * 100]
        for message in messages_a:
            self.assertEqual(self.a.send(message), len(message))
        for message in messages_b:
            self.assertEqual(self.b.send(message), len(message))
        self.pump()
        self.assertEqual([self.a.recv() for _ in messages_b], messages_b)
        self.assertEqual([self.b.recv() for _ in messages_a], messages_a)
        self.assertEqual(self.a.state().nrcv_que, 0)
        self.assertEqual(self.b.state().nrcv_que, 0)

    def test_bidirectional_loss_duplication_delay_reorder_and_rto(self):
        self.a.set_mtu(256)
        self.b.set_mtu(256)
        self.a.configure(nodelay=0, interval=10, fast_resend=0, no_cwnd=1)
        self.b.configure(nodelay=0, interval=10, fast_resend=0, no_cwnd=1)
        messages_a = [
            bytes((index * 3 + 7) & 0xFF for index in range(1600)),
            b"tail-a" * 40,
        ]
        messages_b = [
            bytes((index * 5 + 11) & 0xFF for index in range(1500)),
            b"reply" * 80,
        ]
        for message in messages_a:
            self.assertEqual(self.a.send(message), len(message))
        for message in messages_b:
            self.assertEqual(self.b.send(message), len(message))

        counts, rto_gaps = self._impaired_pump(limit=500)
        for source in ("a", "b"):
            for event in ("dropped", "duplicated", "delayed", "reordered", "rto_retransmissions"):
                self.assertGreater(counts[f"{source}.{event}"], 0, f"{source}.{event}")
            self.assertGreater(counts[f"{source}.dropped_push"], 0)
            self.assertTrue(any(gap >= 200 for gap in rto_gaps[source]), rto_gaps[source])

        self.assertEqual([self.b.recv() for _ in messages_a], messages_a)
        self.assertEqual([self.a.recv() for _ in messages_b], messages_b)
        self.assertIsNone(self.b.recv())
        self.assertIsNone(self.a.recv())
        for session in (self.a, self.b):
            state = session.state()
            self.assertEqual(state.nsnd_buf, 0)
            self.assertEqual(state.nsnd_que, 0)
            self.assertEqual(state.nrcv_buf, 0)
            self.assertEqual(state.nrcv_que, 0)
            self.assertEqual(self.library.kcp_ref_waitsnd(session.handle), 0)
        print("IMPAIRMENT_COUNTS " + " ".join(
            f"{key}={counts[key]}" for key in sorted(counts)
        ))

    def test_normal_mode_loss_recovery_updates_rtt_rto_and_cwnd(self):
        self.a.set_mtu(256)
        self.b.set_mtu(256)
        self.a.configure(nodelay=0, interval=40, fast_resend=0, no_cwnd=0)
        self.b.configure(nodelay=0, interval=40, fast_resend=0, no_cwnd=0)
        message = bytes((index * 7 + 3) & 0xFF for index in range(232 * 3))
        self.assertEqual(self.a.send(message), len(message))

        first_push_times = {}
        retransmission_gaps = []
        cwnd_after_timeout = []
        cwnd_values = []
        srtt_values = []
        dropped = 0
        initial_window_limited = False
        for now in range(0, 4000, 10):
            self.a.update(now)
            self.b.update(now)
            for source, destination in (("a", self.b), ("b", self.a)):
                pending = self.queues[source][:]
                self.queues[source].clear()
                for datagram in pending:
                    segments = decode_segments(datagram)
                    pushes = [segment for segment in segments if segment[1] == 81]
                    if source == "a" and pushes:
                        if not first_push_times:
                            initial_window_limited = True
                            state = self.a.state()
                            self.assertEqual(state.nsnd_buf, 1)
                            self.assertEqual(state.nsnd_que, 2)
                        for segment in pushes:
                            sn = segment[5]
                            if sn in first_push_times:
                                retransmission_gaps.append(now - first_push_times[sn])
                                cwnd_after_timeout.append(self.a.state().cwnd)
                            else:
                                first_push_times[sn] = now
                        if dropped == 0:
                            dropped += 1
                            continue
                    self.assertEqual(destination.input(datagram), 0)
            state = self.a.state()
            cwnd_values.append(state.cwnd)
            srtt_values.append(state.rx_srtt)

        self.assertTrue(initial_window_limited)
        self.assertEqual(dropped, 1)
        self.assertTrue(retransmission_gaps)
        self.assertGreaterEqual(retransmission_gaps[0], 200)
        self.assertIn(1, cwnd_after_timeout)
        self.assertGreater(max(cwnd_values), 1)
        self.assertTrue(any(rtt > 0 for rtt in srtt_values))
        self.assertEqual(self.b.recv(), message)
        self.assertIsNone(self.b.recv())
        state = self.a.state()
        self.assertEqual(state.state, 0)
        self.assertGreater(state.rx_srtt, 0)
        self.assertGreaterEqual(state.rx_rttval, 0)
        self.assertGreaterEqual(state.rx_rto, 100)
        self.assertGreaterEqual(state.rx_rto, state.rx_srtt)
        self.assertLessEqual(state.rx_rto, 60000)
        self.assertGreaterEqual(state.cwnd, 1)
        self.assertLessEqual(state.cwnd, state.rmt_wnd)
        self.assertGreaterEqual(state.ssthresh, 2)
        self.assertEqual(state.nsnd_buf, 0)
        self.assertEqual(state.nsnd_que, 0)
        self.assertEqual(self.b.state().nrcv_buf, 0)
        self.assertEqual(self.b.state().nrcv_que, 0)
        self.assertEqual(self.library.kcp_ref_waitsnd(self.a.handle), 0)
        print(
            "NORMAL_RECOVERY "
            f"dropped={dropped} rto_retransmissions={len(retransmission_gaps)} "
            f"max_cwnd={max(cwnd_values)} rx_srtt={state.rx_srtt} "
            f"rx_rttval={state.rx_rttval} rx_rto={state.rx_rto} "
            f"final_cwnd={state.cwnd} ssthresh={state.ssthresh}"
        )

    def test_invalid_input_and_api_boundaries(self):
        self.assertEqual(self.library.kcp_ref_peeksize(self.a.handle), -1)
        self.assertEqual(self.library.kcp_ref_recv(self.a.handle, None, 0), -1)
        self.assertEqual(self.library.kcp_ref_send(self.a.handle, None, -1), -1)
        for size in (0, 1, 23):
            with self.subTest(short_input=size):
                self.assertEqual(self.a.input(bytes(size)), -1)
        wrong_conv = self._datagram(conv=0x11223345, command=82)
        self.assertEqual(self.a.input(wrong_conv), -1)
        bad_command = self._datagram(command=0xFF)
        self.assertEqual(self.a.input(bad_command), -3)
        bad_length = self._datagram(command=81, declared_length=1)
        self.assertEqual(self.a.input(bad_length), -2)
        for mtu in (-1, 0, 23, 24, 49):
            with self.subTest(invalid_mtu=mtu):
                self.assertEqual(self.library.kcp_ref_set_mtu(self.a.handle, mtu), -1)

        self.assertEqual(self.library.kcp_ref_set_mtu(self.a.handle, 50), 0)
        self.assertEqual(self.library.kcp_ref_set_mtu(self.b.handle, 50), 0)
        mss = 50 - 24
        largest_message = b"a" * (mss * 127)
        oversized_message = b"b" * (mss * 128)
        self.assertEqual(self.a.send(largest_message), len(largest_message))
        self.assertEqual(self.b.send(oversized_message), -2)

    def test_jumbo_mtu_bidirectional_messages(self):
        self.a.set_mtu(9000)
        self.b.set_mtu(9000)
        message_a = bytes(range(256)) * 35 + bytes(range(16))
        message_b = message_a + b"x"
        self.assertEqual(len(message_a), 8976)
        self.assertEqual(self.a.send(message_a), len(message_a))
        self.assertEqual(self.b.send(message_b), len(message_b))
        self.pump()
        self.assertEqual(self.b.recv(), message_a)
        self.assertEqual(self.a.recv(), message_b)
        self.assertIn(9000, self.datagram_sizes)
        self.assertLessEqual(max(self.datagram_sizes), 9000)

    def test_stream_mode_preserves_bytes_without_send_boundaries(self):
        self.a.set_mtu(104)
        self.b.set_mtu(104)
        self.a.set_stream()
        self.b.set_stream()
        chunks = [bytes(range(30)), bytes(range(40)), bytes(range(80))]
        for chunk in chunks:
            self.assertEqual(self.a.send(chunk), len(chunk))
        self.pump()
        received = [self.b.recv(), self.b.recv()]
        self.assertEqual(b"".join(received), b"".join(chunks))
        self.assertNotEqual(received, chunks)
        self.assertTrue(all(len(chunk) <= 80 for chunk in received))

    def test_header_layout(self):
        datagram = decode_segments(self._first_datagram(b"x"))[0]
        self.assertEqual(datagram[1], 81)
        self.assertEqual(datagram[2], 0)
        self.assertEqual(datagram[6], 0)
        self.assertEqual(datagram[7], 1)
        self.assertEqual(datagram[8], b"x")

    def _impaired_pump(self, limit):
        rng = random.Random(0x4B4350)
        counts = Counter()
        scheduled = []
        first_push_dropped = {"a": False, "b": False}
        duplicate_forced = {"a": False, "b": False}
        capture_order = {"a": 0, "b": 0}
        max_delivered_order = {"a": -1, "b": -1}
        first_push_times = {"a": {}, "b": {}}
        rto_gaps = {"a": [], "b": []}

        for tick in range(limit):
            now = tick * 10
            due = [item for item in scheduled if item[0] <= now]
            scheduled = [item for item in scheduled if item[0] > now]
            rng.shuffle(due)
            for _delivery_time, source, order, datagram in due:
                if order < max_delivered_order[source]:
                    counts[f"{source}.reordered"] += 1
                max_delivered_order[source] = max(max_delivered_order[source], order)
                destination = self.b if source == "a" else self.a
                self.assertEqual(destination.input(datagram), 0)

            self.a.update(now)
            self.b.update(now)
            for source in ("a", "b"):
                pending = self.queues[source][:]
                self.queues[source].clear()
                for datagram in pending:
                    self.assertLessEqual(len(datagram), 256)
                    segments = decode_segments(datagram)
                    for segment in segments:
                        self.assertEqual(segment[0], 0x11223344)
                        self.assertIn(segment[1], {81, 82, 83, 84})
                    pushes = [segment for segment in segments if segment[1] == 81]
                    counts[f"{source}.emitted"] += 1
                    for segment in pushes:
                        sn = segment[5]
                        if sn in first_push_times[source]:
                            counts[f"{source}.rto_retransmissions"] += 1
                            rto_gaps[source].append(now - first_push_times[source][sn])
                        else:
                            first_push_times[source][sn] = now

                    order = capture_order[source]
                    capture_order[source] += 1
                    if pushes and not first_push_dropped[source]:
                        first_push_dropped[source] = True
                        counts[f"{source}.dropped"] += 1
                        counts[f"{source}.dropped_push"] += len(pushes)
                        continue

                    delay = rng.choice((0, 0, 10, 20, 30, 40))
                    force_duplicate = pushes and not duplicate_forced[source]
                    if force_duplicate:
                        delay = 90
                    if delay > 0:
                        counts[f"{source}.delayed"] += 1
                    scheduled.append((now + delay, source, order, datagram))

                    if force_duplicate or rng.random() < 0.2:
                        duplicate_forced[source] = True
                        counts[f"{source}.duplicated"] += 1
                        scheduled.append((
                            now + delay + rng.choice((10, 20, 30)),
                            source, order, datagram,
                        ))
        return counts, rto_gaps

    @staticmethod
    def _datagram(conv=0x11223344, command=82, payload=b"", declared_length=None):
        if declared_length is None:
            declared_length = len(payload)
        header = struct.pack(
            "<IBBHIIII", conv, command, 0, 128, 0, 0, 0, declared_length
        )
        return header + payload

    def _first_datagram(self, payload):
        self.assertEqual(self.a.send(payload), len(payload))
        for now in range(20):
            self.a.update(now)
            if self.queues["a"]:
                datagram = self.queues["a"].pop(0)
                self.queues["a"].clear()
                return datagram
        self.fail("no datagram emitted")


if __name__ == "__main__":
    unittest.main()
