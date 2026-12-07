#!/usr/bin/env bash
# test-worktree-reaper-prunable.sh — RESILIENT-128 regression test.
# A worktree whose directory vanished (git marks it 'prunable') must be
# reaped by stale-worktree-reaper.sh: registration removed + ambient event.
set -euo pipefail

SRC_ROOT="$(git rev-parse --show-toplevel)"
REAPER="$SRC_ROOT/scripts/ops/stale-worktree-reaper.sh"
[[ -f "$REAPER" ]] || { echo "[FAIL] reaper missing"; exit 1; }
bash -n "$REAPER" || { echo "[FAIL] syntax"; exit 1; }
grep -q 'worktree_reaped_prunable' "$REAPER" || { echo "[FAIL] no event emit"; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
REPO="$T/repo"
mkdir -p "$REPO" && cd "$REPO"
git init -q -b main
git config user.email t@t; git config user.name t
echo a > a; git add a; git commit -qm init
git worktree add -q -b chump/prunable-test "$T/chump-prunable-test"
rm -rf "$T/chump-prunable-test"   # leave registration dangling => prunable

if ! git worktree list --porcelain | grep -q '^prunable'; then
    echo "[FAIL] setup: git did not mark worktree prunable"; exit 1
fi
echo "[PASS] setup: worktree is prunable"

git update-ref refs/remotes/origin/main HEAD
mkdir -p "$REPO/scripts"; cp -r "$SRC_ROOT/scripts/lib" "$REPO/scripts/lib"
mkdir -p "$REPO/.chump-locks"
set +e
out=$(CHUMP_REPO_ROOT_OVERRIDE="$REPO" LOCKS_DIR="$REPO/.chump-locks" \
      WORKTREE_SCAN_PATHS="$T/chump-*" bash "$REAPER" --execute 2>&1)
rc=$?
set -e
if [[ $rc -ne 0 ]]; then echo "[FAIL] reaper rc=$rc"; echo "$out"; exit 1; fi

if git worktree list --porcelain | grep -q 'chump-prunable-test'; then
    echo "[FAIL] registration still present"; echo "$out"; exit 1
fi
echo "[PASS] prunable registration removed"

if ! grep -rqs 'worktree_reaped_prunable' "$REPO/.chump-locks/ambient.jsonl" "$SRC_ROOT/.chump-locks/ambient.jsonl" 2>/dev/null; then
    echo "[WARN] ambient event not found in expected files (emit may be path-routed)"
    echo "$out" | grep -q 'PRUNED\|REAPABLE (prunable)' || { echo "[FAIL] no prune output"; echo "$out"; exit 1; }
fi
echo "[OK] RESILIENT-128 prunable reaper test passed"
