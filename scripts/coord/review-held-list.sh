#!/usr/bin/env bash
# scripts/coord/review-held-list.sh — CREDIBLE-1526 AC3: list open PRs held by
# the server-side review hold (label `review-held` / `review-needs-mutants`),
# with diff stat. Used by the SessionStart digest and `fleet-brief.sh`.
# Prints nothing when no PR is held. Fail-quiet: never breaks the caller.
# Test seam: REVIEW_HELD_JSON=<file> supplies the `gh pr list` JSON.
set -u
{
    if [[ -n "${REVIEW_HELD_JSON:-}" ]]; then
        cat "$REVIEW_HELD_JSON"
    else
        command -v gh >/dev/null 2>&1 || exit 0
        CHUMP_GH_CALL_CRITICALITY=background gh pr list --state open --limit 100 \
            --json number,title,labels,additions,deletions,changedFiles 2>/dev/null
    fi
} | python3 -c '
import json, sys
try:
    prs = json.load(sys.stdin)
except Exception:
    sys.exit(0)
hold = {"review-held", "review-needs-mutants"}
rows = [p for p in prs if hold & {l.get("name", "").lower() for l in p.get("labels", [])}]
if not rows:
    sys.exit(0)
print("=== HELD PRs (review-held, CREDIBLE-1526) ===")
for p in rows:
    print("#%s +%s/-%s in %s files  %s" % (p["number"], p.get("additions", 0),
          p.get("deletions", 0), p.get("changedFiles", 0), p.get("title", "")[:80]))
print("(%d held; a human APPROVE + label removal releases)" % len(rows))
' 2>/dev/null || true
exit 0
