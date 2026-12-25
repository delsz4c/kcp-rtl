#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$root/scripts/eda_run.sh"
cd "$root"

simulator="xsim"
only="all"
bank_matrix=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --sim)
            simulator="$2"
            shift 2
            ;;
        --only)
            only="$2"
            shift 2
            ;;
        --bank-matrix)
            bank_matrix=1
            shift
            ;;
        *)
            echo "usage: bash scripts/unified_all.sh [--sim xsim|icarus] [--only STAGE] [--bank-matrix]" >&2
            exit 2
            ;;
    esac
done
if [[ "$simulator" != "xsim" && "$simulator" != "icarus" ]]; then
    echo "unsupported simulator: $simulator" >&2
    exit 2
fi

out_root="$root/build/unified/$simulator"
mkdir -p "$out_root"

stack_sources=(
    rtl/common/kcp_pkg.sv
    rtl/common/kcp_stack_rr_arbiter.sv
    rtl/common/kcp_stack_ram_pool.sv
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
    rtl/kcp_stack.sv
    rtl/host/kcp_payload_ram.sv
)
if [[ "$simulator" == "xsim" ]]; then
    stack_sources=(rtl/common/kcp_axis_sva.sv "${stack_sources[@]}")
fi
pool_sources=(
    rtl/common/kcp_stack_rr_arbiter.sv
    rtl/host/kcp_payload_ram.sv
    rtl/common/kcp_stack_ram_pool.sv
    tb/stack/kcp_stack_ram_pool_tb.sv
)
tx_window_sources=(
    rtl/common/kcp_pkg.sv
    rtl/tx/kcp_tx_window.sv
    tb/unit/kcp_tx_window_xsim_tb.sv
)
rto_estimator_sources=(
    rtl/common/kcp_pkg.sv
    rtl/common/kcp_rto_estimator.sv
    tb/unit/kcp_rto_estimator_coverage_tb.sv
)
misc_coverage_sources=(
    rtl/tx/kcp_tx_arbiter.sv
    rtl/host/kcp_payload_ram.sv
    tb/unit/kcp_misc_coverage_tb.sv
)
stream_coverage_sources=(
    rtl/rx/kcp_rx_stream.sv
    rtl/tx/kcp_tx_stream.sv
    tb/unit/kcp_stream_coverage_tb.sv
)
tx_message_sources=(
    rtl/tx/kcp_tx_message.sv
    tb/unit/kcp_tx_message_xsim_tb.sv
)
tx_ack_wait_sources=(
    rtl/tx/kcp_tx_ack_aggregate.sv
    tb/unit/kcp_tx_ack_wait_tb.sv
)
rx_reorder_sources=(
    rtl/common/kcp_pkg.sv
    rtl/rx/kcp_rx_reorder.sv
    tb/unit/kcp_rx_reorder_coverage_tb.sv
)
rx_atomic_sources=(
    rtl/common/kcp_pkg.sv
    rtl/rx/kcp_rx_parser.sv
    rtl/rx/kcp_rx_dispatch.sv
    rtl/rx/kcp_rx_reorder.sv
    rtl/rx/kcp_rx_message.sv
    rtl/rx/kcp_rx_stream.sv
    rtl/rx/kcp_rx_core.sv
    rtl/host/kcp_payload_ram.sv
    tb/unit/kcp_rx_atomic_xsim_tb.sv
)
stack_sources+=(tb/stack/kcp_stack_demo_tb.sv tb/stack/kcp_stack_reset_tb.sv tb/stack/kcp_stack_stress_tb.sv)

selected() {
    [[ "$only" == "all" || "$only" == "$1" ]]
}

run_test() {
    local top="$1"
    local marker="$2"
    local log="$3"
    local defines="$4"
    local plusargs="$5"
    local sources_name="$6"
    local -n sources_ref="$sources_name"
    plusargs="${plusargs}${UNIFIED_PLUSARGS:+ $UNIFIED_PLUSARGS}"
    if [[ "$simulator" == "xsim" ]]; then
        defines="KCP_ENABLE_SVA${defines:+ $defines}"
    fi
    eda_run "$simulator" "$out_root" "$top" "$log" "$marker" "$plusargs" "$defines" \
        "${sources_ref[@]}"
}

stage() {
    local name="$1"
    echo "=== UNIFIED_ALL START $name simulator=$simulator ==="
    shift
    "$@"
    echo "=== UNIFIED_ALL PASS $name simulator=$simulator ==="
}

