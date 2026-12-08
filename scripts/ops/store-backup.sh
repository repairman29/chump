#!/usr/bin/env bash
# scripts/ops/store-backup.sh — RESILIENT-2282: daily sqlite .backup of the
# canonical gap store + weekly offsite (rclone gdrive) copy with receipt.
#
# Daily: sqlite3 .backup -> $BDIR/state-YYYYMMDD.db, keep 14, record gaps count
# in $BDIR/last-count (only if the live count has NOT collapsed — never let a
# wiped store become the new baseline), emit store_backup_ok.
# Weekly (or --offsite): rclone copy newest backup to gdrive:chump-store-backups
# (directly, or via `ssh slim rclone` when rclone is not local) and write a
# receipt listing the remote + mtime.
#
# Usage: store-backup.sh [--offsite] [--dry-run]
# Env: CHUMP_STATE_DB, CHUMP_STORE_BACKUP_DIR, CHUMP_STORE_BACKUP_KEEP (14),
#      CHUMP_STORE_OFFSITE_REMOTE (gdrive:chump-store-backups),
#      CHUMP_STORE_OFFSITE_SSH (slim), CHUMP_STORE_OFFSITE_DAYS (7),
#      CHUMP_STORE_OFFSITE_CMD (override transport, for tests), CHUMP_AMBIENT_LOG
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DB="${CHUMP_STATE_DB:-$HOME/chump/.chump/state.db}"
BDIR="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
KEEP="${CHUMP_STORE_BACKUP_KEEP:-14}"
REMOTE="${CHUMP_STORE_OFFSITE_REMOTE:-gdrive:chump-store-backups}"
SSHHOST="${CHUMP_STORE_OFFSITE_SSH:-slim}"
OFFSITE_DAYS="${CHUMP_STORE_OFFSITE_DAYS:-7}"
LOG="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
FORCE_OFFSITE=0
for a in "$@"; do case "$a" in --offsite) FORCE_OFFSITE=1;; esac; done

emit() { mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
  printf '{"ts":"%s","kind":"%s",%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "$LOG" 2>/dev/null || true; }

[[ -f "$DB" ]] || { echo "store-backup: no db at $DB" >&2; exit 1; }
mkdir -p "$BDIR"

# Never bless a collapsed store as the baseline.
bash "$HERE/store-guard.sh" || { echo "store-backup: guard tripped, not backing up" >&2; exit 3; }

out="$BDIR/state-$(date -u +%Y%m%d).db"
tmp="$out.tmp.$$"
rm -f "$tmp"
if ! sqlite3 "$DB" ".backup '$tmp'"; then rm -f "$tmp"; emit store_backup_stale "\"reason\":\"backup_failed\""; exit 1; fi
n="$(sqlite3 "$tmp" 'SELECT count(*) FROM gaps' 2>/dev/null || echo "")"
if [[ -z "$n" ]]; then rm -f "$tmp"; emit store_backup_stale "\"reason\":\"backup_unreadable\""; exit 1; fi
mv -f "$tmp" "$out"
echo "$n" > "$BDIR/last-count"
# retention
ls -1 "$BDIR"/state-????????.db 2>/dev/null | sort | head -n -"$KEEP" | xargs -r rm -f
emit store_backup_ok "\"file\":\"$out\",\"gaps\":$n,\"bytes\":$(stat -c %s "$out" 2>/dev/null || echo 0)"
echo "store-backup: $out gaps=$n"

# ── weekly offsite ──
stamp="$BDIR/last-offsite"
age_ok=0
if [[ -f "$stamp" ]]; then
  [[ -n "$(find "$stamp" -mtime -"$OFFSITE_DAYS" 2>/dev/null)" ]] && age_ok=1
fi
if (( FORCE_OFFSITE )) || (( ! age_ok )); then
  rc=0
  if [[ -n "${CHUMP_STORE_OFFSITE_CMD:-}" ]]; then
    "$CHUMP_STORE_OFFSITE_CMD" "$out" "$REMOTE" || rc=$?
  elif command -v rclone >/dev/null 2>&1; then
    rclone copyto "$out" "$REMOTE/$(basename "$out")" && rclone lsl "$REMOTE" > "$BDIR/offsite-receipt.txt" || rc=$?
  else
    scp -q "$out" "$SSHHOST:/tmp/$(basename "$out")" \
      && ssh "$SSHHOST" "rclone copyto /tmp/$(basename "$out") $REMOTE/$(basename "$out") && rm -f /tmp/$(basename "$out") && rclone lsl $REMOTE" > "$BDIR/offsite-receipt.txt" || rc=$?
  fi
  if (( rc == 0 )); then touch "$stamp"; emit store_backup_offsite_ok "\"remote\":\"$REMOTE\",\"file\":\"$(basename "$out")\""
    echo "store-backup: offsite ok ($REMOTE); receipt $BDIR/offsite-receipt.txt"
  else emit store_backup_stale "\"reason\":\"offsite_failed\",\"rc\":$rc"; echo "store-backup: offsite FAILED rc=$rc" >&2; exit 2; fi
fi
