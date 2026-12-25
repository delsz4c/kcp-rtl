#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vivado_root="${VIVADO_ROOT:-}"
if [[ -z "$vivado_root" ]] && command -v xvlog >/dev/null 2>&1; then
    vivado_root="$(cd "$(dirname "$(command -v xvlog)")/.." && pwd)"
fi
if [[ -z "$vivado_root" ]]; then
    echo "missing xvlog in PATH; set VIVADO_ROOT to the Vivado installation" >&2
    exit 2
fi
out="$root/build/xsim_interop"
coverage_root="${XSIM_COVERAGE_DIR:-$out/coverage}"
if [[ "$coverage_root" != /* && "$coverage_root" != [A-Za-z]:/* ]]; then
    coverage_root="$root/$coverage_root"
fi
if [[ "${XSIM_COVERAGE:-0}" == "1" && "$coverage_root" == *[[:space:]]* ]]; then
    echo "XSIM_COVERAGE_DIR must not contain whitespace: $coverage_root" >&2
    exit 2
fi
interop_native_path() {
    local path="$1"
    if command -v cygpath >/dev/null 2>&1; then
        if [[ "$path" =~ ^/mnt/([a-zA-Z])/(.*)$ ]]; then
            path="${BASH_REMATCH[1]^^}:/${BASH_REMATCH[2]}"
        else
            path="$(cygpath -m "$path")"
        fi
    fi
    printf '%s\n' "$path"
}
tool_suffix=""
[[ -f "$vivado_root/bin/xvlog.bat" ]] && tool_suffix=".bat"

for tool in xvlog xelab xsim xsc; do
    if [[ ! -f "$vivado_root/bin/$tool$tool_suffix" ]]; then
        echo "missing $vivado_root/bin/$tool$tool_suffix; set VIVADO_ROOT to the Vivado installation" >&2
        exit 2
    fi
done
if [ ! -f "$root/reference/kcp/ikcp.c" ]; then
    echo "missing reference/kcp submodule; run: git submodule update --init --recursive" >&2
    exit 2
fi

mkdir -p "$out"
if command -v cygpath >/dev/null 2>&1; then
    vivado_root="$(cygpath -m "$vivado_root")"
    model_dir="$(cygpath -m "$root/model")"
    reference_dir="$(cygpath -m "$root/reference/kcp")"
    dpi_source="$(cygpath -m "$root/model/kcp_dpi.c")"
    ref_source="$(cygpath -m "$root/model/kcp_ref.c")"
    kcp_source="$(cygpath -m "$root/reference/kcp/ikcp.c")"
else
    model_dir="$root/model"
    reference_dir="$root/reference/kcp"
    dpi_source="$root/model/kcp_dpi.c"
    ref_source="$root/model/kcp_ref.c"
    kcp_source="$root/reference/kcp/ikcp.c"
fi
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    coverage_root="$(interop_native_path "$coverage_root")"
    mkdir -p "$coverage_root"
fi

cd "$out"

check_errors() {
    local log="$1"
    if grep -Eq 'Fatal:|FATAL_ERROR|ERROR:|Error:' "$log"; then
        echo "fatal/error diagnostic found in $out/$log" >&2
        return 1
    fi
}

interop_print_command() {
    local label="$1"
    shift
    printf 'XSIM_COVERAGE %s:' "$label"
    printf ' %q' "$@"
    printf '\n'
}

coverage_name=""
xelab_coverage_args=()
set_coverage_name() {
    local top="$1"
    local log="$2"
    local required="${3:-}"
    local checksum
    coverage_name="${top}_${log%.log}"
    coverage_name="${coverage_name//[^a-zA-Z0-9_.-]/_}"
    checksum="$(printf '%s' "$top|$log|$required|KCP_ENABLE_SVA" | cksum)"
    checksum="${checksum%% *}"
    coverage_name="${coverage_name}_$checksum"
}

prepare_xelab_coverage() {
    xelab_coverage_args=()
    if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
        set_coverage_name "$@"
        xelab_coverage_args=(--cc_type sbct --cov_db_dir "$coverage_root"
            --cov_db_name "$coverage_name")
        if [[ -n "${XSIM_CC_EXCLUSION_FILE:-}" ]]; then
            xelab_coverage_args+=(-ccExclusionFile "$XSIM_CC_EXCLUSION_FILE")
        fi
    fi
}

run_xsim() {
    local top="$1"
    local snapshot="$2"
    local marker="$3"
    local log="$4"
    local required="${5:-}"
    local required_args=()
    local coverage_db=""
    local sim_status
    local marker_count
    if [[ -n "$required" ]]; then
        required_args=(-testplusarg "$required")
    fi
    if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
        set_coverage_name "$top" "$log" "$required"
        coverage_db="$coverage_root/xsim.codeCov/$coverage_name"
        interop_print_command xsim "$vivado_root/bin/xsim${tool_suffix}" "$snapshot" --runall \
            "${required_args[@]}" --log "$log"
    fi

    set +e
    "$vivado_root/bin/xsim${tool_suffix}" "$snapshot" --runall \
        "${required_args[@]}" --log "$log"
    sim_status=$?
    set -e
    if [[ ! -f "$log" ]]; then
        echo "$top did not create $out/$log" >&2
        return 1
    fi
    check_errors "$log"
    marker_count="$(grep -c "$marker" "$log" || true)"
    if [[ "$sim_status" -ne 0 || "$marker_count" -ne 1 ]] ||
       { [[ -n "$required" ]] && ! grep -q "$required" "$log"; }; then
        echo "$top failed: status=$sim_status marker_count=$marker_count; see $out/$log" >&2
        return 1
    fi
    if [[ "${XSIM_COVERAGE:-0}" == "1" && ! -s "$coverage_db/xsim.CCInfo" ]]; then
        echo "$top did not create a nonempty XSIM coverage database: $coverage_db" >&2
        return 1
    fi
    echo "PASS: $top unique_marker=1 diagnostics=clean"
    if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
        echo "XSIM_COVERAGE_DB: $coverage_db"
    fi
}

SECONDS=0
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    interop_print_command xsc "$vivado_root/bin/xsc${tool_suffix}" \
        -gcc_compile_options "-std=c99 -O2 -Wall -Wextra -Werror -Wno-error=attributes -Wno-unused-parameter" \
        -gcc_compile_options "-I$model_dir" -gcc_compile_options "-I$reference_dir" \
        -gcc_compile_options "-I$vivado_root/data/xsim/include" \
        "$dpi_source" "$ref_source" "$kcp_source"
fi
"$vivado_root/bin/xsc${tool_suffix}" \
    -gcc_compile_options "-std=c99 -O2 -Wall -Wextra -Werror -Wno-error=attributes -Wno-unused-parameter" \
    -gcc_compile_options "-I$model_dir" \
    -gcc_compile_options "-I$reference_dir" \
    -gcc_compile_options "-I$vivado_root/data/xsim/include" \
    "$dpi_source" "$ref_source" "$kcp_source" 2>&1 | tee xsc.log
check_errors xsc.log
echo "TIMING: xsc ${SECONDS}s"

sources=(
    rtl/common/kcp_axis_sva.sv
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
    tb/interop/kcp_software_rtl_tb.sv
    tb/interop/kcp_session_interop_tb.sv
    tb/interop/kcp_session_stream_interop_tb.sv
    tb/interop/kcp_session_jumbo_tb.sv
)
sv_sources=()
for source in "${sources[@]}"; do
    if command -v cygpath >/dev/null 2>&1; then
        sv_sources+=("$(cygpath -m "$root/$source")")
    else
        sv_sources+=("$root/$source")
    fi
done
SECONDS=0
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    interop_print_command xvlog "$vivado_root/bin/xvlog${tool_suffix}" --sv \
        --define KCP_ENABLE_SVA --work xil_defaultlib "${sv_sources[@]}"
fi
"$vivado_root/bin/xvlog${tool_suffix}" --sv --define KCP_ENABLE_SVA --work xil_defaultlib \
    "${sv_sources[@]}" 2>&1 | tee xvlog.log
check_errors xvlog.log
echo "TIMING: xvlog ${SECONDS}s"

if [[ "${XSIM_COVERAGE:-0}" == "1" && "${XSIM_COVERAGE_SKIP_SOFTWARE_RTL:-0}" == "1" ]]; then
    echo "WARNING: XSIM 2026.2 code coverage changes kcp_software_rtl_tb behavior; skipping this coverage database only. The normal regression still runs it."
else
    prepare_xelab_coverage kcp_software_rtl_tb xsim_run.log
    rm -rf "$out/xsim.dir/interop/obj"
    SECONDS=0
    if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
        interop_print_command xelab_interop "$vivado_root/bin/xelab${tool_suffix}" \
            xil_defaultlib.kcp_software_rtl_tb --snapshot interop --sv_lib dpi \
            --sv_root "$out/xsim.dir/work/xsc" "${xelab_coverage_args[@]}"
    fi
    "$vivado_root/bin/xelab${tool_suffix}" xil_defaultlib.kcp_software_rtl_tb \
        --snapshot interop --sv_lib dpi --sv_root "$out/xsim.dir/work/xsc" \
        "${xelab_coverage_args[@]}" 2>&1 | tee xelab_interop.log
    check_errors xelab_interop.log
    echo "TIMING: interop_xelab ${SECONDS}s"
    SECONDS=0
    run_xsim kcp_software_rtl_tb interop KCP_INTEROP_PASS xsim_run.log
    echo "TIMING: interop_xsim ${SECONDS}s"
fi

prepare_xelab_coverage kcp_session_interop_tb xsim_core_run.log
rm -rf "$out/xsim.dir/core_interop/obj"
SECONDS=0
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    interop_print_command xelab_core "$vivado_root/bin/xelab${tool_suffix}" \
        xil_defaultlib.kcp_session_interop_tb --snapshot core_interop --sv_lib dpi \
        --sv_root "$out/xsim.dir/work/xsc" "${xelab_coverage_args[@]}"
fi
"$vivado_root/bin/xelab${tool_suffix}" xil_defaultlib.kcp_session_interop_tb \
    --snapshot core_interop --sv_lib dpi --sv_root "$out/xsim.dir/work/xsc" \
    "${xelab_coverage_args[@]}" 2>&1 | tee xelab_core.log
check_errors xelab_core.log
echo "TIMING: core_xelab ${SECONDS}s"
SECONDS=0
run_xsim kcp_session_interop_tb core_interop KCP_INTEROP_PASS xsim_core_run.log
echo "TIMING: core_xsim ${SECONDS}s"

normal_snapshot=core_interop
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    prepare_xelab_coverage kcp_session_interop_tb xsim_normal_run.log NORMAL
    normal_snapshot="core_interop_normal_$coverage_name"
    rm -rf "$out/xsim.dir/$normal_snapshot/obj"
    SECONDS=0
    interop_print_command xelab_core_normal "$vivado_root/bin/xelab${tool_suffix}" \
        xil_defaultlib.kcp_session_interop_tb --snapshot "$normal_snapshot" --sv_lib dpi \
        --sv_root "$out/xsim.dir/work/xsc" "${xelab_coverage_args[@]}"
    "$vivado_root/bin/xelab${tool_suffix}" xil_defaultlib.kcp_session_interop_tb \
        --snapshot "$normal_snapshot" --sv_lib dpi --sv_root "$out/xsim.dir/work/xsc" \
        "${xelab_coverage_args[@]}" 2>&1 | tee xelab_core_normal.log
    check_errors xelab_core_normal.log
    echo "TIMING: normal_xelab ${SECONDS}s"
fi
SECONDS=0
run_xsim kcp_session_interop_tb "$normal_snapshot" KCP_INTEROP_PASS xsim_normal_run.log NORMAL
echo "TIMING: normal_xsim ${SECONDS}s"

prepare_xelab_coverage kcp_session_stream_interop_tb xsim_stream_run.log
rm -rf "$out/xsim.dir/stream_interop/obj"
SECONDS=0
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    interop_print_command xelab_stream "$vivado_root/bin/xelab${tool_suffix}" \
        xil_defaultlib.kcp_session_stream_interop_tb --snapshot stream_interop --sv_lib dpi \
        --sv_root "$out/xsim.dir/work/xsc" "${xelab_coverage_args[@]}"
fi
"$vivado_root/bin/xelab${tool_suffix}" xil_defaultlib.kcp_session_stream_interop_tb \
    --snapshot stream_interop --sv_lib dpi --sv_root "$out/xsim.dir/work/xsc" \
    "${xelab_coverage_args[@]}" 2>&1 | tee xelab_stream.log
check_errors xelab_stream.log
echo "TIMING: stream_xelab ${SECONDS}s"
SECONDS=0
run_xsim kcp_session_stream_interop_tb stream_interop KCP_STREAM_INTEROP_PASS xsim_stream_run.log
if ! grep -Eq 'KCP_STREAM_INTEROP_PASS .*retrans=[1-9][0-9]* .*drop=[1-9][0-9]*/[1-9][0-9]* .*duplicate=[1-9][0-9]*/[1-9][0-9]* .*reorder=[1-9][0-9]*/[1-9][0-9]*' xsim_stream_run.log; then
    echo "stream interop did not exercise retransmission and bidirectional network impairment" >&2
    exit 1
fi
echo "TIMING: stream_xsim ${SECONDS}s"

prepare_xelab_coverage kcp_session_jumbo_tb xsim_jumbo_run.log
rm -rf "$out/xsim.dir/jumbo_interop/obj"
SECONDS=0
if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
    interop_print_command xelab_jumbo "$vivado_root/bin/xelab${tool_suffix}" \
        xil_defaultlib.kcp_session_jumbo_tb --snapshot jumbo_interop --sv_lib dpi \
        --sv_root "$out/xsim.dir/work/xsc" "${xelab_coverage_args[@]}"
fi
"$vivado_root/bin/xelab${tool_suffix}" xil_defaultlib.kcp_session_jumbo_tb \
    --snapshot jumbo_interop --sv_lib dpi --sv_root "$out/xsim.dir/work/xsc" \
    "${xelab_coverage_args[@]}" 2>&1 | tee xelab_jumbo.log
check_errors xelab_jumbo.log
echo "TIMING: jumbo_xelab ${SECONDS}s"
SECONDS=0
run_xsim kcp_session_jumbo_tb jumbo_interop KCP_INTEROP_PASS xsim_jumbo_run.log
echo "TIMING: jumbo_xsim ${SECONDS}s"
