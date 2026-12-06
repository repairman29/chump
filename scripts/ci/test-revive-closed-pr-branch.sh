#!/usr/bin/env bash
# test-revive-closed-pr-branch.sh — ZERO-WASTE-154 AC2
# Depth tier: EDGE — fixture-driven decision matrix for the revive helper.
set -uo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/coord/revive-closed-pr-branch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; F=0
ok(){ echo "PASS: $*"; }; bad(){ echo "FAIL: $*"; F=1; }
export CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_REVIVE_NOW_EPOCH=1796515200  # 2026-12-06
mk(){ echo "[{\"number\":$1,\"title\":\"$2\",\"headRefName\":\"b$1\",\"mergedAt\":$3,\"closedAt\":\"$4\"}]" > "$T/p.json"; }
run(){ CHUMP_REVIVE_PR_JSON="$T/p.json" CHUMP_REVIVE_BRANCH_EXISTS="$1" bash "$R" ZERO-WASTE-901 2>"$T/err"; }

mk 10 "ZERO-WASTE-901: x" null "2026-11-25T00:50:00Z"
[[ "$(run 1)" == "origin/b10" ]] && ok "recent closed-unmerged + branch → revive" || bad "no revive"
grep -q '"outcome":"revived"' "$T/amb.jsonl" && ok "revived event emitted" || bad "no revived event"
[[ "$(run 0)" == "origin/main" ]] && grep -q "gone from origin" "$T/err" && ok "branch gone → main + logged why" || bad "branch-gone"
grep -q '"reason":"branch_deleted"' "$T/amb.jsonl" && ok "branch_deleted event" || bad "no branch_deleted event"
mk 11 "ZERO-WASTE-901: x" null "2026-10-01T00:00:00Z"
[[ "$(run 1)" == "origin/main" ]] && grep -q "no closed-unmerged" "$T/err" && ok ">30d old → main + logged" || bad "old PR"
mk 12 "ZERO-WASTE-901: x" '"2026-11-30T00:00:00Z"' "2026-11-30T00:00:00Z"
[[ "$(run 1)" == "origin/main" ]] && ok "merged PR ignored" || bad "merged PR revived"
mk 13 "ZERO-WASTE-9011: other gap" null "2026-11-30T00:00:00Z"
[[ "$(run 1)" == "origin/main" ]] && ok "other gap id ignored" || bad "id prefix collision"
exit $F
