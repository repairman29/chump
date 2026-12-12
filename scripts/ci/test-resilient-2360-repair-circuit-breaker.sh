#!/usr/bin/env bash
# scripts/ci/test-resilient-2360-repair-circuit-breaker.sh — RESILIENT-2360
#
# Amends RESILIENT-2294 (operator decision 2026-12-11: "I don't want the
# needs human thing"): once a PR's repair fails CHUMP_REPAIR_MAX_ATTEMPTS
# times for the same head, the review organ must CLOSE it (reason comment,
# branch kept, gap reopened for a fresh claim), not label it needs-human —
# the label became a trigger for other robots (agy-closer, chief's
# remove_needs_human), not a signal for a person.
#
#   PR A (fresh, 0 prior failures) and PR B (2 prior failures already
#   recorded) are both queued CHANGES-REQUIRED repairs with only ONE
#   per-tick attempt slot: the fairness ordering must dispatch A, not B.
#   PR B then fails its 3rd time: no 4th dispatch, PR closed with a reason
#   comment, branch NOT deleted, gap reopened + preflight re-run (so the
#   CREDIBLE-1720 reconcile flips its gap_prs row from open to closed), no
#   needs-human label, and one pr_repair_decision_record event (DOC-202
#   shape) mirrored to a stubbed `nats` CLI publishing on chump.landing.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs" \
       CHUMP_REPAIR_EXHAUSTED_DIR="$TMP/exhausted" \
       CHUMP_REPAIR_DISPATCH_WALL_SECS=1 CHUMP_REPAIR_CAP_CHANGES=5 \
       CHUMP_REPAIR_FAIL_BACKOFF_SECS=0 CHUMP_REPAIR_MAX_ATTEMPTS=3 CHUMP_REPAIR_DETACHED_MAX_SECS=5400 \
       CHUMP_NATS_URL="nats://stub:4222"

command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }

