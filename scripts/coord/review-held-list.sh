#!/usr/bin/env bash
# scripts/coord/review-held-list.sh — CREDIBLE-1526 (PHASE-R R3, AC3)
# List open PRs carrying a review hold label, with diff stat. Used by the
# SessionStart digest and `fleet-brief.sh`. Silent when nothing is held.
# Test hook: CHUMP_REVIEW_HELD_JSON = canned `gh pr list --json` payload.
set -uo pipefail
json="${CHUMP_REVIEW_HELD_JSON:-}"
if [[ -z "$json" ]]; then
    command -v gh >/dev/null 2>&1 || exit 0
    json="$(CHUMP_GH_CALL_CRITICALITY=background gh pr list --state open --label review-held \
        --json number,title,additions,deletions,changedFiles --limit 20 2>/dev/null || true)"
fi
[[ -n "$json" ]] || exit 0
python3 -c '
import json, sys
try:
    prs = json.loads(sys.argv[1])
except Exception:
    sys.exit(0)
if not prs:
    sys.exit(0)
print("HELD for review (%d): remove label review-held after human approval" % len(prs))
for p in prs:
    print("  #%s +%s/-%s in %s files  %s" % (p.get("number"), p.get("additions", 0),
          p.get("deletions", 0), p.get("changedFiles", 0), (p.get("title") or "")[:70]))
' "$json"
