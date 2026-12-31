#!/usr/bin/env bash
# scripts/ci/check-empty-diff.sh — m-bf10a625: refuse a PR whose diff is empty.
#
# A branch can carry commits and still change nothing (work reverted, or never
# written). Squash-merged, that reads as a ship and lands no work. This is the
# ONE definition of "empty" shared by `chump preflight` and the review organ.
#
# USAGE
#   check-empty-diff.sh [--base REF]      current repo, REF...HEAD (default origin/main)
#   check-empty-diff.sh --diff-file FILE  a PR diff already in hand
#
# In git mode a branch with no commits ahead of the merge base, or a worktree
# with staged, unstaged or untracked changes, is work in progress: exit 0.
#
# EXIT  0 non-empty or not applicable   1 EMPTY   2 the diff could not be computed
# Callers must never treat 2 as empty. Pinned by scripts/ci/test-check-empty-diff.sh.
set -uo pipefail

BASE="origin/main"; DIFF_FILE=""; MODE=git

unknown() { echo "check-empty-diff: UNKNOWN: $*" >&2; exit 2; }
passed()  { echo "check-empty-diff: ok: $*"; exit 0; }
empty() {
    echo "check-empty-diff: EMPTY: $*"
    echo "   How to bypass cleanly: there is no bypass. Push the missing work, or close the PR / drop the branch."
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --base)      [[ -n "${2:-}" ]] || unknown "--base needs a ref"; BASE="$2"; shift 2 ;;
        --diff-file) [[ -n "${2:-}" ]] || unknown "--diff-file needs a path"; DIFF_FILE="$2"; MODE=file; shift 2 ;;
        -h|--help)   sed -n '2,18p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *)           unknown "unknown argument: $1" ;;
    esac
done

if [[ "$MODE" == file ]]; then
    [[ -f "$DIFF_FILE" && -r "$DIFF_FILE" ]] || unknown "cannot read diff file $DIFF_FILE"
    # Mode-only, rename-only and binary changes still print a `diff --git` header.
    grep -q '[^[:space:]]' "$DIFF_FILE"
    case $? in
        0) passed "the diff has content" ;;
        1) empty "the PR diff has no content" ;;
        *) unknown "could not scan $DIFF_FILE" ;;
    esac
fi

mb="$(git merge-base "$BASE" HEAD 2>/dev/null)" && [[ -n "$mb" ]] \
    || unknown "no merge base between $BASE and HEAD (missing ref or shallow clone?)"
ahead="$(git rev-list --count "$mb..HEAD" 2>/dev/null)" || unknown "cannot count commits since $mb"
[[ "$ahead" == 0 ]] && passed "no commits ahead of $BASE"

dirty="$(git status --porcelain --untracked-files=normal 2>/dev/null)" || unknown "git status failed"
[[ -n "$dirty" ]] && passed "uncommitted changes present"

git diff --quiet --no-ext-diff "$mb" HEAD 2>/dev/null
case $? in
    0) empty "$ahead commit(s) ahead of $BASE, but the net diff is empty" ;;
    1) passed "$ahead commit(s) with a net diff against $BASE" ;;
    *) unknown "git diff $mb HEAD failed" ;;
esac
