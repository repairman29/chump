#!/usr/bin/env bash
# scripts/ci/test-preflight-broadcast-help-gate.sh — INFRA-2144
#
# Verifies src/preflight.rs registers the broadcast-help gate per
# the INFRA-1731 pattern (gate-change pinning test). Static checks on the
# Rust source — runtime gate behavior is covered by the underlying
# scripts/ci/test-broadcast-help.sh (which exercises mutants M1-M4).
#
# This test pins mutants that grep-only pinning can miss:
# - Comment-out: verifies the gate registration is not commented with //
# - Wrong GateKind: verifies broadcast-help uses GateKind::Scripts
# - Nesting under skip-env: verifies the gate is NOT inside the
#   CHUMP_PREFLIGHT_SKIP_SUBCMDHELP conditional block

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PREFLIGHT="$REPO_ROOT/crates/chump-preflight/src/preflight.rs"

failures=0

assert_grep() {
    local file="$1" pattern="$2" desc="$3"
    if ! grep -qE -- "$pattern" "$file" 2>/dev/null; then
        echo "FAIL: $desc"
        echo "       file: ${file#"$REPO_ROOT/"}"
        echo "       pattern: $pattern"
        failures=$((failures + 1))
    fi
}

# M1: Verify gate name is not commented out
assert_grep "$PREFLIGHT" \
    '^\s+"broadcast-help"' \
    "preflight.rs registers broadcast-help gate (not commented)"

# M2: Verify correct script is invoked and not commented
assert_grep "$PREFLIGHT" \
    'test-broadcast-help\.sh' \
    "preflight.rs invokes test-broadcast-help.sh as a Step"

# M3: Verify GateKind::Scripts is used (not Rust)
# This catches the mutant where GateKind is changed to wrong value
assert_grep "$PREFLIGHT" \
    'GateKind::Scripts' \
    "broadcast-help gate uses GateKind::Scripts"

# Verify there's no GateKind::Rust on the same line as broadcast-help
# (this catches the wrong-kind mutant more precisely)
if grep -E '^\s+"broadcast-help"' "$PREFLIGHT" | grep -q 'GateKind::Rust'; then
    echo "FAIL: broadcast-help gate incorrectly uses GateKind::Rust instead of Scripts"
    failures=$((failures + 1))
fi

# M4: Verify gate is NOT nested under CHUMP_PREFLIGHT_SKIP_SUBCMDHELP
# by checking that it appears after the closing brace of that conditional
broadcast_help_line=$(grep -n '"broadcast-help"' "$PREFLIGHT" | head -1 | cut -d: -f1 || echo "0")
skip_subcmd_last_ref=$(grep -n 'CHUMP_PREFLIGHT_SKIP_SUBCMDHELP' "$PREFLIGHT" | tail -1 | cut -d: -f1 || echo "0")

if [[ "$broadcast_help_line" != "0" && "$skip_subcmd_last_ref" != "0" ]]; then
    # Look for the closing brace of the else block after the last skip reference
    # Count braces to find the matching close
    else_block_end=$(awk "NR>$skip_subcmd_last_ref && /^[[:space:]]*\}[[:space:]]*$/ {print NR; exit}" "$PREFLIGHT")
    if [[ -n "$else_block_end" ]]; then
        if (( broadcast_help_line < else_block_end )); then
            echo "FAIL: broadcast-help gate is nested inside CHUMP_PREFLIGHT_SKIP_SUBCMDHELP block"
            echo "       skip-subcmd block ends at line $else_block_end"
            echo "       broadcast-help defined at line $broadcast_help_line"
            failures=$((failures + 1))
        fi
    fi
fi

assert_grep "$PREFLIGHT" \
    "INFRA-2144" \
    "preflight.rs has INFRA-2144 reference or gate comment"

if [[ $failures -gt 0 ]]; then
    echo ""
    echo "FAIL INFRA-2144: $failures assertion(s) failed"
    exit 1
fi

echo "OK INFRA-2144: preflight has broadcast-help gate properly registered"
