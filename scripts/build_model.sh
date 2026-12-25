#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ ! -f "$root/reference/kcp/ikcp.c" ]; then
    echo "missing reference/kcp submodule; run: git submodule update --init --recursive" >&2
    exit 1
fi
mkdir -p "$root/build/model"

"${CC:-gcc}" -std=c99 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -fPIC -shared \
    -I"$root/reference/kcp" \
    "$root/model/kcp_ref.c" "$root/reference/kcp/ikcp.c" \
    -o "$root/build/model/libkcp_ref.so"
