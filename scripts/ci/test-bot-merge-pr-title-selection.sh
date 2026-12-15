#!/usr/bin/env bash
# Hermetic test for bot_merge_select_pr_title in scripts/coord/bot-merge.sh:
# verifies that mechanical commits (census test-wiring, pre-rebase, registry regen)
# never mask the real authored feature commit title in either normal or recovery PR creation.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOT_MERGE="$REPO_ROOT/scripts/coord/bot-merge.sh"
PASS=0
FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

# Extract bot_merge_select_pr_title directly from bot-merge.sh without running main body.
FN_DEF="$(awk '/^bot_merge_select_pr_title\(\)/{flag=1} flag{print} flag && /^\}/{exit}' "$BOT_MERGE")"
[[ -n "$FN_DEF" ]] || { echo "FAIL: bot_merge_select_pr_title not found in $BOT_MERGE" >&2; exit 1; }
eval "$FN_DEF"

# Verify both PR creation sites call bot_merge_select_pr_title.
COUNT="$(grep -c 'bot_merge_select_pr_title ' "$BOT_MERGE" || true)"
if [[ "$COUNT" -ge 2 ]]; then
    ok "bot-merge.sh invokes bot_merge_select_pr_title at both normal and recovery PR create sites ($COUNT calls)"
else
    bad "expected >=2 call sites for bot_merge_select_pr_title in bot-merge.sh, got $COUNT"
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-pr-title.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

init_fixture() {
    local dir="$1"
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    git -C "$dir" config user.name "Test"
    git -C "$dir" config user.email "test@example.com"
    git -C "$dir" config commit.gpgsign false
    printf 'base\n' > "$dir/a.txt"
    git -C "$dir" add a.txt
    git -C "$dir" commit -q -m "base commit"
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
    git -C "$dir" checkout -q -b feature
}

# Case 1: wire-unwired-tests commit FIRST, real feature commit SECOND (worker.sh order)
init_fixture "$TMP/case1"
printf 'w\n' > "$TMP/case1/w.txt"
git -C "$TMP/case1" add w.txt
git -C "$TMP/case1" commit -q -m "EFFECTIVE-358: wire 1 unwired scripts/ci test(s) (census shrink-only fixer)"
printf 'f\n' > "$TMP/case1/f.txt"
git -C "$TMP/case1" add f.txt
git -C "$TMP/case1" commit -q -m "EFFECTIVE-358: design-pass spec checker + worked example spec"
got="$(cd "$TMP/case1" && bot_merge_select_pr_title origin/main..HEAD)"
if [[ "$got" == "EFFECTIVE-358: design-pass spec checker + worked example spec" ]]; then
    ok "case 1: skips leading wire-unwired-tests commit and picks real feature title"
else
    bad "case 1: expected feature title, got: $got"
fi

# Case 2: real feature commit FIRST, wire-unwired-tests commit SECOND (review-organ repair order)
init_fixture "$TMP/case2"
printf 'f\n' > "$TMP/case2/f.txt"
git -C "$TMP/case2" add f.txt
git -C "$TMP/case2" commit -q -m "CREDIBLE-081: fleet-wire leaderboard consumer acks"
printf 'w\n' > "$TMP/case2/w.txt"
git -C "$TMP/case2" add w.txt
git -C "$TMP/case2" commit -q -m "CREDIBLE-081: wire 1 unwired scripts/ci test(s) (census shrink-only fixer)"
got="$(cd "$TMP/case2" && bot_merge_select_pr_title origin/main..HEAD)"
if [[ "$got" == "CREDIBLE-081: fleet-wire leaderboard consumer acks" ]]; then
    ok "case 2: keeps feature title even when wire-unwired-tests commit trails at HEAD"
else
    bad "case 2: expected feature title, got: $got"
fi

# Case 3: wire-only PR falls back cleanly to the wire commit subject (never empty)
init_fixture "$TMP/case3"
printf 'w\n' > "$TMP/case3/w.txt"
git -C "$TMP/case3" add w.txt
git -C "$TMP/case3" commit -q -m "ZERO-WASTE-164: wire 1 unwired scripts/ci test(s) (census shrink-only fixer)"
got="$(cd "$TMP/case3" && bot_merge_select_pr_title origin/main..HEAD)"
if [[ "$got" == "ZERO-WASTE-164: wire 1 unwired scripts/ci test(s) (census shrink-only fixer)" ]]; then
    ok "case 3: wire-only PR falls back cleanly to its commit subject"
else
    bad "case 3: expected fallback wire subject, got: $got"
fi

# Case 4: skips auto: bot-merge pre-rebase and chore(capabilities): regenerate
init_fixture "$TMP/case4"
printf 'r\n' > "$TMP/case4/r.txt"
git -C "$TMP/case4" add r.txt
git -C "$TMP/case4" commit -q -m "auto: bot-merge pre-rebase staging"
printf 'c\n' > "$TMP/case4/c.txt"
git -C "$TMP/case4" add c.txt
git -C "$TMP/case4" commit -q -m "chore(capabilities): regenerate CAPABILITIES_REGISTRY.json"
printf 'f\n' > "$TMP/case4/f.txt"
git -C "$TMP/case4" add f.txt
git -C "$TMP/case4" commit -q -m "feat(harness): add agy 1.5 dispatch backend"
got="$(cd "$TMP/case4" && bot_merge_select_pr_title origin/main..HEAD)"
if [[ "$got" == "feat(harness): add agy 1.5 dispatch backend" ]]; then
    ok "case 4: skips pre-rebase and capabilities regen commits to select feature title"
else
    bad "case 4: expected feature title, got: $got"
fi

echo "test-bot-merge-pr-title-selection: pass=$PASS fail=$FAIL"
[[ "$FAIL" -eq 0 ]]
