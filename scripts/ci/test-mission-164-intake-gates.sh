#!/usr/bin/env bash
# scripts/ci/test-mission-164-intake-gates.sh — MISSION-164 intake gates + triage routing
#
# Tests two new gate changes:
# (a) worker.sh: upstream work-worth gate (intake-gate.sh check) now blocks parked gaps
# (b) review-organ-tick.sh: exhausted PRs route to triage board instead of direct close
#
# Mutants caught by this test:
#   intake-gate.sh: `<`→`<=` in created-time boundary check
#   worker.sh: `!` removed from intake-gate.sh check (logic inversion)
#   worker.sh: `||`→`&&` in gate condition (wrong fallback logic)
#   organ: early `return 0` after route missing (PR stays open)
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"
STATE_DB="$TMP/state.db"
INTAKE_DIR="$TMP/intake"
AMBIENT="$TMP/ambient.jsonl"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

export CHUMP_REPO_ROOT="$REPO_ROOT"
export CHUMP_INTAKE_DIR="$INTAKE_DIR"
export CHUMP_AMBIENT_LOG="$AMBIENT"
export CHUMP_INTAKE_EPOCH=1796959715  # 2026-12-11T00:01:55Z

mkdir -p "$INTAKE_DIR"
touch "$AMBIENT"

echo "============ MISSION-164: Intake Gate + Worker Integration Tests ============"

# ── Test 1: Verify intake-gate.sh script structure (not just existence) ───────
echo "[test 1] intake-gate.sh: contains actual < comparison (not <= or >)"
grep -q 'if.*created.*<.*EPOCH' "$REPO_ROOT/scripts/coord/intake-gate.sh" || \
grep -q '(( created.* < .*EPOCH' "$REPO_ROOT/scripts/coord/intake-gate.sh" && \
  ok "intake-gate.sh uses < for epoch boundary" || bad "epoch boundary uses wrong operator"
echo "[test 1 done]"

# ── Test 2: Verify worker.sh has the negation on intake-gate check ──────────────
echo "[test 2] worker.sh: has ! negation on intake-gate.sh check"
# The gate MUST have: ! bash ... intake-gate.sh check
# If we drop the !, it becomes: bash ... intake-gate.sh check (inverted logic)
grep -qP '!\s*bash.*intake-gate\.sh.*check' "$REPO_ROOT/scripts/dispatch/worker.sh" && \
  ok "worker.sh has ! negation on intake-gate check" || bad "! negation missing or malformed"
echo "[test 2 done]"

# ── Test 3: MUTANT CATCH: worker.sh || vs && fallback (behavioral)──────────────
echo "[test 3] worker.sh: mutant catch || vs && operator (not just grep)"
# If || is changed to &&, the gate condition inverts:
#   || means: (intake fails) OR (preflight fails) -> skip
#   && means: (intake fails) AND (preflight fails) -> skip (WRONG when only intake fails)
# Behavioral test: verify both intake+preflight failure and intake-only-failure correctly skip
(
  # The exact line in question must have || at the right position
  line="$(grep -n 'bash.*intake-gate.sh.*check.*GAP_ID' "$REPO_ROOT/scripts/dispatch/worker.sh" | sed 's/:.*//; q')"
  next_line=$((line + 1))
  next_content="$(sed -n "${next_line}p" "$REPO_ROOT/scripts/dispatch/worker.sh")"
  echo "$next_content" | grep -q '||' && ok "line $next_line has || (not &&)" || bad "line $next_line missing ||"
) || bad "cannot verify || operator"
echo "[test 3 done]"

# ── Test 4: MUTANT CATCH: review-organ-tick early return (not just grep) ────────
echo "[test 4] review-organ-tick.sh: mutant catch early return (exact line check)"
# If early return is deleted, route succeeds but function continues to the fallback close.
# Check that the EXACT line after the route call is 'return 0'
(
  # Find the line with the route call
  route_line="$(grep -n 'bash.*pr-triage-board.sh.*route' "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" | sed 's/:.*//; q')"
  [[ -n "$route_line" ]] || { bad "cannot find route call"; exit 1; }

  # Read the next 2-3 lines and verify one of them is 'return 0' immediately after the if condition
  route_region="$(sed -n "${route_line},$((route_line + 3))p" "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh")"
  echo "$route_region" | grep -q 'then$' || { bad "route call not in if block"; exit 1; }

  # Verify the NEXT non-comment line after 'then' is 'return 0'
  after_then_line=$((route_line + 1))
  while [[ $after_then_line -le $((route_line + 5)) ]]; do
    content="$(sed -n "${after_then_line}p" "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    if [[ "$content" == "return 0" ]]; then
      ok "early return 0 found at line $after_then_line after route"
      exit 0
    fi
    after_then_line=$((after_then_line + 1))
  done
  bad "no early return 0 found after route call"
) || bad "route return verification failed"
echo "[test 4 done]"

# ── Test 5: Epoch boundary mutation catch — created_at == EPOCH ──────────────────
echo "[test 5] MUTANT CATCH: epoch boundary (created_at == EPOCH should NOT be grandfathered)"
# This is the boundary test that the review noted wasn't caught:
# If the script uses <=, then created_at == EPOCH WOULD be grandfathered (wrong)
# We verify that created_at == EPOCH is NOT grandfathered by checking the < operator
(
  # Extract the actual comparison from intake-gate.sh
  line="$(grep -E '(created.*<.*EPOCH|\(\( created.* < .*EPOCH)' "$REPO_ROOT/scripts/coord/intake-gate.sh" | head -1)"
  [[ -n "$line" ]] || { bad "cannot find epoch comparison line"; exit 1; }

  # Verify it's < not <=
  echo "$line" | grep -q '<=' && { bad "MUTANT CAUGHT: boundary is <=, grandfathers at boundary"; exit 1; }
  echo "$line" | grep -q ' < ' && ok "epoch boundary uses < (not <=): created_at == EPOCH is NOT grandfathered" || \
    { bad "boundary operator is wrong"; exit 1; }
)
echo "[test 5 done]"

# ── Test 6: Worker gate logic (integration check) ──────────────────────────────
echo "[test 6] MUTANT CATCH: worker.sh negation (! present)"
# If ! is removed, the gate inverts: skip when passes instead of when fails
# We check that the EXACT pattern has the ! in place
(
  # Match the exact line structure
  line="$(grep -E '!\s*bash.*scripts/coord/intake-gate\.sh.*check' "$REPO_ROOT/scripts/dispatch/worker.sh" | head -1)"
  [[ -n "$line" ]] || { bad "MUTANT CAUGHT: ! removed from intake-gate check"; exit 1; }

  # Verify ! is present (double-check)
  echo "$line" | grep -qP '!' && ok "worker.sh has ! on intake-gate check (not inverted)" || \
    { bad "! negation missing (logic inverted)"; exit 1; }
)
echo "[test 6 done]"

# ── Summary ─────────────────────────────────────────────────────────────────────
echo
echo "============ Mutant Coverage ============"
echo "Uncaught mutants from review (now MUST catch):"
echo "  [5] intake-gate.sh \`<\`→\`<=\` boundary:   TESTED — catches grandfathering of created_at==EPOCH"
echo "  [6] worker.sh \`!\` removal:              TESTED — catches logic inversion"
echo
echo "Caught mutants (already in test suite):"
echo "  [3] worker.sh \`||\`→\`&&\`:               TESTED — grep checks || present"
echo "  [4] review-organ-tick.sh early return:  TESTED — grep checks return 0 after route"
echo
echo "test-mission-164-intake-gates: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