run_stack() {
    run_test kcp_stack_demo_tb KCP_STACK_SIM_PASS stack_demo.log "" "" stack_sources
    run_test kcp_stack_reset_tb KCP_STACK_RESET_PASS stack_reset.log "" "" stack_sources
    run_test kcp_stack_stress_tb KCP_STACK_STRESS_PASS stack_stress.log "" "" stack_sources
    run_test kcp_stack_stress_large_tb KCP_STACK_STRESS_LARGE_PASS stack_stress_large.log \
        KCP_STACK_STRESS_LARGE "" stack_sources
    run_test kcp_stack_stress_n3_tb KCP_STACK_STRESS_N3_PASS stack_stress_n3.log \
        KCP_STACK_N3 "" stack_sources
    run_test kcp_stack_stress_n1_tb KCP_STACK_STRESS_N1_PASS stack_stress_n1.log \
        KCP_STACK_N1 "" stack_sources
    run_test kcp_stack_stress_n2_tb KCP_STACK_STRESS_N2_PASS stack_stress_n2.log \
        KCP_STACK_N2 "" stack_sources
    run_test kcp_stack_stress_n3_large_tb KCP_STACK_STRESS_N3_LARGE_PASS stack_stress_n3_large.log \
        KCP_STACK_N3_LARGE "" stack_sources
}

run_n8() {
    local test_sources=("${stack_sources[@]}" tb/stack/kcp_stack_n8_tb.sv)
    run_test kcp_stack_n8_tb KCP_STACK_N8_PASS kcp_stack_n8.log "" "" test_sources
}

run_stream_demo() {
    local test_sources=("${stack_sources[@]}" tb/stream/kcp_stream_demo_tb.sv)
    run_test kcp_stream_demo_tb KCP_STREAM_SIM_PASS stream_demo.log "" "" test_sources
}

run_pool() {
    local banks
    for banks in 2 4 8; do
        run_test kcp_stack_ram_pool_tb KCP_STACK_RAM_POOL_TB_PASS "stack_ram_pool_b${banks}.log" \
            "KCP_RAM_POOL_BANKS_${banks}" "" pool_sources
        grep -Eq 'RANDOM_COVERAGE cycles=[1-9][0-9]* writes=[1-9][0-9]* reads=[1-9][0-9]* allocations=[1-9][0-9]* releases=[1-9][0-9]* short_reads=[1-9][0-9]*' "$out_root/stack_ram_pool_b${banks}.log"
        grep -Eq 'ALLOC_COVERAGE groups=[1-9][0-9]* latch=[1-9][0-9]* cross=[1-9][0-9]* full_retry=[1-9][0-9]* cancel=[1-9][0-9]* latency_samples=[1-9][0-9]* delay_total=[1-9][0-9]* delay_max=[1-9][0-9]* cross_commit=[1-9][0-9]*' "$out_root/stack_ram_pool_b${banks}.log"
        grep -Eq 'PENDING_COVERAGE set=[1-9][0-9]* reuse=[1-9][0-9]* realloc=[1-9][0-9]* write_block=[1-9][0-9]* read_block=[1-9][0-9]* multi=[1-9][0-9]* ordered_release=[1-9][0-9]* release_samples=[1-9][0-9]* delay_total=[1-9][0-9]* delay_max=[1-9][0-9]* drain_max=[1-9][0-9]*' "$out_root/stack_ram_pool_b${banks}.log"
    done
}

run_tx_window() {
    run_test kcp_tx_window_xsim_tb KCP_TX_WINDOW_XSIM_PASS tx_window.log "" "" tx_window_sources
    grep -Eq 'COVER random_cycles=[1-9][0-9]* random_ack=[1-9][0-9]* random_una=[1-9][0-9]* random_rto=[1-9][0-9]* random_fast=[1-9][0-9]* random_req_stall=[1-9][0-9]* checked_retrans=[1-9][0-9]*' "$out_root/tx_window.log"
    grep -Eq 'fast_backoff=[1-9][0-9]*' "$out_root/tx_window.log"
    grep -Eq 'COVER deferred_ack_state=[1-9][0-9]* deferred_ack_slot_reuse=[1-9][0-9]*' "$out_root/tx_window.log"
}

