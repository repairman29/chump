#!/usr/bin/env bash
# scripts/ci/test-review-organ-tick-passes.sh — RESILIENT-2251
#
# review-organ-tick.sh must never let slow repair dispatches starve the arm and
# fresh-review work. 50 stub PRs (10 approved+green, 20 no-verdict, 20 with a
# CHANGES REQUIRED verdict) are listed newest-first with the CHANGES ones FIRST
# (the old failure order). The repair dispatch stub is slow (sleeps far past the
# wall cap). Asserts, in ONE tick: all 10 approved heads merge, all 20 no-verdict
# heads get a model review, no repair is dispatched before the last arm/review,
# and the tick finishes within a small wall budget.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"
killtree() { local kids c; kids=$(pgrep -P "$1" 2>/dev/null); kill -9 "$1" 2>/dev/null || true; for c in $kids; do killtree "$c"; done; }
cleanup() { local pf; for pf in "$TMP"/rlogs/detached-*.pid; do [[ -f "$pf" ]] && killtree "$(cat "$pf" 2>/dev/null)"; done; rm -rf "$TMP"; }
trap cleanup EXIT
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs" \
       CHUMP_REPAIR_DISPATCH_WALL_SECS=1 CHUMP_REPAIR_ATTEMPT_CAP=5 CHUMP_REPAIR_CAP_CHANGES=5
: >"$TMP/events.log"

