#!/usr/bin/env bash
# test-merged-pr-replay.sh - gate check-pr-scope.sh on historical merged PRs.
#
# 1. The live gate must give every corpus row its expected verdict.
# 2. The replay itself must bite: a gate with one rule broken, and a gate that
#    skips, must both be reported as drift; a thinned or malformed corpus must
#    be refused. Hermetic: no network, no cargo, no writes to this checkout.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPLAY="$ROOT/scripts/eval/merged-pr-replay.py"
CORPUS="$ROOT/scripts/ci/fixtures/merged-pr-replay.jsonl"
GATE="$ROOT/scripts/ci/check-pr-scope.sh"
TITLE_GATE="$ROOT/scripts/ci/test-pr-title-gap-id.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILS=0

# expect_rc <want> <description> <replay args...>
expect_rc() {
    local want="$1" desc="$2" rc=0
    shift 2
    python3 "$REPLAY" "$@" >"$TMP/out" 2>&1 || rc=$?
    if [[ "$rc" -eq "$want" ]]; then
        echo "PASS: $desc"
    else
        echo "FAIL: $desc (exit $rc, want $want)"
        cat "$TMP/out"
        FAILS=$((FAILS + 1))
    fi
}

# broken_gate <name> <sed expression>: copy the gate with one fault injected.
broken_gate() {
    mkdir -p "$TMP/$1"
    cp -R "$ROOT/scripts/ci/lib" "$TMP/$1/lib"
    sed -E "$2" "$GATE" >"$TMP/$1/gate.sh"
    if cmp -s "$GATE" "$TMP/$1/gate.sh"; then
        echo "FAIL: fault '$1' no longer applies to check-pr-scope.sh; update its sed"
        FAILS=$((FAILS + 1))
    fi
}

expect_rc 0 "live gate matches every corpus row"
tail -1 "$TMP/out"

broken_gate rule-a 's/\$\{#src_touched\[@\]\} -gt 0/0 -gt 0/'
expect_rc 1 "catches Rule A no longer firing" --gate "$TMP/rule-a/gate.sh" --only pr-1049

broken_gate rule-b 's/\$\{#silent_reverts\[@\]\} -gt 0/0 -gt 0/'
expect_rc 1 "catches Rule B no longer firing" --gate "$TMP/rule-b/gate.sh" --only pr-2939-silent

broken_gate rule-c 's/\$\{#_gap_ids_in_title\[@\]\}" -ge 2/${#_gap_ids_in_title[@]}" -ge 99/'
expect_rc 1 "catches Rule C no longer firing" --gate "$TMP/rule-c/gate.sh" --only pr-1469

broken_gate overblock 's/\$\{#_gap_ids_in_title\[@\]\}" -ge 2/${#_gap_ids_in_title[@]}" -ge 1/'
expect_rc 1 "catches Rule C blocking a single-gap PR" --gate "$TMP/overblock/gate.sh" --only pr-6327

broken_gate mission-tag 's/\[A-Z\]\{3,\}-\[0-9\]\+/[A-Z]+-[0-9]+/'
expect_rc 1 "catches Rule C counting a mission tag as a gap" --gate "$TMP/mission-tag/gate.sh" --only pr-6446

broken_gate reference 's/^_ref_cue=.*/_ref_cue=NEVER/'
expect_rc 1 "catches Rule C counting a cross-reference" --gate "$TMP/reference/gate.sh" --only pr-3122

broken_gate evasion 's/grep -qxF "docs.gaps.*"/false/'
expect_rc 1 "catches a reference phrase hiding a real bundle" --gate "$TMP/evasion/gate.sh" --only pr-3122-both-yaml

broken_gate non-gap-tokens 's/UTF\|SHA\|AES/NONEXISTENT_STD/g; s/OPUS\|SONNET\|HAIKU/NONEXISTENT_MODEL/g'
expect_rc 1 "catches Rule C counting model/standard tokens as gap IDs" --gate "$TMP/non-gap-tokens/gate.sh" --only pr-6439-with-gap pr-6459-standards

broken_gate skip 's/^MERGE_BASE=.*/MERGE_BASE="$(true \\/'
expect_rc 1 "a gate that skips is not a pass" --gate "$TMP/skip/gate.sh" --only pr-6440

# broken_title_gate <name> <sed expression>: copy test-pr-title-gap-id.sh with one fault injected.
broken_title_gate() {
    mkdir -p "$TMP/$1"
    sed -E "$2" "$TITLE_GATE" >"$TMP/$1/title-gate.sh"
    if cmp -s "$TITLE_GATE" "$TMP/$1/title-gate.sh"; then
        echo "FAIL: fault '$1' no longer applies to test-pr-title-gap-id.sh; update its sed"
        FAILS=$((FAILS + 1))
    fi
}

broken_title_gate title-trailing 's/conventional commit with trailing Single-Hopper mission ID/DISABLED/; s/\\\[m-\[0-9a-zA-Z_-\]\{6,20\}\\\]\$/NEVER_MATCH_TRAILING/'
expect_rc 1 "catches PR title gate blocking trailing mission ID" --title-gate "$TMP/title-trailing/title-gate.sh" --only pr-6458-opened

broken_title_gate title-leading 's/leading Single-Hopper mission ID prefix/DISABLED/; s/\^\\\[m-\[0-9a-zA-Z_-\]\{6,20\}\\\]/^NEVER_MATCH_LEADING/'
expect_rc 1 "catches PR title gate blocking leading mission ID" --title-gate "$TMP/title-leading/title-gate.sh" --only pr-6464

