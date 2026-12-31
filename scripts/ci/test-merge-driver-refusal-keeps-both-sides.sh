#!/usr/bin/env bash
# test-merge-driver-refusal-keeps-both-sides.sh — holler-fp:7f4912616953e050
#
# A custom merge driver that exits non-zero without touching %A leaves OUR side
# in the working tree with no conflict markers, so `git add` + `--continue`
# silently drops the incoming hunk (a ci.yml test step was lost this way).
# Exercises the real drivers through real git, plus queue-driver's auto-resolve.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }
check() { local msg="$1"; shift; if "$@"; then ok "$msg"; else fail "$msg"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
CI=.github/workflows/ci.yml
HOOK=scripts/git-hooks/pre-commit

# new_repo DIR — repo on main with the real drivers + .gitattributes installed.
new_repo() {
  mkdir -p "$1/scripts/setup" "$1/.github/workflows" "$1/scripts/git-hooks"
  cd "$1"
  git init -q -b main
  git config user.email test@test.com
  git config user.name Test
  git config commit.gpgsign false
  git config core.hooksPath /dev/null
  cp -r "$REPO_ROOT/scripts/git" scripts/git
  cp "$REPO_ROOT/scripts/setup/install-merge-drivers.sh" scripts/setup/
  cp "$REPO_ROOT/.gitattributes" .
  bash scripts/setup/install-merge-drivers.sh >/dev/null 2>&1
  cat > "$CI" <<'YML'
name: CI
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - name: build
        run: echo build
      - name: unit
        run: echo unit
YML
  printf '[deps]\nalpha = "1"\nbeta = "1"\n' > Cargo.toml
  printf 'if [ a ]; then\n  x=1\nfi\nmid=1\nlast=1\nexit 0\n' > "$HOOK"
  git add -A
  git commit -q -m base
}
commit_all() { git add -A; git commit -q -m "$1"; }
unmerged()   { [[ -n "$(git diff --name-only --diff-filter=U)" ]]; }

echo "--- 1: cherry-pick adding a ci.yml job the driver declines ---"
new_repo "$TMP/r1"
git checkout -q -b feature
printf '  new-suite:\n    runs-on: ubuntu-latest\n    steps:\n      - name: new-test\n        run: echo new-test\n' >> "$CI"
commit_all "add new-suite"
git checkout -q main
sed -i.bak 's/echo build/echo build --main/' "$CI" && rm -f "$CI.bak"
commit_all "main edits ci.yml"
rc=0; git cherry-pick feature >/dev/null 2>&1 || rc=$?
check "cherry-pick stops instead of reporting success" test "$rc" -ne 0
check "path is marked conflicted" unmerged
check "incoming job is in the working tree" grep -q 'run: echo new-test' "$CI"
check "main's edit is in the working tree" grep -q 'echo build --main' "$CI"
git add "$CI"
git -c core.editor=true cherry-pick --continue >/dev/null 2>&1 || true
check "git add + --continue no longer drops the hunk" \
  bash -c "git show HEAD:$CI | grep -q 'run: echo new-test'"

echo "--- 2: colliding ci.yml edits leave conflict markers ---"
new_repo "$TMP/r2"
git checkout -q -b feature
sed -i.bak 's/echo unit/echo unit --theirs/' "$CI" && rm -f "$CI.bak"
commit_all theirs
git checkout -q main
sed -i.bak 's/echo unit/echo unit --ours/' "$CI" && rm -f "$CI.bak"
commit_all ours
git cherry-pick feature >/dev/null 2>&1 || true
check "markers present" grep -q '^<<<<<<< ours' "$CI"
check "both edits visible" bash -c "grep -q -- --theirs $CI && grep -q -- --ours $CI"

echo "--- 3: append-only driver (Cargo.toml) ---"
new_repo "$TMP/r3"
git checkout -q -b feature
sed -i.bak 's/beta = "1"/beta = "2"/' Cargo.toml && rm -f Cargo.toml.bak
commit_all theirs
git checkout -q main
sed -i.bak 's/beta = "1"/beta = "3"/' Cargo.toml && rm -f Cargo.toml.bak
commit_all ours
rc=0; git cherry-pick feature >/dev/null 2>&1 || rc=$?
check "declined" test "$rc" -ne 0
check "both versions visible in markers" \
  bash -c "grep -q '^<<<<<<< ours' Cargo.toml && grep -q 'beta = \"2\"' Cargo.toml && grep -q 'beta = \"3\"' Cargo.toml"

echo "--- 4: pre-commit driver keeps edits in place ---"
new_repo "$TMP/r4"
git checkout -q -b feature
sed -i.bak 's/last=1/last=theirs/' "$HOOK" && rm -f "$HOOK.bak"
commit_all theirs
git checkout -q main
sed -i.bak 's/x=1/x=ours/' "$HOOK" && rm -f "$HOOK.bak"
commit_all ours
rc=0; git cherry-pick feature >/dev/null 2>&1 || rc=$?
printf 'if [ a ]; then\n  x=ours\nfi\nmid=1\nlast=theirs\nexit 0\n' > "$TMP/want"
check "independent edits merge exactly" cmp -s "$TMP/want" "$HOOK"
check "clean merge reported as clean" test "$rc" -eq 0

echo "--- 5: pre-commit driver still unions two appended guards ---"
new_repo "$TMP/r5"
git checkout -q -b feature
printf 'if [ t ]; then\n  t=1\nfi\n' >> "$HOOK"; commit_all theirs
git checkout -q main
printf 'if [ o ]; then\n  o=1\nfi\n' >> "$HOOK"; commit_all ours
rc=0; git cherry-pick feature >/dev/null 2>&1 || rc=$?
check "auto-resolved" test "$rc" -eq 0
check "both guards present and the script parses" \
  bash -c "grep -q '  t=1' $HOOK && grep -q '  o=1' $HOOK && bash -n $HOOK"

# ── queue-driver: run the real resolve_dirty_pr against a local origin ────────
FN="$TMP/fn.sh"
awk '/^resolve_dirty_pr\(\)/{f=1} f{print} f&&/^}/{exit}' \
  "$REPO_ROOT/scripts/coord/queue-driver.sh" > "$FN"
run_queue_driver() {  # cwd = repo with branches main + feature
  git clone -q --bare . "$1.git"
  git remote add origin "$1.git"
  git fetch -q origin
  mkdir -p .chump-locks
  ( set -euo pipefail
    REPO_ROOT="$PWD"; LOCK_DIR="$PWD/.chump-locks"; DRY_RUN=0
    export REPO_ROOT LOCK_DIR DRY_RUN
    cache_lookup_pr() { echo '{"headRefName":"feature"}'; }
    chump_gh() { return 1; }
    _ambient_write() { echo "$2" >> "$1"; }
    # shellcheck disable=SC1090
    source "$FN"
    resolve_dirty_pr 1 ) > "$1.log" 2>&1
}

echo "--- 6: queue-driver refuses a ci.yml the driver left in conflict ---"
cd "$TMP/r2"
git cherry-pick --abort
before="$(git rev-parse feature)"
rc=0; run_queue_driver "$TMP/o2" || rc=$?
check "returns non-zero" test "$rc" -ne 0
check "PR branch not rewritten" test "$(git ls-remote origin refs/heads/feature | cut -f1)" = "$before"
check "reported as unresolvable" grep -q '"kind":"dirty_pr_unresolvable"' .chump-locks/ambient.jsonl

echo "--- 7: queue-driver auto-resolve keeps the PR's new ci.yml job ---"
cd "$TMP/r1"
git reset -q --hard HEAD~1
rc=0; run_queue_driver "$TMP/o1" || rc=$?
check "returns zero" test "$rc" -eq 0
git fetch -q origin
git show "origin/feature:$CI" > "$TMP/pushed.yml"
check "pushed branch has the PR's job" grep -q 'run: echo new-test' "$TMP/pushed.yml"
check "pushed branch has main's edit" grep -q 'echo build --main' "$TMP/pushed.yml"

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
