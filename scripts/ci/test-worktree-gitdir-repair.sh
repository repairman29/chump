#!/usr/bin/env bash
# RESILIENT-009: corrupt a fresh worktree's .git to point at a sibling's gitdir,
# run gap-claim.sh --verify-gitdir, assert detection + repair + ambient event.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/main"; git init -q "$R"; git -C "$R" config user.email t@e.x; git -C "$R" config user.name t
echo a > "$R/a"; git -C "$R" add a; git -C "$R" commit -qm i
git -C "$R" worktree add -q -b wa "$T/wa"; git -C "$R" worktree add -q -b wb "$T/wb"
printf 'gitdir: %s/.git/worktrees/wb\n' "$R" > "$T/wa/.git"
export CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_REPO="$R"
bash "$ROOT/scripts/coord/gap-claim.sh" --verify-gitdir "$T/wa" TEST-1 || { echo "[FAIL] repair"; exit 1; }
[[ "$(git -C "$T/wa" rev-parse --show-toplevel)" == "$(cd "$T/wa" && pwd -P)" ]] || { echo "[FAIL] toplevel wrong after repair"; exit 1; }
[[ "$(git -C "$T/wa" branch --show-current)" == wa ]] || { echo "[FAIL] branch not restored"; exit 1; }
grep -q '"kind":"worktree_gitdir_repaired_postadd"' "$T/amb.jsonl" && grep -q expected_toplevel "$T/amb.jsonl" || { echo "[FAIL] no event"; exit 1; }
echo "[PASS] RESILIENT-009 gitdir repair"
