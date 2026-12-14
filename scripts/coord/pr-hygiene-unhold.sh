#!/usr/bin/env bash
# scripts/coord/pr-hygiene-unhold.sh — INFRA-9728
#
# Systemic auto-unhold: remove the `review-held` label from open PRs that are
# CLEAN + MERGEABLE, have no review decision, and have sat untouched for more
# than CHUMP_UNHOLD_MIN_AGE_MIN (default 30) minutes.
#
# Safety: before removing the label, verify the PR has a current-head APPROVE
# from the review organ (review_hold_allows). This fails closed: an unreviewed
# PR, or one with an outstanding organ verdict, is never unheld. PRs carrying
# a deliberate hold (no-auto-merge, needs-human, review-needs-mutants) are
# never touched.
#
# Usage: pr-hygiene-unhold.sh [--apply] [--repo owner/repo]   (default: dry-run)
# Test hook: CHUMP_UNHOLD_NOW_EPOCH overrides "now".
# scanner-anchor: "kind":"pr_hygiene_unheld"
set -uo pipefail

APPLY=0; REPO=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --apply) APPLY=1 ;;
        --repo) REPO="${2:-}"; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
    shift
done
MIN_AGE="${CHUMP_UNHOLD_MIN_AGE_MIN:-30}"
NOW="${CHUMP_UNHOLD_NOW_EPOCH:-$(date -u +%s)}"
repo_arg=(); [[ -n "$REPO" ]] && repo_arg=(--repo "$REPO")
AMB="${CHUMP_AMBIENT_LOG:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.chump-locks/ambient.jsonl}"

# shellcheck source=scripts/coord/lib/review-hold.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/review-hold.sh" 2>/dev/null || {
    echo "[pr-hygiene] review-hold.sh not found" >&2; exit 1
}

# Determine the review organ's login (the account whose APPROVE comments we trust)
ORGAN_LOGIN="$(CHUMP_GH_CALL_CRITICALITY=background gh api user --jq '.login' 2>/dev/null || true)"
if [[ -z "$ORGAN_LOGIN" ]]; then
    echo "[pr-hygiene] WARN: cannot determine organ login — will not verify APPROVE; PRs will not be unheld" >&2
fi

list="$(CHUMP_GH_CALL_CRITICALITY=background gh pr list "${repo_arg[@]}" --state open --limit 200 \
    --json number,labels,mergeStateStatus,mergeable,reviewDecision,updatedAt,headRefOid 2>/dev/null)" \
    || { echo "[pr-hygiene] gh pr list failed" >&2; exit 1; }

targets="$(NOW="$NOW" MIN_AGE="$MIN_AGE" python3 -c '
import json, os, sys, datetime
now = int(os.environ["NOW"]); min_age = int(os.environ["MIN_AGE"]) * 60
protect = {"no-auto-merge", "needs-human", "review-needs-mutants"}
for p in json.loads(sys.argv[1] or "[]"):
    names = {(l or {}).get("name", "").lower() for l in p.get("labels") or []}
    if "review-held" not in names or names & protect:
        continue
    if p.get("mergeStateStatus") != "CLEAN" or p.get("mergeable") != "MERGEABLE":
        continue
    if p.get("reviewDecision"):
        continue
    t = datetime.datetime.strptime(p["updatedAt"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
    if now - int(t.timestamp()) > min_age:
        print(json.dumps({"number": p["number"], "headRefOid": p.get("headRefOid", "")}))
' "$list")"

while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    pr_data="$(echo "$line" | python3 -c 'import sys, json; d = json.load(sys.stdin); print(d["number"], d.get("headRefOid", ""))')"
    pr="$(echo "$pr_data" | awk '{print $1}')"
    head="$(echo "$pr_data" | awk '{print $2}')"

    if [[ "$APPLY" == 1 ]]; then
        # Fail-closed: only unhold if organ approved (independent check that ignores review-held label).
        if ! review_hold_check_organ_approval "$pr" "$head" "${REPO:-}" "$ORGAN_LOGIN"; then
            echo "[pr-hygiene] PR #$pr: cannot verify organ APPROVE for head $head — holding" >&2
            continue
        fi
        CHUMP_GH_CALL_CRITICALITY=background gh pr edit "$pr" "${repo_arg[@]}" --remove-label review-held >/dev/null 2>&1 || {
            echo "[pr-hygiene] PR #$pr: unhold failed" >&2
            continue
        }
        mkdir -p "$(dirname "$AMB")" 2>/dev/null
        printf '{"ts":"%s","kind":"pr_hygiene_unheld","pr":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$pr" >> "$AMB" 2>/dev/null || true
        echo "[pr-hygiene] PR #$pr: removed review-held"
    else
        echo "[pr-hygiene] PR #$pr: would remove review-held (dry-run)"
    fi
done <<< "$targets"
exit 0
