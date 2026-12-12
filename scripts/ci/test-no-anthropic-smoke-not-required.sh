#!/usr/bin/env bash
# scripts/ci/test-no-anthropic-smoke-not-required.sh — CREDIBLE-1537 (PHASE-R R3)
#
# Regression gate for the no-anthropic-smoke workflow (CREDIBLE-046): it was
# migrated off per-PR triggers to a nightly `schedule:` by META-260 (#2901)
# precisely so a transient red on this advisory check can never block or
# show up as a non-required red against a PR/push to main. verified-wait.sh
# in ci.yml also never lists it as a lane, so it cannot be promoted into the
# required check by accident either.
#
# This test guards both halves of that fix from silently regressing: if
# someone re-adds a pull_request/merge_group/push trigger to
# no-anthropic-smoke.yml, or wires it into the `verified` job's --lane list
# in ci.yml, the non-required-red condition this gap closed comes back.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$REPO_ROOT"

PASS=0
FAIL=0

pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1" >&2; FAIL=$((FAIL + 1)); }

# has_per_pr_trigger <file> — true (0) if an uncommented pull_request:,
# merge_group:, or push: trigger key exists directly under the top-level
# `on:` block.
has_per_pr_trigger() {
  local f="$1"
  grep -v '^[[:space:]]*#' "$f" | grep -qE '^[[:space:]]{2}(pull_request|merge_group|push):[[:space:]]*$'
}

references_in_verified_lanes() {
  local workflow_job_name="$1"
  grep -v '^[[:space:]]*#' .github/workflows/ci.yml | grep -q -- "--lane \"${workflow_job_name}="
}

echo "=== test-no-anthropic-smoke-not-required (CREDIBLE-1537) ==="

# ── Self-test: prove the detector actually detects the bad state ────────────
# (AC2 — a test that fails without the fix). Build a synthetic bad fixture
# with an ACTIVE pull_request trigger and confirm the detector flags it.
TMP_BAD="$(mktemp)"
TMP_GOOD="$(mktemp)"
trap 'rm -f "$TMP_BAD" "$TMP_GOOD"' EXIT

cat > "$TMP_BAD" <<'EOF'
on:
  pull_request:
  schedule:
    - cron: "0 6 * * *"
  workflow_dispatch:
EOF

if has_per_pr_trigger "$TMP_BAD"; then
  pass "detector flags an active pull_request trigger in a synthetic bad fixture"
else
  fail "detector failed to flag an active pull_request trigger (self-test fixture)"
fi

cat > "$TMP_GOOD" <<'EOF'
on:
  # pull_request:
  schedule:
    - cron: "0 6 * * *"
  workflow_dispatch:
EOF

if ! has_per_pr_trigger "$TMP_GOOD"; then
  pass "detector does not flag a commented-out pull_request trigger (synthetic good fixture)"
else
  fail "detector false-positived on a commented-out pull_request trigger"
fi

# ── Real gate: .github/workflows/no-anthropic-smoke.yml ────────────────────
WF=".github/workflows/no-anthropic-smoke.yml"
if [[ ! -f "$WF" ]]; then
  fail "CREDIBLE-1537: $WF exists"
else
  if has_per_pr_trigger "$WF"; then
    fail "CREDIBLE-1537: $WF has an ACTIVE pull_request/merge_group/push trigger — this re-introduces non-required reds on every PR/push (META-260 regression)"
  else
    pass "CREDIBLE-1537: $WF has no active pull_request/merge_group/push trigger"
  fi

  if grep -v '^[[:space:]]*#' "$WF" | grep -qE '^[[:space:]]{2}workflow_dispatch:[[:space:]]*$'; then
    pass "CREDIBLE-1537: $WF retains workflow_dispatch: for manual runs"
  else
    fail "CREDIBLE-1537: $WF is missing workflow_dispatch: (manual-run escape hatch)"
  fi
fi

# ── verified job must not depend on no-anthropic-smoke ──────────────────────
if references_in_verified_lanes "no-anthropic-smoke"; then
  fail "CREDIBLE-1537: ci.yml's verified job lists no-anthropic-smoke as a --lane — this would promote an advisory nightly check into the required gate"
else
  pass "CREDIBLE-1537: ci.yml's verified job does not depend on no-anthropic-smoke"
fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
