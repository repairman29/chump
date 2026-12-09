#!/usr/bin/env bash
# scripts/ops/store-backup.sh — RESILIENT-2282: backup organ for the canonical gap store.
#
# INCIDENT 2026-12-08: the 40 MB canonical state.db was overwritten by a 36 KB test
# fixture and nothing backed it up (newest copy was 5 weeks old). This organ:
#   * takes a consistent `sqlite3 .backup` to <backups>/state-YYYYMMDD.db (keep 14)
#   * REFUSES to snapshot (and refuses to refresh last-count) when the live store's
#     gaps count collapsed >90% vs backups/last-count -> store_collapsed + page
#   * weekly offsite copy via rclone (directly, or `ssh slim rclone`) with a receipt
#     that lists the remote + mtime (backups/offsite-receipt.txt)
#
# Usage: store-backup.sh [--offsite] [--no-offsite]
# Env:   CHUMP_STORE_DB (default $HOME/chump/.chump/state.db), CHUMP_BACKUP_DIR,
#        CHUMP_BACKUP_KEEP (14), CHUMP_BACKUP_REMOTE (gdrive:chump-store-backups),
#        CHUMP_BACKUP_SSH (e.g. slim — run rclone there instead of locally),
#        CHUMP_BACKUP_OFFSITE_DAYS (7), CHUMP_BACKUP_NO_PAGE=1 (tests)
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/store-guard.sh
source "$SCRIPT_DIR/lib/store-guard.sh"

KEEP="${CHUMP_BACKUP_KEEP:-14}"
REMOTE="${CHUMP_BACKUP_REMOTE:-gdrive:chump-store-backups}"
OFFSITE_DAYS="${CHUMP_BACKUP_OFFSITE_DAYS:-7}"
force_offsite=0; no_offsite=0
for a in "$@"; do case "$a" in --offsite) force_offsite=1;; --no-offsite) no_offsite=1;; esac; done

[[ -f "$STORE_DB" ]] || { echo "store-backup: no store at $STORE_DB" >&2; exit 2; }
mkdir -p "$BACKUP_DIR"

# Guard first: never rotate a good backup out for a collapsed store.
if ! store_guard_check; then
  echo "store-backup: store collapsed — NOT snapshotting; keeping existing backups" >&2
  exit 3
fi

stamp="$(date -u +%Y%m%d)"
dest="$BACKUP_DIR/state-$stamp.db"
tmp="$dest.tmp.$$"
rm -f "$tmp"
if ! sqlite3 "$STORE_DB" ".backup '$tmp'" 2>/dev/null; then
  rm -f "$tmp"; echo "store-backup: sqlite3 .backup failed" >&2; exit 1
fi
count="$(store_guard_count "$tmp")"
if [[ -z "$count" ]]; then rm -f "$tmp"; echo "store-backup: backup unreadable" >&2; exit 1; fi
mv -f "$tmp" "$dest"
printf '%s\n' "$count" > "$BACKUP_DIR/last-count"

# Retention: keep the newest $KEEP state-YYYYMMDD.db.
# shellcheck disable=SC2012
ls -1 "$BACKUP_DIR"/state-[0-9]*.db 2>/dev/null | sort -r | tail -n +"$((KEEP + 1))" | while read -r old; do rm -f "$old"; done

# scanner-anchor: "kind":"store_backup_ok"
store_emit store_backup_ok "\"path\":\"$dest\",\"gaps\":$count,\"bytes\":$(wc -c < "$dest" | tr -d ' ')"
echo "store-backup: ok $dest gaps=$count"

# ---- weekly offsite ----
do_offsite=$force_offsite
marker="$BACKUP_DIR/offsite-last"
if [[ $no_offsite -eq 0 && $do_offsite -eq 0 ]]; then
  if [[ ! -f "$marker" ]] || [[ -n "$(find "$marker" -mtime +"$((OFFSITE_DAYS - 1))" 2>/dev/null)" ]]; then do_offsite=1; fi
fi
[[ $no_offsite -eq 1 ]] && do_offsite=0
if [[ $do_offsite -eq 1 ]]; then
  rc=(rclone); [[ -n "${CHUMP_BACKUP_SSH:-}" ]] && rc=(ssh "$CHUMP_BACKUP_SSH" rclone)
  receipt="$BACKUP_DIR/offsite-receipt.txt"
  ok=0
  if [[ -n "${CHUMP_BACKUP_SSH:-}" ]]; then
    # slim has no access to this box's disk: stream the file over ssh into rclone rcat.
    ssh "$CHUMP_BACKUP_SSH" rclone rcat "$REMOTE/state-$stamp.db" < "$dest" 2>/dev/null && ok=1
  else
    "${rc[@]}" copyto "$dest" "$REMOTE/state-$stamp.db" 2>/dev/null && ok=1
  fi
  if [[ $ok -eq 1 ]]; then
    { echo "# offsite receipt $(date -u +%Y-%m-%dT%H:%M:%SZ) remote=$REMOTE"; "${rc[@]}" lsl "$REMOTE" 2>&1; } > "$receipt"
    touch "$marker"
    # scanner-anchor: "kind":"store_backup_offsite_ok"
    store_emit store_backup_offsite_ok "\"remote\":\"$REMOTE\",\"file\":\"state-$stamp.db\""
    echo "store-backup: offsite ok -> $REMOTE (receipt $receipt)"
  else
    echo "store-backup: offsite FAILED ($REMOTE)" >&2
    # scanner-anchor: "kind":"store_backup_offsite_failed"
    store_emit store_backup_offsite_failed "\"remote\":\"$REMOTE\""
  fi
fi
exit 0
