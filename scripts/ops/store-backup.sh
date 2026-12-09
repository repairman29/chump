#!/usr/bin/env bash
# Rust-Twin: crates/chump-gap-store/src/lib.rs
# store-backup.sh — RESILIENT-2282: daily sqlite .backup of the canonical gap store
# + weekly offsite copy to Drive (rclone) with a listing receipt.
#
#   store-backup.sh [--offsite]    --offsite forces the Drive copy (default: Sundays)
#
# Writes  <state-dir>/backups/state-YYYYMMDD.db  (keep CHUMP_STORE_BACKUP_KEEP=14)
# and     <state-dir>/backups/last-count        (gaps count, consumed by store-guard.sh)
# Refuses to snapshot (and to move last-count) if the live store has collapsed —
# a backup of a wiped store must never replace a good one.
# Offsite: CHUMP_STORE_RCLONE_CMD (default `rclone`; on the Mac set to `ssh slim rclone`)
# copies to CHUMP_STORE_RCLONE_REMOTE (default gdrive:chump-store-backups), then
# `lsl` of the remote is the receipt (name + mtime), saved to backups/offsite-receipt.txt.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CHUMP_REPO_ROOT:-$(cd "$HERE/../.." && pwd)}"
# shellcheck source=../coord/lib/state-store.sh
. "$REPO_ROOT/scripts/coord/lib/state-store.sh"
# shellcheck source=../coord/lib/store-guard.sh
. "$REPO_ROOT/scripts/coord/lib/store-guard.sh"

DB="${CHUMP_STATE_DB:-$(chump_state_db "$REPO_ROOT")}"
BDIR="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
KEEP="${CHUMP_STORE_BACKUP_KEEP:-14}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
DATE="${CHUMP_STORE_BACKUP_DATE:-$(date -u +%Y%m%d)}"
# scanner-anchor: "kind":"store_backup_ok"
# scanner-anchor: "kind":"store_backup_offsite_failed"
emit() { mkdir -p "$(dirname "$AMBIENT")"; printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:+,$2}" >>"$AMBIENT"; }

[[ -f "$DB" ]] || { echo "store-backup: no store at $DB" >&2; exit 2; }
mkdir -p "$BDIR"
store_guard_check "$DB" "$BDIR" || { echo "store-backup: refusing to snapshot a collapsed store" >&2; exit 3; }

OUT="$BDIR/state-$DATE.db"
rm -f "$OUT.tmp"
sqlite3 "$DB" ".backup '$OUT.tmp'" || { echo "store-backup: .backup failed" >&2; rm -f "$OUT.tmp"; exit 1; }
[[ "$(sqlite3 "$OUT.tmp" 'PRAGMA integrity_check;' 2>/dev/null)" == "ok" ]] || { echo "store-backup: integrity_check failed" >&2; rm -f "$OUT.tmp"; exit 1; }
mv -f "$OUT.tmp" "$OUT"
COUNT="$(sqlite3 "$OUT" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null || echo 0)"
printf '%s\n' "$COUNT" >"$BDIR/last-count"
echo "store-backup: wrote $OUT gaps=$COUNT"

# retention: keep newest $KEEP dated snapshots
ls -1 "$BDIR"/state-[0-9]*.db 2>/dev/null | sort -r | tail -n +"$((KEEP + 1))" | while read -r old; do rm -f "$old"; done

# weekly offsite (Sunday) or forced
if [[ "${1:-}" == "--offsite" || "$(date -u +%u)" == "7" ]]; then
  RC="${CHUMP_STORE_RCLONE_CMD:-rclone}"
  REMOTE="${CHUMP_STORE_RCLONE_REMOTE:-gdrive:chump-store-backups}"
  # shellcheck disable=SC2086
  if $RC copyto "$OUT" "$REMOTE/state-$DATE.db" && $RC lsl "$REMOTE" >"$BDIR/offsite-receipt.txt" 2>&1 \
     && grep -q "state-$DATE.db" "$BDIR/offsite-receipt.txt"; then
    echo "store-backup: offsite receipt ($REMOTE):"; cat "$BDIR/offsite-receipt.txt"
  else
    echo "store-backup: OFFSITE FAILED to $REMOTE" >&2
    emit store_backup_offsite_failed "\"remote\":\"$REMOTE\""
    exit 4
  fi
fi
emit store_backup_ok "\"file\":\"$OUT\",\"gaps\":$COUNT,\"source\":\"backup\""
