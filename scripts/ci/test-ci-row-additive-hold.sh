#!/usr/bin/env bash
# scripts/ci/test-ci-row-additive-hold.sh — RESILIENT-2317 AC3.
#
# The review organ must not post a review-needs-mutants hold that nothing can
# clear. An ADDITIVE ci.yml row that only wires a scripts/ci test (ZERO-WASTE-164
# shape) is NOT a gate hold (model review instead); an edit to an existing gate
# step still IS; a Rust gate file still requires a mutant record; and every
# mechanical hold names its clearer.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

# Pull the two functions out of the organ (sourcing it would run a tick).
fn() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$ORGAN"; }
eval "$(fn ci_row_additive_only)"
eval "$(fn gate_files_touched)"
CI='.github/workflows/ci.yml'
source "$REPO_ROOT/scripts/coord/lib/ship-gate-files.sh"
REVIEW_GATE_FILE_GLOBS=("${CHUMP_SHIP_GATE_GLOBS[@]}")
REPO=""
DIFF_FILE="$(mktemp)"; FILES_FILE="$(mktemp)"
trap 'rm -f "$DIFF_FILE" "$FILES_FILE"' EXIT
GH() {
    case "$1 $2" in
        "pr diff") cat "$DIFF_FILE" ;;
        "pr view") cat "$FILES_FILE" ;;
    esac
}

mkdiff() { # $1 = body lines for the ci.yml hunk
    printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -10,3 +10,6 @@\n context\n%s\n' "$CI" "$CI" "$CI" "$CI" "$1" >"$DIFF_FILE"
}

# 1. additive test-wiring row → exempt
mkdiff "$(printf '+      - name: foo test (ZERO-WASTE-164)\n+        run: bash scripts/ci/test-foo.sh')"
ci_row_additive_only 1 && ok "additive wiring row recognised" || bad "additive row not recognised"
printf '%s\n' "$CI" >"$FILES_FILE"
if gate_files_touched 1 >/dev/null; then bad "additive ci.yml row still a gate hold"; else ok "additive ci.yml row routes to model review (not a gate)"; fi

# 2. edit of an existing step (removed line) → still a gate
mkdiff "$(printf -- '-        run: bash scripts/ci/test-foo.sh\n+        run: true')"
if ci_row_additive_only 1; then bad "edit of existing step treated as additive"; else ok "edit of existing step not additive"; fi
gate_files_touched 1 >/dev/null && ok "edit of existing ci.yml step still holds" || bad "edit of existing step escaped the hold"

# 3. added line that is not test wiring (e.g. continue-on-error) → still a gate
mkdiff "$(printf '+      - name: x\n+        continue-on-error: true\n+        run: bash scripts/ci/test-foo.sh')"
ci_row_additive_only 1 && bad "non-wiring added line slipped through" || ok "non-wiring added line still holds"


# 3b. review-organ blocker bypasses: substring test-*.sh comments, || true, stray run/body lines, zero-script step
mkdiff "$(printf '+        if: false  # scripts/ci/test-x.sh')"
ci_row_additive_only 1 && bad "if: false with test-script comment slipped through" || ok "if: false # test-x.sh rejected"

mkdiff "$(printf '+        continue-on-error: true # scripts/ci/test-x.sh')"
ci_row_additive_only 1 && bad "continue-on-error with test-script comment slipped through" || ok "continue-on-error # test-x.sh rejected"

mkdiff "$(printf '+          exit 0  # scripts/ci/test-x.sh')"
ci_row_additive_only 1 && bad "exit 0 # test-x.sh slipped through" || ok "exit 0 # test-x.sh rejected"

mkdiff "$(printf '+      - name: foo\n+        run: bash scripts/ci/test-x.sh || true')"
ci_row_additive_only 1 && bad "run with || true slipped through" || ok "run: bash test-x.sh || true rejected"

mkdiff "$(printf '+          bash scripts/ci/test-x.sh')"
ci_row_additive_only 1 && bad "stray deeply-indented test call without new run: | slipped through" || ok "stray body line without new run: | rejected"

mkdiff "$(printf '+      - name: empty step')"
ci_row_additive_only 1 && bad "step with zero script references slipped through" || ok "lone - name: with zero scripts rejected"

