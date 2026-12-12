#!/usr/bin/env bash
# scripts/ci/test-pr-rescue-schedule-disabled.sh — CREDIBLE-1539 (PHASE-R R3)
#
# Regression gate for row 9 of docs/process/CI_GATES_INVENTORY.md: the
# pr-rescue (RESILIENT-006) workflow was producing non-required reds on main
# every 2h via its `schedule:` cron trigger (fixed by RESILIENT-1644, which
# commented the cron out and kept `workflow_dispatch:` for manual rescue).
#
# This test guards the fix from silently regressing: if someone uncomments
# the `schedule:` trigger again, pr-rescue.yml starts producing non-required
# reds on main on its own 2h cadence again — exactly the condition this gap
# closed. Also asserts `workflow_dispatch:` is still present (the manual
# rescue escape hatch RESILIENT-1644 preserved).

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$REPO_ROOT"

PASS=0
FAIL=0

pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1" >&2; FAIL=$((FAIL + 1)); }

# has_active_schedule_trigger <file> — true (0) if an uncommented `schedule:`
# trigger key exists directly under the top-level `on:` block.
has_active_schedule_trigger() {
  local f="$1"
  grep -v '^[[:space:]]*#' "$f" | grep -qE '^[[:space:]]{2}schedule:[[:space:]]*$'
}

has_workflow_dispatch_trigger() {
  local f="$1"
  grep -v '^[[:space:]]*#' "$f" | grep -qE '^[[:space:]]{2}workflow_dispatch:[[:space:]]*$'
}

echo "=== test-pr-rescue-schedule-disabled (CREDIBLE-1539) ==="

# ── Self-test: prove the detector actually detects the bad state ────────────
# (AC2 — a test that fails without the fix). Build a synthetic bad fixture
# with an ACTIVE schedule trigger and confirm the detector flags it.
TMP_BAD="$(mktemp)"
trap 'rm -f "$TMP_BAD"' EXIT
cat > "$TMP_BAD" <<'EOF'
on:
  schedule:
    - cron: "0 */2 * * *"
  workflow_dispatch:
EOF

if has_active_schedule_trigger "$TMP_BAD"; then
  pass "detector flags an active schedule trigger in a synthetic bad fixture"
else
  fail "detector failed to flag an active schedule trigger (self-test fixture)"
fi

TMP_GOOD="$(mktemp)"
trap 'rm -f "$TMP_BAD" "$TMP_GOOD"' EXIT
cat > "$TMP_GOOD" <<'EOF'
on:
  # schedule:
  #   - cron: "0 */2 * * *"
  workflow_dispatch:
EOF

if ! has_active_schedule_trigger "$TMP_GOOD"; then
  pass "detector does not flag a commented-out schedule trigger (synthetic good fixture)"
else
  fail "detector false-positived on a commented-out schedule trigger"
fi

# ── Real gate: .github/workflows/pr-rescue.yml ───────────────────────────────
WF=".github/workflows/pr-rescue.yml"
if [[ ! -f "$WF" ]]; then
  fail "CREDIBLE-1539: $WF exists"
else
  if has_active_schedule_trigger "$WF"; then
    fail "CREDIBLE-1539: $WF has an ACTIVE schedule: trigger — this re-introduces the non-required-red 2h cron (RESILIENT-1644 regression)"
  else
    pass "CREDIBLE-1539: $WF has no active schedule: trigger"
  fi

  if has_workflow_dispatch_trigger "$WF"; then
    pass "CREDIBLE-1539: $WF retains workflow_dispatch: for manual rescue"
  else
    fail "CREDIBLE-1539: $WF is missing workflow_dispatch: (manual rescue escape hatch)"
  fi
fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
