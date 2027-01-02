#!/usr/bin/env bash
# scripts/ci/test-check-empty-diff.sh — m-bf10a625.
#
# Pins (1) the exit-code contract of scripts/ci/check-empty-diff.sh, (2) the real
# pre-push hook refusing such a branch through a real `git push` (m-6dc55172), and
# (3) what the real review-organ-tick.sh does with it, driven end to end with stub
# gh / chump / claude.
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

echo "[1b] --head judges commits, not the worktree"
g checkout -q -b none origin/main; g commit -q --allow-empty -m "claims work"
echo stray >"$R/stray"
want 0 "stray file exempts the worktree check"
want 1 "stray file does not exempt --head" --head HEAD
want 2 "unresolvable --head" --head no-such-rev
want 2 "--head without a value" --head
rm "$R/stray"

echo "[1c] work the base already has"
base() { g update-ref refs/remotes/origin/main "$1"; }
g checkout -q -b landed origin/main
echo two >"$R/f"; echo new >"$R/a b"; g add -A; g commit -qm work
g checkout -q -b trunk origin/main
echo two >"$R/f"; g commit -qam part; base trunk; g checkout -q landed
want 0 "only part of the branch is on the base"
g checkout -q trunk; echo new >"$R/a b"; echo z >"$R/z"; g add -A; g commit -qm rest
base trunk; g checkout -q landed
want 1 "every change is already on the base, which also moved on"
[[ "$OUT" == *"already on origin/main"* ]] && ok "says the work is already there" || bad "wrong reason: $OUT"
chmod +x "$R/f"; g commit -qam mode
want 0 "same content, but a mode the base lacks"; g reset -q --hard HEAD~1
g checkout -q trunk; echo one >"$R/f"; g commit -qam "revert on base"; base trunk; g checkout -q landed
want 0 "re-landing work the base reverted"

echo "[1d] the real pre-push hook, through a real git push"
P="$TMP/push"; mkdir -p "$P/scripts/ci" "$P/scripts/git-hooks" "$P/home"
git init -q --bare "$TMP/origin.git"
# Only pre-push: the commit hooks would refuse the fixture's own commits.
cp "$REPO_ROOT/scripts/git-hooks/pre-push" "$P/scripts/git-hooks/"
cp -R "$REPO_ROOT/scripts/git-hooks/lib" "$P/scripts/git-hooks/lib"
cp -R "$REPO_ROOT/scripts/lib" "$P/scripts/lib"
cp "$GATE" "$P/scripts/ci/"
p() { env -u CHUMP_DISPATCH_GAP -u CHUMP_FLEET_SESSION -u FLEET_AGENT_ID -u CHUMP_WORKER_TICK \
          HOME="$P/home" CHUMP_AMBIENT_LOG="$TMP/push-ambient" \
          git -C "$P" -c user.email=t@t -c user.name=t "$@"; }
p init -q .; p remote add origin "$TMP/origin.git"
echo home/ >"$P/.gitignore"; echo one >"$P/notes.md"; p add -A; p commit -qm init
p push -q origin HEAD:refs/heads/main 2>/dev/null; p config core.hooksPath "$P/scripts/git-hooks"
on_remote() { git -C "$TMP/origin.git" rev-parse --verify --quiet "refs/heads/$1" >/dev/null; }
p checkout -q -b empty origin/main; p commit -q --allow-empty -m nothing; echo s >"$P/stray"
p push origin empty >"$TMP/push.out" 2>&1 && rc=0 || rc=$?
[[ "$rc" != 0 ]] && ! on_remote empty && grep -q 'empty would land nothing' "$TMP/push.out" \
    && ok "empty branch refused, stray file and all" || bad "empty push rc=$rc: $(cat "$TMP/push.out")"
p push origin empty:refs/heads/release/1 >"$TMP/push.out" 2>&1
on_remote release/1 && ok "release/* is not a PR head" || bad "release push blocked: $(cat "$TMP/push.out")"
rm "$P/stray"; p checkout -q -b real origin/main; echo two >"$P/notes.md"; p commit -qam work
p push origin real >"$TMP/push.out" 2>&1
on_remote real && ok "branch with work is pushed" || bad "real push blocked: $(cat "$TMP/push.out")"
# CI retriggers push an empty commit on top of real work; that must keep working.
p commit -q --allow-empty -m retrigger; p push origin real >"$TMP/push.out" 2>&1
[[ "$(git -C "$TMP/origin.git" rev-parse real)" == "$(p rev-parse real)" ]] \
    && ok "empty retrigger commit on a real branch is pushed" || bad "retrigger blocked: $(cat "$TMP/push.out")"
p push origin :real >"$TMP/push.out" 2>&1
on_remote real && bad "branch deletion blocked: $(cat "$TMP/push.out")" || ok "branch deletion is allowed"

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
