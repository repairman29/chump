#!/usr/bin/env bash
# INFRA-2146: broadcast.sh warns on shell-mangled dollar amounts; single-quoted passes silently.
set -euo pipefail
cd "$(dirname "$0")/../.."
B=scripts/coord/broadcast.sh
bad="$(bash $B WARN "cost: $0.32" 2>&1 >/dev/null || true)"
grep -q 'mangled dollar amount' <<<"$bad" || { echo "FAIL: no warning on mangled input"; exit 1; }
good="$(bash $B WARN 'cost: $0.32 vs $2.20' 2>&1 >/dev/null || true)"
! grep -q 'mangled dollar amount' <<<"$good" || { echo "FAIL: false positive on single-quoted"; exit 1; }
echo "PASS"
