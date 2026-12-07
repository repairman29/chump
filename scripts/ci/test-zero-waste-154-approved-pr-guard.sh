#!/usr/bin/env bash
# test-zero-waste-154-approved-pr-guard.sh — ZERO-WASTE-154
# AC1: hygiene refuses to close a current-head-APPROVEd PR unless it conflicts.
# AC2: picker surfaces a revive hint for a closed-unmerged PR < 30d old.
set -euo pipefail
PASS=0; FAIL=0
ok()  { echo "[PASS] $1"; PASS=$((PASS+1)); }
bad() { echo "[FAIL] $1"; FAIL=$((FAIL+1)); }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT/scripts/ops/lib/approved-pr-guard.sh"

rv() { printf '{"headRefOid":"%s","mergeable":"%s","reviews":[%s]}' "$1" "$2" "$3"; }
APPR='{"state":"APPROVED","commit":{"oid":"h1"},"author":{"login":"rev"}}'
STALE='{"state":"APPROVED","commit":{"oid":"old"},"author":{"login":"rev"}}'
CHG='{"state":"CHANGES_REQUESTED","commit":{"oid":"h1"},"author":{"login":"rev"}}'

CHUMP_APPROVE_GUARD_JSON="$(rv h1 MERGEABLE "$APPR")"
pr_close_allowed_for_hygiene 1 && bad "approved+clean must be spared" || ok "approved+clean spared"
CHUMP_APPROVE_GUARD_JSON="$(rv h1 CONFLICTING "$APPR")"
pr_close_allowed_for_hygiene 1 && ok "approved+CONFLICTING closable" || bad "conflicting should be closable"
CHUMP_APPROVE_GUARD_JSON="$(rv h1 MERGEABLE "$STALE")"
pr_close_allowed_for_hygiene 1 && ok "stale-head approve closable" || bad "stale approve should not protect"
CHUMP_APPROVE_GUARD_JSON="$(rv h1 MERGEABLE "$APPR,$CHG")"
pr_close_allowed_for_hygiene 1 && ok "later CHANGES_REQUESTED supersedes approve" || bad "superseded approve"
CHUMP_APPROVE_GUARD_JSON="$(rv h1 MERGEABLE "")"
pr_close_allowed_for_hygiene 1 && ok "no reviews closable" || bad "no reviews"
unset CHUMP_APPROVE_GUARD_JSON

# Wiring: both reapers source + call the guard.
grep -q 'pr_close_allowed_for_hygiene' "$ROOT/scripts/ops/stale-pr-reaper.sh" && ok "stale-pr-reaper wired" || bad "stale-pr-reaper not wired"
grep -q 'pr_close_allowed_for_hygiene' "$ROOT/scripts/ops/rot-reaper.sh" && ok "rot-reaper wired" || bad "rot-reaper not wired"

# AC2: picker helper (pure function) + hint.
OUT=$(cd "$ROOT/scripts/dispatch" && python3 -I - <<'PY'
import importlib.util, time
spec = importlib.util.spec_from_file_location("p", "_pick_and_claim_gap.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
now = time.time()
iso = lambda d: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - d*86400))
rows = [
 {"number":1,"title":"INFRA-5: x","headRefName":"chump/infra-5","closedAt":iso(3),"mergedAt":None},
 {"number":2,"title":"INFRA-5: old","headRefName":"chump/infra-5-old","closedAt":iso(40),"mergedAt":None},
 {"number":3,"title":"INFRA-5: merged","headRefName":"b","closedAt":iso(1),"mergedAt":iso(1)},
 {"number":4,"title":"INFRA-55: other","headRefName":"c","closedAt":iso(1),"mergedAt":None},
]
h = m.closed_unmerged_pr_for_gap(rows, "INFRA-5", now)
print("hit", h["number"] if h else None)
print("none", m.closed_unmerged_pr_for_gap(rows[1:3], "INFRA-5", now))
PY
)
echo "$OUT" | grep -q '^hit 1$' && ok "picker finds recent closed-unmerged PR" || bad "picker lookup: $OUT"
echo "$OUT" | grep -q '^none None$' && ok "picker ignores >=30d and merged PRs" || bad "picker filters: $OUT"

echo "passed=$PASS failed=$FAIL"
[[ $FAIL -eq 0 ]]
