#!/usr/bin/env bash
# scripts/ops/store-restore-drill.sh — RESILIENT-2282 AC3: restore drill.
# Copies the newest backup into scratch, opens it with the CURRENT chump binary
# (CHUMP_STATE_DB pinned to the scratch copy), counts gaps, prints the count.
# Emits store_backup_ok (fresh, <=36h) or store_backup_stale (older / missing /
# unreadable); stale pages via the curated Discord queue.
# Env: CHUMP_STATE_DB, CHUMP_STORE_BACKUP_DIR, CHUMP_BIN, CHUMP_STORE_STALE_H (36)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DB="${CHUMP_STATE_DB:-$HOME/chump/.chump/state.db}"
BDIR="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
LOG="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
STALE_H="${CHUMP_STORE_STALE_H:-36}"
BIN="${CHUMP_BIN:-$(command -v chump || true)}"

emit() { mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
  printf '{"ts":"%s","kind":"%s",%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "$LOG" 2>/dev/null || true; }
stale() {
  emit store_backup_stale "\"reason\":\"$1\""
  echo "store-restore-drill: STALE ($1)" >&2
  if [[ -z "${CHUMP_STORE_NO_PAGE:-}" && -f "$ROOT/scripts/coord/lib/notify-operator.sh" ]]; then
    # shellcheck disable=SC1091
    source "$ROOT/scripts/coord/lib/notify-operator.sh"
    CHUMP_NOTIFY_KIND=store_backup_stale notify_operator "Gap-store backup STALE ($1) in $BDIR" >/dev/null 2>&1 || true
  fi
  exit 1
}

newest="$(ls -1 "$BDIR"/state-????????.db 2>/dev/null | sort | tail -1)"
[[ -n "$newest" ]] || stale "no_backup"
age_h=$(( ( $(date +%s) - $(stat -c %Y "$newest") ) / 3600 ))
scratch="$(mktemp -d)"; trap 'rm -rf "$scratch"' EXIT
cp "$newest" "$scratch/state.db"
n="$(sqlite3 "$scratch/state.db" 'SELECT count(*) FROM gaps' 2>/dev/null)" || stale "unreadable"
if [[ -n "$BIN" && -x "$BIN" ]]; then
  CHUMP_STATE_DB="$scratch/state.db" "$BIN" gap list --status open >/dev/null 2>&1 \
    || stale "binary_cannot_open"
else
  echo "store-restore-drill: no chump binary; sqlite-only check" >&2
fi
echo "store-restore-drill: $newest gaps=$n age_h=$age_h"
(( age_h <= STALE_H )) || stale "age_${age_h}h"
emit store_backup_ok "\"file\":\"$newest\",\"gaps\":$n,\"age_h\":$age_h,\"drill\":true"
