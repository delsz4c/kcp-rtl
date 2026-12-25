#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python_bin="${PYTHON:-python3}"
simulator="${SIM:-icarus}"

"$root/scripts/build_model.sh"
PYTHONPATH="$root/model${PYTHONPATH:+:$PYTHONPATH}" \
    "$python_bin" -m unittest discover -s "$root/model" -p 'test_*.py' -v
bash "$root/scripts/unified_all.sh" --sim "$simulator" "$@"
