#!/usr/bin/env bash
# scripts/ci/test-resilient-2360-repair-circuit-breaker.sh — RESILIENT-2360
#
# RESILIENT-2294's needs-human breaker counts failures per (kind, pr, HEAD).
# A repair that pushes a NEW commit every attempt (e.g. a bypass-lint fix
# that keeps failing the lint) gets a fresh head each try, so the per-head
# count never crosses CHUMP_REPAIR_MAX_ATTEMPTS and the PR holds a live-repair
# slot forever — the #6086 incident (held a slot from ~09:00Z on
# 2026-12-10 while 17 other CHANGES-REQUIRED PRs logged "slots full").
#
#   AC1 (PR C): three CONSECUTIVE repair failures, each against a DIFFERENT
#               head, trip the breaker on the 3rd failure — no 4th dispatch
#               (for a brand-new 4th head) is ever attempted, and needs-human
#               is applied.
#   AC2 (PR D/E): with only one live-repair slot, a fresh PR (0 prior
#               cumulative attempts) is dispatched AHEAD of a PR that already
#               has 2 prior failed attempts, even though the fleet's PR-list
#               order would have walked the attempted PR first.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"
killtree() { local kids c; kids=$(pgrep -P "$1" 2>/dev/null); kill -9 "$1" 2>/dev/null || true; for c in $kids; do killtree "$c"; done; }
reap_detached() { local pf; for pf in "$TMP"/rlogs/detached-*.pid; do [[ -f "$pf" ]] && killtree "$(cat "$pf" 2>/dev/null)"; done; sleep 0.2; }
cleanup() { reap_detached; rm -rf "$TMP"; }
trap cleanup EXIT
mkdir -p "$TMP/bin" "$TMP/bin2" "$TMP/data" "$TMP/home" "$TMP/co" "$TMP/calls"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs" \
       CHUMP_REPAIR_NEEDS_HUMAN_DIR="$TMP/needshuman" \
       CHUMP_REPAIR_PR_FAIL_DIR="$TMP/prfail" CHUMP_REPAIR_PR_NEEDS_HUMAN_DIR="$TMP/prneedshuman" \
       CHUMP_REPAIR_DISPATCH_WALL_SECS=1 CHUMP_REPAIR_ATTEMPT_CAP=5 CHUMP_REPAIR_CAP_CHANGES=5 \
       CHUMP_REPAIR_FAIL_BACKOFF_SECS=0 CHUMP_REPAIR_MAX_ATTEMPTS=3 CHUMP_REPAIR_DETACHED_MAX_SECS=5400

command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }

PR_C=5003
mkpr() {
    local pr="$1" sha="$2" verdict_kind="${3:-x}"
    python3 - "$pr" "$sha" <<'PY'
import json, os, sys
t = os.environ["TMP"]
pr, sha = sys.argv[1], sys.argv[2]
d = {"isDraft": False, "isCrossRepository": False, "headRefOid": sha,
     "author": {"login": "dev"}, "headRefName": f"chump/resilient-{pr}-x", "labels": [],
     "title": f"PR {pr}", "body": "", "autoMergeRequest": None, "mergeStateStatus": "CLEAN",
     "files": [{"path": "docs/x.md"}],
     "comments": [{"body": "VERDICT: CHANGES REQUIRED\nhead: %s\nblockers: fix the thing" % sha,
                   "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:00Z"}],
     "statusCheckRollup": [{"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
json.dump(d, open(f"{t}/data/{pr}.json", "w"))
PY
}
SHA1="$(printf '%040x' 1)"; mkpr "$PR_C" "$SHA1"
printf '%s\n' "$PR_C" > "$TMP/data/list"

cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") cat "$TMP/data/list"; exit 0 ;;
  "pr merge") echo "merge $3" >>"$TMP/events.log"; exit 0 ;;
  "pr edit")
    n="$3"; shift 3
    while (( $# )); do
      case "$1" in
        --add-label) echo "label-add $n $2" >>"$TMP/events.log"; shift 2 ;;
        --remove-label) echo "label-remove $n $2" >>"$TMP/events.log"; shift 2 ;;
        *) shift ;;
      esac
    done
    exit 0 ;;
  "label create") exit 0 ;;
  "pr view")
    n="$3"; f="$TMP/data/$n.json"; [[ -f "$f" ]] || exit 1
    jq=""; while (( $# )); do [[ "$1" == --jq ]] && jq="$2"; shift; done
    if [[ -n "$jq" ]]; then jq -r "$jq" "$f"; else cat "$f"; fi; exit 0 ;;
esac
exit 0
GH
# PR C (RESILIENT-5003): every dispatch fails fast (rc 1) — used to prove the
# cross-head breaker trips on cumulative count, not per-head count.
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
if [[ "$1" == dispatch ]]; then
    gap="$2"; echo "dispatch $gap" >>"$TMP/events.log"
    case "$gap" in
        RESILIENT-5003) echo "boom"; exit 1 ;;
        RESILIENT-6002) echo "boom"; exit 1 ;;
        RESILIENT-6001) sleep 10 ;;
    esac
