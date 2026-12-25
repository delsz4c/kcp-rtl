# KCP RTL Protocol Stack Usage Guide — 0.2.0rc1

[简体中文](USAGE.md) | **English**

This package provides the single-session `rtl/kcp_session.sv` and multi-session `rtl/kcp_stack.sv`. The cores process complete KCP/UDP payload datagrams and exclude UDP/IP/Ethernet headers. See `docs/user-guide.md`, `spec/interfaces.md`, and the source for complete ports and microarchitectural contracts.

After cloning, initialize the official KCP submodule (or clone with `git clone --recursive`); DPI-C and `reference/kcp` tests depend on it:

```bash
git submodule update --init --recursive
```

## Top levels and compilation

| Top level | Purpose |
|---|---|
| `kcp_session` | Single-session bidirectional message/stream core with a 64-bit datapath and external payload RAM |
| `kcp_stack` | Parameterized session count, conv routing, whole-frame round robin, and shared dynamic multi-bank RAM |

KCP core compile order:

```text
rtl/common/kcp_pkg.sv
rtl/common/kcp_rto_estimator.sv
rtl/rx/kcp_rx_parser.sv
rtl/rx/kcp_rx_dispatch.sv
rtl/rx/kcp_rx_reorder.sv
rtl/rx/kcp_rx_message.sv
rtl/rx/kcp_rx_stream.sv
rtl/rx/kcp_rx_core.sv
rtl/tx/kcp_tx_message.sv
rtl/tx/kcp_tx_stream.sv
rtl/tx/kcp_tx_window.sv
rtl/tx/kcp_tx_payload.sv
rtl/tx/kcp_tx_segment.sv
rtl/tx/kcp_tx_ack_aggregate.sv
rtl/tx/kcp_tx_probe.sv
rtl/tx/kcp_tx_arbiter.sv
rtl/tx/kcp_tx_core.sv
rtl/kcp_session.sv
```

The stack additionally requires `rtl/common/kcp_stack_rr_arbiter.sv`, `rtl/common/kcp_stack_ram_pool.sv`, `rtl/host/kcp_payload_ram.sv`, and `rtl/kcp_stack.sv`. To enable interface assertions, compile `rtl/common/kcp_axis_sva.sv` and define `KCP_ENABLE_SVA`.

DPI-C test libraries also use `model/kcp_dpi.c`, `model/kcp_stack_dpi.c`, `model/kcp_ref.c`, and `reference/kcp/ikcp.c`; these are simulation-only and not synthesizable RTL.

## Parameters and storage

Single-session defaults:

| Parameter | Default | Constraint |
|---|---:|---|
| `RCV_SLOTS` | 2048 | Power of two; `cfg_rcv_wnd <= RCV_SLOTS/2` |
| `SND_SLOTS` | 1024 | Power of two; `cfg_snd_wnd <= SND_SLOTS` |
| `MTU` | 1400 | KCP/UDP payload limit, 48–65535 bytes |
| `MSS` | `MTU-24` | Maximum application payload per segment and minimum allocation per slot |
| `MEM_READ_LATENCY` | 1 | Fixed RAM read latency in cycles; 0 selects explicit response valid mode and values greater than 1 return data after that fixed latency |

```text
RX RAM bytes >= RCV_SLOTS * MSS
TX RAM bytes >= SND_SLOTS * MSS
```

`kcp_stack` defaults to `NUM_SESSIONS=4`, `NUM_BANKS=4`, and RCV/SND=256/128 per session. Default physical pools are `NUM_SESSIONS*RCV_SLOTS` and `NUM_SESSIONS*SND_SLOTS`. Session counts need not be powers of two. Current regressions cover N=1/2/3/4/8; other counts and combinations require separate validation. The dynamic pool path sets `MEM_READ_LATENCY=0` per `kcp_session` and uses the pool-provided `rx/tx_mem_read_response_valid`; the `NUM_BANKS=0` static comparison path uses `MEM_READ_LATENCY=1`.

```text
Σ min(RCV_SLOTS, 2 * cfg_rcv_wnd) <= RX_POOL_SLOTS
Σ cfg_snd_wnd <= TX_POOL_SLOTS
```

