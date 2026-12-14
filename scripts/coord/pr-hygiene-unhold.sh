#!/usr/bin/env bash
# scripts/coord/pr-hygiene-unhold.sh — INFRA-9728
#
# Systemic auto-unhold: remove the `review-held` label from open PRs that are
# CLEAN + MERGEABLE, have no review decision, and have sat untouched for more
# than CHUMP_UNHOLD_MIN_AGE_MIN (default 30) minutes.
#
# Safe by construction: removing the label does NOT arm anything. Arming is
# still gated fail-closed by review_hold_allows (needs a current-head organ
# APPROVE), so this only clears stale label noise. PRs carrying a deliberate
# hold (no-auto-merge, needs-human, review-needs-mutants) are never touched.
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

list="$(gh pr list "${repo_arg[@]}" --state open --limit 200 \
    --json number,labels,mergeStateStatus,mergeable,reviewDecision,updatedAt 2>/dev/null)" \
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
        print(p["number"])
' "$list")"

for pr in $targets; do
    if [[ "$APPLY" == 1 ]]; then
        gh pr edit "$pr" "${repo_arg[@]}" --remove-label review-held >/dev/null 2>&1 || { echo "[pr-hygiene] PR #$pr: unhold failed" >&2; continue; }
        mkdir -p "$(dirname "$AMB")" 2>/dev/null
        printf '{"ts":"%s","kind":"pr_hygiene_unheld","pr":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$pr" >> "$AMB" 2>/dev/null || true
        echo "[pr-hygiene] PR #$pr: removed review-held"
    else
        echo "[pr-hygiene] PR #$pr: would remove review-held (dry-run)"
    fi
done
exit 0
