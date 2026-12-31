#!/usr/bin/env bash
# scripts/ci/test-check-empty-diff.sh — m-bf10a625.
#
# Pins (1) the exit-code contract of scripts/ci/check-empty-diff.sh and (2) what
# the real review-organ-tick.sh does with it, driven end to end with stub gh /
# chump / claude.
#
# Mutants caught: exit 1 or 2 collapsed into another code; the fresh-branch or
# dirty-worktree exemption dropped; the organ's empty check removed or moved
# after gate classification; an unfetchable diff judged empty; an empty PR sent
# to the model or, on tick two, to a repair agent; the no-repair marker matching
# a review that merely quotes it.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GATE="$REPO_ROOT/scripts/ci/check-empty-diff.sh"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# A hook caller exports these; they would point the fixture's git at our own repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

want() { # <rc> <label> <args...>   (runs in $R)
    local rc="$1" label="$2" got=0; shift 2
    OUT="$(cd "$R" && bash "$GATE" "$@" 2>&1)" || got=$?
    [[ "$got" == "$rc" ]] && ok "$label (exit $rc)" || bad "$label: exit $got want $rc: $OUT"
}

echo "[1] git mode"
R="$TMP/r"; mkdir "$R"
g() { git -C "$R" -c user.email=t@t -c user.name=t "$@"; }
g init -q . ; echo one >"$R/f"; g add f; g commit -qm init
g update-ref refs/remotes/origin/main HEAD
want 0 "fresh branch with no commits"
g commit -q --allow-empty -m "claims work"
want 1 "empty commit"
[[ "$OUT" == *"How to bypass cleanly:"* ]] && ok "failure names the way out" || bad "no bypass line: $OUT"
echo two >"$R/f";  want 0 "unstaged change"
g add f;           want 0 "staged change"
g commit -qm two;  want 0 "real net diff"
echo one >"$R/f"; g commit -qam revert
want 1 "commits that net to zero"
echo x >"$R/new";  want 0 "untracked file"; rm "$R/new"
want 2 "unresolvable --base" --base no-such-ref
want 2 "unknown argument" --nope
want 2 "--base without a value" --base
chmod +x "$R/f"; g commit -qam mode; want 0 "mode-only change"
want 0 "explicit --base" --base HEAD~1

echo "[2] --diff-file mode"
: >"$TMP/e"; printf '\n  \n' >"$TMP/blank"; printf 'diff --git a/f b/f\nold mode 100644\n' >"$TMP/d"
want 1 "zero-byte diff" --diff-file "$TMP/e"
want 1 "whitespace-only diff" --diff-file "$TMP/blank"
want 0 "header-only (mode change) diff" --diff-file "$TMP/d"
want 2 "missing diff file" --diff-file "$TMP/absent"

echo "[3] review organ: empty PR, unfetchable diff, real PR, plain CHANGES control"
command -v jq >/dev/null || { echo "SKIP: jq missing"; exit "$(( FAIL > 0 ))"; }
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl" \
       CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs" \
       CHUMP_REPAIR_DISPATCH_WALL_SECS=5
# 1 empty+armed (GitHub lists no files) | 2 diff fetch fails, armed | 3 real
# 4 CHANGES REQUIRED whose model body merely QUOTES the empty-diff marker
python3 - <<'PY'
import json, os
t = os.environ["TMP"]
for n in (1, 2, 3, 4):
    sha = f"{n:040x}"
    quoted = ("VERDICT: CHANGES REQUIRED\nhead: %s\nmutants: NOT RUN — read-only reviewer\n\n---\n"
              "mutants: the mechanical gate (EMPTY-DIFF) branch is untested\nblockers: fix" % sha)
    json.dump({
        "isDraft": False, "isCrossRepository": False, "headRefOid": sha,
        "author": {"login": "dev"}, "headRefName": f"chump/resilient-{n}-x", "labels": [],
        "title": f"PR {n}", "body": "", "autoMergeRequest": {"x": 1} if n < 3 else None,
        "mergeStateStatus": "CLEAN", "files": [] if n == 1 else [{"path": "docs/x.md"}],
        "comments": [{"body": quoted, "author": {"login": "organbot"},
                      "createdAt": "2026-01-01T00:00:00Z"}] if n == 4 else [],
        "statusCheckRollup": [{"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS"}],
    }, open(f"{t}/data/{n}.json", "w"))
