#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v iverilog >/dev/null
command -v gcc >/dev/null
command -v make >/dev/null

python3 -m venv "$root/tools/wsl-venv"
"$root/tools/wsl-venv/bin/python" -m pip install --disable-pip-version-check \
    -r "$root/requirements.txt"

bash "$root/scripts/test.sh"
