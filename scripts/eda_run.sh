#!/usr/bin/env bash

xsim_coverage_print_command() {
    local label="$1"
    shift
    printf 'XSIM_COVERAGE %s:' "$label"
    printf ' %q' "$@"
    printf '\n'
}

xsim_coverage_native_path() {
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

eda_run() {
    local simulator="$1"
    local out="$2"
    local top="$3"
    local log_name="$4"
    local marker="$5"
    local plusargs="$6"
    local defines="$7"
    shift 7
    local sources=("$@")
    local vivado_root="${VIVADO_ROOT:-}"
    if [[ -z "$vivado_root" ]] && command -v xvlog >/dev/null 2>&1; then
        vivado_root="$(cd "$(dirname "$(command -v xvlog)")/.." && pwd)"
    fi
    local xvlog_bin xelab_bin xsim_bin
    local define_args=()
    local xsim_coverage_args=()
    local xsim_coverage_root=""
    local xsim_coverage_name=""
    local xsim_coverage_checksum=""
    local xsim_snapshot="unified_$top"
    local status
    local marker_count

    mkdir -p "$out"
    if [[ "$simulator" == "icarus" ]]; then
        command -v iverilog >/dev/null || {
            echo "iverilog is required for $simulator" >&2
            return 2
        }
        command -v vvp >/dev/null || {
            echo "vvp is required for $simulator" >&2
            return 2
        }
    elif [[ "$simulator" == "xsim" ]]; then
        if [[ -z "$vivado_root" ]]; then
            echo "missing xvlog in PATH; set VIVADO_ROOT to the Vivado installation" >&2
            return 2
        fi
        for tool in xvlog xelab xsim; do
            if [[ -f "$vivado_root/bin/$tool.bat" ]]; then
                printf -v "${tool}_bin" '%s' "$vivado_root/bin/$tool.bat"
            elif [[ -f "$vivado_root/bin/$tool" ]]; then
                printf -v "${tool}_bin" '%s' "$vivado_root/bin/$tool"
            else
                echo "missing $vivado_root/bin/$tool[.bat]; set VIVADO_ROOT" >&2
                return 2
            fi
        done
        if command -v cygpath >/dev/null 2>&1; then
            vivado_root="$(cygpath -m "$vivado_root")"
            out="$(cygpath -m "$out")"
            xvlog_bin="$(cygpath -m "$xvlog_bin")"
            xelab_bin="$(cygpath -m "$xelab_bin")"
            xsim_bin="$(cygpath -m "$xsim_bin")"
        fi
        if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
            xsim_coverage_root="${XSIM_COVERAGE_DIR:-$out/coverage}"
            if [[ "$xsim_coverage_root" != /* && "$xsim_coverage_root" != [A-Za-z]:/* ]]; then
                xsim_coverage_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/$xsim_coverage_root"
            fi
            if [[ "$xsim_coverage_root" == *[[:space:]]* ]]; then
                echo "XSIM_COVERAGE_DIR must not contain whitespace: $xsim_coverage_root" >&2
                return 2
            fi
            xsim_coverage_root="$(xsim_coverage_native_path "$xsim_coverage_root")"
            xsim_coverage_name="${top}_${log_name%.log}"
            xsim_coverage_name="${xsim_coverage_name//[^a-zA-Z0-9_.-]/_}"
            xsim_coverage_checksum="$(printf '%s' "$top|$log_name|$plusargs|$defines" | cksum)"
            xsim_coverage_checksum="${xsim_coverage_checksum%% *}"
            xsim_coverage_name="${xsim_coverage_name}_${xsim_coverage_checksum}"
            xsim_snapshot="unified_$xsim_coverage_name"
            xsim_coverage_args=(--cc_type sbct --cov_db_dir "$xsim_coverage_root"
                --cov_db_name "$xsim_coverage_name")
            if [[ -n "${XSIM_CC_EXCLUSION_FILE:-}" ]]; then
                xsim_coverage_args+=(-ccExclusionFile "$XSIM_CC_EXCLUSION_FILE")
            fi
            mkdir -p "$xsim_coverage_root"
        fi
    else
        echo "usage: eda_run xsim|icarus ..." >&2
        return 2
    fi

    for define in $defines; do
        if [[ "$simulator" == "xsim" ]]; then
            define_args+=("--define" "$define")
        else
            define_args+=("-D$define")
        fi
    done
    plusargs="$(printf '%s' "$plusargs" | xargs)"

    if [[ "$simulator" == "xsim" ]]; then
        local converted_sources=()
        local project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
        for source in "${sources[@]}"; do
            if [[ "$source" != /* ]]; then
                source="$project_root/$source"
            fi
            if command -v cygpath >/dev/null 2>&1; then
                converted_sources+=("$(cygpath -m "$source")")
            else
                converted_sources+=("$source")
            fi
        done
        sources=("${converted_sources[@]}")
        if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
            xsim_coverage_print_command xvlog "$xvlog_bin" --sv --work xil_defaultlib \
                "${define_args[@]}" "${sources[@]}"
        fi
        rm -rf "$out/xsim.dir/$xsim_snapshot/obj"
        set +e
        (cd "$out" && "$xvlog_bin" --sv --work xil_defaultlib "${define_args[@]}" \
            "${sources[@]}") >"$out/${top}_compile.log" 2>&1
        status=$?
        set -e
        if [[ $status -ne 0 ]] ||
           grep -Eq 'FATAL_ERROR|ERROR:|Error:' "$out/${top}_compile.log"; then
            cat "$out/${top}_compile.log" >&2
            [[ $status -ne 0 ]] && return "$status"
            return 1
        fi
        if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
            xsim_coverage_print_command xelab "$xelab_bin" "xil_defaultlib.$top" \
                --snapshot "$xsim_snapshot" "${xsim_coverage_args[@]}"
        fi
        set +e
        (cd "$out" && "$xelab_bin" "xil_defaultlib.$top" --snapshot "$xsim_snapshot" \
            "${xsim_coverage_args[@]}") >"$out/${top}_elaborate.log" 2>&1
        status=$?
        set -e
        if [[ $status -ne 0 ]] ||
           grep -Eq 'FATAL_ERROR|ERROR:|Error:' "$out/${top}_elaborate.log"; then
            cat "$out/${top}_elaborate.log" >&2
            [[ $status -ne 0 ]] && return "$status"
            return 1
        fi
        if [[ "${XSIM_COVERAGE:-0}" == "1" ]]; then
            xsim_coverage_print_command xsim "$xsim_bin" "$xsim_snapshot" $plusargs \
                --runall --log "$out/$log_name"
        fi
        set +e
        (cd "$out" && "$xsim_bin" "$xsim_snapshot" $plusargs --runall --log "$out/$log_name") \
            >"$out/${top}_console.log" 2>&1
        status=$?
        set -e
    else
        local vvp_args=("$out/${top}.vvp")
        if [[ -n "$plusargs" ]]; then
            vvp_args+=("${plusargs//-testplusarg /+}")
        fi
        set +e
        iverilog -g2012 -s "$top" -o "$out/${top}.vvp" \
            "${define_args[@]}" "${sources[@]}" >"$out/${top}_compile.log" 2>&1
        status=$?
        set -e
        if [[ $status -ne 0 ]] || grep -Eq 'error:|Error:|ERROR:' "$out/${top}_compile.log"; then
            cat "$out/${top}_compile.log" >&2
            [[ $status -ne 0 ]] && return "$status"
            return 1
        fi
        set +e
        vvp "${vvp_args[@]}" >"$out/$log_name" 2>&1
        status=$?
        set -e
    fi

    if [[ ! -f "$out/$log_name" ]]; then
        echo "$top did not create $out/$log_name" >&2
        return 1
    fi
    if grep -Eq 'Fatal:|FATAL:|FATAL_ERROR|ERROR:|Error:|Error-' "$out/$log_name"; then
        echo "$top emitted a fatal/error diagnostic; see $out/$log_name" >&2
        return 1
    fi
    marker_count="$(grep -c "$marker" "$out/$log_name" || true)"
    if [[ $status -ne 0 || $marker_count -ne 1 ]]; then
        echo "$top failed: status=$status marker_count=$marker_count; see $out/$log_name" >&2
        return 1
    fi
    if [[ "$simulator" == "xsim" && "${XSIM_COVERAGE:-0}" == "1" ]] &&
       [[ ! -s "$xsim_coverage_root/xsim.codeCov/$xsim_coverage_name/xsim.CCInfo" ]]; then
        echo "$top did not create a nonempty XSIM coverage database: $xsim_coverage_root/xsim.codeCov/$xsim_coverage_name" >&2
        return 1
    fi
    echo "PASS: $top simulator=$simulator log=$out/$log_name"
    if [[ "$simulator" == "xsim" && "${XSIM_COVERAGE:-0}" == "1" ]]; then
        echo "XSIM_COVERAGE_DB: $xsim_coverage_root/xsim.codeCov/$xsim_coverage_name"
    fi
}
