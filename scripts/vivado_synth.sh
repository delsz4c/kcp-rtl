#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: bash scripts/vivado_synth.sh XILINX_PART [CLOCK_PERIOD_NS]" >&2
    exit 2
fi

part="$1"
clock_period="${2:-6.400}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado_bin="${VIVADO:-vivado}"

if command -v cygpath >/dev/null 2>&1; then
    script_path="$(cygpath -m "$root/scripts/vivado_synth.tcl")"
    out_root="$(cygpath -m "$root/build/vivado")"
else
    script_path="$root/scripts/vivado_synth.tcl"
    out_root="$root/build/vivado"
fi

for top in ${VIVADO_TOPS:-kcp_rto_estimator kcp_rx_parser kcp_rx_reorder kcp_rx_message kcp_tx_message kcp_tx_segment kcp_session kcp_stack}; do
    if [[ "$vivado_bin" == *.bat ]] && command -v cmd.exe >/dev/null 2>&1; then
        vivado_windows="$(cygpath -w "$vivado_bin")"
        MSYS2_ARG_CONV_EXCL='*' cmd.exe /c \
            "$vivado_windows -mode batch -nolog -nojournal -source $script_path -tclargs $part $top $out_root/$top $clock_period"
    else
        MSYS2_ARG_CONV_EXCL='*' "$vivado_bin" -mode batch -nolog -nojournal \
            -source "$script_path" \
            -tclargs "$part" "$top" "$out_root/$top" "$clock_period"
    fi
done
