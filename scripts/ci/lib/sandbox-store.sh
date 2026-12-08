#!/usr/bin/env bash
# scripts/ci/lib/sandbox-store.sh — RESILIENT-2283 receipt-harness preamble.
# Source near the top of a scripts/ci/test-*.sh. It:
#   - exports CHUMP_TEST=1 and CHUMP_STATE_DB=<scratch>/state.db so no resolver
#     can hand the test the canonical hub store;
#   - records the canonical store's inode+size now and, at EXIT, fails the test
#     (exit 97) if either changed.
# Canonical path override for fixtures: CHUMP_CANONICAL_STORE.
export CHUMP_TEST=1
_SBX_DIR="$(mktemp -d)"
# Pin only when the test does not model resolver precedence itself.
[[ "${SANDBOX_STORE_NO_PIN:-}" == "1" ]] || export CHUMP_STATE_DB="$_SBX_DIR/state.db"
_SBX_CANON="${CHUMP_CANONICAL_STORE:-${HOME:-/nonexistent}/chump/.chump/state.db}"
_sbx_sig() { stat -c '%i:%s' "$_SBX_CANON" 2>/dev/null || stat -f '%i:%z' "$_SBX_CANON" 2>/dev/null || echo absent; }
_SBX_BEFORE="$(_sbx_sig)"
_sbx_exit() {
    local rc=$? after
    after="$(_sbx_sig)"
    rm -rf "$_SBX_DIR"
    if [[ "$after" != "$_SBX_BEFORE" ]]; then
        echo "  FAIL: RESILIENT-2283 canonical store changed during test ($_SBX_BEFORE -> $after): $_SBX_CANON" >&2
        exit 97
    fi
    exit "$rc"
}
# Chain after any trap the test already set: install via `sandbox_store_arm`
# AFTER the test's own EXIT trap so both run.
sandbox_store_arm() {
    local prev; prev="$(trap -p EXIT | sed -E "s/^trap -- '(.*)' EXIT$/\1/")"
    # shellcheck disable=SC2064
    trap "${prev:+$prev; }_sbx_exit" EXIT
}
