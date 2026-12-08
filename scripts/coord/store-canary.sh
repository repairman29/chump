#!/usr/bin/env bash
# scripts/coord/store-canary.sh — RESILIENT-2283 AC4.
# Detects the canonical gap store being REPLACED (inode change), the 2026-12-08
# wipe class: emits kind=store_replaced to ambient.jsonl and pages the operator
# through the curated Discord path (operator-recall.sh --condition STORE_REPLACED).
# Run from a timer (backup timer / launchd / systemd). Idempotent: state file
# holds the last-seen inode; first run just records it.
#   CHUMP_CANONICAL_STORE  store path   (default $HOME/chump/.chump/state.db)
#   CHUMP_STORE_CANARY_STATE  state file (default <store dir>/.store-canary.inode)
#   CHUMP_AMBIENT_LOG      ambient log
#   CHUMP_STORE_CANARY_NO_PAGE=1  emit only
set -uo pipefail
STORE="${CHUMP_CANONICAL_STORE:-${HOME:-/nonexistent}/chump/.chump/state.db}"
STATE="${CHUMP_STORE_CANARY_STATE:-$(dirname "$STORE")/.store-canary.inode}"
AMB="${CHUMP_AMBIENT_LOG:-$(dirname "$STORE")/../.chump-locks/ambient.jsonl}"
[[ -e "$STORE" ]] || { echo "store-canary: $STORE absent" >&2; exit 0; }
sig() { stat -c '%i' "$STORE" 2>/dev/null || stat -f '%i' "$STORE"; }
size() { stat -c '%s' "$STORE" 2>/dev/null || stat -f '%z' "$STORE"; }
now="$(sig)"; sz="$(size)"
if [[ ! -f "$STATE" ]]; then printf '%s %s\n' "$now" "$sz" >"$STATE"; exit 0; fi
read -r prev prev_sz <"$STATE"
if [[ "$prev" == "$now" ]]; then printf '%s %s\n' "$now" "$sz" >"$STATE"; exit 0; fi
mkdir -p "$(dirname "$AMB")" 2>/dev/null
printf '{"ts":"%s","kind":"store_replaced","store":"%s","old_inode":"%s","new_inode":"%s","old_size":"%s","new_size":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$STORE" "$prev" "$now" "${prev_sz:-?}" "$sz" >>"$AMB"
printf '%s %s\n' "$now" "$sz" >"$STATE"
if [[ "${CHUMP_STORE_CANARY_NO_PAGE:-}" != "1" ]]; then
    bash "$(dirname "${BASH_SOURCE[0]}")/../dispatch/operator-recall.sh" --condition STORE_REPLACED \
        --reason "canonical gap store replaced (inode $prev -> $now, size ${prev_sz:-?} -> $sz): $STORE" >/dev/null 2>&1 || true
fi
exit 0
