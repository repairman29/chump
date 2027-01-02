#!/usr/bin/env bash
# scripts/ci/test-check-push-title.sh - m-772b010b.
#
# Pins (1) the exit-code contract of check-push-title.sh and (2) the real pre-push
# hook refusing such a branch through a real `git push`. Hermetic.
#
# Mutants caught: refusal turned into a pass; "cannot tell" treated as refused;
# only the newest subject judged; the claim/mission exemption widened to any
# chump/* branch; the hook judging later pushes, deletions, release/* or
# bot-merge's own push.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GATE="$REPO_ROOT/scripts/ci/check-push-title.sh"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# A hook caller exports these; they would point the fixture's git at our own repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

P="$TMP/repo"; mkdir -p "$P/scripts/ci" "$P/scripts/git-hooks" "$TMP/home"
git init -q --bare "$TMP/origin.git"
# Only pre-push: the commit hooks would refuse the fixture's own commits.
cp "$REPO_ROOT/scripts/git-hooks/pre-push" "$P/scripts/git-hooks/"
cp -R "$REPO_ROOT/scripts/git-hooks/lib" "$P/scripts/git-hooks/lib"
cp -R "$REPO_ROOT/scripts/lib" "$P/scripts/lib"
cp "$GATE" "$REPO_ROOT/scripts/ci/test-pr-title-gap-id.sh" "$P/scripts/ci/"
p() { env -u CHUMP_DISPATCH_GAP -u CHUMP_FLEET_SESSION -u FLEET_AGENT_ID -u CHUMP_WORKER_TICK \
          HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient" \
          git -C "$P" -c user.email=t@t -c user.name=t "$@"; }
p init -q .; p remote add origin "$TMP/origin.git"
echo one >"$P/notes.md"; p add -A; p commit -qm init
p push -q origin HEAD:refs/heads/main 2>/dev/null; p fetch -q origin
p config core.hooksPath "$P/scripts/git-hooks"
start() { p checkout -q -B work origin/main; }
add()   { echo "$RANDOM$RANDOM" >>"$P/notes.md"; p commit -qam "$1"; }

want() { # <rc> <label> <args...>
    local rc="$1" label="$2" got=0; shift 2
    OUT="$(cd "$P" && bash "$GATE" "$@" 2>&1)" || got=$?
    [[ "$got" == "$rc" ]] && ok "$label (exit $rc)" || bad "$label: exit $got want $rc: $OUT"
}

echo "[1] the gate"
start
want 0 "no commits yet" --branch feat/x
add "feat(routing): enforce the model floor"
want 1 "no ID anywhere (#6437)" --branch feat/opus-46-floor-retire-sonnet
[[ "$OUT" == *"How to bypass cleanly:"* ]] && ok "refusal names the way out" || bad "no way out: $OUT"
want 1 "chump/ branch that is not a claim (#6372)" --branch chump/fix-external-repo-spin
want 0 "claim branch" --branch chump/infra-1234-fleet-2
want 0 "claim branch, hyphenated domain" --branch chump/zero-waste-125-claim
want 0 "mission branch with a WIP subject (#6459)" --branch prime/m-3aae44e0
want 1 "prime/ branch without a mission ID" --branch prime/cleanup
want 2 "unresolvable --base" --branch feat/x --base no-such-ref
want 2 "unresolvable --head" --branch feat/x --head no-such-rev
want 2 "missing --branch"
want 2 "unknown argument" --branch feat/x --nope
add "fix(INFRA-1234): floor the model"
add "test(routing): cover the floor"
want 0 "an older subject carries the ID" --branch feat/x
start; add "[m-opus46fl] enforce the floor"
want 0 "mission ID in a subject" --branch feat/x
mkdir "$TMP/alone"; cp "$GATE" "$TMP/alone/"
(cd "$P" && bash "$TMP/alone/check-push-title.sh" --branch feat/x >/dev/null 2>&1); rc=$?
[[ "$rc" == 2 ]] && ok "missing title gate is 'cannot tell', not refused" || bad "missing title gate: exit $rc want 2"

echo "[2] the real pre-push hook, through a real git push"
remote_sha() { git -C "$TMP/origin.git" rev-parse --verify --quiet "refs/heads/$1"; }
push() { p push origin "$@" >"$TMP/push.out" 2>&1; }
landed() { # <label> <branch>
    [[ "$(remote_sha "$2")" == "$(p rev-parse HEAD)" ]] && ok "$1" || bad "$1: $(cat "$TMP/push.out")"
}
start; add "feat(routing): enforce the model floor"
push HEAD:refs/heads/feat/floor
[[ -z "$(remote_sha feat/floor)" ]] && grep -q 'PR title for feat/floor would fail CI' "$TMP/push.out" \
    && ok "new branch without an ID is refused" || bad "not refused: $(cat "$TMP/push.out")"
push HEAD:refs/heads/release/9;  landed "release/* is not a PR head" release/9
CHUMP_BOT_MERGE_IN_PROGRESS=1 push HEAD:refs/heads/feat/bm; landed "bot-merge titles its own PR" feat/bm
# The branch now exists, as it does once a PR has been retitled by hand.
add "test(routing): cover the floor"
push HEAD:refs/heads/feat/bm;    landed "later push to an existing branch is not judged" feat/bm
push :feat/bm
[[ -z "$(remote_sha feat/bm)" ]] && ok "branch deletion is allowed" || bad "deletion blocked: $(cat "$TMP/push.out")"
p commit -q --amend -m "fix(INFRA-1234): cover the floor"
push HEAD:refs/heads/feat/floor; landed "the advice in the refusal works" feat/floor

echo "test-check-push-title: passed=$PASS failed=$FAIL"
(( FAIL == 0 ))
