#!/usr/bin/env bash
# scripts/ci/test-resilient-2294-repair-needs-human.sh — RESILIENT-2294
#
# chump-review-organ's per-head failure stamp tracked only a timestamp (for
# the backoff window), never a cumulative count — a PR whose repair
# deterministically fails cycled fail -> backoff -> retry forever across
# ticks, with "dispatched=0 skipped=N" every tick and no escape (#6075,
# #6077, #6085). Two independent PRs prove the two AC halves:
#
#   PR A: its detached repair dies without an rc file (process killed, no
#         exit code written). The NEXT tick's reconcile settles the stale
#         .pending marker as a failure and does NOT leave it stuck; the tick
#         after THAT (repair now succeeds) shows dispatched > 0 — a dead
#         marker never blocks a later real dispatch.
#   PR B: its repair always fails fast. After CHUMP_REPAIR_MAX_ATTEMPTS (3)
#         cumulative failures for the same head, the organ stops dispatching
#         entirely, labels the PR needs-human, and the PR stays review-held
#         (never armed, never relabeled away from the hold).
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
       CHUMP_REPAIR_DISPATCH_WALL_SECS=1 CHUMP_REPAIR_ATTEMPT_CAP=5 CHUMP_REPAIR_CAP_CHANGES=5 \
       CHUMP_REPAIR_FAIL_BACKOFF_SECS=0 CHUMP_REPAIR_MAX_ATTEMPTS=3 CHUMP_REPAIR_DETACHED_MAX_SECS=5400

command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }

PR_A=5001; SHA_A="$(printf '%040x' "$PR_A")"
PR_B=5002; SHA_B="$(printf '%040x' "$PR_B")"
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
open(f"{t}/data/list", "w").write(f"$PR_A\n$PR_B\n")
PY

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
# RESILIENT-5001 (PR A): 1st call hangs past the wall cap (killed externally
# to simulate a died detached repair); every later call succeeds immediately.
# RESILIENT-5002 (PR B): every call fails immediately (rc 1).
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
if [[ "$1" == dispatch ]]; then
    gap="$2"; echo "dispatch $gap" >>"$TMP/events.log"
    cf="$TMP/calls/$gap"; n=$(( $(cat "$cf" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$cf"
    case "$gap" in
        RESILIENT-5001) if [[ "$n" == 1 ]]; then sleep 300; else exit 0; fi ;;
        RESILIENT-5002) echo "boom"; exit 1 ;;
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

run_tick() {
  : >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
  PATH="$TMP/bin2:$TMP/bin:$PATH" bash "$ORGAN" \
      --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick.out" 2>&1
}
# run_tick_append — like run_tick but ACCUMULATES events.log/ambient.jsonl/
# tick.out across calls instead of wiping them, so a multi-tick phase can
# assert on "did this happen across any of these ticks" rather than only the
# last one.
run_tick_append() {
  PATH="$TMP/bin2:$TMP/bin:$PATH" bash "$ORGAN" \
      --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >>"$TMP/tick.out" 2>&1
}
pinfo() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d[sys.argv[2]])' "$1" "$2"; }

echo "[phase 1] PR A's repair detaches past the wall cap (pending), then dies with no rc"
run_tick
pendA="$TMP/stamps/${PR_A}-${SHA_A}.pending"
[[ -f "$pendA" ]] && ok "PR A left a .pending stamp for its detached repair" || bad "no pending stamp at $pendA"
grep -q 'detached after' "$TMP/tick.out" && ok "tick log names the detach for PR A" || bad "no detach log line for PR A"
pidA="$(pinfo "$pendA" pid_file)"
[[ -f "$pidA" ]] && killtree "$(cat "$pidA")" && ok "simulated PR A's detached repair dying (process killed)" \
    || bad "could not find/kill PR A's detached pid file"
sleep 0.3

echo "[phase 2] next tick reconciles the dead marker as a FAILURE — it does not stay stuck"
run_tick
[[ -f "$pendA" ]] && bad "PR A's stale .pending marker was NOT cleared by reconcile" \
    || ok "PR A's stale .pending marker was cleared"
grep -q "died without an exit code" "$TMP/tick.out" && ok "tick log records PR A's death (not silently stuck)" \
    || bad "no 'died without an exit code' log line"
grep -qx "dispatch RESILIENT-5001" "$TMP/events.log" && ok "a FRESH dispatch for PR A ran once the stale marker cleared" \
    || bad "no fresh dispatch for RESILIENT-5001 after reconcile"

echo "[phase 3] that fresh dispatch succeeds — this tick's summary reports dispatched>0"
disp_field="$(grep -o '"dispatched":[0-9]*' "$TMP/ambient.jsonl" | tail -1 | grep -o '[0-9]*$')"
[[ -n "$disp_field" && "$disp_field" -gt 0 ]] && ok "review_organ_tick reports dispatched=$disp_field (>0) after a stale-marker reconcile" \
    || bad "review_organ_tick dispatched field is '$disp_field', want >0"
[[ -f "$TMP/stamps/${PR_A}-${SHA_A}" ]] && ok "PR A got a success stamp" || bad "no success stamp for PR A"

# B already failed twice in phases 1-2 (every tick dispatches every queued
# CHANGES-REQUIRED PR, and B has been queued since phase 1). Accumulate
# across however many ticks it takes to cross REPAIR_MAX_ATTEMPTS rather than
# asserting on one fixed tick, so this stays robust to the exact count B
# picked up incidentally earlier in the run.
echo "[phase 4] PR B's repair always fails fast — cumulative failures trip needs-human"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"; : >"$TMP/tick.out"
for i in 1 2 3; do run_tick_append; done
dB=$(grep -c '^dispatch RESILIENT-5002$' "$TMP/events.log")
grep -q "^label-add $PR_B needs-human\$" "$TMP/events.log" && ok "PR B labeled needs-human after $dB more cumulative failures" \
    || bad "no needs-human label-add for PR B: $(grep label-add "$TMP/events.log")"
grep -q '"kind":"pr_repair_needs_human".*"pr":'"$PR_B" "$TMP/ambient.jsonl" \
    && ok "pr_repair_needs_human ambient event emitted for PR B" || bad "no pr_repair_needs_human event: $(grep needs_human "$TMP/ambient.jsonl")"
[[ -f "$TMP/needshuman/changes-$PR_B-$SHA_B" ]] && ok "needs-human marker persisted for (changes, PR B, head)" \
    || bad "no needs-human marker at $TMP/needshuman/changes-$PR_B-$SHA_B"

echo "[phase 5] a further tick does not re-dispatch PR B — it stays review-held, not retried"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
run_tick
dB2=$(grep -c '^dispatch RESILIENT-5002$' "$TMP/events.log")
(( dB2 == 0 )) && ok "no further dispatch for PR B once needs-human is set" || bad "PR B re-dispatched $dB2 times after needs-human"
grep -q 'needs-human' "$TMP/tick.out" && ok "tick log names the needs-human hold for PR B" || bad "tick log missing needs-human mention"
grep -q "^label-remove $PR_B review-held\$" "$TMP/events.log" && bad "review-held was removed from PR B — it must stay held" \
    || ok "review-held was never removed from PR B (AC: held PRs past max attempts leave review-held)"

echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 ))