open(f"{t}/data/list", "w").write("1\n2\n3\n4\n")
PY
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
n="${3:-}"
case "$1 $2" in
  "pr list") cat "$TMP/data/list" ;;
  "pr diff") case "$n" in 1) ;; 2) exit 1 ;; *) printf 'diff --git a/docs/x.md b/docs/x.md\n+%s\n' "$n" ;; esac ;;
  "pr merge") echo "merge $*" >>"$TMP/events.log" ;;
  "pr comment")
    while (( $# )); do [[ "$1" == --body-file ]] && f="$2"; shift; done
    echo "comment $n" >>"$TMP/events.log"; cp "$f" "$TMP/comment.$n"
    # Post it for real, so tick two reads back what tick one wrote.
    jq --rawfile b "$f" '.comments += [{body:$b,author:{login:"organbot"},createdAt:"2026-02-01T00:00:00Z"}]' \
        "$TMP/data/$n.json" >"$TMP/j" && mv "$TMP/j" "$TMP/data/$n.json" ;;
  "pr view")
    f="$TMP/data/$n.json"; [[ -f "$f" ]] || exit 1
    q=.; while (( $# )); do [[ "$1" == --jq ]] && q="$2"; shift; done
    jq -r "$q" "$f" ;;
esac
exit 0
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
[[ "$1" == dispatch ]] && echo "dispatch $2" >>"$TMP/events.log"
exit 0
CH
cat >"$TMP/bin/claude" <<CL
#!/usr/bin/env bash
echo review >>"$TMP/events.log"
printf 'VERDICT: CHANGES REQUIRED\nblockers: needs work\nmutants: none\n'
CL
printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/bin/systemd-run"   # repairs run via setsid
chmod +x "$TMP/bin/"*
tick() {
    : >"$TMP/events.log"
    PATH="$TMP/bin:$PATH" bash "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" \
        --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" >"$TMP/tick.out" 2>&1
}
ev() { grep -c -- "$1" "$TMP/events.log"; }

tick
[[ "$(ev '^review$')" == 1 ]] && ok "only the real PR reached the model" || bad "model calls=$(ev '^review$') want 1"
grep -q 'mechanical gate (EMPTY-DIFF)' "$TMP/comment.1" 2>/dev/null \
    && grep -q '^VERDICT: CHANGES REQUIRED$' "$TMP/comment.1" \
    && ok "empty PR got the mechanical EMPTY-DIFF verdict" || bad "empty PR verdict wrong: $(cat "$TMP/comment.1" 2>&1)"
[[ "$(ev '^merge pr merge 1 .*--disable-auto')" == 1 ]] && ok "empty PR disarmed" || bad "empty PR not disarmed"
[[ "$(ev '^comment 2$')" == 0 ]] && ok "unfetchable diff got no verdict" || bad "unfetchable diff got a verdict: $(cat "$TMP/comment.2")"
[[ "$(ev '^merge pr merge 2 .*--disable-auto')" == 1 ]] && ok "unfetchable diff held and disarmed" || bad "unfetchable diff not disarmed"
grep -q 'PR #2: PR diff unreadable' "$TMP/tick.out" && ok "log names the unreadable diff" || bad "no unreadable-diff log line"
[[ "$(ev '^dispatch RESILIENT-1$')" == 0 ]] && ok "no repair for the empty PR on tick one" || bad "empty PR repaired on tick one"
[[ "$(ev '^dispatch RESILIENT-4$')" == 1 ]] && ok "a review quoting the marker still gets its repair" || bad "quoted marker suppressed the repair"

tick
[[ "$(ev '^dispatch RESILIENT-1$')" == 0 && "$(ev '^comment 1$')" == 0 && "$(ev '^review$')" == 0 ]] \
    && grep -q 'PR #1: current-head verdict already mechanical hold' "$TMP/tick.out" \
    && ok "tick two: empty PR stays held, no repair, no second verdict, no model call" \
    || bad "tick two acted on the empty PR: $(cat "$TMP/events.log")"

echo "test-check-empty-diff: passed=$PASS failed=$FAIL"
(( FAIL == 0 )) || { tail -30 "$TMP/tick.out" >&2; exit 1; }
