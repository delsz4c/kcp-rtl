#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
coverage_root="${XSIM_COVERAGE_DIR:-$root/build/xsim_coverage}"
if [[ "$coverage_root" != /* && "$coverage_root" != [A-Za-z]:/* ]]; then
    coverage_root="$root/$coverage_root"
fi
if [[ -z "$coverage_root" || "$coverage_root" == "/" || "$coverage_root" == [A-Za-z]:/ ]]; then
    echo "invalid XSIM_COVERAGE_DIR: $coverage_root" >&2
    exit 2
fi
if [[ "$coverage_root" == *[[:space:]]* ]]; then
    echo "XSIM_COVERAGE_DIR must not contain whitespace: $coverage_root" >&2
    exit 2
fi
coverage_root="${coverage_root%/}"
native_path() {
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
coverage_root="$(native_path "$coverage_root")"

find_xcrg() {
    local candidate
    local vivado_root="${VIVADO_ROOT:-}"
    local candidates=()
    if [[ -n "$vivado_root" ]]; then
        candidates+=("$vivado_root/bin/xcrg.bat" "$vivado_root/bin/xcrg")
    fi
    if command -v xcrg.bat >/dev/null 2>&1; then
        command -v xcrg.bat
        return 0
    fi
    if command -v xcrg >/dev/null 2>&1; then
        command -v xcrg
        return 0
    fi
    if [[ -z "$vivado_root" ]] && command -v xvlog >/dev/null 2>&1; then
        vivado_root="$(cd "$(dirname "$(command -v xvlog)")/.." && pwd)"
        candidates+=("$vivado_root/bin/xcrg.bat" "$vivado_root/bin/xcrg")
    fi
    for candidate in "${candidates[@]}"; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    echo "xcrg is required; set VIVADO_ROOT or add xcrg to PATH" >&2
    return 2
}

xcrg_bin="$(find_xcrg)"
code_cov_root="$coverage_root/xsim.codeCov"
report_dir="$coverage_root/report"
report_text_dir="$report_dir/codeCoverageReport"
per_db_root="$coverage_root/per_db"
union_report="$coverage_root/rtl_source_union.txt"
unified_log="$coverage_root/unified.log"
xcrg_log="$coverage_root/xcrg.log"
xcrg_console_log="$coverage_root/xcrg_console.log"
db_manifest="$coverage_root/databases.txt"
commands_log="$coverage_root/commands.log"

print_command() {
    local command_line
    printf -v command_line ' %q' "$@"
    printf 'XSIM_COVERAGE COMMAND:%s\n' "$command_line" | tee -a "$commands_log"
}

mkdir -p "$coverage_root"
rm -rf -- "$code_cov_root" "$report_dir" "$per_db_root"
rm -f -- "$unified_log" "$xcrg_log" "$xcrg_console_log" "$db_manifest" "$commands_log" "$union_report"
: > "$commands_log"

printf 'XSIM_COVERAGE_DIR: %s\n' "$coverage_root"
printf 'XSIM_COVERAGE_XCRG: %s\n' "$xcrg_bin"
unified_command=(env XSIM_COVERAGE=1 "XSIM_COVERAGE_DIR=$coverage_root"
    bash "$root/scripts/unified_all.sh" --sim xsim "$@")
print_command "${unified_command[@]}"
set +e
"${unified_command[@]}" 2>&1 | tee "$unified_log"
unified_status=$?
set -e
grep '^XSIM_COVERAGE ' "$unified_log" >> "$commands_log" || true
if [[ $unified_status -ne 0 ]]; then
    echo "XSIM compilation/simulation failed; see $unified_log" >&2
    exit "$unified_status"
fi
if ! grep -q '^XSIM_ALL_PASS stages=' "$unified_log"; then
    echo "XSIM success marker missing; see $unified_log" >&2
    exit 1
fi

mapfile -t expected_dbs < <(sed -n 's/^XSIM_COVERAGE_DB: //p' "$unified_log")
if [[ ${#expected_dbs[@]} -eq 0 ]]; then
    echo "no XSIM coverage databases were registered by this run" >&2
    exit 1
fi

declare -A db_seen=()
for db in "${expected_dbs[@]}"; do
    if [[ "$db" != "$code_cov_root/"* || "${db%/*}" != "$code_cov_root" ]]; then
        echo "unexpected XSIM coverage database path: $db" >&2
        exit 1
    fi
    if [[ -n "${db_seen[$db]+present}" ]]; then
        echo "duplicate XSIM coverage database path: $db" >&2
        exit 1
    fi
    db_seen["$db"]=1
    if [[ ! -d "$db" ]]; then
        echo "missing XSIM coverage database: $db" >&2
        exit 1
    fi
    if [[ ! -s "$db/xsim.CCInfo" ]]; then
        echo "empty XSIM coverage database: $db" >&2
        exit 1
    fi
done

mapfile -t actual_dbs < <(find "$code_cov_root" -mindepth 1 -maxdepth 1 -type d -print | LC_ALL=C sort)
if [[ ${#actual_dbs[@]} -ne ${#expected_dbs[@]} ]]; then
    echo "XSIM coverage database count mismatch: registered=${#expected_dbs[@]} found=${#actual_dbs[@]}" >&2
    exit 1
fi
for db in "${actual_dbs[@]}"; do
    if [[ -z "${db_seen[$db]+present}" ]]; then
        echo "unregistered XSIM coverage database found: $db" >&2
        exit 1
    fi
done

printf '%s\n' "${actual_dbs[@]}" > "$db_manifest"
printf 'XSIM_COVERAGE_DB_LIST count=%d:\n' "${#actual_dbs[@]}"
printf '  %s\n' "${actual_dbs[@]}"

if [[ "${XSIM_COVERAGE_NATIVE_MERGE:-0}" == "1" ]]; then
    xcrg_command=("$xcrg_bin")
    for db in "${actual_dbs[@]}"; do
        xcrg_command+=(-cov_db_dir "$coverage_root" -cov_db_name "${db##*/}")
    done
    xcrg_command+=(-merge_dir "$coverage_root" -merge_db_name merged
        -report_dir "$report_dir" -report_format text -log "$xcrg_log")
    print_command "${xcrg_command[@]}"
    set +e
    "${xcrg_command[@]}" > "$xcrg_console_log" 2>&1
    xcrg_status=$?
    set -e
    if [[ -s "$xcrg_log" ]]; then
        cat "$xcrg_log"
    else
        cat "$xcrg_console_log"
    fi
    if [[ $xcrg_status -ne 0 ]]; then
        echo "XCRG failed with status $xcrg_status; see $xcrg_log and $xcrg_console_log" >&2
        exit "$xcrg_status"
    fi
    if [[ ! -s "$code_cov_root/merged/xsim.CCInfo" ]]; then
        echo "XCRG did not create a nonempty merged coverage database" >&2
        exit 1
    fi
    for report_file in dashboard.txt modinfo.txt; do
        if [[ ! -s "$report_text_dir/$report_file" ]]; then
            echo "XCRG did not generate a nonempty $report_file" >&2
            exit 1
        fi
    done
else
    echo "XSIM_COVERAGE_NOTE: native XCRG merge disabled; per-database source union is the primary report"
fi

for db in "${actual_dbs[@]}"; do
    name="${db##*/}"
    per_db="$per_db_root/$name"
    mkdir -p "$per_db/xsim.codeCov"
    cp -r "$db" "$per_db/xsim.codeCov/"
    per_db_command=("$xcrg_bin" -cov_db_dir "$per_db" -cov_db_name "$name"
        -report_dir "$per_db/report" -report_format text -log "$per_db/xcrg.log")
    print_command "${per_db_command[@]}"
    set +e
    "${per_db_command[@]}" > "$per_db/console.log" 2>&1
    per_db_status=$?
    set -e
    if [[ $per_db_status -ne 0 || ! -s "$per_db/report/codeCoverageReport/modinfo.txt" ]]; then
        echo "XCRG failed for $name; see $per_db/console.log" >&2
        exit 1
    fi
done
if command -v python3 >/dev/null 2>&1; then
    python_bin=python3
elif command -v python >/dev/null 2>&1; then
    python_bin=python
else
    echo "Python is required for the source-union coverage report" >&2
    exit 2
fi
union_command=("$python_bin" "$root/scripts/xsim_coverage_union.py" "$db_manifest"
    --per-db "$per_db_root" --output "$union_report")
print_command "${union_command[@]}"
"${union_command[@]}"
printf 'XSIM_COVERAGE_SOURCE_UNION: %s\n' "$union_report"

if [[ "${XSIM_COVERAGE_NATIVE_MERGE:-0}" == "1" ]]; then
    printf 'XSIM_COVERAGE_MERGED_DB: %s\n' "$code_cov_root/merged"
    printf 'XSIM_COVERAGE_REPORT: %s\n' "$report_text_dir"
fi
printf 'XSIM_COVERAGE_DB_MANIFEST: %s\n' "$db_manifest"
printf 'XSIM_COVERAGE_COMMAND_LOG: %s\n' "$commands_log"
if [[ "${XSIM_COVERAGE_NATIVE_MERGE:-0}" == "1" ]]; then
    printf 'XSIM_COVERAGE_XCRG_LOG: %s\n' "$xcrg_log"
fi
printf 'XSIM_COVERAGE_PASS databases=%d\n' "${#actual_dbs[@]}"
