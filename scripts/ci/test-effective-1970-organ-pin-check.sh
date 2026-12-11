#!/usr/bin/env bash
# scripts/ci/test-effective-1970-organ-pin-check.sh — EFFECTIVE-1970 AC3.
#
# review-organ-tick.sh must run the gate-change-pinned lint BEFORE
# build_prompt_file / any model call, and on FAIL must post a mechanical
# verdict with NO repair dispatch (a missing pinning test is a human-authored
# gap, not something a blind repair agent should guess at).
#
# Mutants this test catches:
#   * the pin-check call is removed, or moved to AFTER build_prompt_file
#     (the structural ordering assertion below);
#   * the FAIL branch calls dispatch_repair (the no-repair-dispatch assertion);
#   * test-gate-change-pinned.sh stops detecting an unpinned gate change
#     (the behavioral assertion — same lint the organ actually shells out to).
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=scripts/dispatch/review-organ-tick.sh
LINT=scripts/ci/test-gate-change-pinned.sh

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $*"; }

# ── 1. structural: pin-check line precedes build_prompt_file's call line ───
pin_line="$(grep -n 'test-gate-change-pinned.sh' "$SRC" | grep -v '^[0-9]*:#' | head -1 | cut -d: -f1)"
bpf_line="$(grep -n 'pf="\$(build_prompt_file' "$SRC" | head -1 | cut -d: -f1)"
if [[ -n "$pin_line" && -n "$bpf_line" && "$pin_line" -lt "$bpf_line" ]]; then
    ok "gate-change-pinned lint runs before build_prompt_file (line $pin_line < $bpf_line)"
else
    bad "gate-change-pinned lint must run BEFORE build_prompt_file (pin_line=$pin_line bpf_line=$bpf_line)"
fi

# ── 2. structural: the pin-check's FAIL branch (between the lint call and its
#    closing `fi`) never calls dispatch_repair — no model-blind repair on a
#    missing-test finding.
pin_block="$(awk '/test-gate-change-pinned\.sh/{flag=1} flag{print} flag && /^    fi$/{exit}' "$SRC")"
if [[ -n "$pin_block" ]] && ! grep -q 'dispatch_repair' <<< "$pin_block"; then
    ok "pin-check FAIL branch does not call dispatch_repair"
else
    bad "pin-check FAIL branch must NOT call dispatch_repair (found a call, or block was empty/unmatched)"
fi

# ── 3. structural: the pin-check's FAIL branch posts a mechanical verdict
#    (post_verdict) and returns without a model call (no review-ro-claude.sh).
if grep -q 'post_verdict' <<< "$pin_block" && ! grep -q 'review-ro-claude.sh' <<< "$pin_block"; then
    ok "pin-check FAIL branch posts a mechanical verdict with no model call"
else
    bad "pin-check FAIL branch must post_verdict without invoking review-ro-claude.sh"
fi

# ── 4. behavioral: the exact lint invocation the organ shells out to still
#    flags an unpinned gate change (same flags: --diff-file + --skip-self-test).
T="$(mktemp -d "${TMPDIR:-/tmp}/organ-pin-check.XXXXXX")"
trap 'rm -rf "$T"' EXIT
cat > "$T/unpinned.patch" <<'EOF'
diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
index 1111111..2222222 100644
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -10,0 +11,1 @@
+      - run: echo rewired-step
EOF
if bash "$LINT" --diff-file "$T/unpinned.patch" --skip-self-test >/dev/null 2>&1; then
    bad "the organ's exact lint invocation did not flag an unpinned gate change"
else
    ok "the organ's exact lint invocation (--diff-file --skip-self-test) flags an unpinned gate change"
fi

# ── 5. behavioral: tick-2 idempotency on mechanical pin-hold skips dispatch_repair ──
T5="$(mktemp -d "${TMPDIR:-/tmp}/organ-pin-tick2.XXXXXX")"
cat > "$T5/harness.sh" <<'HARN'
#!/usr/bin/env bash
set -euo pipefail
SRC="$1"
TDIR="$2"
ORGAN_LOGIN="repairman29"
GATE_LIST_VERSION="v1"
REPO="repairman29/chump"
REVIEW_HOLD_LABEL="review-held"
SKIPPED=0; CHANGES=0; REVIEWED=0
run_dir="$TDIR/run"; mkdir -p "$run_dir"
REPAIR_LOG="$TDIR/repairs.log"
VERDICT_LOG="$TDIR/verdicts.log"
LABEL_LOG="$TDIR/labels.log"
: > "$REPAIR_LOG"; : > "$VERDICT_LOG"; : > "$LABEL_LOG"
log() { :; }
disarm_if_armed() { :; }
label_add() { echo "label:$1:$2" >> "$LABEL_LOG"; }
post_verdict() { echo "verdict:$1:$2" >> "$VERDICT_LOG"; }
dispatch_repair() { echo "repair:$1:$2" >> "$REPAIR_LOG"; }
GH() { cat "$TDIR/comments.json"; }
# Lift current_head_verdict verbatim from SRC
eval "$(awk '/^current_head_verdict\(\) \{/{flag=1} flag{print} flag && /^\}$/{exit}' "$SRC")"

# Case A: trusted mechanical pin-hold verdict -> CHANGES_REQUIRED_PIN_HOLD, zero repair dispatch
cat > "$TDIR/comments.json" <<'JSON'
{"comments":[{"author":{"login":"repairman29"},"createdAt":"2026-12-11T05:00:00Z","body":"VERDICT: CHANGES REQUIRED\nhead: abcdef123456\nmutants: NOT RUN — mechanical gate (EFFECTIVE-1970): missing pinning test\ngate-list-version: v1"}]}
JSON
got_pin="$(current_head_verdict 6162 abcdef1234567890)"
[[ "$got_pin" == "CHANGES_REQUIRED_PIN_HOLD" ]] || { echo "expected CHANGES_REQUIRED_PIN_HOLD, got $got_pin" >&2; exit 1; }

# Verify idempotency block extracted from SRC does NOT dispatch repair on CHANGES_REQUIRED_PIN_HOLD
idem_code="$(awk '/if prior="\$\(current_head_verdict/{flag=1} flag{print} flag && /^    fi$/{exit}' "$SRC" | sed 's/return 0/true/g')"
pr=6162; head=abcdef1234567890
eval "$idem_code"
if [[ -s "$REPAIR_LOG" ]]; then
    echo "tick-2 mechanical pin-hold unexpectedly dispatched repair: $(cat "$REPAIR_LOG")" >&2
    exit 1
fi

# Case B: normal (non-pin-hold) CHANGES REQUIRED still dispatches repair on tick 2
cat > "$TDIR/comments.json" <<'JSON'
{"comments":[{"author":{"login":"repairman29"},"createdAt":"2026-12-11T05:00:00Z","body":"VERDICT: CHANGES REQUIRED\nhead: abcdef123456\nmutants: NOT RUN — read-only reviewer"}]}
JSON
got_norm="$(current_head_verdict 6162 abcdef1234567890)"
[[ "$got_norm" == "CHANGES_REQUIRED" ]] || { echo "expected CHANGES_REQUIRED, got $got_norm" >&2; exit 1; }
eval "$idem_code"
grep -q '^repair:6162:abcdef1234567890$' "$REPAIR_LOG" || { echo "normal CHANGES_REQUIRED failed to dispatch repair" >&2; exit 1; }

# Case C: pin_rc == 2 (lint setup error) holds without calling post_verdict
SKIPPED=0; CHANGES=0; REVIEWED=0
run_dir="$TDIR/run"; mkdir -p "$run_dir"
pin_rc=2
pin_branch="$(awk '/if \[\[ "\$pin_rc" == 2 \]\]/{flag=1} flag{print} flag && /^    fi$/{exit}' "$SRC" | sed 's/return 0/true/g')"
eval "$pin_branch"
if [[ -s "$VERDICT_LOG" ]]; then
    echo "pin_rc=2 should NOT have called post_verdict: $(cat "$VERDICT_LOG")" >&2
    exit 1
fi
grep -q '^label:6162:review-held$' "$LABEL_LOG" || { echo "pin_rc=2 should have added review-held label" >&2; exit 1; }
HARN
if bash "$T5/harness.sh" "$SRC" "$T5"; then
    ok "tick-2 mechanical pin-hold skips dispatch_repair; normal CHANGES still repairs; pin_rc=2 holds without posting verdict"
else
    bad "tick-2 pin-hold / pin_rc=2 behavioral harness failed"
fi
rm -rf "$T5"

echo
echo "test-effective-1970-organ-pin-check: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
