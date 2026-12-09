#!/usr/bin/env bash
# test-registry-snapshot.sh — RESILIENT-1902
#
# Verifies:
#   1. scripts/ops/registry-snapshot.sh writes a local state-<date>.db.gz,
#      enforces retention, and pushes refs/stash/registry/<date> to origin
#      for 3 consecutive simulated days (AC1).
#   2. `chump registry restore` is wired (src/commands/registry_restore.rs
#      registers "registry" via the self-registration interface) — the
#      actual restore-from-snapshot/row-count behavior (AC2) is covered by
#      cargo unit tests in that file, not re-proven here in bash.
#   3. fleet-doctor-strict.sh's check_registry_snapshot(): no snapshot dir →
#      fail; fresh snapshot → pass; backdated (>36h) snapshot → fail (AC3).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "ok   - $1"; }; bad() { echo "FAIL - $1"; fail=1; }

# ── Fixture repo: bare "origin" + a working checkout with its own state.db ──
REMOTE="$T/origin.git"
git init --bare -q "$REMOTE"
WORK="$T/work"
mkdir -p "$WORK/.chump"
git init -q "$WORK"
git -C "$WORK" remote add origin "$REMOTE"
git -C "$WORK" config user.email test@test
git -C "$WORK" config user.name test
echo seed >"$WORK/README.md"
git -C "$WORK" add README.md
git -C "$WORK" commit -q -m seed

DB="$WORK/.chump/state.db"
sqlite3 "$DB" "CREATE TABLE gaps(id TEXT PRIMARY KEY, status TEXT); WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<50) INSERT INTO gaps SELECT 'G-'||i,'open' FROM c;"

export CHUMP_REPO_ROOT="$ROOT" CHUMP_REGISTRY_GIT_ROOT="$WORK" CHUMP_STATE_DB="$DB" CHUMP_AMBIENT_LOG="$T/ambient.jsonl"

# ── Test 1 (AC1): 3 consecutive daily snapshots push 3 distinct refs ───────
for d in 20261207 20261208 20261209; do
    CHUMP_REGISTRY_SNAPSHOT_DATE="$d" bash "$ROOT/scripts/ops/registry-snapshot.sh" >"$T/out-$d.log" 2>&1
    rc=$?
    [[ $rc -eq 0 ]] || { bad "snapshot day $d exited $rc: $(cat "$T/out-$d.log")"; }
done
REFS="$(git -C "$WORK" ls-remote origin 'refs/stash/registry/*' 2>/dev/null | awk '{print $2}' | sort)"
EXPECT="refs/stash/registry/20261207
refs/stash/registry/20261208
refs/stash/registry/20261209"
if [[ "$REFS" == "$EXPECT" ]]; then
    ok "3 consecutive daily snapshots each landed on their own refs/stash/registry/<date> ref"
else
    bad "expected 3 dated refs, got: $REFS"
fi
grep -q '"kind":"registry_snapshot_ok"' "$T/ambient.jsonl" && ok "registry_snapshot_ok emitted" || bad "no registry_snapshot_ok event"

# ── Test 2: local retention keeps newest CHUMP_REGISTRY_SNAPSHOT_KEEP ──────
for d in $(seq -w 1 16); do
    CHUMP_REGISTRY_SNAPSHOT_DATE="202611$d" bash "$ROOT/scripts/ops/registry-snapshot.sh" --no-push --no-slim >/dev/null 2>&1
done
N="$(ls "$WORK/.chump/snapshots"/state-2*.db.gz 2>/dev/null | wc -l)"
[[ "$N" == 14 ]] && ok "retention keeps 14 local snapshots" || bad "retention: found $N"

# ── Test 3 (AC3): fleet-doctor check_registry_snapshot staleness ───────────
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/fleet-doctor-strict.sh"
reset_checks() { CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0; }
last_status() { printf '%s' "${STATUSES[-1]:-}"; }

SDIR="$T/snapshots-doctor"
rm -rf "$WORK/.chump/snapshots"; mkdir -p "$SDIR"

reset_checks
CHUMP_REGISTRY_SNAPSHOT_DIR="$T/absent" check_registry_snapshot
[[ "$(last_status)" == "fail" ]] && ok "no snapshot dir -> fail" || bad "expected fail with no dir, got $(last_status)"

reset_checks
: >"$SDIR/state-20261209.db.gz"
CHUMP_REGISTRY_SNAPSHOT_DIR="$SDIR" check_registry_snapshot
[[ "$(last_status)" == "pass" ]] && ok "fresh snapshot -> pass" || bad "expected pass for fresh file, got $(last_status)"

reset_checks
touch -d '2 days ago' "$SDIR/state-20261209.db.gz"
CHUMP_REGISTRY_SNAPSHOT_DIR="$SDIR" check_registry_snapshot
[[ "$(last_status)" == "fail" ]] && ok "backdated (>36h) snapshot -> fail" || bad "expected fail for stale file, got $(last_status)"

# ── Test 4 (AC4 wiring sanity): chump registry restore is self-registered ──
grep -q 'CommandEntry::new("registry", run_cli)' "$ROOT/src/commands/registry_restore.rs" \
    && ok "chump registry restore self-registered" \
    || bad "registry_restore.rs missing self-registration"

exit $fail
