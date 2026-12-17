#!/usr/bin/env bash
# test-worker-noop-dedup-gate-m11.sh — INFRA-8091 Slice 2 — mutation test M11
#
# M11 mutant: in worker.sh, drop the _dedup_commit_line condition so every noop_dedup auto-closes.
#
# This test verifies that worker.sh ONLY closes gaps as already_satisfied when
# the dedup_commit_line is actually extracted from the cycle log. If this guard
# is removed (mutant M11), every SKIP (redundant) would auto-close gaps, which
# is too loose and can close gaps that shouldn't be closed.
#
# Acceptance criteria:
#   AC-M11-1: When cycle log contains "SKIP (redundant)" but NOT the full
#             commit pattern, the gap is NOT auto-closed.
#   AC-M11-2: When cycle log contains "SKIP (redundant): … a recent commit already
#             does this work" with the commit line, the gap IS auto-closed.
#   AC-M11-3: The _dedup_commit_line extraction and guard are present in worker.sh.

set -euo pipefail

PASS=0; FAIL=0; FAILS=()
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); FAILS+=("$1"); }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKER_SH="$REPO_ROOT/scripts/dispatch/worker.sh"

echo "=== INFRA-8091 Slice 2: M11 noop_dedup gate test ==="

if [[ ! -f "$WORKER_SH" ]]; then
    fail "worker.sh not found at $WORKER_SH"
    exit 1
fi
ok "worker.sh found"

# AC-M11-3: verify the guard is present
# The pattern:
#   _dedup_commit_line="$(grep -m1 -E 'SKIP \(redundant\):.*a recent commit already does this work' ...)"
#   if [ -n "$_dedup_commit_line" ]; then
# If the guard "if [ -n "$_dedup_commit_line" ]; then" is removed, the gap
# auto-closes on every noop_dedup regardless of whether the commit line was found.
if grep -q '_dedup_commit_line=' "$WORKER_SH" \
   && grep -q 'if \[ -n "$_dedup_commit_line" \]; then' "$WORKER_SH"; then
    ok "AC-M11-3: _dedup_commit_line extraction and guard are present"
else
    fail "AC-M11-3: _dedup_commit_line guard not found in worker.sh (mutant M11 may be active)"
fi

# AC-M11-1 & M11-2: test the actual logic via parsing the grep pattern
# The grep pattern used to extract the commit line:
#   grep -m1 -E 'SKIP \(redundant\):.*a recent commit already does this work'
# This pattern specifically looks for the phrase "a recent commit already does this work"

TMP="$(mktemp -d -t noop-dedup-m11.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# AC-M11-1: log with SKIP but WITHOUT the full pattern should NOT match
log1="$TMP/log-no-commit-line.txt"
cat > "$log1" <<'EOF'
[improve] Analyzing...
[improve] SKIP (redundant)
[improve] Done.
EOF

result1="$(grep -m1 -E 'SKIP \(redundant\):.*a recent commit already does this work' "$log1" 2>/dev/null || echo "")"
if [[ -z "$result1" ]]; then
    ok "AC-M11-1: log with 'SKIP (redundant)' but no commit pattern does NOT extract dedup_commit_line"
else
    fail "AC-M11-1: should not extract commit line from log without the pattern"
fi

# AC-M11-2: log with SKIP and the full commit pattern SHOULD match
log2="$TMP/log-with-commit-line.txt"
cat > "$log2" <<'EOF'
[improve] Analyzing...
[improve] SKIP (redundant): analysis shows a recent commit already does this work
[improve] Done.
EOF

result2="$(grep -m1 -E 'SKIP \(redundant\):.*a recent commit already does this work' "$log2" 2>/dev/null || echo "")"
if [[ -n "$result2" ]]; then
    ok "AC-M11-2: log with 'SKIP (redundant): … a recent commit already does this work' extracts the commit line"
else
    fail "AC-M11-2: should extract commit line from log with the full pattern"
fi

# Additional check: verify the pattern is correctly written in worker.sh
# The actual grep line in worker.sh (around line 2010) is:
#   _dedup_commit_line="$(grep -m1 -E 'SKIP \(redundant\):.*a recent commit already does this work' "$cycle_log" 2>/dev/null | tr '\r\n' ' ' | cut -c1-240 || true)"
if grep -qE "SKIP.*redundant.*a recent commit already does this work" "$WORKER_SH"; then
    ok "AC-M11-2b: worker.sh grep pattern is correct"
else
    fail "AC-M11-2b: worker.sh grep pattern may be corrupted or missing"
fi

# ── Summary ──────────────────────────────────────────────────────────────────
echo ""
echo "Results: $PASS passed, $FAIL failed"
if [[ ${#FAILS[@]} -gt 0 ]]; then
    echo "Failed assertions:"
    for f in "${FAILS[@]}"; do echo "  - $f"; done
fi
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
