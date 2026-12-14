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
# - Wrong scope block: verifies the gate is in Scripts-scope, not Rust-scope
# - Nesting under skip-env: verifies the gate is NOT inside the
#   CHUMP_PREFLIGHT_SKIP_SUBCMDHELP conditional block

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PREFLIGHT="${PREFLIGHT:-$REPO_ROOT/crates/chump-preflight/src/preflight.rs}"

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

# M1: Verify gate name is not commented out (exact match: "broadcast-help",)
assert_grep "$PREFLIGHT" \
    '^\s+"broadcast-help",' \
    "preflight.rs registers broadcast-help gate (not commented)"

# M2: Verify correct script is invoked and not commented
assert_grep "$PREFLIGHT" \
    'test-broadcast-help\.sh' \
    "preflight.rs invokes test-broadcast-help.sh as a Step"

# M3: Verify GateKind::Scripts is used (not Rust) by checking within
# the step() call that contains "broadcast-help". Extract the step block
# and verify the GateKind within it.
broadcast_help_line=$(grep -n '^\s*"broadcast-help",' "$PREFLIGHT" | cut -d: -f1)
if [[ -z "$broadcast_help_line" ]]; then
    echo "FAIL: could not locate broadcast-help gate line"
    failures=$((failures + 1))
else
    # Extract the step() call: from broadcast_help_line back to find the opening
    # steps.push(step(...)), then forward to find GateKind. The call looks like:
    # steps.push(step(
    #     "broadcast-help",
    #     &["bash", "scripts/ci/test-broadcast-help.sh"],
    #     GateKind::Scripts,
    # ));
    # So GateKind should be 2-3 lines after the name. Extract lines and verify.
    gate_kind_line=$(sed -n "${broadcast_help_line},+5p" "$PREFLIGHT" | grep -E 'GateKind::(Scripts|Rust)' | head -1 || true)

    if [[ -z "$gate_kind_line" ]]; then
        echo "FAIL: could not find GateKind in broadcast-help step"
        failures=$((failures + 1))
    elif echo "$gate_kind_line" | grep -q 'GateKind::Rust'; then
        echo "FAIL: broadcast-help gate uses GateKind::Rust instead of GateKind::Scripts"
        echo "       line: $gate_kind_line"
        failures=$((failures + 1))
    elif ! echo "$gate_kind_line" | grep -q 'GateKind::Scripts'; then
        echo "FAIL: broadcast-help gate uses unexpected GateKind value"
        echo "       line: $gate_kind_line"
        failures=$((failures + 1))
    fi
fi

# M4: Verify gate is in Scripts-scope block, not Rust-scope block.
# Use brace-counting to find the actual end of Rust scope.
if [[ -n "$broadcast_help_line" ]]; then
    scripts_scope_start=$(grep -n 'if scope.includes(GateKind::Scripts)' "$PREFLIGHT" | head -1 | cut -d: -f1)
    rust_scope_start=$(grep -n 'if scope.includes(GateKind::Rust)' "$PREFLIGHT" | cut -d: -f1)

    if [[ -z "$scripts_scope_start" ]] || [[ -z "$rust_scope_start" ]]; then
        echo "FAIL: could not locate scope blocks in preflight.rs"
        failures=$((failures + 1))
    else
        # Find the end of Rust scope by counting braces from rust_scope_start
        # Read the file, extract from rust_scope_start onwards, count opening braces,
        # and stop when we find a closing brace that matches the opening.
        rust_scope_end=$(awk "
            NR == $rust_scope_start { depth=0; next }
            NR > $rust_scope_start {
                # Count opening and closing braces
                for (i=1; i<=length(\$0); i++) {
                    c = substr(\$0, i, 1)
                    if (c == \"{\") depth++
                    if (c == \"}\") {
                        depth--
                        if (depth < 0) {
                            print NR
                            exit
                        }
                    }
                }
            }
        " "$PREFLIGHT")

        if [[ -z "$rust_scope_end" ]]; then
            echo "FAIL: could not find end of Rust-scope block"
            failures=$((failures + 1))
        elif (( broadcast_help_line < rust_scope_end )); then
            echo "FAIL: broadcast-help gate is inside Rust-scope block, not Scripts-scope"
            echo "       Rust-scope block: lines $rust_scope_start-$rust_scope_end"
            echo "       broadcast-help at line $broadcast_help_line"
            echo "       Scripts-scope starts at line $scripts_scope_start (after Rust scope)"
            failures=$((failures + 1))
        fi
    fi
fi

# M5: Verify gate is NOT nested under CHUMP_PREFLIGHT_SKIP_SUBCMDHELP
# by checking that it appears after the closing brace of that conditional
if [[ -n "$broadcast_help_line" ]]; then
    skip_subcmd_last_ref=$(grep -n 'CHUMP_PREFLIGHT_SKIP_SUBCMDHELP' "$PREFLIGHT" | tail -1 | cut -d: -f1 || echo "0")

    if [[ "$skip_subcmd_last_ref" != "0" ]]; then
        # Find the closing brace of the else block following the last skip reference
        else_block_end=$(awk "NR>$skip_subcmd_last_ref && /^[[:space:]]*\}[[:space:]]*\$/ {print NR; exit}" "$PREFLIGHT")
        if [[ -n "$else_block_end" ]]; then
            if (( broadcast_help_line < else_block_end )); then
                echo "FAIL: broadcast-help gate is nested inside CHUMP_PREFLIGHT_SKIP_SUBCMDHELP block"
                echo "       skip-subcmd block ends at line $else_block_end"
                echo "       broadcast-help defined at line $broadcast_help_line"
                failures=$((failures + 1))
            fi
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