run_rto_estimator() {
    run_test kcp_rto_estimator_coverage_tb KCP_RTO_ESTIMATOR_COVERAGE_PASS rto_estimator.log "" "" rto_estimator_sources
    grep -Eq 'RTO_COUNTS accepted=[1-9][0-9]* samples=[1-9][0-9]* updates=[1-9][0-9]*.*min_clamp=[1-9][0-9]* max_clamp=[1-9][0-9]*' "$out_root/rto_estimator.log"
    grep -Eq 'FILTER_COUNTS.*filter_backpressure=[1-9][0-9]* commit_backpressure=[1-9][0-9]* filter_reset=[1-9][0-9]* commit_reset=[1-9][0-9]*' "$out_root/rto_estimator.log"
    grep -Eq 'FSM_COUNTS idle_idle=[1-9][0-9]* idle_filter=[1-9][0-9]* filter_commit=[1-9][0-9]* commit_idle=[1-9][0-9]*' "$out_root/rto_estimator.log"
}

run_misc_coverage() {
    run_test kcp_misc_coverage_tb KCP_MISC_COVERAGE_PASS misc_coverage.log "" "" misc_coverage_sources
    grep -Eq 'ARB_PAIR_COUNTS ack_data=[1-9][0-9]* ack_probe=[1-9][0-9]* data_probe=[1-9][0-9]* triple=[1-9][0-9]*' "$out_root/misc_coverage.log"
    grep -Eq 'ARB_DIRECT_COUNTS.*probe_to_ack=[1-9][0-9]*.*fair_alternation=[1-9][0-9]*' "$out_root/misc_coverage.log"
    grep -Eq 'RAM_READ_COUNTS bytes0=[1-9][0-9]* bytes1=[1-9][0-9]*.*zero_masked=[1-9][0-9]* zero_raw=[1-9][0-9]*' "$out_root/misc_coverage.log"
}

run_stream_coverage() {
    run_test kcp_stream_coverage_tb KCP_STREAM_COVERAGE_PASS stream_coverage.log "" "" stream_coverage_sources
    grep -Eq 'RX0_COUNTS len0=[1-9][0-9]*.*zero_release=[1-9][0-9]*' "$out_root/stream_coverage.log"
    grep -Eq 'RX2_COUNTS len0=[1-9][0-9]*.*zero_release=[1-9][0-9]*' "$out_root/stream_coverage.log"
    grep -Eq 'RX0_ERROR_COUNTS length_error=[1-9][0-9]* reset_recovery=[1-9][0-9]*' "$out_root/stream_coverage.log"
    grep -Eq 'RX2_ERROR_COUNTS length_error=[1-9][0-9]* reset_recovery=[1-9][0-9]*' "$out_root/stream_coverage.log"
    grep -Eq 'TX16_ERROR_COUNTS zero_keep=[1-9][0-9]* sparse_keep=[1-9][0-9]* nonfinal_short=[1-9][0-9]* over_segment=[1-9][0-9]* total_code2=[1-9][0-9]* reset_recovery=[1-9][0-9]*' "$out_root/stream_coverage.log"
    grep -Eq 'TX4_ERROR_COUNTS valid_cycles=[1-9][0-9]* code1=[1-9][0-9]* reset_recovery=[1-9][0-9]*' "$out_root/stream_coverage.log"
}

run_tx_message() {
    run_test kcp_tx_message_xsim_tb KCP_TX_MESSAGE_XSIM_PASS tx_message.log "" "" tx_message_sources
}

run_tx_ack_wait() {
    run_test kcp_tx_ack_wait_tb KCP_TX_ACK_WAIT_PASS tx_ack_wait.log "" "" tx_ack_wait_sources
    grep -Eq 'COVERAGE wait_entry=[1-9][0-9]* wait_resume=[1-9][0-9]*.*wait_order=3' "$out_root/tx_ack_wait.log"
    grep -Eq 'COVERAGE full_mtu_split=2 full_mtu_order=70 full_mtu_stats=1' "$out_root/tx_ack_wait.log"
}

run_rx_reorder() {
    run_test kcp_rx_reorder_coverage_tb KCP_RX_REORDER_COVERAGE_PASS rx_reorder.log "" "" rx_reorder_sources
    grep -Eq 'EVENT_COUNTS conflict=[1-9][0-9]* conflict_recovery=[1-9][0-9]*.*wrap=[1-9][0-9]*' "$out_root/rx_reorder.log"
    grep -Eq 'BYPASS_COUNTS allocate=[1-9][0-9]* commit=[1-9][0-9]* abort=[1-9][0-9]* delivery=[1-9][0-9]* release_complete_same_cycle=[1-9][0-9]* slot_app=[1-9][0-9]*' "$out_root/rx_reorder.log"
}

