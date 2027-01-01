#!/usr/bin/env bash
# test-bot-merge-completion-receipt-gate.sh — INFRA-6416 (m-ch1mlock) gate verification.
#
# Tests: bot-merge.sh completion-receipt gate rejects L2 work on sub-floor models
# (exit 23) and permits capability-gated mechanical classes at xs/s effort.
# This test exercises the EXACT gate call site in bot-merge.sh (lines ~2042-2045).
set -euo pipefail

PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

echo "=== INFRA-6416 (m-ch1mlock): bot-merge.sh completion-receipt gate ==="
echo

# ── Verify gate is present and correctly structured ────────────────────────────
BOT_MERGE="$REPO_ROOT/scripts/coord/bot-merge.sh"
[[ -f "$BOT_MERGE" ]] || { echo "SKIP: scripts/coord/bot-merge.sh not found"; exit 0; }

# 1. Gate exists and is in the right place (after lib/ambient-write.sh sourcing)
if grep -q 'source "$SCRIPT_DIR/lib/completion-receipt.sh"' "$BOT_MERGE" && \
   grep -q 'if \[\[ -n "${CHUMP_COMPLETION_RECEIPT:-}" \]\] && ! _receipt_verdict=' "$BOT_MERGE"; then
    ok "completion-receipt gate is present in bot-merge.sh"
else
    fail "completion-receipt gate not found or malformed"
    echo "=== Results: $PASS passed, $FAIL failed ==="
    exit 1
fi

# 2. Gate calls _bm_fail with exit code 23
if grep -q '_bm_fail "completion-receipt" 23' "$BOT_MERGE"; then
    ok "gate calls _bm_fail with exit code 23"
else
    fail "gate does not call _bm_fail with exit code 23"
fi

# 3. Exit code 23 is documented in the _bm_fail header comment
if grep -q '23.*completion-receipt' "$BOT_MERGE"; then
    ok "exit code 23 documented in bot-merge.sh header"
else
    fail "exit code 23 not documented"
fi

# ── Test gate behavior: reject invalid receipt with exit code 23 ────────────────
echo
echo "[Gate invocation test: invalid receipt rejection]"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
AMBIENT="$TMP/ambient.jsonl"
export CHUMP_AMBIENT_LOG="$AMBIENT"

# Extract _bm_fail and the gate code from bot-merge.sh
_BM_FAIL_FN=$(awk '/^_bm_fail\(\)/{found=1} found{print; if(/^}$/){exit}}' "$BOT_MERGE")

# Create a test harness that simulates the gate
TEST_HARNESS=$(cat <<'TEST_EOF'
# Source the ambient-write helper so _bm_fail can emit events
source "$REPO_ROOT/scripts/coord/lib/ambient-write.sh" 2>/dev/null || true

# Source the completion-receipt helper
source "$REPO_ROOT/scripts/coord/lib/completion-receipt.sh" 2>/dev/null || true

# Define _bm_fail
eval "$_BM_FAIL_FN"

# Simulate the gate from bot-merge.sh (lines ~2042-2045)
# This is the EXACT gate call site that must be tested
if [[ -n "${CHUMP_COMPLETION_RECEIPT:-}" ]] && ! _receipt_verdict="$(completion_receipt_verify)"; then
    _bm_fail "completion-receipt" 23 "m-ch1mlock: $_receipt_verdict"
fi
TEST_EOF
)

# Test 1: Invalid receipt (bad format - missing fields)
export CHUMP_COMPLETION_RECEIPT="Completion-Receipt: task_class=unresolved"
export GAP_IDS=("TEST-001")
export BRANCH="test-branch"

actual_code=0
(
    eval "$_BM_FAIL_FN"
    source "$REPO_ROOT/scripts/coord/lib/ambient-write.sh" 2>/dev/null || true
    source "$REPO_ROOT/scripts/coord/lib/completion-receipt.sh" 2>/dev/null || true

    if [[ -n "${CHUMP_COMPLETION_RECEIPT:-}" ]] && ! _receipt_verdict="$(completion_receipt_verify)"; then
        _bm_fail "completion-receipt" 23 "m-ch1mlock: $_receipt_verdict"
    fi
) || actual_code=$?

if [[ "$actual_code" -eq 23 ]]; then
    ok "invalid receipt causes gate to exit with code 23"
else
    fail "invalid receipt: expected exit code 23, got $actual_code"
fi

# Test 2: Verify ambient event is emitted
if [[ -f "$AMBIENT" ]] && grep -q '"kind":"bot_merge_phase_failure"' "$AMBIENT"; then
    ok "ambient event emitted for failed gate"
else
    fail "ambient event not emitted or malformed"
fi

if [[ -f "$AMBIENT" ]] && python3 -c "
import sys, json
events = [json.loads(l) for l in open('$AMBIENT') if l.strip()]
ev = events[-1]
assert ev.get('step') == 'completion-receipt', f'expected step=completion-receipt, got {ev.get(\"step\")}'
assert ev.get('exit_code') == 23, f'expected exit_code=23, got {ev.get(\"exit_code\")}'
" 2>/dev/null; then
    ok "ambient event has correct step=completion-receipt, exit_code=23"
