#!/usr/bin/env bash
# test-registry-snapshot.sh — RESILIENT-1902
#
# Hermetic end-to-end test for the registry off-node snapshot capability:
#   1. registry-snapshot.sh backs up a real state.db to a local .db.gz,
#      matches the source row count, prunes local copies to --keep, and
#      pushes the gzip to refs/stash/registry/<date> on a fixture "origin".
#   2. registry-restore.sh rebuilds a hub's state.db from (a) the local gz
#      file and (b) the refs/stash/registry/<date> ref, and the row count
#      matches the source in both cases (AC2).
#   3. fleet-doctor-strict.sh's check_registry_snapshot_freshness goes RED
#      when the newest snapshot is missing or backdated past the threshold,
#      and PASS when it is fresh (AC3).
#
# Isolation: everything lives under a mktemp dir — fixture git repos, a
# fixture "origin" bare remote, a fixture state.db. No network, no touching
# the real $HOME or this repo's own state.db.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SNAPSHOT_SH="$REPO_ROOT/scripts/coord/registry-snapshot.sh"
RESTORE_SH="$REPO_ROOT/scripts/coord/registry-restore.sh"
DOCTOR_SH="$REPO_ROOT/scripts/coord/fleet-doctor-strict.sh"

command -v sqlite3 >/dev/null 2>&1 || { echo "SKIP: sqlite3 not on PATH"; exit 0; }
[[ -x "$SNAPSHOT_SH" ]] || { echo "FAIL: $SNAPSHOT_SH missing or not executable" >&2; exit 1; }
[[ -x "$RESTORE_SH" ]] || { echo "FAIL: $RESTORE_SH missing or not executable" >&2; exit 1; }
[[ -f "$DOCTOR_SH" ]] || { echo "FAIL: $DOCTOR_SH missing" >&2; exit 1; }

PASS=0; FAILS=0
ok(){ printf '  [PASS] %s\n' "$*"; PASS=$((PASS+1)); }
bad(){ printf '  [FAIL] %s\n' "$*" >&2; FAILS=$((FAILS+1)); }

TMP="$(mktemp -d -t registry-snapshot-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email "fixture@example.invalid"
git config --global user.name "fixture"
git config --global init.defaultBranch main
git config --global advice.detachedHead false

# ── Fixture "origin" bare remote ────────────────────────────────────────────
ORIGIN="$TMP/origin.git"
git init -q --bare "$ORIGIN"

# ── Fixture hub checkout + fixture canonical state.db ───────────────────────
REPO="$TMP/hub"
mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" remote add origin "$ORIGIN"
git -C "$REPO" commit -q --allow-empty -m init

mkdir -p "$REPO/.chump"
STATE_DB="$REPO/.chump/state.db"
sqlite3 "$STATE_DB" "CREATE TABLE gaps (id TEXT PRIMARY KEY, status TEXT);"
for i in 1 2 3 4 5; do
    sqlite3 "$STATE_DB" "INSERT INTO gaps (id, status) VALUES ('FIX-$i', 'open');"
done
SRC_ROWS="$(sqlite3 "$STATE_DB" "SELECT COUNT(*) FROM gaps;")"
[[ "$SRC_ROWS" == "5" ]] || bad "fixture setup: expected 5 source rows, got $SRC_ROWS"

SNAP_DIR="$TMP/snapshots"

# ── 1. snapshot: creates gz, matches row count, pushes to origin ───────────
OUT="$(CHUMP_REPO="$REPO" CHUMP_STATE_DB="$STATE_DB" CHUMP_REGISTRY_SNAPSHOT_DIR="$SNAP_DIR" \
    CHUMP_REGISTRY_SNAPSHOT_DATE="2026-01-01" \
    bash "$SNAPSHOT_SH" 2>&1)" || bad "registry-snapshot.sh exited non-zero: $OUT"

if [[ -f "$SNAP_DIR/state-2026-01-01.db.gz" ]]; then
    ok "snapshot: local gz created"
else
    bad "snapshot: $SNAP_DIR/state-2026-01-01.db.gz missing (output: $OUT)"
fi

if [[ "$OUT" == *"5 gaps"* ]]; then
    ok "snapshot: row count in output matches source (5)"
else
    bad "snapshot: expected '5 gaps' in output, got: $OUT"
fi

if git -C "$REPO" ls-remote origin 'refs/stash/registry/2026-01-01' | grep -q .; then
    ok "snapshot: refs/stash/registry/2026-01-01 pushed to origin"
else
    bad "snapshot: refs/stash/registry/2026-01-01 not found on origin"
fi

# ── 1b. prune: --keep 1 across two dates leaves only the newest local copy ──
CHUMP_REPO="$REPO" CHUMP_STATE_DB="$STATE_DB" CHUMP_REGISTRY_SNAPSHOT_DIR="$SNAP_DIR" \
    CHUMP_REGISTRY_SNAPSHOT_DATE="2026-01-02" \
    bash "$SNAPSHOT_SH" --keep 1 >/dev/null 2>&1 || bad "second snapshot run failed"

