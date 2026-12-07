#!/usr/bin/env bash
# approved-pr-guard.sh — ZERO-WASTE-154
#
# Never close a PR that carries a CURRENT-HEAD review APPROVE for hygiene.
# 2026-11-25 queue hygiene closed 73 PRs incl. review-organ APPROVEd ones; the
# fleet redid 25 from scratch (49 sonnet runs, 0 landed). Rebase or revive
# instead. The ONLY exception: the rebase fails with conflicts (mergeable ==
# CONFLICTING) — then the approval no longer describes landable content.
#
#   pr_has_current_head_approve <pr>   rc 0 = latest review of some author on
#                                      the CURRENT head sha is APPROVED
#   pr_close_allowed_for_hygiene <pr> [mergeable]
#                                      rc 0 = ok to close, rc 1 = SPARE
# Test override: CHUMP_APPROVE_GUARD_JSON='{"headRefOid":"..","mergeable":"..",
#   "reviews":[{"state":"APPROVED","commit":{"oid":".."},"author":{"login":".."}}]}'
# Bypass (not recommended): CHUMP_REAPER_SPARE_APPROVED=0

_apg_fetch() {
    if [[ -n "${CHUMP_APPROVE_GUARD_JSON:-}" ]]; then
        printf '%s' "$CHUMP_APPROVE_GUARD_JSON"
    else
        gh pr view "$1" --json headRefOid,mergeable,reviews 2>/dev/null || echo '{}'
    fi
}

pr_has_current_head_approve() {
    _apg_fetch "$1" | python3 -c '
import json, sys
try: d = json.load(sys.stdin)
except Exception: sys.exit(1)
head = d.get("headRefOid") or ""
latest = {}
for r in d.get("reviews") or []:
    a = (r.get("author") or {}).get("login") or "?"
    latest[a] = r  # reviews are chronological; last one per author wins
ok = any(r.get("state") == "APPROVED" and head and
         ((r.get("commit") or {}).get("oid") == head) for r in latest.values())
sys.exit(0 if ok else 1)'
}

pr_close_allowed_for_hygiene() {
    local pr="$1" mergeable="${2:-}"
    [[ "${CHUMP_REAPER_SPARE_APPROVED:-1}" == "0" ]] && return 0
    pr_has_current_head_approve "$pr" || return 0
    if [[ -z "$mergeable" ]]; then
        mergeable=$(_apg_fetch "$pr" | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("mergeable",""))
except Exception: print("")')
    fi
    [[ "$mergeable" == "CONFLICTING" ]] && return 0
    return 1
}

# Emit the spare event (best-effort). $1=pr $2=source
approved_pr_spared_emit() {
    local amb="${REAPER_LOCK_DIR:-${AMBIENT_LOG:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.chump-locks/ambient.jsonl}}"
    [[ -d "$amb" ]] && amb="$amb/ambient.jsonl"
    printf '{"ts":"%s","kind":"pr_close_spared_approved","pr":%s,"source":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:-reaper}" >> "$amb" 2>/dev/null || true
}
