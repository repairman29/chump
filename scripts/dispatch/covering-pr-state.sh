#!/usr/bin/env bash
# RESILIENT-2316: print the state of a PR that an agent claims "already shipped"
# a gap. Output (one word): merged | open | closed | unknown.
# `open` means the PR is the gap IN FLIGHT, not satisfied — never auto-close on it.
# Usage: covering-pr-state.sh <pr-number> [gap-id]
# Stub hook: CHUMP_GH_BIN overrides `gh` (tests).
set -uo pipefail
pr="${1:-}"; gap="${2:-}"
[ -n "$pr" ] || { echo unknown; exit 0; }
GH="${CHUMP_GH_BIN:-gh}"
out="$("$GH" api "repos/{owner}/{repo}/pulls/$pr" \
    --jq '"\(.state) \(.merged_at // "-") \(.head.ref)"' 2>/dev/null)" || { echo unknown; exit 0; }
state="${out%% *}"; rest="${out#* }"; merged_at="${rest%% *}"; head="${rest#* }"
if [ "$state" = "open" ]; then echo open; exit 0; fi
if [ "$state" = "closed" ] && [ "$merged_at" != "-" ] && [ -n "$merged_at" ]; then
    # merged, but a merged PR whose head branch is the gap's own is still fine.
    echo merged; exit 0
fi
[ "$state" = "closed" ] && { echo closed; exit 0; }
echo unknown
