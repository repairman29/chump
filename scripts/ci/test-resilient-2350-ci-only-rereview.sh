#!/usr/bin/env bash
# RESILIENT-2350: a current-head CHANGES REQUIRED whose ONLY reason is CI failure
# gets exactly ONE re-review once the newest run of the head is green, instead
# of a repair. Drives the real review-organ-tick.sh with stub gh/chump/claude:
#  (a) CI-only verdict, cancelled old run + green new run -> 1 review, no repair
#  (b) CI-only verdict, newest run FAILURE                -> held, repair as before
#  (c) CI item + code-finding item (also citing CI), CI green -> no review, repair
#  (d) second tick on (a)'s head                          -> marker: no 2nd review
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
command -v jq >/dev/null || { echo "jq required" >&2; exit 1; }
TMP="$(mktemp -d)"; trap 'pkill -P $$ 2>/dev/null; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs" CHUMP_REPAIR_DISPATCH_WALL_SECS=5
python3 - <<'PY'
import json, os
t = os.environ["TMP"]
def ck(c, run): return {"name": "verified", "status": "COMPLETED", "conclusion": c, "workflowName": "CI",
                        "detailsUrl": f"https://github.com/o/r/actions/runs/{run}/job/1"}
CI_ONLY = "CI red: required check verified failed (run cancelled)"
for n, blockers, roll in ((2001, CI_ONLY, [ck("CANCELLED", 100), ck("SUCCESS", 200)]),
                          (2002, CI_ONLY, [ck("SUCCESS", 100), ck("FAILURE", 200)]),
                          (2003, "CI red: verified failed; verified fails because the new exit-1 gate has no pinning test", [ck("SUCCESS", 200)])):
    sha = f"{n:040x}"
    body = f"VERDICT: CHANGES REQUIRED\nhead: {sha}\nblockers: {blockers}\nVERDICT: CHANGES REQUIRED"
    json.dump({"isDraft": False, "isCrossRepository": False, "headRefOid": sha, "author": {"login": "dev"},
               "headRefName": f"chump/resilient-{n}-x", "labels": [], "title": f"PR {n}", "body": "",
               "autoMergeRequest": None, "mergeStateStatus": "CLEAN", "files": [{"path": "docs/x.md"}],
               "comments": [{"body": body, "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:00Z"}],
               "statusCheckRollup": roll}, open(f"{t}/data/{n}.json", "w"))
open(f"{t}/data/list", "w").write("2001\n2002\n2003\n")
PY
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") cat "$TMP/data/list" ;;
  "pr diff") echo "diff --git a/x b/x"; echo "+$3" ;;
  "pr merge") echo "merge $3" >>"$TMP/events.log" ;;
  "pr view") f="$TMP/data/$3.json"; [[ -f "$f" ]] || exit 1
    jq=""; while (( $# )); do [[ "$1" == --jq ]] && jq="$2"; shift; done
    if [[ -n "$jq" ]]; then jq -r "$jq" "$f"; else cat "$f"; fi ;;
esac
exit 0
GH
printf '#!/usr/bin/env bash\n[[ "$1" == dispatch ]] && echo "dispatch $2" >>"$TMP/events.log"\nexit 0\n' >"$TMP/bin/chump"
cat >"$TMP/bin/claude" <<CL
#!/usr/bin/env bash
echo "review" >>"$TMP/events.log"
printf 'VERDICT: APPROVE\nblockers: none\nmutants: none\n'
CL
chmod +x "$TMP/bin/"*
tick() { : >"$TMP/events.log"; PATH="$TMP/bin:$PATH" bash "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" \
    --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick$1.out" 2>&1; sleep 1; }
n_ev() { grep -c -- "$1" "$TMP/events.log"; }

tick 1
[[ "$(n_ev '^review$')" == 1 ]] && ok "exactly one re-review in tick 1 (the CI-only + green head)" \
    || bad "tick 1 reviews=$(n_ev '^review$') want 1"
grep -q 'PR #2001: .*ONE re-review' "$TMP/tick1.out" && ok "(a) #2001 CI-only verdict + newer green run -> re-reviewed" \
    || bad "(a) #2001 was not re-reviewed"
[[ "$(n_ev 'dispatch RESILIENT-2001')" == 0 ]] && ok "(a) #2001 got no repair dispatch" || bad "(a) #2001 repair dispatched"
[[ -f "$TMP/co/.chump-locks/ci-only-rereview/2001-$(printf '%040x' 2001)" ]] && ok "(a) per-PR+head marker written" \
    || bad "(a) marker missing"
grep -q 'PR #2002: CI-only CHANGES REQUIRED but newest runs not green (red)' "$TMP/tick1.out" \
    && ok "(b) #2002 newest run FAILURE -> stays held" || bad "(b) #2002 not held as red"
[[ "$(n_ev 'dispatch RESILIENT-2002')" == 1 ]] && ok "(b) #2002 repair path unchanged (dispatched)" || bad "(b) #2002 no repair"
grep -q 'PR #2003: current-head verdict already CHANGES REQUIRED — held' "$TMP/tick1.out" \
    && ok "(c) #2003 code-finding verdict -> no re-review" || bad "(c) #2003 not held"
[[ "$(n_ev 'dispatch RESILIENT-2003')" == 1 ]] && ok "(c) #2003 repair dispatched as before" || bad "(c) #2003 no repair"

tick 2   # #2001's latest organ verdict is still the CI-only one (stub gh does not persist comments)
[[ "$(n_ev '^review$')" == 0 ]] && ok "(d) marker blocks a second re-review of the same head" \
    || bad "(d) tick 2 reviews=$(n_ev '^review$') want 0"
grep -q 'PR #2001: current-head verdict already CHANGES REQUIRED — held' "$TMP/tick2.out" \
    && ok "(d) #2001 falls back to the held/repair path" || bad "(d) #2001 not held on tick 2"
echo "PASS=$PASS FAIL=$FAIL"; [[ $FAIL -eq 0 ]]
