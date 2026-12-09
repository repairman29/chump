#!/usr/bin/env bash
# test-registry-snapshot.sh — RESILIENT-1902
#
# Verifies:
#   1. registry-snapshot.sh pushes refs/stash/registry/<date> to a fixture
#      origin, writes a local gz copy + last-push receipt, emits
#      registry_snapshot_ok.
#   2. `chump registry restore --from refs/stash/registry/<date> --into <db>`
#      rebuilds a db whose gaps count matches the source.
#   3. `chump registry restore --from <local-gz> --into <db>` does the same
#      from the local copy.
#   4. retention: pushing >14 dated snapshots keeps only the newest 14 refs on
#      origin and the newest 14 local gz files.
#   5. fleet-doctor's registry-snapshot check: missing receipt -> fail,
#      backdated (>36h) receipt -> fail, fresh receipt -> pass.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/ci/lib/discover-chump-bin.sh"

fail=0
ok()  { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; fail=1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

git init --bare -q "$T/origin.git"
mkdir -p "$T/repo/.chump"
git -C "$T/repo" init -q
git -C "$T/repo" remote add origin "$T/origin.git"
git -C "$T/repo" -c user.email=a@b.com -c user.name=a commit --allow-empty -q -m init
git -C "$T/repo" push -q origin HEAD:refs/heads/main

sqlite3 "$T/repo/.chump/state.db" \
  "CREATE TABLE gaps(id TEXT PRIMARY KEY, status TEXT); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<50) INSERT INTO gaps SELECT 'G-'||i,'open' FROM c;"

run_snapshot() {  # <date>
  CHUMP_REPO_ROOT="$T/repo" CHUMP_STATE_DB="$T/repo/.chump/state.db" \
    CHUMP_AMBIENT_LOG="$T/repo/.chump-locks/ambient.jsonl" \
    CHUMP_REGISTRY_SNAPSHOT_DATE="$1" \
    bash "$ROOT/scripts/ops/registry-snapshot.sh" --no-scp
}

# ── 1. snapshot pushes + local copy + receipt + ambient ────────────────────
out="$(run_snapshot 2026-12-01 2>&1)"
grep -q "pushed refs/stash/registry/2026-12-01 gaps=50" <<<"$out" && ok "snapshot push reports gaps=50" || bad "snapshot push: $out"
git -C "$T/origin.git" for-each-ref 'refs/stash/registry/' | grep -q "refs/stash/registry/2026-12-01" \
  && ok "ref landed on origin" || bad "ref missing on origin"
[[ -f "$T/repo/.chump/snapshots/state-2026-12-01.db.gz" ]] && ok "local gz copy written" || bad "local gz copy missing"
[[ "$(cat "$T/repo/.chump/snapshots/last-push")" == "2026-12-01" ]] && ok "receipt written" || bad "receipt wrong/missing"
grep -q '"kind":"registry_snapshot_ok".*"gaps":50' "$T/repo/.chump-locks/ambient.jsonl" && ok "ambient emitted" || bad "ambient missing"

# ── 2. restore from the git ref (run inside the fixture repo so `git fetch`
#    targets the fixture origin, not the real checkout's remote) ───────────
out="$(cd "$T/repo" && "$CHUMP_BIN" registry restore --from refs/stash/registry/2026-12-01 --into "$T/restored-ref.db" --json 2>&1)"
grep -q '"gaps":50' <<<"$out" && ok "restore --from ref reports gaps=50" || bad "restore --from ref: $out"
n="$(sqlite3 "$T/restored-ref.db" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null)"
[[ "$n" == "50" ]] && ok "restored db (ref) has 50 gaps (matches source)" || bad "restored db (ref) count=$n"

# ── 3. restore from the local gz copy ───────────────────────────────────────
out="$("$CHUMP_BIN" registry restore --from "$T/repo/.chump/snapshots/state-2026-12-01.db.gz" --into "$T/restored-local.db" --json 2>&1)"
n="$(sqlite3 "$T/restored-local.db" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null)"
[[ "$n" == "50" ]] && ok "restored db (local gz) has 50 gaps (matches source)" || bad "restored db (local gz): $out count=$n"

# ── 4. retention: 16 dated snapshots -> keep newest 14 locally + on origin ──
for d in $(seq -w 2 16); do run_snapshot "2026-12-$d" >/dev/null 2>&1 || bad "snapshot day $d"; done
local_n=$(ls "$T/repo/.chump/snapshots"/state-2026-12-*.db.gz | wc -l)
[[ "$local_n" == 14 ]] && ok "retention keeps 14 local snapshots" || bad "retention local: $local_n"
origin_n=$(git -C "$T/origin.git" for-each-ref 'refs/stash/registry/' | wc -l)
[[ "$origin_n" == 14 ]] && ok "retention keeps 14 origin refs" || bad "retention origin: $origin_n"

# ── 5. fleet-doctor registry-snapshot check ─────────────────────────────────
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/fleet-doctor-strict.sh"
reset_checks() { CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0; }

D="$T/doctor-fixture/.chump"
mkdir -p "$D"
reset_checks
CHUMP_STATE_DB="$D/state.db" check_registry_snapshot_freshness
[[ "${STATUSES[-1]}" == "fail" ]] && ok "doctor: missing receipt -> fail" || bad "doctor missing-receipt: ${STATUSES[-1]}"

mkdir -p "$D/snapshots"
echo "2026-12-01" >"$D/snapshots/last-push"
touch -d '48 hours ago' "$D/snapshots/last-push"
reset_checks
CHUMP_STATE_DB="$D/state.db" check_registry_snapshot_freshness
[[ "${STATUSES[-1]}" == "fail" ]] && ok "doctor: backdated (48h) receipt -> fail" || bad "doctor backdated: ${STATUSES[-1]}"

touch "$D/snapshots/last-push"
reset_checks
CHUMP_STATE_DB="$D/state.db" check_registry_snapshot_freshness
[[ "${STATUSES[-1]}" == "pass" ]] && ok "doctor: fresh receipt -> pass" || bad "doctor fresh: ${STATUSES[-1]}"

exit $fail
