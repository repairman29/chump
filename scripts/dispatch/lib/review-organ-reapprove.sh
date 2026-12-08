#!/usr/bin/env bash
# scripts/dispatch/lib/review-organ-reapprove.sh — ZERO-WASTE-166
#
# Loop 1 of the 2026-12-08 stall: the review organ APPROVEd the same CI-red PR on
# every repaired head (#5979: 22 APPROVEs on 22 heads). Two helpers, sourced by
# review-organ-tick.sh (needs GH, log, emit, json_str, ts, ORGAN_LOGIN, REPO_ROOT):
#
#   census_red_only <pr> <head>      rc 0 when every failing check is on a
#       fast-checks/test/verified job whose ONLY failing step is the scripts/ci
#       census shrink-only gate (an unwired scripts/ci test). Mechanical — a model
#       repair cannot fix it, wire-unwired-tests.sh does.
#   route_census_red_to_fixer <pr> <head>   rc 0 when handled (fixer, never repair).
#   reapprove_loop_check <pr>        emits review_organ_reapprove_loop once the PR
#       carries >= CHUMP_REAPPROVE_LOOP_MIN (3) organ APPROVEs on distinct heads.
#
# scanner-anchor: "kind":"review_organ_reapprove_loop"
# scanner-anchor: "kind":"review_organ_census_fixer"

CENSUS_FIXER="${CHUMP_CENSUS_FIXER:-$REPO_ROOT/scripts/coord/wire-unwired-tests.sh}"

# census_red_only <pr> <head> — prints the failing check names, rc 0 iff census-only.
census_red_only() {
    local pr="$1" head="$2" roll slug="${REPO:-}" names="" jobid line
    [[ -n "$slug" ]] || slug='{owner}/{repo}'
    roll="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json statusCheckRollup,headRefOid 2>/dev/null || true)"
    [[ -n "$roll" ]] || return 1
    # Lines "name<TAB>detailsUrl" of every failing check; rc 1 if none / head moved /
    # any failing check is outside fast-checks|test|verified.
    names="$(HEAD_SHA="$head" python3 -c '
import json, os, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    sys.exit(1)
if (d.get("headRefOid") or "").lower() != os.environ.get("HEAD_SHA", "").lower():
    sys.exit(1)
ok = {"fast-checks", "test", "verified"}
out = []
for c in d.get("statusCheckRollup") or []:
    if (c.get("status") or "").upper() not in ("", "COMPLETED"):
        continue
    if (c.get("conclusion") or "").upper() != "FAILURE":
        continue
    n = (c.get("name") or "").strip()
    if n.lower() not in ok:
        sys.exit(1)
    out.append(n + "\t" + (c.get("detailsUrl") or ""))
if not out:
    sys.exit(1)
print("\n".join(out))
' "$roll" 2>/dev/null)" || return 1
    local failing=""
    while IFS=$'\t' read -r line url; do
        [[ -n "$line" ]] || continue
        jobid="$(printf '%s' "$url" | sed -n 's#.*/job/\([0-9]\+\).*#\1#p')"
        [[ -n "$jobid" ]] || return 1
        local steps
        steps="$(CHUMP_GH_CALL_CRITICALITY=background GH api "repos/${slug}/actions/jobs/${jobid}" \
            --jq '.steps[] | select(.conclusion=="failure") | .name' 2>/dev/null)" || return 1
        [[ -n "$steps" ]] || return 1
        # every failing step must be the census shrink-only gate
        while IFS= read -r s; do
            [[ "$s" == *"census shrink-only"* ]] || return 1
        done <<< "$steps"
        failing+="${failing:+,}$line"
    done <<< "$names"
    [[ -n "$failing" ]] || return 1
    printf '%s' "$failing"
}

