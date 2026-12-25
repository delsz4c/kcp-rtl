import random

import cocotb


def signed_difference(a, b):
    value = (a - b) & 0xFFFFFFFF
    return value - (1 << 32) if value & 0x80000000 else value


@cocotb.test()
async def constants_match_reference(dut):
    dut.a.value = 0
    dut.b.value = 0
    await cocotb.triggers.Timer(1, units="ns")
    assert dut.cmd_push.value.integer == 81
    assert dut.cmd_ack.value.integer == 82
    assert dut.cmd_wask.value.integer == 83
    assert dut.cmd_wins.value.integer == 84
    assert dut.header_bytes.value.integer == 24
    assert dut.default_mss.value.integer == 1376
    assert dut.jumbo_queue_depth.value.integer == 512


@cocotb.test()
async def modular_comparisons_cover_wrap_and_random(dut):
    rng = random.Random(0x4B4350)
    values = [
        0,
        1,
        2,
        0x7FFFFFFE,
        0x7FFFFFFF,
        0x80000000,
        0x80000001,
        0xFFFFFFFD,
        0xFFFFFFFE,
        0xFFFFFFFF,
    ]
    pairs = [(a, b) for a in values for b in values]
    pairs.extend((rng.getrandbits(32), rng.getrandbits(32)) for _ in range(2000))

    for a, b in pairs:
        dut.a.value = a
        dut.b.value = b
        await cocotb.triggers.Timer(1, units="ps")
        expected_lt = signed_difference(a, b) < 0
        assert dut.a_lt_b.value.integer == expected_lt, (hex(a), hex(b))
        assert dut.a_ge_b.value.integer == (not expected_lt), (hex(a), hex(b))