REMAINING="$(ls -1 "$SNAP_DIR"/state-*.db.gz 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$REMAINING" == "1" ]] && [[ -f "$SNAP_DIR/state-2026-01-02.db.gz" ]]; then
    ok "snapshot: --keep 1 pruned to the single newest local copy"
else
    bad "snapshot: expected exactly 1 remaining snapshot (newest), got $REMAINING: $(ls "$SNAP_DIR" 2>/dev/null)"
fi

# ── 2a. restore from local gz file ──────────────────────────────────────────
RESTORE_INTO_A="$TMP/restored-a/state.db"
OUT="$(CHUMP_REPO="$REPO" bash "$RESTORE_SH" --from "$SNAP_DIR/state-2026-01-02.db.gz" --into "$RESTORE_INTO_A" 2>&1)" \
    || bad "registry-restore.sh (local gz) exited non-zero: $OUT"
RESTORED_ROWS_A="$(sqlite3 "$RESTORE_INTO_A" "SELECT COUNT(*) FROM gaps;" 2>/dev/null || echo "?")"
if [[ "$RESTORED_ROWS_A" == "$SRC_ROWS" ]]; then
    ok "restore: from local gz — row count matches source ($SRC_ROWS)"
else
    bad "restore: from local gz — row count $RESTORED_ROWS_A != source $SRC_ROWS"
fi

# ── 2b. restore from refs/stash/registry/<date> on origin ──────────────────
REPO2="$TMP/hub2"
mkdir -p "$REPO2"
git -C "$REPO2" init -q
git -C "$REPO2" remote add origin "$ORIGIN"
git -C "$REPO2" commit -q --allow-empty -m init

RESTORE_INTO_B="$TMP/restored-b/state.db"
OUT="$(CHUMP_REPO="$REPO2" bash "$RESTORE_SH" --from "refs/stash/registry/2026-01-01" --into "$RESTORE_INTO_B" 2>&1)" \
    || bad "registry-restore.sh (origin ref) exited non-zero: $OUT"
RESTORED_ROWS_B="$(sqlite3 "$RESTORE_INTO_B" "SELECT COUNT(*) FROM gaps;" 2>/dev/null || echo "?")"
if [[ "$RESTORED_ROWS_B" == "$SRC_ROWS" ]]; then
    ok "restore: from refs/stash/registry/2026-01-01 on origin — row count matches source ($SRC_ROWS)"
else
    bad "restore: from origin ref — row count $RESTORED_ROWS_B != source $SRC_ROWS (output: $OUT)"
fi

# ── 3. fleet-doctor-strict.sh check_registry_snapshot_freshness ────────────
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1090
source "$DOCTOR_SH"
reset_checks() { CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0; }
last_status() { printf '%s' "${STATUSES[-1]:-}"; }

DOCTOR_DIR="$TMP/doctor-snapshots"

# 3a. no snapshot dir at all -> fail
reset_checks
CHUMP_REGISTRY_SNAPSHOT_DIR="$DOCTOR_DIR/absent" check_registry_snapshot_freshness
if [[ "$(last_status)" == "fail" ]]; then
    ok "fleet-doctor: no snapshot dir -> fail"
else
    bad "fleet-doctor: expected fail with no snapshot dir, got $(last_status)"
fi

# 3b. backdated file past the threshold -> fail (AC3's literal "backdated file")
mkdir -p "$DOCTOR_DIR"
STALE="$DOCTOR_DIR/state-2020-01-01.db.gz"
echo fixture > "$STALE"
touch -d '2020-01-01T00:00:00' "$STALE" 2>/dev/null || touch -t 202001010000 "$STALE"
reset_checks
CHUMP_REGISTRY_SNAPSHOT_DIR="$DOCTOR_DIR" CHUMP_REGISTRY_SNAPSHOT_STALE_HOURS=36 \
    check_registry_snapshot_freshness
if [[ "$(last_status)" == "fail" ]]; then
    ok "fleet-doctor: backdated snapshot (2020) -> fail"
else
    bad "fleet-doctor: expected fail with backdated snapshot, got $(last_status)"
fi
rm -f "$STALE"

# 3c. fresh file -> pass
FRESH="$DOCTOR_DIR/state-fresh.db.gz"
echo fixture > "$FRESH"
reset_checks
CHUMP_REGISTRY_SNAPSHOT_DIR="$DOCTOR_DIR" CHUMP_REGISTRY_SNAPSHOT_STALE_HOURS=36 \
    check_registry_snapshot_freshness
if [[ "$(last_status)" == "pass" ]]; then
    ok "fleet-doctor: freshly-written snapshot -> pass"
else
    bad "fleet-doctor: expected pass with a fresh snapshot, got $(last_status)"
fi

echo
if [[ "$FAILS" -eq 0 ]]; then
    echo "ALL TESTS PASSED (test-registry-snapshot.sh): $PASS passed"
    exit 0
else
    echo "test-registry-snapshot.sh: $FAILS failed, $PASS passed" >&2
    exit 1
fi
