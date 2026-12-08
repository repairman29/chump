#!/usr/bin/env bash
# scripts/ci/test-zero-waste-166-reapprove-loop.sh — ZERO-WASTE-166
# The review organ must not re-run the model on a head whose patch-id equals a head
# it already APPROVEd (inherit instead), must route census-red (fast-checks) to the
# no-model fixer, and must emit review_organ_reapprove_loop at >=3 distinct-head APPROVEs.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORGAN="${ORGAN_UNDER_TEST:-$REPO_ROOT/scripts/dispatch/review-organ-tick.sh}"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co/scripts/coord"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs" CHUMP_REPAIR_DISPATCH_WALL_SECS=1
: >"$TMP/events.log"
# Diff content is fixed => identical patch-id for every head.
PID="$(printf 'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n' | git patch-id --stable | awk '{print $1}')"
python3 - "$PID" <<'PY'
import json, os, sys
t, pid = os.environ["TMP"], sys.argv[1]
def appr(h, p=True):
    return {"body": "VERDICT: APPROVE\n\nhead: %s\n%s\nblockers: none\n\nVERDICT: APPROVE" % (h, "patch-id: "+pid if p else ""),
            "author": {"login": "organbot"}, "createdAt": "2026-01-01T00:00:0%dZ" % int(h[-1])}
def pr(n, head, comments, roll):
    d = {"isDraft": False, "isCrossRepository": False, "headRefOid": head, "author": {"login": "dev"},
         "headRefName": f"chump/zero-waste-{n}-x", "labels": [], "title": f"PR {n}", "body": "",
         "autoMergeRequest": None, "mergeStateStatus": "BLOCKED", "files": [{"path": "docs/x.md"}],
         "comments": comments, "statusCheckRollup": roll}
    json.dump(d, open(f"{t}/data/{n}.json", "w"))
h = lambda c: c * 39 + "0"
red = [{"name": "fast-checks", "status": "COMPLETED", "conclusion": "FAILURE"}]
# 2001: APPROVEd on heads 1,2 (same patch-id); current head 3 has no verdict -> inherit
pr(2001, h("c")[:-1] + "3", [appr(h("a")[:-1] + "1"), appr(h("b")[:-1] + "2")], red)
json.dump(["2001"], open(f"{t}/data/list.json", "w"))
open(f"{t}/data/list", "w").write("2001\n")
PY
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") cat "$TMP/data/list"; exit 0 ;;
  "pr diff") [[ -n "$MUTANT_DIFF" ]] && printf 'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+c\n' || printf 'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n'; exit 0 ;;
  "pr merge") echo "merge $3" >>"$TMP/events.log"; exit 0 ;;
  "pr comment")
    echo "comment $3" >>"$TMP/events.log"
    bf=""; for ((i=1;i<=$#;i++)); do [[ "${!i}" == --body-file ]] && { j=$((i+1)); bf="${!j}"; }; done
    cp "$bf" "$TMP/last-comment" 2>/dev/null
    f="$TMP/data/$3.json"; jq --rawfile b "$bf" '.comments += [{"body":$b,"author":{"login":"organbot"},"createdAt":"2026-01-02T00:00:00Z"}]' "$f" >"$f.n" && mv "$f.n" "$f"
    exit 0 ;;
  "pr view")
    n="$3"; f="$TMP/data/$n.json"; [[ -f "$f" ]] || exit 1
    jq=""; while (( $# )); do [[ "$1" == --jq ]] && jq="$2"; shift; done
    if [[ -n "$jq" ]]; then jq -r "$jq" "$f"; else cat "$f"; fi; exit 0 ;;
esac
exit 0
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
[[ "$1" == dispatch ]] && echo "dispatch $2" >>"$TMP/events.log"; exit 0
CH
cat >"$TMP/bin/claude" <<CL
#!/usr/bin/env bash
echo "review" >>"$TMP/events.log"
printf 'VERDICT: APPROVE\nblockers: none\nmutants: none\n'
CL
cat >"$TMP/co/scripts/coord/wire-unwired-tests.sh" <<'FX'
#!/usr/bin/env bash
echo "fixer $*" >>"$TMP/events.log"; exit 0
FX
chmod +x "$TMP/bin/"* "$TMP/co/scripts/coord/wire-unwired-tests.sh"
run() { PATH="$TMP/bin:$PATH" bash "$ORGAN" --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick.out" 2>&1; }

echo "[1] same patch-id on a new head -> inherited verdict, no model call"
run
! grep -q '^review$' "$TMP/events.log" && ok "no model review for identical-patch-id head" || bad "model was called"
grep -q '^comment 2001' "$TMP/events.log" && grep -q 'inherited APPROVE from prior head' "$TMP/last-comment" 2>/dev/null \
  && ok "inherited verdict posted naming the prior head" || bad "no inherited-verdict comment ($(cat "$TMP/last-comment" 2>/dev/null | head -5))"
echo "[2] census-red routed to the fixer, never a model repair"
grep -q '^fixer ' "$TMP/events.log" && ok "wire-unwired fixer invoked" || bad "fixer not invoked"
! grep -q '^dispatch ' "$TMP/events.log" && ok "no model repair dispatched" || bad "model repair dispatched"
grep -q 'FIXER (not model repair)' "$TMP/tick.out" && ok "log says fixer not repair" || bad "log wording missing"
echo "[3] >=3 APPROVEs on distinct heads -> review_organ_reapprove_loop"
grep -q '"kind":"review_organ_reapprove_loop","pr":2001,"count":3,"failing_checks":"fast-checks"' "$TMP/ambient.jsonl" \
  && ok "loop event emitted with pr/count/failing checks" || bad "no loop event: $(grep reapprove "$TMP/ambient.jsonl")"
echo "[4] a differing patch-id still gets a model review"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"; rm -rf "$TMP/stamps" "$TMP/cistamps" "$TMP/fail"
jq '.comments |= .[:2] | .headRefOid = ("d"*39 + "4")' "$TMP/data/2001.json" >"$TMP/n.json" && mv "$TMP/n.json" "$TMP/data/2001.json"
MUTANT_DIFF=1 run
grep -q '^review$' "$TMP/events.log" && ok "different content -> model review runs" || bad "model skipped on differing patch-id"
echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 )) || { tail -15 "$TMP/tick.out" >&2; exit 1; }
