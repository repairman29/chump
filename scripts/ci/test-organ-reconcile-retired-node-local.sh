#!/usr/bin/env bash
# scripts/ci/test-organ-reconcile-retired-node-local.sh
#
# RESILIENT-1055 + RESILIENT-1600: Verify that retired units which are ALSO
# node-local (like chump-worker@N declared in the manifest as `retired`) are
# NOT reaped by the retired-unit reaping loop. Node-local units are installed
# and managed by chump-node-install.sh, not by the manifest, so a retired
# declaration in the manifest is NOT an instruction to remove them from the
# node — it's an instruction that they should NOT come back via the manifest.
#
# This test proves that the retired-unit loop includes a node-local guard
# (organ_is_node_local check) before reaping any retired unit.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

RECONCILE="$REPO_ROOT/scripts/ops/organ-reconcile.sh"
pass() { echo "  ✓ $*"; }
fail() { echo "  ✗ $*" >&2; exit 1; }

echo "=== test-organ-reconcile-retired-node-local.sh (RESILIENT-1055 + RESILIENT-1600) ==="

[[ -f "$RECONCILE" ]] || fail "reconcile script missing: $RECONCILE"
bash -n "$RECONCILE" || fail "reconcile bash -n failed"
pass "reconcile script present, syntax clean"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

STATE_DIR="$TMP/state"
mkdir -p "$STATE_DIR"
CALL_LOG="$TMP/calls.log"
ACTIVE_FILE="$STATE_DIR/active.txt"
touch "$ACTIVE_FILE" "$CALL_LOG"

STUB="$TMP/systemctl-stub"
cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$CALL_LOG"
case "$1" in
    is-active)
        unit="${@: -1}"
        grep -qxF "$unit" "$ACTIVE_FILE" 2>/dev/null && exit 0 || exit 3
        ;;
    is-enabled)
        unit="${@: -1}"
        grep -qxF "$unit" "$ACTIVE_FILE" 2>/dev/null && exit 0 || exit 1
        ;;
    disable|stop|reset-failed)
        unit="${@: -1}"
        grep -vxF "$unit" "$ACTIVE_FILE" > "$ACTIVE_FILE.tmp" 2>/dev/null
        mv "$ACTIVE_FILE.tmp" "$ACTIVE_FILE" 2>/dev/null || true
        exit 0
        ;;
    is-failed)
        unit="${@: -1}"
        grep -qxF "$unit" "$ACTIVE_FILE" 2>/dev/null && echo "failed" || echo "inactive"
        exit 0
        ;;
    show)
        echo "ExecStart=/bin/true"
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$STUB"

BACKOFF_DIR="$TMP/organ-backoff"
AMBIENT="$TMP/ambient.jsonl"

run_reconcile() {  # mode
    : > "$CALL_LOG"
    STATE_DIR="$STATE_DIR" CALL_LOG="$CALL_LOG" \
    ACTIVE_FILE="$ACTIVE_FILE" \
    CHUMP_ORGAN_RECONCILE_SYSTEMCTL_BIN="$STUB" \
    CHUMP_ORGAN_MANIFEST_PLATFORM="systemd" \
    CHUMP_ORGAN_RECONCILE_ALLOW_NONROOT=1 \
    CHUMP_ORGAN_RECONCILE_BACKOFF_DIR="$BACKOFF_DIR" \
    CHUMP_ORGAN_RECONCILE_BACKOFF_COOLDOWN_S=3600 \
    CHUMP_ORGAN_RECONCILE_VERIFY_DELAY_S=0 \
    CHUMP_ORGAN_MANIFEST="$MANIFEST" \
    CHUMP_ORGAN_RECONCILE_SYSTEMD_DIR="${SYSTEMD_TEST_DIR:-$TMP/no-unit-files-here}" \
    NODE_AMBIENT="$AMBIENT" \
    bash "$RECONCILE" "$1"
}

# ── Test 1: Retired node-local units are NOT reaped ──────────────────────────
# A retired worker@1 is both:
#   1. In the `retired` state (explicitly marked for removal)
#   2. Matches organ_is_node_local (chump-worker@* pattern)
# The reap loop MUST skip it because it's node-local (installed by node-install.sh).
MANIFEST="$TMP/manifest-retired-node-local.txt"
cat > "$MANIFEST" <<'EOF'
retired  chump-worker@1.service  role=muscle home=any
EOF

