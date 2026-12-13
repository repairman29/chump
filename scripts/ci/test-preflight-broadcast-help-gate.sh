#!/usr/bin/env bash
# scripts/ci/test-preflight-broadcast-help-gate.sh — INFRA-2144
#
# Verifies src/preflight.rs registers the broadcast-help gate per
# the INFRA-1731 pattern (gate-change pinning test). Static checks on the
# Rust source — runtime gate behavior is covered by the underlying
# scripts/ci/test-broadcast-help.sh (which exercises mutants M1-M4).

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

assert_grep "$PREFLIGHT" \
    '"broadcast-help"' \
    "preflight.rs registers broadcast-help gate"

assert_grep "$PREFLIGHT" \
    "test-broadcast-help.sh" \
    "preflight.rs invokes test-broadcast-help.sh as a Step"

assert_grep "$PREFLIGHT" \
    "INFRA-2144" \
    "preflight.rs has INFRA-2144 reference or gate comment"

if [[ $failures -gt 0 ]]; then
    echo ""
    echo "FAIL INFRA-2144: $failures assertion(s) failed"
    exit 1
fi

echo "OK INFRA-2144: preflight has broadcast-help gate properly registered"
