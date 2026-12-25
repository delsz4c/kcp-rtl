#!/usr/bin/env python3
import argparse
from collections import defaultdict
from pathlib import Path
import re


TB_MODULES = {
    "kcp_stream_sim_endpoint",
    "kcp_stack_n8_channel",
    "kcp_duplex_network_channel",
    "kcp_rx_stream_coverage_unit",
    "kcp_tx_mss4_coverage_unit",
    "kcp_tx_stream_coverage_unit",
    "kcp_handshake_sva",
    "kcp_axis_sva",
    "kcp_axis_sva_default",
    "kcp_pkg",
}
MODULE_RE = re.compile(r"Code Coverage information of module\s*:\s*(\S+)")
SECTION_RES = {
    "statement": re.compile(r"Statement Coverage Summary for Module"),
    "branch": re.compile(r"Branch Coverage of Module"),
    "condition": re.compile(r"Condition Coverage of Module"),
    "toggle": re.compile(r"Toggle Coverage of Module"),
}
COUNT_RE = re.compile(r"[1-9][0-9]*[TF]")
COND_RESULT_RE = re.compile("__(TRUE|FALSE)$")
PARAM_RE = re.compile(r"(?:[0-9]+'[bBoOdDhH][0-9a-fA-FxXzZ_]+|\b[0-9]+\b)")


def split_row(line):
    if not line.startswith("|"):
        return None
    parts = line.split("|")
    if len(parts) < 4:
        return None
    return parts


def line_number(parts, previous):
    value = parts[1].strip()
    return int(value) if value.isdigit() else previous


def parse_report(path, statements, branches, conditions):
    module = None
    section = None
    current_line = 0
    for text in path.read_text(encoding="utf-8", errors="replace").splitlines():
        match = MODULE_RE.search(text)
        if match:
            module = match.group(1)
            if module.endswith("_default"):
                module = module[:-len("_default")]
            section = None
            current_line = 0
            continue
        if module is None:
            continue
        next_section = None
        for name, pattern in SECTION_RES.items():
            if pattern.search(text):
                next_section = name
                break
        if next_section is not None:
            section = next_section
            continue
        if module.endswith("_tb") or module in TB_MODULES:
            continue
        parts = split_row(text)
        if parts is None:
            continue
        current_line = line_number(parts, current_line)
        if section == "statement" and len(parts) >= 5:
            count_text = parts[-2].strip()
            if not count_text.isdigit():
                continue
            count = int(count_text)
            if count == 0:
                continue
            execution_text = parts[-3].strip()
            execution = int(execution_text) if execution_text.isdigit() else 0
            key = (module, current_line)
            old_total, old_covered = statements[key]
            statements[key] = (max(old_total, count), old_covered or execution > 0)
        elif section == "branch" and len(parts) >= 5:
            branch = re.match(r"\s*Branch\s+([0-9]+)", parts[3])
            if branch is None:
                continue
            key = (module, current_line, int(branch.group(1)))
            branches[key] = branches[key] or COUNT_RE.search(parts[4]) is not None
        elif section == "condition" and len(parts) >= 4:
            expression = parts[2].strip()
            match = COND_RESULT_RE.search(expression)
            if match is None or not parts[3].strip().isdigit():
                continue
            normalized = PARAM_RE.sub("#", expression)
            key = (module, current_line, normalized)
            conditions[key] = conditions[key] or int(parts[3]) > 0


def percentage(covered, total):
    return 100.0 * covered / total if total else 100.0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--per-db", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    statements = defaultdict(lambda: (0, False))
    branches = defaultdict(bool)
    conditions = defaultdict(bool)
    databases = [line.strip() for line in args.manifest.read_text().splitlines() if line.strip()]
    for database in databases:
        name = Path(database).name
        report = args.per_db / name / "report" / "codeCoverageReport" / "modinfo.txt"
        if not report.is_file():
            raise SystemExit(f"missing per-database report: {report}")
        parse_report(report, statements, branches, conditions)
    if not statements:
        raise SystemExit("no RTL statement coverage records were parsed")

    modules = sorted({module for module, _ in statements})
    totals = {"line": [0, 0], "cond": [0, 0], "branch": [0, 0]}
    rows = []
    for module in modules:
        line_total = sum(1 for name, _ in statements if name == module)
        line_covered = sum(1 for (name, _), (_, covered) in statements.items()
                           if name == module and covered)
        cond_total = sum(1 for name, *_ in conditions if name == module)
        cond_covered = sum(1 for key, covered in conditions.items()
                           if key[0] == module and covered)
        branch_total = sum(1 for name, *_ in branches if name == module)
        branch_covered = sum(1 for key, covered in branches.items()
                             if key[0] == module and covered)
        rows.append((module, line_covered, line_total, cond_covered, cond_total,
                     branch_covered, branch_total))
        for metric, covered, total in (
            ("line", line_covered, line_total),
            ("cond", cond_covered, cond_total),
            ("branch", branch_covered, branch_total),
        ):
            totals[metric][0] += covered
            totals[metric][1] += total

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as out:
        out.write("XSIM source-union RTL code coverage\n")
        out.write(f"Databases: {len(databases)}\n")
        out.write("Executable source lines, branch outcomes and condition outcomes are merged by module and source location; TB modules and SVA helpers are excluded.\n")
        out.write("Toggle coverage is not merged because XCRG uses parameter- and instance-specific bit shapes.\n\n")
        out.write(f"{'MODULE':36s} {'LINE':>18s} {'COND':>18s} {'BRANCH':>18s}\n")
        for module, line_cov, line_tot, cond_cov, cond_tot, branch_cov, branch_tot in rows:
            line = f"{line_cov}/{line_tot} {percentage(line_cov, line_tot):6.2f}%"
            cond = f"{cond_cov}/{cond_tot} {percentage(cond_cov, cond_tot):6.2f}%"
            branch = f"{branch_cov}/{branch_tot} {percentage(branch_cov, branch_tot):6.2f}%"
            out.write(f"{module:36s} {line:>18s} {cond:>18s} {branch:>18s}\n")
        out.write("\n")
        for metric in ("line", "cond", "branch"):
            covered, total = totals[metric]
            out.write(f"TOTAL {metric.upper():7s} {covered}/{total} = {percentage(covered, total):.2f}%\n")
    print(f"XSIM_SOURCE_UNION_REPORT: {args.output}")
    for metric in ("line", "cond", "branch"):
        covered, total = totals[metric]
        print(f"TOTAL {metric.upper()}: {covered}/{total} = {percentage(covered, total):.2f}%")


if __name__ == "__main__":
    main()
