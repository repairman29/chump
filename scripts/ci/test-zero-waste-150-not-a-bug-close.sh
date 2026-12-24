#!/usr/bin/env bash
# ZERO-WASTE-150: guard that (1) no docs/<ID>-NOTES.md exists, (2) `chump gap close
# --not-a-bug` is implemented + registered, (3) worker.sh points agents at it.
set -euo pipefail

# INFRA-9823: isolate from fleet canonical gap/store server env vars
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_GAP_API_URL CHUMP_STORE_API_URL \
    CHUMP_GAP_URL CHUMP_STORE_BACKEND CHUMP_TEAM_URL CHUMP_STORE_SHADOW CHUMP_STATE_DB
cd "$(git rev-parse --show-toplevel)"
fail() { echo "FAIL: $*" >&2; exit 1; }
n=$(find docs -maxdepth 1 -name "*-NOTES*.md" | wc -l)
[ "$n" -eq 0 ] || fail "docs/<ID>-NOTES.md files present ($n); use chump gap close --not-a-bug"
grep -q 'fn close_not_a_bug' crates/chump-gap-store/src/lib.rs || fail "store close_not_a_bug missing"
grep -q '"--not-a-bug"' src/cli_dispatch/gap_modes.rs || fail "CLI --not-a-bug missing"
grep -q 'kind: gap_closed_not_a_bug' docs/observability/EVENT_REGISTRY.yaml || fail "event not registered"
grep -q 'gap close ${GAP_ID} --not-a-bug' scripts/dispatch/worker.sh || fail "worker.sh does not call --not-a-bug"

# Behavioural pins: run the real CLI against a throwaway repo + state.db.
BIN="${CHUMP_BIN:-}"
if [ -z "$BIN" ]; then
  tgt="${CARGO_TARGET_DIR:-$(pwd)/target}"
  [ -x "$tgt/debug/chump" ] || cargo build --bin chump >/dev/null 2>&1
  BIN="$tgt/debug/chump"
fi
[ -x "$BIN" ] || fail "chump binary not found ($BIN)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
( cd "$T" && git init -q && git -c user.email=a@b -c user.name=t commit -q --allow-empty -m i ) >/dev/null
export CHUMP_STATE_DB="$T/.chump/state.db" CHUMP_GAP_RESERVE_NO_OUTCOME=1 CHUMP_GAP_RESERVE_NO_SIMILARITY=1
cd "$T"
rc() { set +e; "$@" >/dev/null 2>&1; r=$?; set -e; echo "$r"; }
id=$("$BIN" gap reserve --domain ZW --title "nab probe" --priority P2 2>/dev/null | tail -1)
[ -n "$id" ] || fail "could not reserve probe gap"
[ "$(rc "$BIN" gap close "$id" --not-a-bug)" = 2 ] || fail "missing --reason must exit 2"
[ "$(rc "$BIN" gap close "$id" --not-a-bug --reason "  ")" = 1 ] || fail "blank reason must exit 1"
[ "$(rc "$BIN" gap close ZW-9999 --not-a-bug --reason x)" = 1 ] || fail "missing gap must exit 1"
[ "$(rc "$BIN" gap close "$id" --not-a-bug --reason "leaked fixture")" = 0 ] || fail "close must exit 0"
[ "$(rc "$BIN" gap close "$id" --not-a-bug --reason again)" = 1 ] || fail "re-close of terminal gap must exit 1"
echo "PASS: ZERO-WASTE-150 not-a-bug close wired"