# 3c. positive case: newly added multi-line run: | wiring scripts/ci/test-*.sh
mkdiff "$(printf '+      - name: multi-line test (ZERO-WASTE-164)\n+        run: |\n+          # comment inside run block\n+          bash scripts/ci/test-foo.sh')"
ci_row_additive_only 1 && ok "additive multi-line run: | test row recognised" || bad "additive multi-line run: | row not recognised"

# 3d. negative case: newly added multi-line run: | containing exit 0 # test-x.sh
mkdiff "$(printf '+      - name: sneak\n+        run: |\n+          exit 0 # scripts/ci/test-foo.sh\n+          bash scripts/ci/test-foo.sh')"
ci_row_additive_only 1 && bad "exit 0 inside new run: | slipped through" || ok "exit 0 inside new run: | rejected"


# 3e. review-organ step-boundary blockers (Mutant A & B): trailing context indented deeper than added step
mkdiff_trailing() { # $1 = added lines, $2 = trailing context lines (already prefixed with space)
    printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -10,3 +10,6 @@\n      - name: prev\n%s\n%s\n' "$CI" "$CI" "$CI" "$CI" "$1" "$2" >"$DIFF_FILE"
}
# Mutant A: inserting a step between an existing gate step's run: and its env: steals env:
mkdiff_trailing "$(printf '+      - name: x\n+        run: bash scripts/ci/test-x.sh')" "$(printf '         env:\n           CHUMP_STRICT: "1"')"
ci_row_additive_only 1 && bad "Mutant A (step inserted before existing env:) slipped through" || ok "Mutant A (trailing env: at indent > step_ind) rejected"

# Mutant B: inserting a step mid-way through an existing run: | block folds remaining lines into new plain scalar
mkdiff_trailing "$(printf '+      - name: x\n+        run: bash scripts/ci/test-x.sh')" "$(printf '           bash scripts/ci/real-gate.sh')"
ci_row_additive_only 1 && bad "Mutant B (step inserted inside existing run: | block) slipped through" || ok "Mutant B (trailing run-block continuation at indent > step_ind) rejected"

# Positive step-boundary check: trailing context at indent <= step_ind (next sibling step) passes
mkdiff_trailing "$(printf '+      - name: x\n+        run: bash scripts/ci/test-x.sh')" "$(printf '       - name: next gate')"
ci_row_additive_only 1 && ok "step inserted cleanly on step boundary (trailing - name: at step_ind) passes" || bad "clean step boundary falsely rejected"

# Verify run: deeper than step_ind + 2 is rejected
mkdiff "$(printf '+      - name: x\n+          run: bash scripts/ci/test-x.sh')"
ci_row_additive_only 1 && bad "over-indented run: slipped through" || ok "over-indented run: (ind != step_ind + 2) rejected"

# 4. additive row but other gate file also touched → still a gate
mkdiff "$(printf '+      - name: foo\n+        run: bash scripts/ci/test-foo.sh')"
printf '%s\nscripts/coord/bot-merge.sh\n' "$CI" >"$FILES_FILE"
gate_files_touched 1 >/dev/null && ok "ci row + bot-merge.sh still holds" || bad "bot-merge.sh escaped"

# 5. Rust gate file still a gate
printf 'crates/chump-preflight/src/preflight.rs\n' >"$FILES_FILE"
gate_files_touched 1 >/dev/null && ok "Rust gate file still holds (needs mutant record)" || bad "Rust gate file escaped"

# 6. unreadable diff fails closed
: >"$DIFF_FILE"; printf '%s\n' "$CI" >"$FILES_FILE"
gate_files_touched 1 >/dev/null && ok "empty diff fails closed" || bad "empty diff did not fail closed"

# 7. hold names its clearer; fleet-doctor checks the clearer
grep -q 'clearer: \$clearer' "$ORGAN" && ok "mechanical hold names its clearer" || bad "hold lacks clearer"
grep -q '^check_mutants_organ_timer$' "$REPO_ROOT/scripts/coord/fleet-doctor-strict.sh" \
    && ok "fleet-doctor checks the mutants organ timer" || bad "fleet-doctor lacks mutants-organ check"

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
