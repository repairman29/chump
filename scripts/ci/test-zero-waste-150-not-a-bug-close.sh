#!/usr/bin/env bash
# ZERO-WASTE-150: guard that (1) no docs/<ID>-NOTES.md exists, (2) `chump gap close
# --not-a-bug` is implemented + registered, (3) worker.sh points agents at it.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
fail() { echo "FAIL: $*" >&2; exit 1; }
n=$(ls docs/*-NOTES*.md 2>/dev/null | wc -l)
[ "$n" -eq 0 ] || fail "docs/<ID>-NOTES.md files present ($n); use chump gap close --not-a-bug"
grep -q 'fn close_not_a_bug' crates/chump-gap-store/src/lib.rs || fail "store close_not_a_bug missing"
grep -q '"--not-a-bug"' src/cli_dispatch/gap_modes.rs || fail "CLI --not-a-bug missing"
grep -q 'kind: gap_closed_not_a_bug' docs/observability/EVENT_REGISTRY.yaml || fail "event not registered"
grep -q 'gap close ${GAP_ID} --not-a-bug' scripts/dispatch/worker.sh || fail "worker.sh does not call --not-a-bug"
echo "PASS: ZERO-WASTE-150 not-a-bug close wired"
