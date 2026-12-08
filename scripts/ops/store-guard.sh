#!/usr/bin/env bash
# scripts/ops/store-guard.sh — RESILIENT-2282 AC4: tick-start collapse guard.
#
# Compares the canonical gap store's gaps count against the last known-good
# snapshot count (.chump/backups/last-count, written by store-backup.sh). If the
# count collapsed to <10% of that snapshot (>90% drop), the store is treated as
# wiped (2026-12-08: a 36 KB fixture replaced a ~15k-gap store): emit
# store_collapsed, page via the curated Discord queue, and exit 3 so the
# calling organ REFUSES to write / migrate a stub.
#
# Usage (at the top of any organ tick):
#   scripts/ops/store-guard.sh || exit $?        # exit 0 ok, 3 collapsed
# Env: CHUMP_STATE_DB, CHUMP_STORE_BACKUP_DIR, CHUMP_AMBIENT_LOG,
#      CHUMP_STORE_COLLAPSE_PCT (default 10)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DB="${CHUMP_STATE_DB:-$HOME/chump/.chump/state.db}"
BDIR="${CHUMP_STORE_BACKUP_DIR:-$(dirname "$DB")/backups}"
LOG="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
PCT="${CHUMP_STORE_COLLAPSE_PCT:-10}"

[[ -s "$BDIR/last-count" ]] || exit 0          # no snapshot yet: nothing to compare
last="$(tr -dc '0-9' < "$BDIR/last-count")"
[[ -n "$last" && "$last" -gt 0 ]] || exit 0
now="$(sqlite3 "$DB" 'SELECT count(*) FROM gaps' 2>/dev/null || echo 0)"
now="${now:-0}"

if (( now * 100 < last * PCT )); then
  mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
  printf '{"ts":"%s","kind":"store_collapsed","db":"%s","gaps_now":%s,"gaps_last":%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$DB" "$now" "$last" >> "$LOG" 2>/dev/null || true
  echo "store-guard: STORE COLLAPSED gaps=$now vs last snapshot=$last — refusing writes (RESILIENT-2282)" >&2
  if [[ -z "${CHUMP_STORE_NO_PAGE:-}" && -f "$ROOT/scripts/coord/lib/notify-operator.sh" ]]; then
    # shellcheck disable=SC1091
    source "$ROOT/scripts/coord/lib/notify-operator.sh"
    CHUMP_NOTIFY_KIND=store_collapsed notify_operator \
      "STORE COLLAPSED: $DB has $now gaps (last snapshot $last). Organs refusing writes. Restore from .chump/backups." >/dev/null 2>&1 || true
  fi
  exit 3
fi
exit 0
