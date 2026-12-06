#!/usr/bin/env bash
# RESILIENT-009: corrupt a fresh worktree's .git to point at a sibling's gitdir; assert detect + repair.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git init -q "$T/repo" && cd "$T/repo"
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git worktree add -q "$T/wt-a" -b a; git worktree add -q "$T/wt-b" -b b
printf 'gitdir: %s\n' "$T/repo/.git/worktrees/wt-a" > "$T/wt-b/.git"
gd="$(git -C "$T/wt-b" rev-parse --absolute-git-dir)"
[[ "$gd" == "$T/repo/.git/worktrees/wt-a" ]] || { echo "FAIL: corruption not in place ($gd)"; exit 1; }
export CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_REPO="$T/repo"
bash "$ROOT/scripts/coord/gap-claim.sh" --verify-gitdir "$T/wt-b" TEST-1
[[ "$(git -C "$T/wt-b" rev-parse --absolute-git-dir)" == "$T/repo/.git/worktrees/wt-b" ]] || { echo "FAIL: not repaired"; exit 1; }
grep -q '"kind":"worktree_gitdir_repaired_postadd"' "$T/amb.jsonl" && grep -q expected_toplevel "$T/amb.jsonl" || { echo "FAIL: no event"; exit 1; }
echo "PASS"
