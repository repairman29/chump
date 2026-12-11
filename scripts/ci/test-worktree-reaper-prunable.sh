#!/usr/bin/env bash
# test-worktree-reaper-prunable.sh — RESILIENT-128 regression test.
# A worktree whose directory vanished is flagged `prunable` by
# `git worktree list --porcelain`; stale-worktree-reaper.sh must drop the
# registration and emit kind=worktree_reaped_prunable.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
REAPER="$REPO_ROOT/scripts/ops/stale-worktree-reaper.sh"
[[ -f "$REAPER" ]] || { echo "[FAIL] reaper missing"; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
R="$T/repo"
mkdir -p "$R"
git -C "$R" init -q -b main
git -C "$R" config user.email t@t
git -C "$R" config user.name t
echo a > "$R/a"; git -C "$R" add a; git -C "$R" commit -qm init
git init -q --bare "$T/origin.git"
git -C "$R" remote add origin "$T/origin.git"
git -C "$R" push -q origin main
mkdir -p "$R/scripts"; cp -r "$REPO_ROOT/scripts/lib" "$R/scripts/lib"
mkdir -p "$R/.claude/worktrees" "$R/.chump-locks"
WT="$R/.claude/worktrees/prunable-test"
git -C "$R" worktree add -q -b chump/prunable-test "$WT"
rm -rf "$WT"   # leave the registration dangling -> prunable

if ! git -C "$R" worktree list --porcelain | grep -q '^prunable'; then
    echo "[FAIL] setup: worktree not reported prunable"; exit 1
fi
echo "[PASS] setup: git reports worktree as prunable"

set +e
out=$(CHUMP_REPO_ROOT_OVERRIDE="$R" WORKTREE_SCAN_PATHS=".claude/worktrees" \
      bash "$REAPER" --execute 2>&1)
rc=$?
set -e
if [[ $rc -ne 0 ]]; then echo "[FAIL] reaper rc=$rc"; echo "$out"; exit 1; fi

if git -C "$R" worktree list --porcelain | grep -q 'prunable-test'; then
    echo "[FAIL] registration still present"; echo "$out"; exit 1
fi
echo "[PASS] prunable registration removed"

if ! grep -q 'worktree_reaped_prunable' "$R/.chump-locks/ambient.jsonl" 2>/dev/null; then
    echo "[FAIL] no worktree_reaped_prunable ambient event"; echo "$out"; exit 1
fi
echo "[PASS] ambient kind=worktree_reaped_prunable emitted"
echo "[OK] RESILIENT-128 prunable reaper test passed"
