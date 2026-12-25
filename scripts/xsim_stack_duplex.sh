#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "${1:-}" in
    "")
        exec bash "$root/scripts/unified_all.sh" --sim xsim --only duplex
        ;;
    --credit-repro)
        shift
        exec bash "$root/scripts/unified_all.sh" --sim xsim --only duplex_credit_recovery "$@"
        ;;
    *)
        echo "usage: bash scripts/xsim_stack_duplex.sh [--credit-repro]" >&2
        exit 2
        ;;
esac
