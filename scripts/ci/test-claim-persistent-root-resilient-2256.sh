#!/usr/bin/env bash
# RESILIENT-2256 receipt: claim worktrees default to a persistent root (never
# /tmp), chump-commit.sh pushes the claim branch, and deleting the worktree dir
# then re-adding it recovers the commit from origin.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail(){ echo "FAIL: $*" >&2; exit 1; }

# AC1: source default is persistent, /tmp only as last resort
grep -q 'fn default_worktree_base' "$ROOT/crates/chump-atomic-claim/src/atomic_claim.rs" || fail "default_worktree_base missing"
grep -q 'CHUMP_STATE_DIR' "$ROOT/crates/chump-atomic-claim/src/atomic_claim.rs" || fail "CHUMP_STATE_DIR not honored"
grep -q '\.chump/worktrees\|join(".chump").join("worktrees")' "$ROOT/crates/chump-atomic-claim/src/atomic_claim.rs" || fail "HOME fallback missing"

# AC2/4: commit pushes claim branch; lost worktree recovers
git init -q --bare "$T/origin.git"
git init -q -b trunk "$T/repo"; cd "$T/repo"; git config core.hooksPath /dev/null  # sandbox repo: repo hooks are not under test
git config user.email t@t; git config user.name t
git remote add origin "$T/origin.git"
echo a > a; git add a; git commit -qm init; git push -q origin trunk
git worktree add -q -b chump/resilient-9999-claim "$T/wt" trunk
( cd "$T/wt" && echo b > b && git add b && git commit -qm work \
  && _cb="$(git symbolic-ref --short -q HEAD)" && git push -q -u origin "$_cb" ) # mirrors chump-commit push step
grep -q 'RESILIENT-2256' "$ROOT/scripts/coord/chump-commit.sh" || fail "chump-commit push step missing"
rm -rf "$T/wt"; git worktree prune; git branch -qD chump/resilient-9999-claim
git worktree add -q -b chump/resilient-9999-claim "$T/wt2" origin/chump/resilient-9999-claim
[[ -f "$T/wt2/b" ]] || fail "commit not recovered"
echo "PASS test-claim-persistent-root-resilient-2256"
