#!/usr/bin/env bash
# CREDIBLE-1484: pin the private-lane gate in worker.sh against specific mutants.
#
# The resolver (private_lane_resolve) is tested separately by test-private-lane.sh.
# This test verifies the gate implementation in worker.sh:
# 1. When a gap has private_repo:<slug>, the gate calls private_lane_resolve
# 2. If resolution fails, the gate REFUSES the gap (via continue + cooldown + release)
# 3. Worktree creation branches off _private_wt_repo, not $REPO_ROOT
# 4. No code path falls back to public worktree when resolution fails
#
# Mutants this test pins:
# - Remove the `continue` after refusal → gap goes to public worktree
# - Revert `${_private_wt_repo:-$REPO_ROOT}` to `$REPO_ROOT` → branches from public repo
# - Comment out the refusal block entirely → gap routes to external_repo or regular flow
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORKER_SCRIPT="$ROOT/scripts/dispatch/worker.sh"

fail=0
ok(){ echo "✓ $1"; }
bad(){ echo "✗ $1"; fail=1; }

# Test 1: refusal block exists in the right section (between private_lane_resolve call and log success)
sed -n '/if ! _private_wt_repo="$(private_lane_resolve/,/log "CREDIBLE-1484: gap.*routed to private repo/p' "$WORKER_SCRIPT" | \
    grep -q 'continue' && ok "refusal-has-continue" || bad "refusal-has-continue"

# Test 2: cooldown file is written on refusal
sed -n '/if ! _private_wt_repo="$(private_lane_resolve/,/continue/p' "$WORKER_SCRIPT" | \
    grep -q '_cd_dir.*AGENT_ID.*GAP_ID' && ok "refusal-writes-cooldown" || bad "refusal-writes-cooldown"

# Test 3: gap release is called on refusal (before continue)
sed -n '/if ! _private_wt_repo="$(private_lane_resolve/,/continue/p' "$WORKER_SCRIPT" | \
    grep -q 'chump gap release' && ok "refusal-calls-gap-release" || bad "refusal-calls-gap-release"

# Test 4: sleep before continue on refusal
sed -n '/if ! _private_wt_repo="$(private_lane_resolve/,/continue/p' "$WORKER_SCRIPT" | \
    grep -q 'sleep.*CHUMP_PREFLIGHT_FAIL_SLEEP' && ok "refusal-sleeps" || bad "refusal-sleeps"

# Test 5: private_lane_resolve is called conditionally (only if slug is non-empty)
grep -q 'if \[ -n "$_priv_slug" \]' "$WORKER_SCRIPT" && ok "conditional-resolve" || bad "conditional-resolve"

# Test 6: private_wt_repo is passed to worktree add, not REPO_ROOT
# Check that worktree add uses ${_private_wt_repo:-$REPO_ROOT} when _private_wt_repo is set
grep -q 'git -C "${_private_wt_repo:-$REPO_ROOT}" worktree add' "$WORKER_SCRIPT" && ok "worktree-uses-private" || bad "worktree-uses-private"

# Test 7: gap_json extraction (not just chump gap show fallback for tag detection)
# The fix should read gap_json via Python first, then fall back to chump gap show
grep -q "printf.*gap_json.*python3 -c" "$WORKER_SCRIPT" && ok "tag-reads-gap_json" || bad "tag-reads-gap_json"

# Test 8: fallback to chump gap show only if gap_json extraction fails
grep -q 'if \[ -z "$_priv_slug" \]' "$WORKER_SCRIPT" && ok "tag-fallback" || bad "tag-fallback"

# Test 9: private_lane_resolve failure stores error in temp file and reads it
grep -q 'private_lane_resolve.*2>".*\.privlane' "$WORKER_SCRIPT" && ok "resolve-captures-stderr" || bad "resolve-captures-stderr"

# Test 10: the conditional refusal block is specifically scoped (if ! _private_wt_repo="...")
grep -q 'if ! _private_wt_repo="$(private_lane_resolve' "$WORKER_SCRIPT" && ok "resolve-call-negated" || bad "resolve-call-negated"

# Test 11: the resolver call has NO fallback (no || echo "$REPO_ROOT" or similar)
# This pins against the fail-open mutant where resolver failure silently uses public repo.
# Extract the line with the resolver call and verify it doesn't have a fallback.
resolver_line="$(grep 'if ! _private_wt_repo="$(private_lane_resolve' "$WORKER_SCRIPT" | head -1)"
if [ -z "$resolver_line" ]; then
    bad "resolver-line-not-found"
else
    # Verify the resolver call has no || fallback that would catch failures.
    # The correct pattern is: private_lane_resolve ... 2>...");
    # The incorrect pattern is: private_lane_resolve ... 2>...) || echo "$REPO_ROOT"
    if echo "$resolver_line" | grep -qE '\)"; *then' && ! echo "$resolver_line" | grep -q ' || '; then
        ok "resolver-no-fallback"
    else
        bad "resolver-no-fallback"
    fi
fi

exit $fail