# route_census_red_to_fixer <pr> <head> — rc 0 = handled, caller must NOT dispatch a
# model repair; rc 1 = not census-only, caller proceeds as before.
route_census_red_to_fixer() {
    local pr="$1" head="$2" failing
    failing="$(census_red_only "$pr" "$head")" || return 1
    local stamp_dir="${CHUMP_CENSUS_FIXER_STAMP_DIR:-${CHECKOUT:-.}/.chump-locks/census-fixer-dispatched}"
    mkdir -p "$stamp_dir" 2>/dev/null || true
    if [[ -f "$stamp_dir/${pr}-${head}" ]]; then
        log "PR #$pr: census-red head ${head:0:12} — fixer already run for this head; no model repair (ZERO-WASTE-166)"
        return 0
    fi
    if [[ -x "$CENSUS_FIXER" ]]; then
        log "PR #$pr: APPROVEd but red only on the census shrink-only step ($failing) → running fixer $(basename "$CENSUS_FIXER") (fixer, not repair)"
        local rc=0
        "$CENSUS_FIXER" --pr "$pr" >/dev/null 2>&1 || rc=$?
        (( rc == 0 )) && printf '%s\n' "$failing" > "$stamp_dir/${pr}-${head}" 2>/dev/null || true
        emit "$(printf '{"ts":"%s","kind":"review_organ_census_fixer","pr":%s,"head":"%s","failing":"%s","ok":%s,"exit":%s}' \
            "$(ts)" "$pr" "$(json_str "$head")" "$(json_str "$failing")" "$([[ $rc == 0 ]] && echo true || echo false)" "$rc")"
    else
        log "PR #$pr: APPROVEd but red only on the census shrink-only step ($failing) — fixer $(basename "$CENSUS_FIXER") not present (ZERO-WASTE-164); holding, NO model repair (fixer, not repair)"
    fi
    return 0
}

# reapprove_loop_check <pr> — emit review_organ_reapprove_loop when the organ has
# APPROVEd >= N distinct heads of this still-open PR. Emits at most once per count.
reapprove_loop_check() {
    local pr="$1" min="${CHUMP_REAPPROVE_LOOP_MIN:-3}" payload res
    [[ -n "${ORGAN_LOGIN:-}" ]] || return 0
    payload="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json comments,statusCheckRollup 2>/dev/null || true)"
    [[ -n "$payload" ]] || return 0
    res="$(TRUSTED_AUTHOR="$ORGAN_LOGIN" python3 -c '
import json, os, re, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    sys.exit(1)
t = os.environ["TRUSTED_AUTHOR"].strip().lower()
verd = re.compile(r"^[ \t]*VERDICT:[ \t]*APPROVE[ \t]*$", re.I | re.M)
hd = re.compile(r"^[ \t]*head:[ \t]*([0-9a-fA-F]{7,40})", re.I | re.M)
heads = set()
for c in d.get("comments") or []:
    a = (c.get("author") or {}).get("login", "") if isinstance(c, dict) else ""
    b = c.get("body", "") if isinstance(c, dict) else ""
    if a.strip().lower() != t or not verd.search(b):
        continue
    m = hd.search(b)
    if m:
        heads.add(m.group(1).lower())
failed = sorted({(c.get("name") or "") for c in d.get("statusCheckRollup") or []
                 if (c.get("conclusion") or "").upper() == "FAILURE"})
print(len(heads), ",".join(f for f in failed if f))
' "$payload" 2>/dev/null)" || return 0
    local count="${res%% *}" failed="${res#* }"
    [[ "$count" =~ ^[0-9]+$ ]] || return 0
    (( count >= min )) || return 0
    local mark="${CHUMP_REAPPROVE_LOOP_STAMP_DIR:-${CHECKOUT:-.}/.chump-locks/reapprove-loop}"
    mkdir -p "$mark" 2>/dev/null || true
    [[ -f "$mark/${pr}-${count}" ]] && return 0
    : > "$mark/${pr}-${count}" 2>/dev/null || true
    log "PR #$pr: REAPPROVE LOOP — $count APPROVEs on distinct heads without merging (failing: ${failed:-none})"
    emit "$(printf '{"ts":"%s","kind":"review_organ_reapprove_loop","pr":%s,"count":%s,"failing_checks":"%s"}' \
        "$(ts)" "$pr" "$count" "$(json_str "$failed")")"
}