python3 - <<'PY'
import json, os
t = os.environ["TMP"]
order = []
def mk(n, kind):
    sha = f"{n:040x}"
    body = {"APPROVED": "VERDICT: APPROVE\nhead: %s\nblockers: none" % sha,
            "CHANGES":  "VERDICT: CHANGES REQUIRED\nhead: %s\nblockers: fix the thing" % sha}.get(kind)
    comments = [{"body": body, "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:00Z"}] if body else []
    d = {"isDraft": False, "isCrossRepository": False, "headRefOid": sha,
         "author": {"login": "dev"}, "headRefName": f"chump/resilient-{n}-x", "labels": [],
         "title": f"PR {n}", "body": "", "autoMergeRequest": None, "mergeStateStatus": "CLEAN",
         "files": [{"path": "docs/x.md"}], "comments": comments,
         "statusCheckRollup": [{"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
    json.dump(d, open(f"{t}/data/{n}.json", "w"))
    order.append(n)
n = 1000
for kind, cnt in (("CHANGES", 20), ("NONE", 20), ("APPROVED", 10)):   # CHANGES listed first
    for _ in range(cnt):
        n += 1; mk(n, kind)
open(f"{t}/data/list", "w").write("\n".join(map(str, order)) + "\n")
PY

cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
a="$*"
case "$1 $2" in
  "pr list") cat "$TMP/data/list"; exit 0 ;;
  "pr diff") echo "diff --git a/x b/x"; echo "+$3"; exit 0 ;;
  "pr merge") echo "merge $3" >>"$TMP/events.log"; exit 0 ;;
  "pr view")
    n="$3"; f="$TMP/data/$n.json"; [[ -f "$f" ]] || exit 1
    jq=""; while (( $# )); do [[ "$1" == --jq ]] && jq="$2"; shift; done
    if [[ -n "$jq" ]]; then jq -r "$jq" "$f"; else cat "$f"; fi; exit 0 ;;
esac
exit 0
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
if [[ "$1" == dispatch ]]; then echo "dispatch $2" >>"$TMP/events.log"; sleep "$(cat "$TMP/dispatch_sleep" 2>/dev/null || echo 15)"; exit 0; fi
exit 0
CH
# review-ro-claude.sh runs claude under `env -i`, so bake the log path in.
cat >"$TMP/bin/claude" <<CL
#!/usr/bin/env bash
echo "review" >>"$TMP/events.log"
printf 'VERDICT: CHANGES REQUIRED\nblockers: needs work\nmutants: none\n'
CL
chmod +x "$TMP/bin/"*; command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }
# RESILIENT-2251 repair: systemd-run stub (bin2) records the scope and execs the
# command; a failing stub (bin3) makes the probe fail so the setsid fallback runs.
mkdir -p "$TMP/bin2" "$TMP/bin3"
cat >"$TMP/bin2/systemd-run" <<'SR'
#!/usr/bin/env bash
unit=""; while (( $# )); do case "$1" in --unit) unit="$2"; shift 2;; --) shift; break;; *) shift;; esac; done
[[ -n "$unit" ]] && echo "scope $unit" >>"$TMP/events.log"
exec "$@"
SR
printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/bin3/systemd-run"
chmod +x "$TMP/bin2/systemd-run" "$TMP/bin3/systemd-run"

t0=$(date +%s)
PATH="$TMP/bin2:$TMP/bin:$PATH" bash "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" \
    --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick.out" 2>&1
dt=$(( $(date +%s) - t0 ))

merges=$(grep -c '^merge ' "$TMP/events.log"); reviews=$(grep -c '^review$' "$TMP/events.log")
disp=$(grep -c '^dispatch ' "$TMP/events.log")
[[ "$merges" == 10 ]] && ok "all 10 approved-green heads merged ($merges)" || bad "merges=$merges want 10"
[[ "$reviews" == 20 ]] && ok "all 20 no-verdict heads reviewed ($reviews)" || bad "reviews=$reviews want 20"
last_work=$(grep -n '^\(merge\|review\)' "$TMP/events.log" | tail -1 | cut -d: -f1)
first_disp=$(grep -n '^dispatch ' "$TMP/events.log" | head -1 | cut -d: -f1)
if [[ -z "$first_disp" ]]; then bad "no repair dispatched at all (repair pass did not run)"
elif (( first_disp > last_work )); then ok "no repair started before the last arm/review"
else bad "repair started (line $first_disp) before last arm/review (line $last_work)"; fi
(( disp <= 5 )) && ok "repair dispatches bounded by attempt cap ($disp<=5)" || bad "dispatches=$disp > 5"
(( dt < 90 )) && ok "tick finished in ${dt}s despite 15s-per-repair stubs" || bad "tick took ${dt}s"
scopes=$(grep -c '^scope chump-repair-' "$TMP/events.log")
(( disp > 0 && scopes == disp )) && ok "every repair launched in its own systemd scope ($scopes/$disp)" \
    || bad "repairs not launched via systemd-run scope: scopes=$scopes dispatches=$disp"
# Fallback: no usable systemd-run -> repairs still launch (setsid), never silently skipped.
: >"$TMP/events.log"; rm -rf "$TMP/stamps" "$TMP/cistamps" "$TMP/fail"
PATH="$TMP/bin3:$TMP/bin:$PATH" bash "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" \
    --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick2.out" 2>&1
disp2=$(grep -c '^dispatch ' "$TMP/events.log"); scopes2=$(grep -c '^scope ' "$TMP/events.log")
(( disp2 > 0 && scopes2 == 0 )) && ok "without a user manager repairs still launch via setsid ($disp2)" \
    || bad "fallback: dispatches=$disp2 scopes=$scopes2"
grep -q 'launched via setsid' "$TMP/tick2.out" && ok "tick log names the launcher (setsid)" || bad "tick log does not name the launcher"
grep -q 'launched via scope' "$TMP/tick.out" && ok "tick log names the launcher (scope)" || bad "tick log does not name the scope launcher"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"
pinfo() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d[sys.argv[2]])' "$1" "$2"; }

echo "[phase 3] a repair still running at the wall is PENDING, not a success"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"; rm -rf "$TMP/stamps" "$TMP/cistamps" "$TMP/fail" "$TMP/rlogs"
echo 300 >"$TMP/dispatch_sleep"
PATH="$TMP/bin2:$TMP/bin:$PATH" bash "$ORGAN" \
    --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick3.out" 2>&1
disp3=$(grep -c '^dispatch ' "$TMP/events.log")
pend3=$(ls "$TMP/stamps"/*.pending 2>/dev/null | wc -l | tr -d ' ')
succ3=$(ls "$TMP/stamps" 2>/dev/null | grep -vc '\.pending$')
(( disp3 > 0 && pend3 == disp3 )) && ok "every detached repair left a .pending stamp ($pend3/$disp3)" || bad "pending=$pend3 dispatches=$disp3"
(( succ3 == 0 )) && ok "no success stamp for a repair still running at the wall" || bad "$succ3 success stamps written for running repairs"
det3=$(grep -c '"kind":"pr_repair_detached"' "$TMP/ambient.jsonl"); okt3=$(grep -c '"kind":"pr_repair_dispatched".*"ok":true' "$TMP/ambient.jsonl")
(( det3 == disp3 && okt3 == 0 )) && ok "pending repairs emit pr_repair_detached and never ok:true ($det3)" || bad "detached=$det3 ok:true=$okt3"
grep -q 'outcome PENDING' "$TMP/tick3.out" && ok "tick log says the outcome is pending" || bad "no PENDING log line"
pidsok=0; for pf in "$TMP"/rlogs/detached-*.pid; do [[ -s "$pf" ]] && kill -0 "$(cat "$pf")" 2>/dev/null && pidsok=$((pidsok+1)); done
(( pidsok == disp3 )) && ok "pid file names a live repair for each pending stamp ($pidsok)" || bad "live pids=$pidsok dispatches=$disp3"

echo "[phase 4] next tick reconciles: finished ok / failed / died / still running"
mapfile -t PEND < <(ls "$TMP/stamps"/*.pending 2>/dev/null | sort)
if (( ${#PEND[@]} < 4 )); then bad "need >=4 pending stamps for phase 4, have ${#PEND[@]}"; else
  A="${PEND[0]}"; Bp="${PEND[1]}"; C="${PEND[2]}"; D="${PEND[3]}"
  echo 0 > "$(pinfo "$A" rc_file)"
  echo 7 > "$(pinfo "$Bp" rc_file)"; echo "boom from B" > "$(pinfo "$Bp" out)"
  killtree "$(cat "$(pinfo "$C" pid_file)")"; sleep 1
  gA=$(pinfo "$A" gap); gB=$(pinfo "$Bp" gap); gC=$(pinfo "$C" gap); gD=$(pinfo "$D" gap)
  prB=$(pinfo "$Bp" pr); hB=$(pinfo "$Bp" head); prC=$(pinfo "$C" pr); hC=$(pinfo "$C" head)
  : >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
  PATH="$TMP/bin2:$TMP/bin:$PATH" bash "$ORGAN" \
      --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick4.out" 2>&1
  [[ -f "${A%.pending}" && ! -f "$A" ]] && ok "A finished rc 0 -> success stamp, pending cleared" || bad "A: success=$([[ -f ${A%.pending} ]] && echo y || echo n) pending=$([[ -f $A ]] && echo y || echo n)"
  [[ ! -f "${Bp%.pending}" && ! -f "$Bp" && -f "$TMP/fail/changes-$prB-$hB" ]] && ok "B finished rc 7 -> no success stamp, pending cleared, failure stamp written" || bad "B: success=$([[ -f ${Bp%.pending} ]] && echo y || echo n) pending=$([[ -f $Bp ]] && echo y || echo n) fail=$([[ -f $TMP/fail/changes-$prB-$hB ]] && echo y || echo n)"
  grep -q '"kind":"pr_repair_failed".*"exit":7' "$TMP/ambient.jsonl" && ok "B emits pr_repair_failed with exit 7" || bad "no pr_repair_failed exit 7 event"
  grep -q 'boom from B' "$TMP/rlogs/changes-$prB-$hB.log" 2>/dev/null && ok "B output preserved in the repair log" || bad "B output not in rlogs/changes-$prB-$hB.log"
  [[ ! -f "${C%.pending}" && ! -f "$C" && -f "$TMP/fail/changes-$prC-$hC" ]] && grep -q 'died without an exit code' "$TMP/tick4.out" \
      && ok "C died (no rc, pid gone) -> recorded as failure, named in the log" || bad "C: pending=$([[ -f $C ]] && echo y || echo n) fail=$([[ -f $TMP/fail/changes-$prC-$hC ]] && echo y || echo n) log=$(grep -c 'died without' "$TMP/tick4.out")"
  [[ -f "$D" && ! -f "${D%.pending}" ]] && ok "D still running -> pending kept, no success stamp" || bad "D: pending=$([[ -f $D ]] && echo y || echo n) success=$([[ -f ${D%.pending} ]] && echo y || echo n)"
  redisp=0; for g in "$gA" "$gB" "$gC" "$gD"; do grep -q "^dispatch $g\$" "$TMP/events.log" && redisp=$((redisp+1)); done
  (( redisp == 0 )) && ok "none of A/B/C/D re-dispatched (success stamp, backoff, backoff, pending)" || bad "$redisp of A/B/C/D were re-dispatched"
  grep -q 'still in flight (pending)' "$TMP/tick4.out" && ok "tick log names the in-flight pending repair" || bad "no in-flight log line for D"
fi
echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 )) || { grep -m8 "no verdict\|reviewer\|PR #1021" "$TMP/tick.out" >&2; tail -15 "$TMP/tick.out" >&2; exit 1; }
