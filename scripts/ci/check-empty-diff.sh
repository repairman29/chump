#!/usr/bin/env bash
# scripts/ci/check-empty-diff.sh — m-bf10a625: refuse a PR whose diff is empty.
#
# A branch can carry commits and still change nothing (work reverted, or never
# written). Squash-merged, that reads as a ship and lands no work. This is the
# ONE definition of "empty" shared by `chump preflight`, the pre-push hook and
# the review organ. m-6dc55172: a branch whose every change is already on the
# base (a gap shipped twice) lands nothing either, so it counts as EMPTY too.
#
# USAGE
#   check-empty-diff.sh [--base REF]      current repo, REF...HEAD (default origin/main)
#   check-empty-diff.sh --head REV        judge REV (what a push sends), not HEAD
#   check-empty-diff.sh --diff-file FILE  a PR diff already in hand
#
# In git mode a branch with no commits ahead of the merge base, or a worktree
# with staged, unstaged or untracked changes, is work in progress: exit 0.
# --head ignores the worktree: CI only ever sees the commits.
#
# EXIT  0 non-empty or not applicable   1 EMPTY   2 the diff could not be computed
# Callers must never treat 2 as empty. Pinned by scripts/ci/test-check-empty-diff.sh.
set -uo pipefail

BASE="origin/main"; HEAD_REV=""; DIFF_FILE=""; MODE=git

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
        --head)      [[ -n "${2:-}" ]] || unknown "--head needs a revision"; HEAD_REV="$2"; shift 2 ;;
        --diff-file) [[ -n "${2:-}" ]] || unknown "--diff-file needs a path"; DIFF_FILE="$2"; MODE=file; shift 2 ;;
        -h|--help)   sed -n '2,22p' "${BASH_SOURCE[0]}"; exit 0 ;;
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

tip="$(git rev-parse --verify --quiet "${HEAD_REV:-HEAD}^{commit}" 2>/dev/null)" \
    || unknown "cannot resolve ${HEAD_REV:-HEAD} to a commit"
mb="$(git merge-base "$BASE" "$tip" 2>/dev/null)" && [[ -n "$mb" ]] \
    || unknown "no merge base between $BASE and ${HEAD_REV:-HEAD} (missing ref or shallow clone?)"
ahead="$(git rev-list --count "$mb..$tip" 2>/dev/null)" || unknown "cannot count commits since $mb"
[[ "$ahead" == 0 ]] && passed "no commits ahead of $BASE"

if [[ -z "$HEAD_REV" ]]; then
    dirty="$(git status --porcelain --untracked-files=normal 2>/dev/null)" || unknown "git status failed"
    [[ -n "$dirty" ]] && passed "uncommitted changes present"
fi

# One raw line per changed path: old/new mode, old/new blob, status, path.
ours="$(git diff-tree -r --no-renames "$mb" "$tip" 2>/dev/null)" || unknown "git diff-tree $mb $tip failed"
[[ -z "$ours" ]] && empty "$ahead commit(s) ahead of $BASE, but the net diff is empty"

# If the base made every one of those same changes since the merge base, merging
# is a no-op. Exact matches only: a file the base has since edited further does
# not match, so a doubtful case passes.
theirs="$(git diff-tree -r --no-renames "$mb" "$BASE" 2>/dev/null)" || unknown "git diff-tree $mb $BASE failed"
missing="$(LC_ALL=C comm -23 <(LC_ALL=C sort <<<"$ours") <(LC_ALL=C sort <<<"$theirs"))" \
    || unknown "could not compare the branch with $BASE"
[[ -z "$missing" ]] && empty "$ahead commit(s) ahead of $BASE, but every change is already on $BASE"
passed "$ahead commit(s) with a net diff against $BASE"
