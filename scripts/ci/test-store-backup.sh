#!/usr/bin/env bash
# test-store-backup.sh — RESILIENT-2282 receipt: backup, retention, restore drill, collapse guard,
# and mutant (guard neutered -> test must FAIL, i.e. mutant KILLED).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_STORE_NO_PAGE=1 CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_STORE_DRILL_BIN=none
export CHUMP_STORE_BACKUP_DIR="$T/.chump/backups"
mkdir -p "$T/.chump"; DB="$T/.chump/state.db"; export CHUMP_STATE_DB="$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT PRIMARY KEY, status TEXT); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<100) INSERT INTO gaps SELECT 'G-'||i,'open' FROM c;"
fail() { echo "FAIL: $*" >&2; exit 1; }
run_all() { # $1 = guard script path
  rm -rf "$T/.chump/backups" "$T/.chump/STORE_COLLAPSED"; : > "$CHUMP_AMBIENT_LOG"
  cp "$ROOT/scripts/ops/store-backup.sh" "$T/store-backup.sh"; cp "$1" "$T/store-collapse-guard.sh"
  bash "$T/store-backup.sh" >/dev/null || fail "backup"
  [ "$(cat "$T/.chump/backups/last-count")" = 100 ] || fail "last-count"
  bash "$ROOT/scripts/ops/store-restore-drill.sh" >/dev/null || fail "drill"
  grep -q store_backup_ok "$CHUMP_AMBIENT_LOG" || fail "store_backup_ok not emitted"
  # collapse: wipe to 5 gaps -> guard must exit non-zero and emit
  sqlite3 "$DB" "DELETE FROM gaps WHERE id NOT IN ('G-1','G-2','G-3','G-4','G-5')"
  bash "$T/store-collapse-guard.sh" "$DB" 2>/dev/null && fail "guard did not refuse collapsed store"
  grep -q store_collapsed "$CHUMP_AMBIENT_LOG" || fail "store_collapsed not emitted"
  bash "$T/store-backup.sh" >/dev/null 2>&1 && fail "backup overwrote with collapsed store"
  sqlite3 "$DB" "CREATE TABLE IF NOT EXISTS x(a)"; return 0
}
# retention
mkdir -p "$T/.chump/backups"; for i in $(seq 1 20); do touch "$T/.chump/backups/state-202601$(printf %02d $i).db"; done
CHUMP_STORE_BACKUP_KEEP=14 bash "$ROOT/scripts/ops/store-backup.sh" >/dev/null || fail "retention backup"
[ "$(ls "$T"/.chump/backups/state-*.db | wc -l)" = 14 ] || fail "retention != 14"
# stale
rm -rf "$T/.chump/backups"; mkdir -p "$T/.chump/backups"; sqlite3 "$DB" "SELECT 1" >/dev/null
cp "$DB" "$T/.chump/backups/state-20200101.db"; touch -d '3 days ago' "$T/.chump/backups/state-20200101.db"
bash "$ROOT/scripts/ops/store-restore-drill.sh" >/dev/null && fail "stale backup not flagged"
grep -q store_backup_stale "$CHUMP_AMBIENT_LOG" || fail "store_backup_stale not emitted"
# real guard passes
run_all "$ROOT/scripts/ops/store-collapse-guard.sh" || exit 1
# mutant: guard removed (always exit 0) must be caught
sqlite3 "$DB" "DELETE FROM gaps"; sqlite3 "$DB" "WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<100) INSERT INTO gaps SELECT 'G-'||i,'open' FROM c"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/noguard.sh"
if ( run_all "$T/noguard.sh" ) >/dev/null 2>&1; then echo "FAIL: mutant SURVIVED" >&2; exit 1; fi
echo "OK: backup/retention/drill/stale/guard verified; mutant (guard removed) KILLED"