# Simulate that chump-worker@1 is currently active on the node
echo "chump-worker@1.service" > "$ACTIVE_FILE"
rm -rf "$BACKOFF_DIR"
: > "$AMBIENT"

# Run reconcile --apply, which should encounter the retired unit but NOT reap it
run_reconcile --apply >/dev/null

# Verify the unit is still active (NOT reaped)
grep -qxF "chump-worker@1.service" "$ACTIVE_FILE" \
    || fail "retired node-local chump-worker@1.service must NOT be reaped — it should still be active"

# Verify no disable/stop was called on it (the CALL_LOG should not contain disable chump-worker@1)
grep -q "disable.*chump-worker@1.service" "$CALL_LOG" \
    && fail "reconcile must NEVER call disable on a retired node-local unit; calls: $(cat "$CALL_LOG")"

pass "1: retired node-local worker@1 is NOT reaped (node-local guard applies)"

# ── Test 2: Retired non-node-local units ARE reaped ────────────────────────────
# A retired brain-only organ (not node-local) should be reaped if it's active.
MANIFEST="$TMP/manifest-retired-non-local.txt"
cat > "$MANIFEST" <<'EOF'
retired  chump-fake-retired-organ.service  role=brain home=any
EOF

# Simulate that chump-fake-retired-organ is currently active
echo "chump-fake-retired-organ.service" > "$ACTIVE_FILE"
rm -rf "$BACKOFF_DIR"
: > "$AMBIENT"

# Run reconcile --apply, which should encounter the retired unit and reap it
run_reconcile --apply >/dev/null

# Verify the unit is no longer active (was reaped)
grep -qxF "chump-fake-retired-organ.service" "$ACTIVE_FILE" \
    && fail "retired non-node-local unit should have been reaped (removed from active set)"

# Verify disable was called on it
grep -q "disable.*chump-fake-retired-organ.service" "$CALL_LOG" \
    || fail "reconcile must disable a retired non-node-local unit; calls: $(cat "$CALL_LOG")"

pass "2: retired non-node-local unit IS reaped (correctly removed)"

# ── Test 3: Retired node-local heartbeat is NOT reaped ────────────────────────
# Another node-local pattern: chump-cj-worker, chump-node-heartbeat, etc.
MANIFEST="$TMP/manifest-retired-heartbeat.txt"
cat > "$MANIFEST" <<'EOF'
retired  chump-node-heartbeat.service  role=muscle home=any
EOF

echo "chump-node-heartbeat.service" > "$ACTIVE_FILE"
rm -rf "$BACKOFF_DIR"
: > "$AMBIENT"

run_reconcile --apply >/dev/null

grep -qxF "chump-node-heartbeat.service" "$ACTIVE_FILE" \
    || fail "retired node-local chump-node-heartbeat.service must NOT be reaped"

grep -q "disable.*chump-node-heartbeat.service" "$CALL_LOG" \
    && fail "reconcile must NEVER call disable on retired node-local heartbeat; calls: $(cat "$CALL_LOG")"

pass "3: retired node-local heartbeat is NOT reaped"

# ── Test 4: Multiple retired units (mixed node-local and non-local) ────────────
# Test that the loop correctly filters each one based on node-local status.
MANIFEST="$TMP/manifest-retired-mixed.txt"
cat > "$MANIFEST" <<'EOF'
retired  chump-worker@2.service  role=muscle home=any
retired  chump-stale-organ.service  role=brain home=any
retired  chump-cj-worker.service  role=muscle home=any
EOF

# All three are active
printf "chump-worker@2.service\nchump-stale-organ.service\nchump-cj-worker.service\n" > "$ACTIVE_FILE"
rm -rf "$BACKOFF_DIR"
: > "$AMBIENT"

run_reconcile --apply >/dev/null

# chump-worker@2 and chump-cj-worker are node-local → still active
grep -qxF "chump-worker@2.service" "$ACTIVE_FILE" \
    || fail "retired node-local chump-worker@2 must NOT be reaped"
grep -qxF "chump-cj-worker.service" "$ACTIVE_FILE" \
    || fail "retired node-local chump-cj-worker must NOT be reaped"

# chump-stale-organ is NOT node-local → should be reaped
grep -qxF "chump-stale-organ.service" "$ACTIVE_FILE" \
    && fail "retired non-node-local chump-stale-organ should have been reaped"

pass "4: mixed retired units correctly filtered (node-local skipped, non-local reaped)"

echo "ALL PASS"