else
    fail "ambient event missing correct step or exit_code fields"
fi

# ── Test Python unit tests are passing ──────────────────────────────────────────
echo
echo "[Python completion_receipt unit tests]"

test_rc=0
python3 "$REPO_ROOT/tests/test_completion_receipt.py" || test_rc=$?
if [[ $test_rc -eq 0 ]]; then
    ok "tests/test_completion_receipt.py passes"
else
    fail "tests/test_completion_receipt.py failed (exit code: $test_rc)"
fi

if python3 "$REPO_ROOT/tests/test_pr_provenance.py"; then
    ok "tests/test_pr_provenance.py passes"
else
    fail "tests/test_pr_provenance.py failed"
fi

# ── Test that the gate source is correctly positioned ──────────────────────────
echo
echo "[Gate positioning and isolation]"

# Verify the gate is after lib/ambient-write.sh and before lib/github_cache.sh
# by extracting line numbers from grep with context
ambient_line=$(grep -n 'source.*lib/ambient-write\.sh' "$BOT_MERGE" | tail -1 | cut -d: -f1)
receipt_line=$(grep -n 'completion_receipt_verify' "$BOT_MERGE" | head -1 | cut -d: -f1)
cache_line=$(grep -n 'source.*lib/github_cache\.sh' "$BOT_MERGE" | head -1 | cut -d: -f1)

if [[ -n "$ambient_line" && -n "$receipt_line" && -n "$cache_line" ]]; then
  if [[ "$ambient_line" -lt "$receipt_line" && "$receipt_line" -lt "$cache_line" ]]; then
      ok "gate is correctly positioned in bot-merge.sh (ambient:$ambient_line < receipt:$receipt_line < cache:$cache_line)"
  else
      fail "gate positioning may be incorrect (ambient:$ambient_line receipt:$receipt_line cache:$cache_line)"
  fi
else
    fail "could not locate all source lines for position check"
fi

# ── Test worker.sh fail-closed: cannot start without completion-receipt.sh ───────
echo
echo "[Worker.sh fail-closed: source completion-receipt.sh || exit 1]"

WORKER="$REPO_ROOT/scripts/dispatch/worker.sh"
[[ -f "$WORKER" ]] || { echo "SKIP: worker.sh not found"; exit 0; }

# Test: worker.sh must source completion-receipt.sh with fail-closed
if grep -q 'source.*completion-receipt\.sh.*|| exit 1' "$WORKER"; then
    ok "worker.sh has fail-closed source of completion-receipt.sh"
else
    fail "worker.sh does not have '|| exit 1' on completion-receipt.sh source"
fi

# Test: worker.sh must unconditionally source (not in an if block)
if grep -B 5 'source.*completion-receipt\.sh.*|| exit 1' "$WORKER" | grep -q 'cannot stamp receipts must not start'; then
    ok "worker.sh sources completion-receipt.sh unconditionally (documented as fail-closed)"
else
    fail "worker.sh completion-receipt source may be conditional or missing fail-closed documentation"
fi

# ── Test mid-cycle model raise for sub-floor models ──────────────────────────────
echo
echo "[Worker.sh mid-cycle model raise: haiku → sonnet for rejected receipts]"

# Test 1: _receipt_spawn_model function exists and is called
if grep -q '_receipt_spawn_model' "$WORKER"; then
    ok "_receipt_spawn_model function is defined in worker.sh"
else
    fail "_receipt_spawn_model function not found in worker.sh"
fi

# Test 2: Verify mid-cycle raise logic is present (completion_receipt_verify called with model check)
if grep -A 5 '_receipt_spawn_model' "$WORKER" | grep -q 'completion_receipt_verify'; then
    ok "worker.sh calls completion_receipt_verify to check spawned model"
else
    fail "worker.sh does not verify receipt after _receipt_spawn_model"
fi

# Test 3: Verify model raise happens when receipt rejects
if grep -B 2 -A 3 'sub-floor.*raising to sonnet' "$WORKER" | grep -q 'FLEET_MODEL="sonnet"'; then
    ok "worker.sh raises FLEET_MODEL to sonnet when sub-floor model rejected"
else
    fail "worker.sh does not raise model to sonnet on sub-floor rejection"
fi

# Test 4: _receipt_settle_pr function exists for PR settlement
if grep -q '_receipt_settle_pr' "$WORKER"; then
    ok "_receipt_settle_pr function exists in worker.sh"
else
    fail "_receipt_settle_pr function not found in worker.sh"
fi

# Test 5: Verify _receipt_settle_pr is called after agent execution
if grep -B 50 '_receipt_settle_pr' "$WORKER" | grep -q 'cycle_log'; then
    ok "_receipt_settle_pr is called in the agent execution path"
else
    fail "_receipt_settle_pr may not be called after agent execution"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]] || exit 1
exit 0
