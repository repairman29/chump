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

broken_gate skip 's/^MERGE_BASE=.*/MERGE_BASE="$(true \\/'
expect_rc 1 "a gate that skips is not a pass" --gate "$TMP/skip/gate.sh" --only pr-6440

head -3 "$CORPUS" >"$TMP/thin.jsonl"
expect_rc 2 "refuses a thinned corpus" --corpus "$TMP/thin.jsonl"

{ cat "$CORPUS"; echo '{not json'; } >"$TMP/bad.jsonl"
expect_rc 2 "refuses a malformed corpus" --corpus "$TMP/bad.jsonl"

if [[ "$FAILS" -ne 0 ]]; then
    echo "merged-pr-replay: $FAILS check(s) failed"
    exit 1
fi
echo "merged-pr-replay: all checks passed"
