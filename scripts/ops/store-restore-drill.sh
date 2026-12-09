#!/usr/bin/env bash
# store-restore-drill.sh — RESILIENT-2282: restore the newest backup into scratch, open it
# with the current chump binary (CHUMP_STATE_DB=scratch chump gap list), print the gaps count.
# Emits store_backup_ok, or store_backup_stale (newest backup >36h old; pages the operator).
# Env: CHUMP_STORE_BACKUP_DIR, CHUMP_STORE_STALE_SECS (129600), CHUMP_STORE_DRILL_BIN
#      (default: chump; set to "none" to skip the binary open), CHUMP_STORE_NO_PAGE.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
COMMON="$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null || true)"
MAIN="${COMMON:+$(cd "$ROOT" && cd "$COMMON/.." && pwd)}"; MAIN="${MAIN:-$ROOT}"
BK="${CHUMP_STORE_BACKUP_DIR:-$MAIN/.chump/backups}"
STALE="${CHUMP_STORE_STALE_SECS:-129600}"
BIN="${CHUMP_STORE_DRILL_BIN:-chump}"
AMB="${CHUMP_AMBIENT_LOG:-$MAIN/.chump-locks/ambient.jsonl}"
emit() { echo "{\"ts\":\"$(date -u +%FT%TZ)\",\"kind\":\"$1\"${2:+,$2}}" >> "$AMB" 2>/dev/null || true; }
page() { [ -z "${CHUMP_STORE_NO_PAGE:-}" ] && [ -f "$ROOT/scripts/coord/lib/notify-operator.sh" ] && { . "$ROOT/scripts/coord/lib/notify-operator.sh"; notify_operator "$1" >/dev/null 2>&1; }; return 0; }

newest="$(ls -1 "$BK"/state-[0-9]*.db 2>/dev/null | sort | tail -1)"
if [ -z "$newest" ]; then
  emit store_backup_stale "\"reason\":\"no_backup\""; page "store_backup_stale: no backup in $BK"
  echo "store_backup_stale: no backup"; exit 2
fi
age=$(( $(date +%s) - $(stat -c %Y "$newest" 2>/dev/null || stat -f %m "$newest") ))
if [ "$age" -gt "$STALE" ]; then
  emit store_backup_stale "\"file\":\"$(basename "$newest")\",\"age_secs\":$age"
  page "store_backup_stale: newest backup $(basename "$newest") is ${age}s old (>${STALE}s)"
  echo "store_backup_stale: $newest age=${age}s"; exit 2
fi
scratch="$(mktemp -d)"; trap 'rm -rf "$scratch"' EXIT
cp "$newest" "$scratch/state.db"
n="$(sqlite3 "$scratch/state.db" 'SELECT count(*) FROM gaps' 2>/dev/null || echo 0)"
if [ "$BIN" != none ] && command -v "$BIN" >/dev/null 2>&1; then
  CHUMP_STATE_DB="$scratch/state.db" "$BIN" gap list --status open >/dev/null 2>&1 \
    || { echo "restore drill: $BIN could not open restored db" >&2; emit store_backup_stale "\"file\":\"$(basename "$newest")\",\"reason\":\"binary_open_failed\""; exit 1; }
fi
[ "${n:-0}" -gt 0 ] || { emit store_backup_stale "\"reason\":\"zero_gaps\""; echo "restore drill: 0 gaps" >&2; exit 1; }
emit store_backup_ok "\"file\":\"$(basename "$newest")\",\"gaps\":$n,\"age_secs\":$age"
echo "restore drill ok: $(basename "$newest") gaps=$n"
