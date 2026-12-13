#!/usr/bin/env bash
# INFRA-2038: chump gap ship of an idempotent metadata-only flip (closed_pr already
# set + matches) must succeed without CHUMP_GAP_SHIP_SKIP_STALE_CHECK=1 even when
# the branch is >15 commits behind origin/main.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
CHUMP_BIN="${CHUMP_BIN:-${CARGO_TARGET_DIR:-$REPO_ROOT/target}/debug/chump}"
[[ -x "$CHUMP_BIN" ]] || CHUMP_BIN="chump"
command -v "$CHUMP_BIN" >/dev/null 2>&1 || [[ -x "$CHUMP_BIN" ]] || fail "no chump binary"
# shellcheck source=../coord/lib/test-sandbox.sh
source "$REPO_ROOT/scripts/coord/lib/test-sandbox.sh"
TMP="$(mktemp -d -t test-infra-2038.XXXXXX)"
SANDBOX="$TMP/sandbox"
trap 'chump_test_sandbox_cleanup "$SANDBOX"; rm -rf "$TMP"' EXIT
git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$SANDBOX" 2>/dev/null
git -C "$SANDBOX" config user.email t@chump.bot
git -C "$SANDBOX" config user.name Test
git -C "$SANDBOX" config commit.gpgsign false
git -C "$SANDBOX" checkout -q -B main
git -C "$SANDBOX" commit -q --allow-empty -m "base"
CHUMP_ALLOW_MAIN_PUSH=1 git -C "$SANDBOX" push -q origin main
chump_test_sandbox_setup "$SANDBOX"
cd "$SANDBOX"
GAP=$(CHUMP_RESERVE_SCAN_OPEN_PRS=0 "$CHUMP_BIN" gap reserve --domain CREDIBLE --title "CREDIBLE: metadata-only stale smoke" --priority P3 --force 2>&1 | grep '^CREDIBLE-' | tail -1)
[ -n "$GAP" ] || fail "cannot reserve gap"
"$CHUMP_BIN" gap set "$GAP" --closed-pr 12345 >/dev/null 2>&1 || fail "cannot set closed_pr"
git -C "$SANDBOX" add -A >/dev/null 2>&1 || true
git -C "$SANDBOX" commit -q --allow-empty -m "feat($GAP): landed (#12345)" >/dev/null 2>&1 || true
CHUMP_ALLOW_MAIN_PUSH=1 git -C "$SANDBOX" push -q origin main
BASE=$(git -C "$SANDBOX" rev-parse HEAD)
for i in $(seq 1 30); do git -C "$SANDBOX" commit -q --allow-empty -m "c$i"; done
CHUMP_ALLOW_MAIN_PUSH=1 git -C "$SANDBOX" push -q origin main
git -C "$SANDBOX" reset -q --hard "$BASE"
"$CHUMP_BIN" gap link-pr "$GAP" 12345 --sha "$BASE" >/dev/null 2>&1 || true
env -u CHUMP_GAP_SHIP_SKIP_STALE_CHECK -u CHUMP_GAP_SERVER CHUMP_BINARY_STALENESS_CHECK=0 \
  "$CHUMP_BIN" gap ship "$GAP" --closed-pr 12345 || fail "metadata-only ship blocked by stale gate"
pass "metadata-only ship succeeded 30 commits behind without bypass"