PR_A=5101; SHA_A="$(printf '%040x' "$PR_A")"
PR_B=5102; SHA_B="$(printf '%040x' "$PR_B")"
python3 - <<PY
import json, os
t = os.environ["TMP"]
def mk(pr, sha):
    d = {"isDraft": False, "isCrossRepository": False, "headRefOid": sha,
         "author": {"login": "dev"}, "headRefName": f"chump/resilient-{pr}-x", "labels": [],
         "title": f"PR {pr}", "body": "", "autoMergeRequest": None, "mergeStateStatus": "CLEAN",
         "files": [{"path": "docs/x.md"}],
         "comments": [{"body": "VERDICT: CHANGES REQUIRED\nhead: %s\nblockers: fix the thing" % sha,
                       "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:00Z"}],
         "statusCheckRollup": [{"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
    json.dump(d, open(f"{t}/data/{pr}.json", "w"))
mk($PR_A, "$SHA_A"); mk($PR_B, "$SHA_B")
open(f"{t}/data/list", "w").write(f"$PR_B\n$PR_A\n")
PY

cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") cat "$TMP/data/list"; exit 0 ;;
  "pr merge") echo "merge $3" >>"$TMP/events.log"; exit 0 ;;
  "pr close")
    n="$3"; shift 3; comment=""; flags=""
    # Record every non-comment flag so a --delete-branch / -d is visible to the
    # assertions (the comment text itself is kept off this line).
    while (( $# )); do case "$1" in --comment) comment="$2"; shift 2 ;; *) flags+=" $1"; shift ;; esac; done
    echo "close-flags $n:${flags}" >>"$TMP/events.log"
    echo "close $n: $comment" >>"$TMP/events.log"
    exit 0 ;;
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
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
if [[ "$1" == dispatch ]]; then
    gap="$2"; echo "dispatch $gap" >>"$TMP/events.log"
    exit 1   # every repair fails fast in this test
fi
if [[ "$1" == gap && "$2" == set ]]; then
    echo "gap-set $3 $4 $5" >>"$TMP/events.log"; exit 0
fi
if [[ "$1" == gap && "$2" == preflight ]]; then
    echo "gap-preflight $3" >>"$TMP/events.log"; exit 0
fi
exit 0
CH
cat >"$TMP/bin/claude" <<'CL'
#!/usr/bin/env bash
echo "review" >>"$TMP/events.log"
printf 'VERDICT: CHANGES REQUIRED\nblockers: needs work\nmutants: none\n'
CL
cat >"$TMP/bin/nats" <<'NA'
#!/usr/bin/env bash
echo "nats-pub $*" >>"$TMP/events.log"
exit 0
NA
chmod +x "$TMP/bin/"*
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"

run_tick() {
  : >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
  PATH="$TMP/bin:$PATH" bash "$ORGAN" \
      --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick.out" 2>&1
}
# run_tick_append — like run_tick but ACCUMULATES events.log/ambient.jsonl
# across calls, so a multi-tick phase can assert on "across however many
# ticks this phase ran" instead of only the last tick.
run_tick_append() {
  PATH="$TMP/bin:$PATH" bash "$ORGAN" \
      --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >>"$TMP/tick.out" 2>&1
}

echo "[phase 1] PR B already has 2 prior failures; PR A is fresh; only 1 slot/tick"
mkdir -p "$TMP/fail"
printf '2\n' > "$TMP/fail/changes-${PR_B}-${SHA_B}"
CHUMP_REPAIR_ATTEMPT_CAP=1 run_tick
unset CHUMP_REPAIR_ATTEMPT_CAP
grep -qx "dispatch RESILIENT-${PR_A}" "$TMP/events.log" \
    && ok "fairness: fresh PR A (0 prior failures) was dispatched this tick" \
    || bad "fresh PR A was NOT dispatched: $(cat "$TMP/events.log")"
grep -qx "dispatch RESILIENT-${PR_B}" "$TMP/events.log" \
    && bad "PR B (2 prior failures) was dispatched ahead of fresh PR A — fairness ordering broken" \
    || ok "PR B (2 prior failures) correctly deferred behind fresh PR A"

echo "[phase 2] PR B accumulates its 3rd failure -> circuit breaker closes it"
# One tick, default (unbounded) per-tick cap: both A (now count 1 -> 2) and B
# (count 2 -> 3) dispatch and fail; B crosses REPAIR_MAX_ATTEMPTS=3 and closes.
# A single tick keeps A's count at 2 (it must NOT also cross the threshold
# here — that is covered on its own in phase 4).
run_tick
grep -q "^close ${PR_B}: Repair circuit breaker" "$TMP/events.log" \
    && ok "PR B closed with a reason comment naming the repair circuit breaker" \
    || bad "no close call for PR B: $(cat "$TMP/events.log")"
grep -q "^close ${PR_B}:.*3/3" "$TMP/events.log" \
    && ok "close comment names the repeated-failure count (3/3)" \
    || bad "close comment missing attempt count: $(grep '^close' "$TMP/events.log")"
grep -q "delete-branch" "$TMP/events.log" \
    && bad "branch delete was requested — branch must be kept" \
    || ok "branch kept (no --delete-branch in the close call)"
grep -q "^close-flags ${PR_B}:" "$TMP/events.log" \
    && ok "close call's flags were recorded (the branch-kept check is not vacuous)" \
    || bad "no close-flags line for PR B: $(cat "$TMP/events.log")"
grep -qE "^close-flags ${PR_B}:.*( -d( |$))" "$TMP/events.log" \
    && bad "branch delete requested via -d — branch must be kept" \
    || ok "branch kept (no -d in the close call)"
grep -q "^gap-set RESILIENT-${PR_B} --status open" "$TMP/events.log" \
    && ok "gap RESILIENT-${PR_B} reopened (status open)" \
    || bad "gap was not reopened: $(cat "$TMP/events.log")"
grep -q "^gap-preflight RESILIENT-${PR_B}" "$TMP/events.log" \
    && ok "preflight re-run on the reopened gap (CREDIBLE-1720 reconcile flips gap_prs to closed)" \
    || bad "no preflight re-run after close: $(cat "$TMP/events.log")"
grep -q "needs-human" "$TMP/events.log" \
    && bad "needs-human label applied — that outcome is retired (RESILIENT-2360)" \
    || ok "no needs-human label applied"

echo "[phase 3] exactly one decision record, DOC-202 shape, mirrored to NATS chump.landing"
cnt="$(grep -c '"kind":"pr_repair_decision_record"' "$TMP/ambient.jsonl")"
[[ "$cnt" == 1 ]] && ok "exactly one pr_repair_decision_record event across phases 1-2's ticks" \
    || bad "expected exactly 1 decision record, got $cnt: $(grep decision_record "$TMP/ambient.jsonl")"
rec="$(grep -o '"decision":"[^"]*"' "$TMP/ambient.jsonl" | head -1)"
echo "$rec" | grep -q "PR #${PR_B}" && echo "$rec" | grep -q "gap RESILIENT-${PR_B}" \
    && echo "$rec" | grep -q "3/3 failed repairs" && echo "$rec" | grep -q "finding:" \
    && echo "$rec" | grep -q "decision: closed" \
    && ok "decision record carries PR | gap | verdict count | finding | decision (DOC-202 shape)" \
    || bad "decision record missing a DOC-202 field: $rec"
grep -q "^nats-pub .*chump.landing" "$TMP/events.log" \
    && ok "decision record mirrored to NATS subject chump.landing" \
    || bad "no nats publish to chump.landing: $(grep nats-pub "$TMP/events.log")"

echo "[phase 4] a further tick does not re-dispatch the closed PR B"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
run_tick
grep -qx "dispatch RESILIENT-${PR_B}" "$TMP/events.log" \
    && bad "PR B re-dispatched after circuit breaker closed it" \
    || ok "no further dispatch for PR B once closed"

echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 ))
