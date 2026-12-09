#!/usr/bin/env bash
# store-collapse-guard.sh — RESILIENT-2282: tick-start guard against a collapsed gap store.
# Usage: store-collapse-guard.sh [db]   (default: $CHUMP_STATE_DB or main-repo .chump/state.db)
# Compares `SELECT count(*) FROM gaps` with .chump/backups/last-count (written by
# store-backup.sh). Count < 10% of last snapshot (or gaps table unreadable while a
# snapshot exists) => emit store_collapsed, drop .chump/STORE_COLLAPSED, exit 3.
# Every organ/worker must run this first and refuse writes on non-zero.
# Env: CHUMP_STORE_COLLAPSE_PCT (default 10), CHUMP_STORE_BACKUP_DIR, CHUMP_AMBIENT_LOG.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
COMMON="$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null || true)"
MAIN="${COMMON:+$(cd "$ROOT" && cd "$COMMON/.." && pwd)}"; MAIN="${MAIN:-$ROOT}"
DB="${1:-${CHUMP_STATE_DB:-$MAIN/.chump/state.db}}"
BK="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
PCT="${CHUMP_STORE_COLLAPSE_PCT:-10}"
LAST_FILE="$BK/last-count"
[ -f "$LAST_FILE" ] || exit 0          # no snapshot yet -> nothing to compare
last="$(tr -dc '0-9' < "$LAST_FILE")"; [ -n "$last" ] && [ "$last" -gt 0 ] || exit 0
now="$(sqlite3 "$DB" 'SELECT count(*) FROM gaps' 2>/dev/null || true)"
now="${now:-0}"
if [ "$((now * 100))" -lt "$((last * PCT))" ]; then
  echo "store_collapsed: $DB has $now gaps, last snapshot $last (<${PCT}%) — refusing writes" >&2
  echo "{\"ts\":\"$(date -u +%FT%TZ)\",\"kind\":\"store_collapsed\",\"db\":\"$DB\",\"count\":$now,\"last_count\":$last}" \
    >> "${CHUMP_AMBIENT_LOG:-$MAIN/.chump-locks/ambient.jsonl}" 2>/dev/null || true
  date -u +%FT%TZ > "$(dirname "$DB")/STORE_COLLAPSED" 2>/dev/null || true
  if [ -f "$ROOT/scripts/coord/lib/notify-operator.sh" ] && [ -z "${CHUMP_STORE_NO_PAGE:-}" ]; then
    # shellcheck source=/dev/null
    . "$ROOT/scripts/coord/lib/notify-operator.sh" && notify_operator "store_collapsed: $DB has $now gaps vs $last at last snapshot — organs refusing writes" >/dev/null 2>&1 || true
  fi
  exit 3
fi
rm -f "$(dirname "$DB")/STORE_COLLAPSED" 2>/dev/null || true
exit 0
