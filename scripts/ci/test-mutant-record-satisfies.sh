#!/usr/bin/env bash
# scripts/ci/test-mutant-record-satisfies.sh — RESILIENT-2219 AC4.
#
# review-organ-tick.sh has accepted a mutant-capable review RECORD since
# CREDIBLE-1600 (mutant_record_satisfies, sourced in-process by process_pr), but
# nothing proved end-to-end that a real organ tick (a) ARMS a gate-file PR once a
# trusted record names the EXACT current PR-diff patch-id, and (b) keeps HOLDING
# a gate-file PR whose only record carries a STALE patch-id (one that doesn't
# match the current diff). Drives the real script with stub gh/claude/chump, one
# PR of each shape, both touching a ship-gate file (scripts/coord/bot-merge.sh).
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

command -v git >/dev/null || { echo "SKIP: git missing"; exit 0; }
command -v jq  >/dev/null || { echo "SKIP: jq missing"; exit 0; }

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"

# The two PRs touch a gate file (scripts/coord/bot-merge.sh) so gate_rc==0 and
# the organ requires a mutant-capable record before it will even run a model
# review. Stub `gh pr diff` emits identical, deterministic content per PR
# number so the real `git patch-id --stable` computes a stable id we can
# pre-compute below and embed in the "good" PR's record.
GOOD_PR=9001
STALE_PR=9002
diff_body() { printf 'diff --git a/x b/x\nindex 000..111 100644\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new-%s\n' "$1"; }
GOOD_PID="$(diff_body "$GOOD_PR" | git patch-id --stable | awk '{print $1}')"
[[ -n "$GOOD_PID" ]] || { echo "SKIP: git patch-id unavailable"; exit 0; }
STALE_PID="0000000000000000000000000000000000000000"   # never matches a real id

python3 - <<PY
import json, os
t = os.environ["TMP"]

def mk(n, pid, kind):
    sha = f"{n:040x}"
    comment_pid = pid
    body = "head: %s\npatch-id: %s\nmutant 1: KILLED\n" % (sha, comment_pid)
    comments = [{"body": body, "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:00Z"}]
    d = {"isDraft": False, "isCrossRepository": False, "headRefOid": sha,
         "author": {"login": "dev"}, "headRefName": f"chump/resilient-{n}-x", "labels": [],
         "title": f"PR {n}", "body": "", "autoMergeRequest": None, "mergeStateStatus": "CLEAN",
         "files": [{"path": "scripts/coord/bot-merge.sh"}], "comments": comments,
         "statusCheckRollup": [{"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
    json.dump(d, open(f"{t}/data/{n}.json", "w"))

mk($GOOD_PR, "$GOOD_PID", "good")
mk($STALE_PR, "$STALE_PID", "stale")
open(f"{t}/data/list", "w").write("$GOOD_PR\n$STALE_PR\n")
PY

cat >"$TMP/bin/gh" <<GH
#!/usr/bin/env bash
case "\$1 \$2" in
  "pr list") cat "$TMP/data/list"; exit 0 ;;
  "pr diff")
    n="\$3"
    case "\$n" in
      $GOOD_PR) $(declare -f diff_body); diff_body "$GOOD_PR" ;;
      $STALE_PR) $(declare -f diff_body); diff_body "$STALE_PR" ;;
    esac
    exit 0 ;;
  "pr merge") echo "merge \$3" >>"$TMP/events.log"; exit 0 ;;
  "label create") exit 0 ;;
  "pr edit")
    n=""; op=""; lbl=""
    args=("\$@")
    for ((i=0;i<\${#args[@]};i++)); do
      case "\${args[i]}" in
        --add-label) echo "add-label \${args[i+1]} pr=\${args[2]}" >>"$TMP/events.log" ;;
        --remove-label) echo "remove-label \${args[i+1]} pr=\${args[2]}" >>"$TMP/events.log" ;;
      esac
    done
    exit 0 ;;
  "pr comment")
    cat >/dev/null
    bf=""; args=("\$@")
    for ((i=0;i<\${#args[@]};i++)); do [[ "\${args[i]}" == --body-file ]] && bf="\${args[i+1]}"; done
    if [[ -n "\$bf" ]]; then
        cat "\$bf" >>"$TMP/comments-\$3.log"
        # Mirror a real gh: the posted comment now shows up on the NEXT pr view
        # --json comments call — review_hold_allows re-reads it to decide arming.
        BODY_FILE="\$bf" DATA_FILE="$TMP/data/\$3.json" python3 -c '
import json, os
f = os.environ["DATA_FILE"]
d = json.load(open(f))
body = open(os.environ["BODY_FILE"]).read()
d.setdefault("comments", []).append({"body": body, "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:01Z"})
json.dump(d, open(f, "w"))
'
    fi
    exit 0 ;;
  "pr view")
    n="\$3"; f="$TMP/data/\$n.json"; [[ -f "\$f" ]] || exit 1
    jq=""; while (( \$# )); do [[ "\$1" == --jq ]] && jq="\$2"; shift; done
    if [[ -n "\$jq" ]]; then jq -r "\$jq" "\$f"; else cat "\$f"; fi; exit 0 ;;
esac
exit 0
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
if [[ "$1" == dispatch ]]; then echo "dispatch $2" >>"$TMP/events.log"; exit 0; fi
exit 0
CH
# A model review that always APPROVEs — the organ must still gate on the
# mutant record FIRST; the stale-PR path must never reach this stub.
cat >"$TMP/bin/claude" <<'CL'
#!/usr/bin/env bash
echo "review" >>"$TMP/events.log"
printf 'VERDICT: APPROVE\nhead: 0\nblockers: none\nmutants: see record\n'
CL
chmod +x "$TMP/bin/"*

PATH="$TMP/bin:$PATH" bash "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" \
    --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick.out" 2>&1

if grep -q "^merge $GOOD_PR" "$TMP/events.log" 2>/dev/null; then
    ok "good record (exact current patch-id, named mutant, trusted author) → PR #$GOOD_PR armed"
else
    bad "good record did not arm PR #$GOOD_PR (events: $(cat "$TMP/events.log" 2>/dev/null))"
fi

if grep -q "^merge $STALE_PR" "$TMP/events.log" 2>/dev/null; then
    bad "stale-patch-id record wrongly armed PR #$STALE_PR"
else
    ok "stale-patch-id record did NOT arm PR #$STALE_PR (held)"
fi

if grep -q "add-label review-needs-mutants pr=$STALE_PR" "$TMP/events.log" 2>/dev/null; then
    ok "PR #$STALE_PR labeled review-needs-mutants (mechanical hold, no valid record)"
else
    bad "PR #$STALE_PR missing the review-needs-mutants label"
fi

if grep -qF "mutants: NOT RUN" "$TMP/comments-$STALE_PR.log" 2>/dev/null; then
    ok "PR #$STALE_PR verdict comment names the unmet mutant requirement"
else
    bad "PR #$STALE_PR verdict comment missing the expected mutants line"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
