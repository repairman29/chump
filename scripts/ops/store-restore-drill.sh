#!/usr/bin/env bash
# Rust-Twin: crates/chump-gap-store/src/lib.rs
# store-restore-drill.sh — RESILIENT-2282: prove the newest backup is restorable.
# Copies the newest <state-dir>/backups/state-*.db into a scratch dir, opens it
# (sqlite integrity + gaps count; with CHUMP_DRILL_BIN set, also the current chump
# binary via `gap list`), prints the gaps count, and emits store_backup_ok, or
# store_backup_stale (newest backup > 36h old / none / unrestorable) which pages.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CHUMP_REPO_ROOT:-$(cd "$HERE/../.." && pwd)}"
# shellcheck source=../coord/lib/state-store.sh
. "$REPO_ROOT/scripts/coord/lib/state-store.sh"
DB="${CHUMP_STATE_DB:-$(chump_state_db "$REPO_ROOT")}"
BDIR="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
MAX_AGE_H="${CHUMP_STORE_BACKUP_MAX_AGE_H:-36}"
# scanner-anchor: "kind":"store_backup_ok"
# scanner-anchor: "kind":"store_backup_stale"
emit() { mkdir -p "$(dirname "$AMBIENT")"; printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:+,$2}" >>"$AMBIENT"; }
stale() {
  echo "store-restore-drill: STALE: $1" >&2
  emit store_backup_stale "\"reason\":\"$1\",\"max_age_h\":$MAX_AGE_H"
  if [[ -f "$REPO_ROOT/scripts/coord/lib/notify-operator.sh" ]]; then
    ( . "$REPO_ROOT/scripts/coord/lib/notify-operator.sh"; CHUMP_NOTIFY_KIND=store_backup_stale CHUMP_NOTIFY_SEVERITY=halt notify_operator "store_backup_stale: $1 (RESILIENT-2282)" ) >/dev/null 2>&1 || true
  fi
  exit 1
}
NEWEST="$(ls -1 "$BDIR"/state-[0-9]*.db 2>/dev/null | sort | tail -1)"
[[ -n "$NEWEST" ]] || stale "no backups in $BDIR"
AGE_H=$(( ( $(date +%s) - $(stat -c %Y "$NEWEST") ) / 3600 ))
(( AGE_H <= MAX_AGE_H )) || stale "newest backup $NEWEST is ${AGE_H}h old"
SCRATCH="$(mktemp -d)"; trap 'rm -rf "$SCRATCH"' EXIT
cp "$NEWEST" "$SCRATCH/state.db"
[[ "$(sqlite3 "$SCRATCH/state.db" 'PRAGMA integrity_check;')" == "ok" ]] || stale "restored copy of $NEWEST fails integrity_check"
COUNT="$(sqlite3 "$SCRATCH/state.db" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null)" || stale "restored copy has no readable gaps table"
if [[ -n "${CHUMP_DRILL_BIN:-}" ]]; then
  CHUMP_STATE_DB="$SCRATCH/state.db" "$CHUMP_DRILL_BIN" gap list --status open >/dev/null 2>&1 || stale "current binary cannot open restored $NEWEST"
fi
echo "store-restore-drill: OK newest=$NEWEST age_h=$AGE_H gaps=$COUNT"
emit store_backup_ok "\"file\":\"$NEWEST\",\"gaps\":$COUNT,\"source\":\"drill\""
