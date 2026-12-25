# KCP Pure-RTL Protocol Stack

[简体中文](README.md) | **English** · [Usage guide](USAGE.en.md) · Version `0.2.0rc1`

A synthesizable KCP pure-RTL protocol stack release package containing the single-session `kcp_session`, parameterized multi-session `kcp_stack`, shared dynamic payload RAM, official C/Python models, and related verification.

The unified regression contains 17 XSIM stages and 16 Icarus pure-SystemVerilog stages (`--bank-matrix` adds one stage), covering N=1/2/3/4/8 session scenarios; XSIM additionally enables SVA and five official C DPI-C suites. Target-board validation, full P&R for the current configurations, and stable-release acceptance remain open.

## Features

| Area | Current capabilities |
|---|---|
| `kcp_session` | Bidirectional message/stream modes, all four KCP commands, ACK/UNA, deduplication and reordering, RTT/RTO, timeout and fast retransmission |
| Flow control and recovery | Normal/`nocwnd`, WASK/WINS, optional keepalive, RESET/RESUME |
| `kcp_stack` | Parameterized session count, conv-based RX routing, whole-frame TX round robin, and global dynamic multi-bank payload RAM (sub-bank pipeline and explicit response valid) |
| Datapath | 64-bit AXI-Stream, complete KCP/UDP payload datagrams, application/network backpressure, and configurable payload RAM read latency |
| Verification | N=1/2/3/4 small configurations, N=3/4 large configurations, N=3/4 bank matrix, independent N=8 concurrency, five official C DPI-C suites, and XSIM coverage capture |

The cores process KCP inside UDP payloads. Dynamic connection tables, encryption, authentication, FEC, handshakes, NAT traversal, and PMTU discovery are outside the current scope.

## Directory layout

```text
rtl/common/         Protocol constants, RTT/RTO, shared RAM, and arbitration
rtl/rx/             KCP receive, deduplication/reordering, and message/stream delivery
rtl/tx/             KCP fragmentation, send window, retransmission, and encoding
rtl/kcp_session.sv  Single-session bidirectional protocol core
rtl/kcp_stack.sv    Multi-session and shared-RAM top level
rtl/host/           Only kcp_payload_ram.sv protocol payload storage
model/              Official C/Python reference models, DPI-C, and kcp_stack_dpi.c
tb/                 Unified pure-SV, five DPI-C suites, and cocotb comparison tests
scripts/            Simulation, regression, coverage, OOC, and P&R flows
spec/               Interfaces, protocol differences, and RTL conventions
docs/               User guide, protocol analysis, and verification records
reference/          Official KCP submodule and third-party source records
USAGE.md            中文集成与操作说明
USAGE.en.md         English integration and usage guide
VERSION             Package version (0.2.0rc1)
MANIFEST.sha256     SHA-256 manifest of packaged files
```

This package does not include DMA/GDMA, VFIO host utilities, Taxi, or the UDP adapter. Integrators provide board-level UDP/IP/MAC/PHY using the `verilog-ethernet` commit recorded in `reference/SOURCES.md`.

## Quick start

After cloning, initialize the official KCP submodule first (or clone with `git clone --recursive`):

```bash
git submodule update --init --recursive
```

Run the same pure-SV scenarios with Vivado XSIM on Windows/Linux or Icarus on Linux/WSL:

```bash
VIVADO_ROOT=/path/to/Vivado/<version> bash scripts/unified_all.sh --sim xsim
bash scripts/unified_all.sh --sim icarus
bash scripts/unified_all.sh --sim xsim --only bank_matrix --bank-matrix
bash scripts/unified_all.sh --sim icarus --only bank_matrix --bank-matrix
```

Without `--bank-matrix`, success requires `XSIM_ALL_PASS stages=17` or `UNIFIED_ALL_PASS stages=16`, plus a unique PASS marker from every test; with bank matrix the totals are 18 and 17. XSIM additionally enables SVA and runs five official C DPI-C suites (module, message core, normal, stream, and 9000 MTU jumbo); Icarus does not run DPI-C. `scripts/xsim_all.sh` and `scripts/xsim_*.sh` provide convenience entry scripts.

Coverage capture entry points:

```bash
XSIM_COVERAGE_SKIP_SOFTWARE_RTL=1 bash scripts/xsim_coverage.sh --bank-matrix
```

The XSIM source-union coverage measured KCP protocol modules at LINE=96.33%, COND=90.95%, and BRANCH=95.92%; see [Verification and timing](docs/verification.md) for methodology and limits.

Run model tests, the unified Icarus regression, and all three official C/C++ modes on Linux/WSL:

```bash
bash scripts/test.sh
bash scripts/test_reference.sh
```

The current `test.sh` does not require cocotb: it runs 7 Python model unit tests and then the unified Icarus regression. `test_reference.sh` checks the default/normal/fast official C/C++ modes. Optional cocotb comparison: prepare the environment with `bootstrap_wsl.sh` and run `tools/wsl-venv/bin/python tb/run_tests.py` directly (this package registers 15 KCP protocol configurations). See [Verification and timing](docs/verification.md) for results and coverage.

Vivado project entry points:

```bash
vivado -mode batch -source scripts/create_session_sim_prj.tcl -tclargs -run
vivado -mode batch -source scripts/create_stack_sim_prj.tcl -tclargs -run
```

The stack project defaults to `kcp_stack_interop_tb`, which connects each of four sessions to an independent official C golden model through `model/kcp_stack_dpi.c` and reports `KCP_STACK_INTEROP_PASS sessions=4`; the pure-SV `kcp_stack_demo_tb` remains available as an alternative top.

## Integration and verification documents

- [Usage guide](USAGE.en.md): top levels, parameters, RAM, tests, and implementation commands;
- [`kcp_session` user guide](docs/user-guide.md): complete ports, handshakes, configuration, and operation;
- [Interface specification](spec/interfaces.md): stack, shared RAM, `MEM_READ_LATENCY`, and module semantics;
- [Protocol compatibility](spec/compatibility.md): official KCP baseline and intentional differences;
- [KCP protocol source analysis](docs/kcp-analysis.md);
- [Verification and timing](docs/verification.md): N=1/2/3/4/8 coverage matrix, coverage methodology, and timing notes.

The sustained-occupancy threshold is 85% for N=1 and 95% for N≥2. These figures come from directed simulations and do not replace target-board 1G/10G or 10-minute/24-hour validation. The four-session stack OOC snapshot reaches WNS=2.256 ns against the 2.000 ns optimization target, but this release still requires fresh OOC/P&R sign-off; the default 2048/1024 single-session configuration has no full implementation report for this release.

## Background

The author first learned about the KCP protocol about two to three years ago through Genshin Impact. Although the account with a C6 Nahida and her signature weapon has since been retired, that experience was the starting point for this KCP protocol stack project. This project is open-sourced to save others some tokens and provide a reference implementation.

## Third-party sources and licenses

Project-added content is licensed under the [MIT License](LICENSE). Official KCP is pinned through a git submodule at `b1a7a2101dcbb96017681a500d6b82bbe5a88766`, with its MIT license in [`reference/kcp/LICENSE`](https://github.com/skywind3000/kcp/blob/b1a7a2101dcbb96017681a500d6b82bbe5a88766/LICENSE).

The fixed `verilog-ethernet` commit and its MIT license are recorded in [`reference/SOURCES.md`](reference/SOURCES.md). Integrators obtain it separately and retain its copyright notices.

This project was developed with assistance from **Kimi / Kimi Code**.