The stack requires MSS to be a multiple of 8, a power-of-two bank count, and pool capacities divisible by the bank count. Each large bank is split into four sub-banks when capacity allows, with low-fanout registered pipelines for read/write grants and return data. `NUM_BANKS=0` is retained only for static-partition comparison.

## Application and RAM handshakes

- All state uses one `clk`; `rst` is synchronous and active high. `current_ms` must advance continuously.
- Message mode submits `s_msg_valid/s_msg_ready + s_msg_length` before exactly that many data bytes. Zero-length messages and up to 127 MSS fragments are supported.
- With `cfg_stream=1`, the application sends a byte stream directly and `tlast` closes the current segment. The receiver delivers ordered segments; the application restores its own frame boundaries.
- `tx_msg_done` means the final fragment entered the send window; it is not a peer ACK.
- `s_udp_axis_*` and `m_udp_axis_*` carry complete UDP payload datagrams. TX emits one datagram per PUSH segment and aggregates up to `floor(MTU/24)` pure ACKs.

External RAM contract:

```text
Write acceptance = payload_write && payload_write_ready
Read acceptance  = mem_read_valid && mem_read_ready
Fixed latency    = read data valid MEM_READ_LATENCY cycles after acceptance (default 1)
Explicit valid   = with MEM_READ_LATENCY=0, read data is valid in the same cycle as mem_read_response_valid
```

Independent RAM ties ready high; shared RAM uses arbitration-driven ready. Explicit-response mode uses a 16-entry output-prefetch credit, while fixed one-cycle latency uses three entries; with continuous application readiness and RAM grants, the core sustains one 64-bit beat per cycle. Variable-latency storage should provide response valid or be adapted to a fixed-latency staging RAM first.

## Session and keepalive

RESET clears local protocol state and restarts from SN 0. RESUME preserves the session, unacknowledged TX segments, and statistics, then retransmits unacknowledged segments. Use it only with the same peer and conv when both sides retain state. Neither mode erases payload RAM byte by byte.

`cfg_keepalive_interval_ms=0` disables keepalive and receive timeout. When enabled, probes use standard WASK/WINS commands. A receive timeout sets `keepalive_dead_link`; the core reports the condition without reconnecting automatically.

## Running verification

Unified pure-SystemVerilog main regression:

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/unified_all.sh --sim xsim
bash scripts/unified_all.sh --sim icarus
bash scripts/unified_all.sh --sim xsim --only bank_matrix --bank-matrix
bash scripts/unified_all.sh --sim icarus --only bank_matrix --bank-matrix
# Individual-stage examples
bash scripts/unified_all.sh --sim icarus --only stack_n8
bash scripts/unified_all.sh --sim xsim --only rx_atomic
```

XSIM defines 17 stages (16 pure-SV stages plus official C DPI-C interoperability) and reports `XSIM_ALL_PASS stages=17`; Icarus runs 16 pure-SV stages and reports `UNIFIED_ALL_PASS stages=16`. `--bank-matrix` adds one stage for 18/17 totals. Every test also requires a unique PASS marker; logs are under `build/unified/<simulator>/`. XSIM additionally enables SVA and five official DPI-C suites; Icarus does not run DPI-C. `VIVADO_ROOT` accepts a Windows or Linux Vivado installation; `scripts/xsim_all.sh` and `scripts/xsim_*.sh` provide convenience entry scripts.

The matrix covers N=1/2/3/4 small configurations, N=3/4 large configurations, N=3/4 with 2/8 banks, independent dynamic pools with 2/4/8 banks, TX window, RTO estimator, TX arbiter/payload RAM, RX/TX stream parameters and errors, TX message, ACK aggregation wait, active-frame RESUME, RX reorder directed coverage, RX atomic commit, dual stack, SN5 credit recovery, RESUME/performance, and N=8 concurrency. The sustained-occupancy threshold is 85% for N=1 and 95% for N≥2.

Model tests, unified Icarus regression, and all three official C/C++ modes:

```bash
bash scripts/test.sh
bash scripts/test_reference.sh
```

The current `test.sh` does not require cocotb: it runs 7 Python model tests and then the unified Icarus regression. `test_reference.sh` checks default/normal/fast modes (3010 echoed messages in the package rerun). Optional cocotb comparison: prepare the environment with `bootstrap_wsl.sh` and run `tools/wsl-venv/bin/python tb/run_tests.py` directly (15 KCP protocol configurations are registered in this package). See `docs/verification.md` for results and coverage.

Coverage capture:

```bash
XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1 bash scripts/xsim_coverage.sh --bank-matrix
```

`XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1` only skips the `kcp_software_rtl_tb` coverage database (XSIM 2026.2 instrumentation has a reproduced behavior difference with that testbench); the normal regression still runs all five interoperability suites.

Vivado simulation projects:

```bash
vivado -mode batch -source scripts/create_session_sim_prj.tcl -tclargs -run
vivado -mode batch -source scripts/create_stack_sim_prj.tcl -tclargs -run
```

The single-session project uses top `kcp_stream_demo_tb` (`KCP_STREAM_SIM_PASS`). The stack project defaults to `kcp_stack_interop_tb`, where the script calls `xsc` to build a DPI library from `model/kcp_stack_dpi.c`, `model/kcp_ref.c`, and official `reference/kcp/ikcp.c`, checking four concurrent message sessions byte-for-byte against golden C with `KCP_STACK_INTEROP_PASS sessions=4`. Switching `sim_1` top to `kcp_stack_demo_tb` runs the pure-SV demo (`KCP_STACK_SIM_PASS sessions=4`).

## Vivado OOC and P&R

Supported `VIVADO_TOPS`: `kcp_rto_estimator`, `kcp_rx_parser`, `kcp_rx_reorder`, `kcp_rx_message`, `kcp_tx_message`, `kcp_tx_segment`, `kcp_session`, and `kcp_stack`.

Single-session OOC:

```bash
VIVADO=/path/to/vivado VIVADO_TOPS=kcp_session \
KCP_RCV_SLOTS=256 KCP_SND_SLOTS=128 KCP_MTU=1400 \
    bash scripts/vivado_synth.sh xc7vx690tffg1761-3 6.400
