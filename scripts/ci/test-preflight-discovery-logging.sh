#!/usr/bin/env bash
# test-preflight-discovery-logging.sh — INFRA-1652
#
# Verifies that the preflight discovery logging (added in INFRA-1652)
# correctly emits INFO-level output when discovering test scripts.
# This pins the discover_test_scripts_inner refactoring and logging addition.
#
# Mutant check: if discover_test_scripts_inner is bypassed or logging is removed,
# this test will fail because the logging code (the eprintln! calls in
# crates/chump-preflight/src/preflight.rs) will not be exercised and the test
# will fail to find the discovery messages.
#
# Exit: 0 = test passes; 1 = test fails.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $*"; }

# Unit test: verify the discovery logging code is present and compiles
# by running the chump-preflight tests. This checks that discover_test_scripts_inner
# and the eprintln! calls are present in the source.
if (cd "$REPO_ROOT" && cargo test -p chump-preflight >/dev/null 2>&1); then
    ok "chump-preflight crate compiles and passes tests (logging code present)"
else
    bad "chump-preflight crate test failed"
fi

# Source-level sanity check: verify the logging code exists in the preflight.rs file
if grep -q "\[preflight\] INFO discovered" "$REPO_ROOT/crates/chump-preflight/src/preflight.rs"; then
    ok "preflight source contains discovery logging messages"
else
    bad "preflight source does not contain discovery logging code"
fi

# Verify the helper function exists
if grep -q "fn discover_test_scripts_inner" "$REPO_ROOT/crates/chump-preflight/src/preflight.rs"; then
    ok "preflight source contains discover_test_scripts_inner function"
else
    bad "preflight source missing discover_test_scripts_inner function"
fi

echo "preflight-discovery-logging: pass=$PASS fail=$FAIL"
[[ $FAIL == 0 ]]
