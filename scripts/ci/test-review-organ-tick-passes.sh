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

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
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
if [[ "$1" == dispatch ]]; then echo "dispatch $2" >>"$TMP/events.log"; sleep 15; exit 0; fi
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
echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 )) || { grep -m8 "no verdict\|reviewer\|PR #1021" "$TMP/tick.out" >&2; tail -15 "$TMP/tick.out" >&2; exit 1; }