```

Stack OOC:

```bash
VIVADO=/path/to/vivado VIVADO_TOPS=kcp_stack \
KCP_RCV_SLOTS=256 KCP_SND_SLOTS=128 KCP_MTU=1400 \
KCP_NUM_BANKS=4 KCP_RX_POOL_SLOTS=1024 KCP_TX_POOL_SLOTS=512 \
    bash scripts/vivado_synth.sh xc7vx690tffg1761-3 6.400
```

Optional synthesis controls: `KCP_SYNTH_DIRECTIVE`, `KCP_SYNTH_RETIMING`, `KCP_FLATTEN_HIERARCHY`, and `KCP_MIN_WNS`.

Full P&R:

```bash
VIVADO=/path/to/vivado bash scripts/vivado_pnr.sh \
    build/vivado/kcp_session/kcp_session_synth.dcp \
    build/vivado/kcp_session_pnr
```

Implementation can use a tighter clock period and restore the report period before reporting:

```bash
KCP_PNR_REPORT_PERIOD_NS=6.400 \
KCP_PNR_IMPLEMENTATION_PERIOD_NS=4.400 \
    bash scripts/vivado_pnr.sh \
    build/vivado/kcp_stack/kcp_stack_synth.dcp \
    build/vivado/kcp_stack_pnr
```

`KCP_PNR_IMPLEMENTATION_PERIOD_NS` must be tighter than the report period, and `KCP_PNR_REPORT_PERIOD_NS` must not be shorter than the DCP clock period. `KCP_PNR_FLOORPLAN_XDC`, `KCP_PNR_PHYSOPT_DIRECTIVE`, `KCP_PNR_MIN_WNS`, and `KCP_PNR_MIN_WHS` are also supported.

The OOC optimization target is WNS≥2.000 ns; the full-P&R engineering target is WNS≥2.000 ns and WHS≥0; final setup/hold slack must both be nonnegative with zero combinational loops and routing errors. The four-session stack OOC snapshot reports WNS=2.256 ns against the 2.000 ns optimization target; the routed snapshot reports WNS=0.241 ns and WHS=0.042 ns, meeting only the hard timing requirement. This release requires fresh sign-off for the actual parameters; see `docs/verification.md` for details. Board-level UDP/IP/MAC/PHY and 1G/10G long-run validation belong to target-board integration.
