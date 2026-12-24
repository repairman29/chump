#!/usr/bin/env bash
# INFRA-2038: chump gap ship of an idempotent metadata-only flip (closed_pr already
# set + matches) must succeed without CHUMP_GAP_SHIP_SKIP_STALE_CHECK=1 even when
# the branch is >15 commits behind origin/main.
set -euo pipefail

# INFRA-9819: Isolate test from canonical/remote gap-server and host state DB env vars.
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL CHUMP_STATE_DB 2>/dev/null || true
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

# Helper: test a negative case (should fail with stale_branch_blocked)
test_negative_case() {
  local test_name="$1"
  local closed_pr_db="$2"
  local closed_pr_arg="$3"
  local extra_flag="$4"

  local tmp_neg=$(mktemp -d -t test-infra-2038-neg.XXXXXX)
  local sandbox_neg="$tmp_neg/sandbox"
  trap "chump_test_sandbox_cleanup '$sandbox_neg'; rm -rf '$tmp_neg'" RETURN

  git init -q --bare "$tmp_neg/origin.git"
  git clone -q "$tmp_neg/origin.git" "$sandbox_neg" 2>/dev/null
  git -C "$sandbox_neg" config user.email t@chump.bot
  git -C "$sandbox_neg" config user.name Test
  git -C "$sandbox_neg" config commit.gpgsign false
  git -C "$sandbox_neg" checkout -q -B main
  git -C "$sandbox_neg" commit -q --allow-empty -m "base"
  CHUMP_ALLOW_MAIN_PUSH=1 git -C "$sandbox_neg" push -q origin main
  chump_test_sandbox_setup "$sandbox_neg"
  cd "$sandbox_neg"

  local gap_neg=$(CHUMP_RESERVE_SCAN_OPEN_PRS=0 "$CHUMP_BIN" gap reserve --domain CREDIBLE --title "CREDIBLE: $test_name" --priority P3 --force 2>&1 | grep '^CREDIBLE-' | tail -1)
  [ -n "$gap_neg" ] || fail "cannot reserve gap for $test_name"

  if [ -n "$closed_pr_db" ]; then
    "$CHUMP_BIN" gap set "$gap_neg" --closed-pr "$closed_pr_db" >/dev/null 2>&1 || fail "cannot set closed_pr for $test_name"
  fi

  git -C "$sandbox_neg" add -A >/dev/null 2>&1 || true
  git -C "$sandbox_neg" commit -q --allow-empty -m "feat: test" >/dev/null 2>&1 || true
  CHUMP_ALLOW_MAIN_PUSH=1 git -C "$sandbox_neg" push -q origin main
  BASE_NEG=$(git -C "$sandbox_neg" rev-parse HEAD)
  for i in $(seq 1 30); do git -C "$sandbox_neg" commit -q --allow-empty -m "c$i"; done
  CHUMP_ALLOW_MAIN_PUSH=1 git -C "$sandbox_neg" push -q origin main
  git -C "$sandbox_neg" reset -q --hard "$BASE_NEG"

  "$CHUMP_BIN" gap link-pr "$gap_neg" 99999 --sha "$BASE_NEG" >/dev/null 2>&1 || true

  local cmd="env -u CHUMP_GAP_SHIP_SKIP_STALE_CHECK -u CHUMP_GAP_SERVER CHUMP_BINARY_STALENESS_CHECK=0 '$CHUMP_BIN' gap ship '$gap_neg'"
  if [ -n "$closed_pr_arg" ]; then
    cmd="$cmd --closed-pr $closed_pr_arg"
  fi
  if [ -n "$extra_flag" ]; then
    cmd="$cmd $extra_flag"
  fi

  local output
  output=$(eval "$cmd" 2>&1) && fail "stale gate should block $test_name (command succeeded)" || true
  echo "$output" | grep -q "behind" || fail "stale gate should block $test_name with 'behind' message (got: $output)"
  pass "$test_name correctly blocked by stale gate"
}

# Negative case (a): mismatched --closed-pr should refuse
test_negative_case "mismatched_closed_pr" "12345" "54321" ""

# Negative case (b): matching --closed-pr WITH --update-yaml should refuse
test_negative_case "closed_pr_with_update_yaml" "99999" "99999" "--update-yaml"

# Negative case (c): no --closed-pr should refuse
test_negative_case "no_closed_pr" "" "" ""
