#!/usr/bin/env bash
# CREDIBLE-1526: review-held-list.sh lists held PRs with diff stat; code-reviewer
# applies the label on ESCALATE; review-hold workflow exists.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
cat > "$tmp" <<'J'
[{"number":11,"title":"held one","labels":[{"name":"review-held"}],"additions":5,"deletions":2,"changedFiles":3},
 {"number":12,"title":"clean","labels":[],"additions":1,"deletions":1,"changedFiles":1}]
J
out="$(REVIEW_HELD_JSON="$tmp" scripts/coord/review-held-list.sh)"
grep -q '#11 +5/-2 in 3 files' <<<"$out" || { echo "FAIL held row: $out"; exit 1; }
! grep -q '#12' <<<"$out" || { echo "FAIL clean PR listed"; exit 1; }
[[ "$(grep -c 'add-label review-held' scripts/coord/code-reviewer-agent.sh)" -ge 2 ]] || { echo "FAIL label on ESCALATE"; exit 1; }
grep -q 'review-hold:' .github/workflows/review-hold.yml || { echo "FAIL workflow"; exit 1; }
echo "PASS test-review-held-list"
