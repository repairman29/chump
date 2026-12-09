#!/usr/bin/env bash
# test-registry-snapshot.sh — RESILIENT-1902 receipt: daily off-node
# registry-snapshot.sh push to refs/stash/registry/<date>, retention, and
# fleet-doctor's registry-snapshot-freshness check (including the backdated
# mutant-killer case). `chump registry restore` round-trip is covered
# separately by binary integration (requires a built `chump`; this script
# proves the shell+doctor half, which doesn't).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "ok   - $1"; }; bad() { echo "FAIL - $1"; fail=1; }

# bare remote standing in for origin, plus a local clone that is the repo
# registry-snapshot.sh operates in.
BARE="$T/origin.git"
git init -q --bare "$BARE"
REPO="$T/repo"
git clone -q "$BARE" "$REPO"
git -C "$REPO" config user.email test@test.local
git -C "$REPO" config user.name test
echo init > "$REPO/README.md"
git -C "$REPO" add -A && git -C "$REPO" commit -q -m init
git -C "$REPO" push -q origin main

mkdir -p "$REPO/.chump"
DB="$REPO/.chump/state.db"
sqlite3 "$DB" "CREATE TABLE gaps(id TEXT PRIMARY KEY, status TEXT); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<50) INSERT INTO gaps SELECT 'G-'||i,'open' FROM c;"
export CHUMP_STATE_DB="$DB" CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_REPO_ROOT="$ROOT" CHUMP_REGISTRY_GIT_ROOT="$REPO"

# 1. snapshot pushes refs/stash/registry/<date> and writes a local gz
CHUMP_REGISTRY_SNAPSHOT_DATE="2026-12-01" bash "$ROOT/scripts/ops/registry-snapshot.sh" >"$T/registry-snapshot.out" 2>&1
out="$(cat "$T/registry-snapshot.out")"
if echo "$out" | grep -q "pushed refs/stash/registry/2026-12-01" \
   && git -C "$BARE" show-ref --verify --quiet refs/stash/registry/2026-12-01 \
   && [[ -f "$REPO/.chump/registry-snapshots/state-2026-12-01.db.gz" ]]; then
    ok "snapshot pushes refs/stash/registry/<date> and keeps a local gz"
else
    bad "snapshot push: $out"
fi
grep -q '"kind":"registry_snapshot_ok"' "$T/ambient.jsonl" && ok "registry_snapshot_ok emitted" || bad "no registry_snapshot_ok event"

# 2. 3 consecutive days land (AC1)
for d in 2026-12-02 2026-12-03; do
    CHUMP_REGISTRY_SNAPSHOT_DATE="$d" bash "$ROOT/scripts/ops/registry-snapshot.sh" >/dev/null 2>&1 || bad "snapshot $d failed"
    git -C "$BARE" show-ref --verify --quiet "refs/stash/registry/$d" || bad "missing ref for $d"
done
ok "3 consecutive daily snapshots all landed on origin"

# 3. retention: keep newest N local dated snapshots
for d in 2026-12-04 2026-12-05 2026-12-06; do
    CHUMP_REGISTRY_SNAPSHOT_DATE="$d" bash "$ROOT/scripts/ops/registry-snapshot.sh" >/dev/null 2>&1
done
CHUMP_REGISTRY_SNAPSHOT_DATE="2026-12-07" CHUMP_REGISTRY_SNAPSHOT_KEEP=3 bash "$ROOT/scripts/ops/registry-snapshot.sh" >/dev/null 2>&1
n="$(ls "$REPO/.chump/registry-snapshots"/state-2026-12-*.db.gz 2>/dev/null | wc -l)"
[[ "$n" == 3 ]] && ok "retention keeps newest 3" || bad "retention: expected 3, got $n"

# 4. fleet-doctor registry-snapshot-freshness check: fresh → pass
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/fleet-doctor-strict.sh"
last_status() { printf '%s' "${STATUSES[-1]:-}"; }
last_detail() { printf '%s' "${DETAILS[-1]:-}"; }

REPO_ROOT="$REPO"
check_registry_snapshot_freshness
[[ "$(last_status)" == "pass" ]] && ok "doctor: fresh snapshot → pass" || bad "doctor: expected pass, got $(last_status) $(last_detail)"

# 5. backdated file → fail (AC3 + mutant-killer: a check that ignores mtime would still pass here)
touch -d '2 days ago' "$REPO/.chump/registry-snapshots"/state-2026-12-*.db.gz
CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0
check_registry_snapshot_freshness
if [[ "$(last_status)" == "fail" ]] && [[ "$(last_detail)" == *"old"* ]]; then
    ok "doctor: backdated (>36h) snapshot → FAIL"
else
    bad "doctor: expected fail on backdated snapshot, got $(last_status) $(last_detail)"
fi

# 6. no snapshot dir at all → fail
EMPTY="$T/empty-repo"; mkdir -p "$EMPTY/.chump"
CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0
REPO_ROOT="$EMPTY" CHUMP_STATE_DB="$EMPTY/.chump/state.db" check_registry_snapshot_freshness
[[ "$(last_status)" == "fail" ]] && ok "doctor: no snapshot at all → FAIL" || bad "doctor: expected fail on missing snapshots"

exit $fail
