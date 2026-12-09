#!/usr/bin/env bash
# scripts/ops/store-restore-drill.sh — RESILIENT-2282: prove the newest backup restores.
# Copies the newest backups/state-*.db into a scratch dir (never the live path), opens
# it with the current chump binary (best-effort) and sqlite3, prints the gaps count, and
# emits store_backup_ok, or store_backup_stale when the newest backup is >36h old
# (stale pages via curated Discord). Exit 0 ok, 1 stale/unreadable, 2 no backup.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/store-guard.sh"
STALE_H="${CHUMP_BACKUP_STALE_HOURS:-36}"

# shellcheck disable=SC2012
newest="$(ls -1 "$BACKUP_DIR"/state-[0-9]*.db 2>/dev/null | sort | tail -n1)"
if [[ -z "$newest" ]]; then
  # scanner-anchor: "kind":"store_backup_stale"
  store_emit store_backup_stale "\"reason\":\"no_backup\",\"dir\":\"$BACKUP_DIR\""
  store_page "store_backup_stale: no backups in $BACKUP_DIR"
  echo "drill: no backup found in $BACKUP_DIR" >&2; exit 2
fi
age_h=$(( ( $(date +%s) - $(stat -c %Y "$newest" 2>/dev/null || stat -f %m "$newest") ) / 3600 ))
scratch="$(mktemp -d)"; trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/.chump"; cp "$newest" "$scratch/.chump/state.db"
count="$(store_guard_count "$scratch/.chump/state.db")" || count=""
if [[ -z "$count" ]]; then
  store_emit store_backup_stale "\"reason\":\"unreadable\",\"path\":\"$newest\""
  store_page "store_backup_stale: newest backup $newest is unreadable"
  echo "drill: $newest unreadable" >&2; exit 1
fi
bin="${CHUMP_BIN:-$(command -v chump 2>/dev/null || true)}"
if [[ -n "$bin" ]]; then
  if CHUMP_STATE_DB="$scratch/.chump/state.db" "$bin" gap list --status open >/dev/null 2>&1; then
    echo "drill: chump binary opened restored store"
  else
    echo "drill: WARN chump binary could not list the restored store" >&2
  fi
else
  echo "drill: chump binary not on PATH — sqlite-only check"
fi
echo "drill: restored $newest (age ${age_h}h) gaps=$count"
if [[ "$age_h" -gt "$STALE_H" ]]; then
  store_emit store_backup_stale "\"reason\":\"age\",\"path\":\"$newest\",\"age_hours\":$age_h,\"gaps\":$count"
  store_page "store_backup_stale: newest backup is ${age_h}h old (>${STALE_H}h): $newest"
  exit 1
fi
store_emit store_backup_ok "\"path\":\"$newest\",\"gaps\":$count,\"age_hours\":$age_h,\"drill\":true"
exit 0
