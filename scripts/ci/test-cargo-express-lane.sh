#!/usr/bin/env bash
# RESILIENT-2253: shell-only diff takes the express lane; Rust diff does not;
# node lock serialises cargo-heavy phases.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/scripts/coord/lib/cargo-express-lane.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
if chump_diff_needs_cargo <<< $'scripts/coord/foo.sh\nscripts/ci/test-x.sh\ndocs/a.md\nscripts/coord/x.txt\nfoo.json'; then
    fail "shell-only diff must take express lane"
fi
for p in src/main.rs crates/a/src/lib.rs Cargo.toml Cargo.lock crates/a/Cargo.toml workspace-hack/Cargo.toml; do
    chump_diff_needs_cargo <<< $'scripts/a.sh\n'"$p" || fail "$p must require cargo gates"
done
if command -v flock >/dev/null 2>&1; then
    CHUMP_CARGO_NODE_LOCK="$(mktemp -u)"
    export CHUMP_CARGO_NODE_LOCK
    LIB="$ROOT/scripts/coord/lib/cargo-express-lane.sh"
    bash -c ". '$LIB'; chump_cargo_node_lock_acquire first; sleep 4" 2>/dev/null &
    holder=$!
    sleep 1
    out="$(CHUMP_CARGO_NODE_LOCK_WAIT_S=1 bash -c ". '$LIB'; chump_cargo_node_lock_acquire second" 2>&1)"
    grep -q "waiting" <<< "$out" || fail "second holder must log a wait reason"
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
    rm -f "$CHUMP_CARGO_NODE_LOCK"
fi
echo "PASS test-cargo-express-lane"