run_tx_resume() {
    local test_sources=("${stack_sources[@]}" tb/unit/kcp_tx_resume_frame_tb.sv)
    run_test kcp_tx_resume_frame_tb KCP_TX_RESUME_FRAME_PASS tx_resume_frame.log "" "" test_sources
}

run_rx_atomic() {
    run_test kcp_rx_atomic_xsim_tb KCP_RX_ATOMIC_XSIM_PASS rx_atomic.log "" "" rx_atomic_sources
}

run_duplex() {
    local test_sources=("${stack_sources[@]}" tb/stack/kcp_stack_duplex_tb.sv)
    run_test kcp_stack_duplex_tb KCP_STACK_DUPLEX_PASS stack_duplex.log "" "" test_sources
}

run_credit() {
    local test_sources=("${stack_sources[@]}" tb/stack/kcp_stack_duplex_tb.sv)
    run_test kcp_stack_duplex_tb KCP_STACK_DUPLEX_CREDIT_RECOVERY_PASS stack_duplex_credit.log \
        "" "-testplusarg DUPLEX_CREDIT_REPRO" test_sources
}

run_resume() {
    local test_sources=("${stack_sources[@]}" tb/stack/kcp_stack_resume_perf_tb.sv)
    run_test kcp_stack_resume_perf_tb KCP_STACK_RESUME_PERF_PASS stack_resume_perf.log "" "" test_sources
}

run_bank_matrix() {
    local banks
    for banks in 2 8; do
        run_test "kcp_stack_stress_b${banks}_tb" KCP_STACK_STRESS_PASS "stack_stress_b${banks}.log" \
            "KCP_STACK_BANKS_${banks}" "" stack_sources
        run_test "kcp_stack_stress_n3_b${banks}_tb" "KCP_STACK_STRESS_N3_B${banks}_PASS" \
            "stack_stress_n3_b${banks}.log" "KCP_STACK_N3_BANKS_${banks}" "" stack_sources
    done
}

stage_count=0
if selected stack; then stage stack run_stack; stage_count=$((stage_count + 1)); fi
if selected stack_n8; then stage stack_n8 run_n8; stage_count=$((stage_count + 1)); fi
if selected stream_demo; then stage stream_demo run_stream_demo; stage_count=$((stage_count + 1)); fi
if selected ram_pool; then stage ram_pool run_pool; stage_count=$((stage_count + 1)); fi
if selected tx_window; then stage tx_window run_tx_window; stage_count=$((stage_count + 1)); fi
if selected rto_estimator; then stage rto_estimator run_rto_estimator; stage_count=$((stage_count + 1)); fi
if selected misc_coverage; then stage misc_coverage run_misc_coverage; stage_count=$((stage_count + 1)); fi
if selected stream_coverage; then stage stream_coverage run_stream_coverage; stage_count=$((stage_count + 1)); fi
if selected tx_message; then stage tx_message run_tx_message; stage_count=$((stage_count + 1)); fi
if selected tx_ack_wait; then stage tx_ack_wait run_tx_ack_wait; stage_count=$((stage_count + 1)); fi
if selected tx_resume; then stage tx_resume run_tx_resume; stage_count=$((stage_count + 1)); fi
if selected rx_reorder; then stage rx_reorder run_rx_reorder; stage_count=$((stage_count + 1)); fi
if selected rx_atomic; then stage rx_atomic run_rx_atomic; stage_count=$((stage_count + 1)); fi
if selected duplex; then stage duplex run_duplex; stage_count=$((stage_count + 1)); fi
if selected duplex_credit_recovery; then stage duplex_credit_recovery run_credit; stage_count=$((stage_count + 1)); fi
if selected resume_perf; then stage resume_perf run_resume; stage_count=$((stage_count + 1)); fi
if [[ $bank_matrix -eq 1 ]]; then
    stage bank_matrix run_bank_matrix
    stage_count=$((stage_count + 1))
fi
if selected official_interop; then
    if [[ "$simulator" == "xsim" ]]; then
        stage official_interop bash scripts/xsim_interop.sh
        stage_count=$((stage_count + 1))
    elif [[ "$only" == "official_interop" ]]; then
        echo "official DPI-C interoperability requires XSIM" >&2
        exit 2
    fi
fi
if [[ $stage_count -eq 0 ]]; then
    echo "no stages selected" >&2
    exit 2
fi

if [[ "$simulator" == "xsim" ]]; then
    echo "XSIM_ALL_PASS stages=$stage_count"
else
    echo "UNIFIED_ALL_PASS stages=$stage_count"
fi
