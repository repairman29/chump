#!/usr/bin/env bash
# scripts/ci/lib/sandbox-store.sh — RESILIENT-2283 receipt-harness preamble.
# Source AFTER TMP is created. Pins CHUMP_STATE_DB to a scratch store and, at
# exit, asserts the canonical hub store's inode+size are unchanged (a fixture
# that replaces it fails the test). Chains any existing EXIT trap.
CHUMP_TEST=1; export CHUMP_TEST
# Source BEFORE the test reassigns HOME; the test's own EXIT cleanup must call
# sandbox_store_assert (a later `trap ... EXIT` would override any trap here).
_SBX_CANON="${CHUMP_CANONICAL_STATE_DB:-$HOME/chump/.chump/state.db}"
_SBX_BEFORE="$(stat -c '%i:%s' "$_SBX_CANON" 2>/dev/null || echo absent)"
_SBX_DIR="$(mktemp -d)"
CHUMP_STATE_DB="$_SBX_DIR/state.db"; export CHUMP_STATE_DB
sandbox_store_assert() {
    local now; now="$(stat -c '%i:%s' "$_SBX_CANON" 2>/dev/null || echo absent)"
    rm -rf "$_SBX_DIR"
    if [[ "$now" != "$_SBX_BEFORE" ]]; then
        echo "  FAIL: sandbox-store: canonical $_SBX_CANON changed ($_SBX_BEFORE -> $now) [RESILIENT-2283]" >&2
        return 1
    fi
    echo "  PASS: sandbox-store: canonical store untouched"
}
