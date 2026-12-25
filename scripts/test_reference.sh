#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/build/reference_kcp"
python_bin="${PYTHON:-python3}"
if [ ! -f "$root/reference/kcp/test.cpp" ]; then
    echo "missing reference/kcp submodule; run: git submodule update --init --recursive" >&2
    exit 1
fi
mkdir -p "$out"

"${CXX:-g++}" -std=c++11 -O2 -Wall -Wextra \
    "$root/reference/kcp/test.cpp" -o "$out/kcp_test"
printf '\n\n\n' | "$out/kcp_test" > "$out/official_test.log"

"$python_bin" - "$out/official_test.log" <<'PY'
from collections import Counter
from pathlib import Path
import re
import sys

text = Path(sys.argv[1]).read_text(encoding="utf-8")
if "ERROR" in text:
    raise SystemExit("official KCP test reported ERROR")
received = Counter(re.findall(r"\[RECV\] mode=(\d+)", text))
results = re.findall(r"^(default|normal|fast) mode result", text, re.MULTILINE)
assert all(received[str(mode)] >= 1001 for mode in range(3)), received
assert results == ["default", "normal", "fast"], results
print("PASS: official KCP C/C++ default/normal/fast, "
      f"{sum(received.values())} echoed messages")
PY