broken_title_gate title-census 's/\^census: \[0-9\]\{4\}-\[0-9\]\{2\}-\[0-9\]\{2\}/^NEVER_CENSUS/'
expect_rc 1 "catches PR title gate blocking nightly census bot PR" --title-gate "$TMP/title-census/title-gate.sh" --only pr-6463

broken_title_gate title-no-id 's/lacks a leading or conventional-commit gap ID.*/VALID: mutated/; s/^    return 1$/    return 0/'
expect_rc 1 "catches PR title gate accepting a title with no ID" --title-gate "$TMP/title-no-id/title-gate.sh" --only pr-6464-no-id pr-6465-branch-title

broken_title_gate title-skip 's/printf '\''PASS: %s\\n'\'' "\$live_msg"/:/'
expect_rc 1 "a title gate that exits 0 without PASS is not a pass" --title-gate "$TMP/title-skip/title-gate.sh" --only pr-6466

# broken_push_gate <name> <sed expression>: the same for check-push-title.sh, which
# finds the title gate beside itself.
PUSH_GATE="$ROOT/scripts/ci/check-push-title.sh"
broken_push_gate() {
    mkdir -p "$TMP/$1"
    cp "$TITLE_GATE" "$TMP/$1/"
    sed -E "$2" "$PUSH_GATE" >"$TMP/$1/push-gate.sh"
    if cmp -s "$PUSH_GATE" "$TMP/$1/push-gate.sh"; then
        echo "FAIL: fault '$1' no longer applies to check-push-title.sh; update its sed"
        FAILS=$((FAILS + 1))
    fi
}

broken_push_gate push-claim 's/\^chump\/.*passed/^chump\/ ]] \&\& passed/'
expect_rc 1 "catches the push gate exempting every chump/ branch" --push-gate "$TMP/push-claim/push-gate.sh" --only pr-6372-opened

broken_push_gate push-mission 's/\^prime\/m-/^NEVER/'
expect_rc 1 "catches the push gate blocking a mission branch" --push-gate "$TMP/push-mission/push-gate.sh" --only pr-6459

broken_push_gate push-silent 's/^exit 1$/exit 0/'
expect_rc 1 "a push gate that refuses but exits 0 is not a pass" --push-gate "$TMP/push-silent/push-gate.sh" --only pr-6437-opened

# Detached-HEAD CI regression checks (m-fe9f8060):
# 1. Rule C intentional-bundle label lookup must pass explicit PR_NUMBER + GITHUB_REPOSITORY
#    (bare `gh pr view --json labels` fails on Actions detached merge ref).
# 2. Rule B body-mention match must survive a >64KB PR body with the mention at the top
#    (echo "$PR_BODY_FOR_B" | grep -q fails with SIGPIPE under set -o pipefail).
check_ci_edge_cases() {
    local r="$TMP/ci-edge-repo" bin="$TMP/ci-edge-bin"
    mkdir -p "$r" "$bin"
    git -C "$r" init -q -b main
    git -C "$r" config user.email t@t && git -C "$r" config user.name t
    echo "base" > "$r/recent.txt"
    git -C "$r" add . && git -C "$r" commit -q -m "base"
    git -C "$r" update-ref refs/remotes/origin/main HEAD
    git -C "$r" checkout -q -b pr
    rm "$r/recent.txt"
    git -C "$r" add -A && git -C "$r" commit -q -m "remove recent.txt"

    # Stub gh: bare `gh pr view` exits 1 (Actions detached HEAD), numbered `gh pr view 42` succeeds.
    cat > "$bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1" == "pr" && "$2" == "view" ]]; then
    shift 2
    [[ "${1:-}" != --* && -n "${1:-}" ]] || exit 1
    case "$*" in
        *"--json labels"*) echo "intentional-bundle" ;;
        *"--json body"*)   cat "$LONG_BODY_FILE" ;;
        *) exit 1 ;;
    esac
    exit 0
fi
exit 1
GH
    chmod +x "$bin/gh"

    # Long (>400KB) PR body mentioning recent.txt on line 1.
    python3 -c 'print("Deletes recent.txt intentionally.\n" + ("filler line\n" * 40000))' > "$TMP/long-body.txt"

    local out rc=0
    out="$(cd "$r" && env -u GITHUB_EVENT_PATH PATH="$bin:$PATH" \
        LONG_BODY_FILE="$TMP/long-body.txt" \
        PR_NUMBER=42 GITHUB_REPOSITORY="repairman29/chump" \
        PR_TITLE="feat(INFRA-1,INFRA-2): bundle with label and long body" \
        CHUMP_AMBIENT_LOG="$TMP/amb.jsonl" \
        bash "$GATE" --base main 2>&1)" || rc=$?
    if [[ "$rc" -eq 0 ]] && grep -q "intentional-bundle label present" <<< "$out" \
       && grep -q "Rule B: no silent reverts" <<< "$out"; then
        echo "PASS: detached-HEAD Rule C label lookup and >64KB Rule B body mention"
    else
        echo "FAIL: detached-HEAD Rule C label / long-body Rule B failed (rc=$rc)"
        echo "$out"
        FAILS=$((FAILS + 1))
    fi
}
check_ci_edge_cases

head -3 "$CORPUS" >"$TMP/thin.jsonl"
expect_rc 2 "refuses a thinned corpus" --corpus "$TMP/thin.jsonl"

{ cat "$CORPUS"; echo '{not json'; } >"$TMP/bad.jsonl"
expect_rc 2 "refuses a malformed corpus" --corpus "$TMP/bad.jsonl"

if [[ "$FAILS" -ne 0 ]]; then
    echo "merged-pr-replay: $FAILS check(s) failed"
    exit 1
fi
echo "merged-pr-replay: all checks passed"
