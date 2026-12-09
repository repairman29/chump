#!/usr/bin/env bash
# test-store-backup.sh — RESILIENT-2282 receipt: backup, retention, drill, offsite,
# collapse guard, and mutant (guard removed -> test must FAIL i.e. mutant KILLED).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "ok   - $1"; }; bad() { echo "FAIL - $1"; fail=1; }
mkdir -p "$T/.chump"
DB="$T/.chump/state.db"
sqlite3 "$DB" "CREATE TABLE gaps(id TEXT PRIMARY KEY, status TEXT); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<200) INSERT INTO gaps SELECT 'G-'||i,'open' FROM c;"
export CHUMP_STATE_DB="$DB" CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_REPO_ROOT="$ROOT"
# fake rclone: copyto -> cp into a dir, lsl -> ls -l
mkdir -p "$T/remote"
cat >"$T/rclone" <<RC
#!/usr/bin/env bash
case "\$1" in copyto) cp "\$2" "$T/remote/\$(basename "\$3")";; lsl) ls -l --time-style=long-iso "$T/remote";; esac
RC
chmod +x "$T/rclone"
export CHUMP_STORE_RCLONE_CMD="$T/rclone"

# 1. retention: 16 dated snapshots -> keep 14
for d in $(seq -w 1 16); do CHUMP_STORE_BACKUP_DATE="202611$d" bash "$ROOT/scripts/ops/store-backup.sh" >/dev/null 2>&1 || bad "backup day $d"; done
n=$(ls "$T/.chump/backups"/state-2*.db | wc -l)
[[ "$n" == 14 ]] && ok "retention keeps 14" || bad "retention: $n"
[[ "$(cat "$T/.chump/backups/last-count")" == 200 ]] && ok "last-count=200" || bad "last-count"
# 2. offsite receipt
out="$(bash "$ROOT/scripts/ops/store-backup.sh" --offsite 2>&1)"
grep -q "offsite receipt" <<<"$out" && grep -q "state-" "$T/.chump/backups/offsite-receipt.txt" && ok "offsite receipt lists remote" || bad "offsite: $out"
# 3. drill
out="$(bash "$ROOT/scripts/ops/store-restore-drill.sh" 2>&1)"
grep -q "gaps=200" <<<"$out" && grep -q store_backup_ok "$T/ambient.jsonl" && ok "drill ok gaps=200" || bad "drill: $out"
# 4. stale backup -> store_backup_stale
touch -d '3 days ago' "$T/.chump/backups"/state-*.db
bash "$ROOT/scripts/ops/store-restore-drill.sh" >/dev/null 2>&1 && bad "stale not detected" || { grep -q store_backup_stale "$T/ambient.jsonl" && ok "stale detected" || bad "no stale event"; }
# 5. collapse guard: wipe to 5 gaps
run_guard() { bash -c ". '$1'; store_guard_check '$DB'" >/dev/null 2>&1; }
sqlite3 "$DB" "DELETE FROM gaps WHERE id NOT IN (SELECT id FROM gaps LIMIT 5);"
run_guard "$ROOT/scripts/coord/lib/store-guard.sh"; rc=$?
[[ $rc == 3 ]] && grep -q store_collapsed "$T/ambient.jsonl" && ok "guard refuses collapsed store (rc=3)" || bad "guard rc=$rc"
bash "$ROOT/scripts/ops/store-backup.sh" >/dev/null 2>&1; [[ $? == 3 && "$(cat "$T/.chump/backups/last-count")" == 200 ]] && ok "backup refuses collapsed store, baseline kept" || bad "backup of collapsed store"
# 6. mutant: guard neutered -> same check must now FAIL (KILLED)
sed 's/return 3/return 0/' "$ROOT/scripts/coord/lib/store-guard.sh" >"$T/mutant.sh"
run_guard "$T/mutant.sh"; [[ $? != 3 ]] && ok "mutant (guard removed) KILLED" || bad "mutant survived"
# 7. worker wiring
grep -q 'store_guard_check' "$ROOT/scripts/dispatch/worker.sh" && ok "worker.sh calls guard" || bad "worker not wired"
exit $fail
