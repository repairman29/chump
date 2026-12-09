#!/usr/bin/env bash
# scripts/ci/test-store-backup.sh — RESILIENT-2282 receipt: backup, retention, offsite
# receipt, restore drill, stale detection, collapse guard + mutant (guard removed -> KILLED).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "ok   $*"; }; bad() { echo "FAIL $*"; fail=1; }
export CHUMP_BACKUP_NO_PAGE=1 CHUMP_AMBIENT_LOG="$T/ambient.jsonl"
export CHUMP_STORE_DB="$T/.chump/state.db" CHUMP_BACKUP_DIR="$T/.chump/backups"
mkdir -p "$T/.chump"
sqlite3 "$CHUMP_STORE_DB" "CREATE TABLE gaps (id TEXT PRIMARY KEY, status TEXT); WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<200) INSERT INTO gaps SELECT 'X-'||i,'open' FROM n;"

bash "$ROOT/scripts/ops/store-backup.sh" --no-offsite >/dev/null 2>&1 \
  && [[ "$(sqlite3 "$CHUMP_BACKUP_DIR/state-$(date -u +%Y%m%d).db" 'select count(*) from gaps')" == 200 ]] \
  && ok "daily backup has 200 gaps" || bad "daily backup"
[[ "$(cat "$CHUMP_BACKUP_DIR/last-count")" == 200 ]] && ok "last-count=200" || bad "last-count"
grep -q '"kind":"store_backup_ok"' "$T/ambient.jsonl" && ok "store_backup_ok emitted" || bad "store_backup_ok"

# retention 14
for d in $(seq 1 20); do cp "$CHUMP_BACKUP_DIR/state-$(date -u +%Y%m%d).db" "$CHUMP_BACKUP_DIR/state-2020$(printf %02d $((d % 12 + 1)))$(printf %02d $d).db"; done
bash "$ROOT/scripts/ops/store-backup.sh" --no-offsite >/dev/null 2>&1
[[ "$(ls "$CHUMP_BACKUP_DIR"/state-[0-9]*.db | wc -l)" -le 14 ]] && ok "retention <=14" || bad "retention"

# offsite receipt with a fake rclone
mkdir -p "$T/bin"; cat > "$T/bin/rclone" <<'R'
#!/usr/bin/env bash
case "$1" in copyto) cp "$2" "$FAKE_REMOTE_DIR/$(basename "$3")";; lsl) ls -l --time-style=long-iso "$FAKE_REMOTE_DIR";; esac
R
chmod +x "$T/bin/rclone"; mkdir -p "$T/remote"
PATH="$T/bin:$PATH" FAKE_REMOTE_DIR="$T/remote" bash "$ROOT/scripts/ops/store-backup.sh" --offsite >/dev/null 2>&1
grep -q "state-$(date -u +%Y%m%d).db" "$CHUMP_BACKUP_DIR/offsite-receipt.txt" 2>/dev/null && ok "offsite receipt lists remote file+mtime" || bad "offsite receipt"

# restore drill
bash "$ROOT/scripts/ops/store-restore-drill.sh" 2>&1 | grep -q "gaps=200" && ok "drill prints gaps=200" || bad "drill"
# stale
touch -d '3 days ago' "$CHUMP_BACKUP_DIR"/state-*.db
bash "$ROOT/scripts/ops/store-restore-drill.sh" >/dev/null 2>&1; [[ $? -eq 1 ]] && grep -q store_backup_stale "$T/ambient.jsonl" && ok "stale detected" || bad "stale"

# collapse guard
sqlite3 "$CHUMP_STORE_DB" "DELETE FROM gaps WHERE id NOT IN ('X-1','X-2')"
bash "$ROOT/scripts/ops/lib/store-guard.sh" check >/dev/null 2>&1; [[ $? -ne 0 ]] && grep -q store_collapsed "$T/ambient.jsonl" && ok "guard refuses collapsed store" || bad "guard"
bash "$ROOT/scripts/ops/store-backup.sh" --no-offsite >/dev/null 2>&1; [[ $? -eq 3 && "$(cat "$CHUMP_BACKUP_DIR/last-count")" == 200 ]] && ok "backup refuses to snapshot a collapsed store" || bad "backup-on-collapse"

# mutant: guard neutered -> this test must notice (KILLED)
sed 's/^store_guard_check() {/store_guard_check() { return 0;/' "$ROOT/scripts/ops/lib/store-guard.sh" > "$T/mut.sh"
bash "$T/mut.sh" check >/dev/null 2>&1 && ok "mutant (guard removed) KILLED — collapsed store passes only without the guard" || bad "mutant survived"

[[ $fail -eq 0 ]] && echo "PASS" || { echo "FAILED"; exit 1; }
