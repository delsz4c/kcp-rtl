import ctypes
import os
import struct
from pathlib import Path


class State(ctypes.Structure):
    _fields_ = [
        (name, ctypes.c_int32 if name in {"rx_srtt", "rx_rttval", "rx_rto"} else ctypes.c_uint32)
        for name in [
            "state", "snd_una", "snd_nxt", "rcv_nxt", "rmt_wnd", "cwnd",
            "ssthresh", "rx_srtt", "rx_rttval", "rx_rto", "nsnd_buf",
            "nsnd_que", "nrcv_buf", "nrcv_que", "ackcount", "current",
        ]
    ]


OUTPUT = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p)


class Session:
    def __init__(self, library, conv, output):
        self.library = library

        def emit(data, length, _user):
            result = output(ctypes.string_at(data, length))
            return 0 if result is None else int(result)

        self.output_callback = OUTPUT(emit)
        self.handle = library.kcp_ref_create(conv, self.output_callback, None)
        if not self.handle:
            raise MemoryError("ikcp_create failed")

    def close(self):
        if self.handle:
            self.library.kcp_ref_destroy(self.handle)
            self.handle = None

    def configure(self, nodelay=1, interval=10, fast_resend=2, no_cwnd=1, snd_wnd=128, rcv_wnd=128):
        result = self.library.kcp_ref_configure(
            self.handle, nodelay, interval, fast_resend, no_cwnd, snd_wnd, rcv_wnd
        )
        assert result == 0

    def set_mtu(self, mtu):
        result = self.library.kcp_ref_set_mtu(self.handle, mtu)
        assert result == 0

    def set_stream(self, stream=1):
        result = self.library.kcp_ref_set_stream(self.handle, stream)
        assert result == 0

    def send(self, data):
        return self.library.kcp_ref_send(self.handle, data, len(data))

    def recv(self):
        size = self.library.kcp_ref_peeksize(self.handle)
        if size < 0:
            return None
        buffer = ctypes.create_string_buffer(size)
        result = self.library.kcp_ref_recv(self.handle, buffer, size)
        assert result == size
        return buffer.raw

    def input(self, data):
        return self.library.kcp_ref_input(self.handle, data, len(data))

    def update(self, now):
        self.library.kcp_ref_update(self.handle, now & 0xFFFFFFFF)

    def state(self):
        value = State()
        self.library.kcp_ref_get_state(self.handle, ctypes.byref(value))
        return value


def load_library(path=None):
    if path is None:
        filename = "kcp_ref.dll" if os.name == "nt" else "libkcp_ref.so"
        path = Path(__file__).resolve().parents[1] / "build" / "model" / filename
    library = ctypes.CDLL(str(path))
    library.kcp_ref_create.argtypes = [ctypes.c_uint32, OUTPUT, ctypes.c_void_p]
    library.kcp_ref_create.restype = ctypes.c_void_p
    library.kcp_ref_destroy.argtypes = [ctypes.c_void_p]
    library.kcp_ref_send.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
    library.kcp_ref_send.restype = ctypes.c_int
    library.kcp_ref_recv.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int]
    library.kcp_ref_recv.restype = ctypes.c_int
    library.kcp_ref_input.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
    library.kcp_ref_input.restype = ctypes.c_int
    library.kcp_ref_peeksize.argtypes = [ctypes.c_void_p]
    library.kcp_ref_peeksize.restype = ctypes.c_int
    library.kcp_ref_update.argtypes = [ctypes.c_void_p, ctypes.c_uint32]
    library.kcp_ref_set_mtu.argtypes = [ctypes.c_void_p, ctypes.c_int]
    library.kcp_ref_set_mtu.restype = ctypes.c_int
    library.kcp_ref_set_stream.argtypes = [ctypes.c_void_p, ctypes.c_int]
    library.kcp_ref_set_stream.restype = ctypes.c_int
    library.kcp_ref_configure.argtypes = [ctypes.c_void_p] + [ctypes.c_int] * 6
    library.kcp_ref_configure.restype = ctypes.c_int
    library.kcp_ref_get_state.argtypes = [ctypes.c_void_p, ctypes.POINTER(State)]
    return library


def decode_segments(datagram):
    segments = []
    offset = 0
    while len(datagram) - offset >= 24:
        fields = struct.unpack_from("<IBBHIIII", datagram, offset)
        offset += 24
        length = fields[-1]
        payload = datagram[offset:offset + length]
        assert len(payload) == length
        segments.append((*fields, payload))
        offset += length
    assert offset == len(datagram)
    return segments
