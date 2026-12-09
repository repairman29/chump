#!/usr/bin/env bash
# RESILIENT-2283 AC4: inode-change canary for the canonical gap store.
# Run from a timer (or the backup timer). Emits kind=store_replaced to ambient
# when the state.db inode changes between runs; the curated Discord pager picks
# the event up. Usage: store-replaced-canary.sh [--db PATH] [--stamp PATH]
set -uo pipefail
DB="${CHUMP_CANONICAL_STATE_DB:-$HOME/chump/.chump/state.db}"
STAMP="${CHUMP_STORE_CANARY_STAMP:-$HOME/.chump/store-inode.stamp}"
AMB="${CHUMP_AMBIENT_LOG:-.chump-locks/ambient.jsonl}"
while [[ $# -gt 0 ]]; do case "$1" in --db) DB="$2"; shift 2;; --stamp) STAMP="$2"; shift 2;; *) shift;; esac; done
cur="$(stat -c '%i' "$DB" 2>/dev/null || echo absent)"
mkdir -p "$(dirname "$STAMP")"
prev="$(cat "$STAMP" 2>/dev/null || true)"
echo "$cur" >"$STAMP"
if [[ -n "$prev" && "$prev" != "$cur" ]]; then
    mkdir -p "$(dirname "$AMB")"
    printf '{"ts":"%s","kind":"store_replaced","db":"%s","old_inode":"%s","new_inode":"%s","size":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$DB" "$prev" "$cur" "$(stat -c '%s' "$DB" 2>/dev/null || echo 0)" >>"$AMB"
    echo "store_replaced: $DB inode $prev -> $cur" >&2
    exit 2
fi
exit 0
