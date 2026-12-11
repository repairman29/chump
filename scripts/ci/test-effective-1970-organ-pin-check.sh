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

echo
echo "test-effective-1970-organ-pin-check: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
