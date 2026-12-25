#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
yosys_bin="${YOSYS:-yosys}"
mkdir -p "$root/build/synth"

for top in kcp_rto_estimator kcp_rx_parser kcp_rx_reorder kcp_rx_message kcp_rx_stream kcp_tx_message kcp_tx_stream kcp_tx_segment; do
    sources=("$root/rtl/common/kcp_pkg.sv")
    case "$top" in
        kcp_rto_estimator) sources+=("$root/rtl/common/kcp_rto_estimator.sv") ;;
        kcp_rx_parser) sources+=("$root/rtl/rx/kcp_rx_parser.sv") ;;
        kcp_rx_reorder) sources+=("$root/rtl/rx/kcp_rx_reorder.sv") ;;
        kcp_rx_message) sources=("$root/rtl/rx/kcp_rx_message.sv") ;;
        kcp_rx_stream) sources=("$root/rtl/rx/kcp_rx_stream.sv") ;;
        kcp_tx_message) sources=("$root/rtl/tx/kcp_tx_message.sv") ;;
        kcp_tx_stream) sources=("$root/rtl/tx/kcp_tx_stream.sv") ;;
        kcp_tx_segment) sources=("$root/rtl/tx/kcp_tx_segment.sv") ;;
    esac

    "$yosys_bin" -l "$root/build/synth/$top.log" -p \
        "read_verilog -sv ${sources[*]}; synth -top $top; check -assert; write_json $root/build/synth/$top.json; stat"
    printf 'PASS: synth %s\n' "$top"
done
