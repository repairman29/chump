#!/usr/bin/env bash
# revive-closed-pr-branch.sh — ZERO-WASTE-154 AC2
#
# Picker/worker helper. Given a gap ID, decide the start-point for its worktree:
# if a closed-UNMERGED PR for the gap (< MAX_AGE_DAYS old, default 30) still has
# its head branch on origin, print `origin/<branch>` so the worker REVIVES that
# work (then rebases onto main) instead of redoing it from scratch. Otherwise
# print `origin/main` and LOG WHY on stderr. Every closed-unmerged hit emits
# kind=rework_after_close to ambient.jsonl (consumed by `chump waste-tally`).
#
# Usage: revive-closed-pr-branch.sh <GAP-ID>      → stdout: start-point ref
# Env:   CHUMP_REVIVE_MAX_AGE_DAYS (30), CHUMP_REVIVE_DISABLE=1 (always main)
#        CHUMP_REVIVE_PR_JSON  TEST HOOK: fixture instead of `gh pr list`
#        CHUMP_REVIVE_BRANCH_EXISTS  TEST HOOK: "1"/"0" instead of git probe
#        CHUMP_REVIVE_NOW_EPOCH  TEST HOOK: pin "now"
set -uo pipefail
GAP="${1:-}"
[[ -z "$GAP" ]] && { echo "usage: $0 <GAP-ID>" >&2; echo "origin/main"; exit 0; }
MAIN="origin/main"
MAX_DAYS="${CHUMP_REVIVE_MAX_AGE_DAYS:-30}"
ROOT="${CHUMP_REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
log() { echo "[revive-closed-pr $GAP] $*" >&2; }

if [[ "${CHUMP_REVIVE_DISABLE:-0}" == 1 ]]; then log "disabled → fresh worktree"; echo "$MAIN"; exit 0; fi

if [[ -n "${CHUMP_REVIVE_PR_JSON:-}" ]]; then
    JSON="$(cat "$CHUMP_REVIVE_PR_JSON" 2>/dev/null || echo '[]')"
else
    JSON="$(CHUMP_GH_CALL_CRITICALITY=background gh pr list --state closed --search "$GAP in:title" \
        --limit 20 --json number,title,headRefName,mergedAt,closedAt 2>/dev/null || echo '[]')"
fi
NOW="${CHUMP_REVIVE_NOW_EPOCH:-$(date +%s)}"

# newest closed-unmerged PR whose title cites the gap and is within the age window
PICK="$(printf '%s' "$JSON" | GAP="$GAP" NOW="$NOW" MAXD="$MAX_DAYS" python3 -I -c '
import json,sys,os,re
from datetime import datetime
gap,now,maxd=os.environ["GAP"],int(os.environ["NOW"]),int(os.environ["MAXD"])
best=None
for p in json.load(sys.stdin):
    if p.get("mergedAt") or not p.get("closedAt"): continue
    if not re.search(r"(?<![A-Z0-9-])"+re.escape(gap)+r"(?![0-9])",p.get("title","")): continue
    t=int(datetime.fromisoformat(p["closedAt"].replace("Z","+00:00")).timestamp())
    if (now-t)>maxd*86400: continue
    if best is None or t>best[0]: best=(t,p["number"],p["headRefName"])
if best: print(best[1],best[2])
' 2>/dev/null || true)"

if [[ -z "$PICK" ]]; then
    log "no closed-unmerged PR < ${MAX_DAYS}d old → fresh worktree from main"
    echo "$MAIN"; exit 0
fi
PR="${PICK%% *}"; BR="${PICK#* }"

emit() {  # <outcome> <why>
    printf '{"ts":"%s","kind":"rework_after_close","gap_id":"%s","pr":%s,"branch":"%s","outcome":"%s","reason":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$GAP" "$PR" "$BR" "$1" "$2" >> "$AMBIENT" 2>/dev/null || true
}

if [[ -n "${CHUMP_REVIVE_BRANCH_EXISTS:-}" ]]; then
    exists="$CHUMP_REVIVE_BRANCH_EXISTS"
else
    git -C "$ROOT" fetch origin "$BR" --quiet 2>/dev/null; 
    git -C "$ROOT" rev-parse --verify --quiet "refs/remotes/origin/$BR" >/dev/null 2>&1 && exists=1 || exists=0
fi
if [[ "$exists" != 1 ]]; then
    log "closed-unmerged PR #$PR found but branch '$BR' is gone from origin → cannot revive, fresh worktree"
    emit fresh branch_deleted; echo "$MAIN"; exit 0
fi
log "closed-unmerged PR #$PR (branch $BR) → REVIVING instead of redoing from scratch"
emit revived closed_unmerged_pr
echo "origin/$BR"
