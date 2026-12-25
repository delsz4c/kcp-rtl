#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "usage: bash scripts/vivado_pnr.sh INPUT_DCP OUT_DIR" >&2
    exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado_bin="${VIVADO:-vivado}"
if command -v cygpath >/dev/null 2>&1; then
    script_path="$(cygpath -m "$root/scripts/vivado_pnr.tcl")"
    input_dcp="$(cygpath -m "$1")"
    out_dir="$(cygpath -m "$2")"
else
    script_path="$root/scripts/vivado_pnr.tcl"
    input_dcp="$1"
    out_dir="$2"
fi

if [[ "$vivado_bin" == *.bat ]] && command -v cmd.exe >/dev/null 2>&1; then
    vivado_windows="$(cygpath -w "$vivado_bin")"
    MSYS2_ARG_CONV_EXCL='*' cmd.exe /c \
        "$vivado_windows -mode batch -nolog -nojournal -source $script_path -tclargs $input_dcp $out_dir"
else
    MSYS2_ARG_CONV_EXCL='*' "$vivado_bin" -mode batch -nolog -nojournal \
        -source "$script_path" -tclargs "$input_dcp" "$out_dir"
fi
