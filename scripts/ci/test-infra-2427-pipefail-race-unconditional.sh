#!/usr/bin/env bash
# scripts/ci/test-infra-2427-pipefail-race-unconditional.sh
#
# INFRA-2427: Verify pipefail-race-sweep gate cannot be bypassed.
#
# After INFRA-2427 (delete CHUMP_PREFLIGHT_SKIP_PIPEFAIL bypass), the
# pipefail-race-sweep step runs unconditionally when Scripts scope is active.
#
# This test verifies that:
#   1. Setting CHUMP_PREFLIGHT_SKIP_PIPEFAIL env var does NOT skip the step
#   2. The pipefail-race-sweep step is included in the Scripts scope
#
# Mutants caught:
#   - Wrapping the step.push in an if-statement around CHUMP_PREFLIGHT_SKIP_PIPEFAIL
#   - Removing the step.push line entirely
#   - Changing the step name or command incorrectly
#

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CHUMP="${CHUMP_BIN:-${REPO_ROOT}/target/debug/chump}"

if [[ ! -x "$CHUMP" ]]; then
    CHUMP="${HOME}/.cargo/bin/chump"
fi
if [[ ! -x "$CHUMP" ]]; then
    CHUMP="$(command -v chump 2>/dev/null || echo "")"
fi
if [[ -z "$CHUMP" || ! -x "$CHUMP" ]]; then
    echo "  SKIP: chump binary not found (run 'cargo build --bin chump')"
    exit 0
fi

# Test 1: Verify pipefail-race-sweep appears in --json output for Scripts scope
echo "  Test 1: pipefail-race-sweep included in Scripts scope"
output=$("$CHUMP" preflight --scope scripts --json --keep-going 2>&1 || true)
if echo "$output" | grep -q '"step":"pipefail-race-sweep"'; then
    echo "    PASS: pipefail-race-sweep step found in scripts scope"
else
    echo "    FAIL: pipefail-race-sweep step not found in scripts scope output"
    echo "    Output: $output"
    exit 1
fi

# Test 2: Verify CHUMP_PREFLIGHT_SKIP_PIPEFAIL env var does NOT skip the step
echo "  Test 2: CHUMP_PREFLIGHT_SKIP_PIPEFAIL is now ignored"
output2=$(CHUMP_PREFLIGHT_SKIP_PIPEFAIL=1 "$CHUMP" preflight --scope scripts --json --keep-going 2>&1 || true)
if echo "$output2" | grep -q '"step":"pipefail-race-sweep"'; then
    echo "    PASS: pipefail-race-sweep still runs even with CHUMP_PREFLIGHT_SKIP_PIPEFAIL=1"
else
    echo "    FAIL: pipefail-race-sweep was skipped despite being unconditional"
    echo "    Output: $output2"
    exit 1
fi

# Test 3: Verify no "preflight_pipefail_bypassed" ambient event is emitted
echo "  Test 3: No bypass ambient event emitted"
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
export CHUMP_AMBIENT_DIR="$tmpdir"
export CHUMP_PREFLIGHT_SKIP_PIPEFAIL=1
output3=$("$CHUMP" preflight --scope scripts --json --keep-going 2>&1 || true)
if [[ -f "$tmpdir/ambient.jsonl" ]]; then
    if grep -q "preflight_pipefail_bypassed" "$tmpdir/ambient.jsonl"; then
        echo "    FAIL: bypass event was emitted (gate is still conditional)"
        exit 1
    fi
fi
echo "    PASS: No bypass event emitted"

echo "  All tests passed"
exit 0
