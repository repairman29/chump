#!/usr/bin/env bash
# scripts/ci/check-push-title.sh - m-772b010b: refuse a new branch whose PR will
# be refused for its title.
#
# CI's title gate (test-pr-title-gap-id.sh, INFRA-8594) needs a gap or mission ID
# in the PR title. Until now nothing checked that before CI: `chump preflight`
# runs the gate's fixtures but has no title to give it. Six PRs pushed between
# 2026-12-15 and 2026-12-30 (#6372 #6378 #6385 #6387 #6423 #6437) each lost a
# full CI run to it and were then retitled. A PR title normally comes from a
# commit subject, so if no subject on the branch would pass, say so at the push.
#
# The rule for a good title is not restated here: every subject goes through
# test-pr-title-gap-id.sh --check-only.
#
# USAGE  check-push-title.sh --branch NAME [--head REV] [--base REF]
#
# Not judged (exit 0): claim branches (chump/<gap-id>-*) and prime/m-* branches,
# whose PR title is built by bot-merge or the Prime host from the ID in the name.
#
# EXIT  0 some subject would pass, or not applicable   1 REFUSED   2 cannot tell
# Callers must never treat 2 as refused. Pinned by scripts/ci/test-check-push-title.sh.
set -uo pipefail

BASE="origin/main"; HEAD_REV="HEAD"; BRANCH=""
TITLE_GATE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-pr-title-gap-id.sh"

unknown() { echo "check-push-title: UNKNOWN: $*" >&2; exit 2; }
passed()  { echo "check-push-title: ok: $*"; exit 0; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --branch) [[ -n "${2:-}" ]] || unknown "--branch needs a name"; BRANCH="$2"; shift 2 ;;
        --head)   [[ -n "${2:-}" ]] || unknown "--head needs a revision"; HEAD_REV="$2"; shift 2 ;;
        --base)   [[ -n "${2:-}" ]] || unknown "--base needs a ref"; BASE="$2"; shift 2 ;;
        *)        unknown "unknown argument: $1" ;;
    esac
done
[[ -n "$BRANCH" ]] || unknown "--branch is required"
[[ -f "$TITLE_GATE" ]] || unknown "title gate not found: $TITLE_GATE"

[[ "$BRANCH" =~ ^chump/[A-Za-z]+(-[A-Za-z]+)?-[0-9]+(-|$) ]] && passed "claim branch, titled by bot-merge"
[[ "$BRANCH" =~ ^prime/m-[0-9A-Za-z_-]{6,20}$ ]] && passed "mission branch, titled by the Prime host"

mb="$(git merge-base "$BASE" "$HEAD_REV" 2>/dev/null)" && [[ -n "$mb" ]] \
    || unknown "no merge base between $BASE and $HEAD_REV (missing ref or shallow clone?)"
subjects="$(git log --no-merges --format=%s "$mb..$HEAD_REV" 2>/dev/null)" \
    || unknown "cannot list commits since $mb"
[[ -n "$subjects" ]] || passed "no commits ahead of $BASE"

while IFS= read -r subject; do
    [[ -n "$subject" ]] || continue
    rc=0
    PR_TITLE="$subject" HEAD_REF="$BRANCH" PR_AUTHOR="" bash "$TITLE_GATE" --check-only >/dev/null 2>&1 || rc=$?
    case "$rc" in
        0) passed "'$subject' is a valid PR title" ;;
        1) ;;
        *) unknown "title gate exited $rc" ;;
    esac
done <<<"$subjects"

echo "check-push-title: REFUSED: no commit on '$BRANCH' names a gap or mission, so CI will refuse the PR title:"
head -3 <<<"$subjects" | sed 's/^/     /'
echo "   How to bypass cleanly: put the ID in a commit subject and push again, e.g. git commit --amend -m 'fix(INFRA-1234): <summary>' or '[m-<id>] <summary>', and use it as the PR title."
exit 1
