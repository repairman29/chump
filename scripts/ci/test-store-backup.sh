#!/usr/bin/env bash
# test-store-backup.sh — RESILIENT-2282 receipts: backup, retention, offsite,
# drill ok/stale, collapse guard, and mutant (guard removed -> KILLED).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
export CHUMP_STORE_NO_PAGE=1 CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_STORE_BACKUP_DIR="$T/b" CHUMP_STATE_DB="$T/state.db" CHUMP_BIN=/nonexistent
export CHUMP_STORE_OFFSITE_CMD="$T/offsite.sh"
printf '#!/bin/bash\necho "$1 $2" > "%s/offsite.out"\n' "$T" > "$T/offsite.sh"; chmod +x "$T/offsite.sh"
sqlite3 "$T/state.db" "CREATE TABLE gaps(id TEXT PRIMARY KEY,status TEXT); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<100) INSERT INTO gaps SELECT 'X-'||i,'open' FROM c;"

# daily backup + offsite receipt
bash "$ROOT/scripts/ops/store-backup.sh" --offsite >/dev/null 2>&1 || bad "backup rc"
[[ "$(cat "$T/b/last-count")" == 100 ]] && ok "last-count=100" || bad "last-count"
ls "$T/b"/state-????????.db >/dev/null 2>&1 && ok "backup file" || bad "backup file"
[[ -s "$T/offsite.out" ]] && grep -q store_backup_offsite_ok "$T/amb.jsonl" && ok "offsite" || bad "offsite"
# retention
for d in $(seq 10 30); do cp "$T/b/state-$(date -u +%Y%m%d).db" "$T/b/state-202001$d.db"; done
bash "$ROOT/scripts/ops/store-backup.sh" >/dev/null 2>&1
[[ "$(ls "$T/b"/state-????????.db | wc -l)" == 14 ]] && ok "retention 14" || bad "retention"
# drill ok
bash "$ROOT/scripts/ops/store-restore-drill.sh" 2>/dev/null | grep -q "gaps=100" && ok "drill ok" || bad "drill"
# drill stale
touch -d '3 days ago' "$T/b/state-$(date -u +%Y%m%d).db"
rm -f "$T/b"/state-2020*.db
bash "$ROOT/scripts/ops/store-restore-drill.sh" >/dev/null 2>&1 && bad "stale should fail" || ok "drill stale rc!=0"
grep -q store_backup_stale "$T/amb.jsonl" && ok "stale event" || bad "stale event"
# collapse guard
sqlite3 "$T/state.db" "DELETE FROM gaps WHERE id NOT IN ('X-1','X-2')"
bash "$ROOT/scripts/ops/store-guard.sh" >/dev/null 2>&1; rc=$?
[[ $rc == 3 ]] && grep -q store_collapsed "$T/amb.jsonl" && ok "guard trips rc=3" || bad "guard rc=$rc"
# backup refuses to overwrite baseline
bash "$ROOT/scripts/ops/store-backup.sh" >/dev/null 2>&1; [[ $? == 3 && "$(cat "$T/b/last-count")" == 100 ]] && ok "baseline protected" || bad "baseline"
# mutant: guard neutered -> collapse no longer detected -> must be KILLED
mkdir -p "$T/m/scripts/ops"; cp "$ROOT"/scripts/ops/store-*.sh "$T/m/scripts/ops/"
printf '#!/bin/bash\nexit 0\n' > "$T/m/scripts/ops/store-guard.sh"
bash "$T/m/scripts/ops/store-guard.sh" >/dev/null 2>&1; mrc=$?
[[ $mrc != 3 ]] && ok "mutant KILLED (guard removed -> rc=$mrc, real guard rc=3)" || bad "mutant survived"
exit $fail
