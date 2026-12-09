#!/usr/bin/env bash
# store-backup.sh — RESILIENT-2282: daily sqlite .backup of the canonical gap store.
# Writes <db dir>/backups/state-YYYYMMDD.db, keeps CHUMP_STORE_BACKUP_KEEP (14),
# records .chump/backups/last-count, and (weekly, or --offsite) copies offsite via
# rclone (direct, or `ssh slim rclone` when CHUMP_STORE_OFFSITE_SSH=slim) and writes
# a receipt listing the remote + mtime. Refuses to snapshot a collapsed store.
# Env: CHUMP_STATE_DB, CHUMP_STORE_BACKUP_DIR, CHUMP_STORE_BACKUP_KEEP,
#      CHUMP_STORE_OFFSITE_REMOTE (default gdrive:chump-store-backups),
#      CHUMP_STORE_OFFSITE_SSH, CHUMP_STORE_RCLONE (rclone bin), CHUMP_AMBIENT_LOG.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
COMMON="$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null || true)"
MAIN="${COMMON:+$(cd "$ROOT" && cd "$COMMON/.." && pwd)}"; MAIN="${MAIN:-$ROOT}"
DB="${CHUMP_STATE_DB:-$MAIN/.chump/state.db}"
BK="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
KEEP="${CHUMP_STORE_BACKUP_KEEP:-14}"
REMOTE="${CHUMP_STORE_OFFSITE_REMOTE:-gdrive:chump-store-backups}"
RCLONE="${CHUMP_STORE_RCLONE:-rclone}"
AMB="${CHUMP_AMBIENT_LOG:-$MAIN/.chump-locks/ambient.jsonl}"
OFFSITE=0; [ "${1:-}" = "--offsite" ] && OFFSITE=1
[ "$(date +%u)" = 7 ] && OFFSITE=1     # weekly: Sundays
emit() { echo "{\"ts\":\"$(date -u +%FT%TZ)\",\"kind\":\"$1\"${2:+,$2}}" >> "$AMB" 2>/dev/null || true; }

[ -f "$DB" ] || { echo "store-backup: no db at $DB" >&2; exit 1; }
mkdir -p "$BK"
# Never overwrite good history with a collapsed store.
bash "$HERE/store-collapse-guard.sh" "$DB" || exit 3
out="$BK/state-$(date +%Y%m%d).db"
tmp="$out.tmp.$$"
sqlite3 "$DB" ".backup '$tmp'" || { rm -f "$tmp"; echo "store-backup: .backup failed" >&2; exit 1; }
n="$(sqlite3 "$tmp" 'SELECT count(*) FROM gaps' 2>/dev/null || echo 0)"
[ "${n:-0}" -gt 0 ] || { rm -f "$tmp"; echo "store-backup: backup has 0 gaps — discarding" >&2; exit 1; }
mv -f "$tmp" "$out"
echo "$n" > "$BK/last-count"
# retention
ls -1 "$BK"/state-[0-9]*.db 2>/dev/null | sort -r | tail -n +"$((KEEP + 1))" | xargs -r rm -f
echo "store-backup: $out gaps=$n"

if [ "$OFFSITE" = 1 ]; then
  rc() { if [ -n "${CHUMP_STORE_OFFSITE_SSH:-}" ]; then ssh "$CHUMP_STORE_OFFSITE_SSH" "$RCLONE" "$@"; else "$RCLONE" "$@"; fi; }
  if [ -n "${CHUMP_STORE_OFFSITE_SSH:-}" ]; then
    stage="/tmp/chump-store-offsite-$$.db"
    scp -q "$out" "$CHUMP_STORE_OFFSITE_SSH:$stage" && src="$stage" || src=""
  else src="$out"; fi
  if [ -n "$src" ] && rc copyto "$src" "$REMOTE/$(basename "$out")" \
     && listing="$(rc lsl "$REMOTE" 2>&1)"; then
    printf '%s\n' "$listing" > "$BK/offsite-receipt.txt"
    emit store_offsite_ok "\"remote\":\"$REMOTE\",\"file\":\"$(basename "$out")\""
    echo "store-backup: offsite ok -> $REMOTE (receipt $BK/offsite-receipt.txt)"
  else
    emit store_offsite_failed "\"remote\":\"$REMOTE\""
    echo "store-backup: offsite FAILED" >&2
  fi
  [ -n "${stage:-}" ] && ssh "$CHUMP_STORE_OFFSITE_SSH" rm -f "$stage" 2>/dev/null
fi
exit 0