fi
exit 0
CH
cat >"$TMP/bin/claude" <<'CL'
#!/usr/bin/env bash
echo "review" >>"$TMP/events.log"
printf 'VERDICT: CHANGES REQUIRED\nblockers: needs work\nmutants: none\n'
CL
cat >"$TMP/bin2/systemd-run" <<'SR'
#!/usr/bin/env bash
unit=""; while (( $# )); do case "$1" in --unit) unit="$2"; shift 2;; --) shift; break;; *) shift;; esac; done
[[ -n "$unit" ]] && echo "scope $unit" >>"$TMP/events.log"
exec "$@"
SR
chmod +x "$TMP/bin/"* "$TMP/bin2/systemd-run"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"

run_tick_append() {
  PATH="$TMP/bin2:$TMP/bin:$PATH" bash "$ORGAN" \
      --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >>"$TMP/tick.out" 2>&1
}

echo "[AC1] PR C fails repair 3 times, each against a DIFFERENT head — breaker trips on cumulative count"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"; : >"$TMP/tick.out"
for i in 1 2 3; do
    SHA="$(printf '%040x' "$i")"
    mkpr "$PR_C" "$SHA"
    run_tick_append
done
dC=$(grep -c '^dispatch RESILIENT-5003$' "$TMP/events.log")
(( dC == 3 )) && ok "PR C's repair was dispatched exactly 3 times (once per distinct head)" \
    || bad "expected 3 dispatches of RESILIENT-5003 across 3 distinct heads, got $dC"
grep -q "^label-add $PR_C needs-human\$" "$TMP/events.log" && ok "PR C labeled needs-human after 3 cumulative cross-head failures" \
    || bad "no needs-human label-add for PR C: $(grep label-add "$TMP/events.log")"
grep -q '"kind":"pr_repair_needs_human".*"pr":'"$PR_C"'.*"cross_head":true' "$TMP/ambient.jsonl" \
    && ok "cross-head pr_repair_needs_human event emitted for PR C" || bad "no cross_head needs_human event: $(grep needs_human "$TMP/ambient.jsonl")"

echo "[AC1b] a 4th attempt, against a BRAND-NEW 4th head, is never dispatched"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
SHA4="$(printf '%040x' 4)"
mkpr "$PR_C" "$SHA4"
run_tick_append
dC2=$(grep -c '^dispatch RESILIENT-5003$' "$TMP/events.log")
(( dC2 == 0 )) && ok "no 4th dispatch for PR C against its new 4th head" || bad "PR C was re-dispatched $dC2 times for a new head after needs-human"
grep -q 'cumulative repair attempts exhausted across heads' "$TMP/tick.out" && ok "tick log names the cross-head needs-human hold" \
    || bad "tick log missing cross-head needs-human mention"

echo "[AC2] with 1 live-repair slot, a fresh PR dispatches ahead of a PR with 2 prior attempts"
PR_E=6002  # already has 2 prior cumulative failures, listed FIRST (fleet PR-list order)
PR_D=6001  # fresh — 0 prior attempts, listed second
SHA_E="$(printf '%040x' "$PR_E")"; SHA_D="$(printf '%040x' "$PR_D")"
mkpr "$PR_E" "$SHA_E"; mkpr "$PR_D" "$SHA_D"
printf '%s\n%s\n' "$PR_E" "$PR_D" > "$TMP/data/list"
mkdir -p "$TMP/prfail"
printf '2\n' > "$TMP/prfail/changes-$PR_E"
export CHUMP_REPAIR_MAX_LIVE=1
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"; : >"$TMP/tick.out"
run_tick_append
reap_detached
dD=$(grep -c '^dispatch RESILIENT-6001$' "$TMP/events.log")
dE=$(grep -c '^dispatch RESILIENT-6002$' "$TMP/events.log")
(( dD >= 1 )) && ok "fresh PR D (0 prior attempts) was dispatched this tick" || bad "PR D (fresh) was not dispatched: events=$(cat "$TMP/events.log")"
(( dE == 0 )) && ok "attempted PR E (2 prior attempts) was NOT dispatched this tick — it yielded the sole live slot to D" \
    || bad "PR E (2 prior attempts) was dispatched $dE times — fairness ordering did not favor the fresher PR D"
grep -q 'live repair bound reached' "$TMP/tick.out" && ok "tick log shows PR E skipped on the live-repair bound (slot went to D)" \
    || bad "no live-repair-bound skip recorded: $(cat "$TMP/tick.out")"

echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 ))
