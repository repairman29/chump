#!/usr/bin/env bash
# INFRA-9728: pr-hygiene-unhold.sh removes review-held only from stale CLEAN
# MERGEABLE undecided PRs with current-head APPROVE; protected/young/dirty/unreviewed PRs are untouched.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/lib"

# Mock gh pr list, gh pr edit, gh pr view, and gh api calls
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1" == "pr" && "$2" == "list" ]]; then
    cat "$GH_FIXTURE"
    exit 0
fi
if [[ "$1" == "pr" && "$2" == "edit" ]]; then
    # Record the PR number and which label was removed
    # Format: "pr:<number> label:<label-removed>"
    pr="$3"
    if [[ "$4" == "--remove-label" ]]; then
        echo "pr:$pr label:$5" >> "$GH_EDITS"
    elif [[ "$4" == "--add-label" ]]; then
        echo "pr:$pr added:$5" >> "$GH_EDITS"  # Mutant survivor: --add-label instead of --remove-label
    fi
    exit 0
fi
if [[ "$1" == "pr" && "$2" == "view" ]]; then
    pr="$3"
    if [[ "$pr" == "6" ]]; then
        # PR #6: has organ APPROVE for this head (should PASS)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: 1234567890ab\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "1" ]]; then
        # PR #1: unreviewed (no comments)
        cat <<'JSON'
{"comments":[],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "5" ]]; then
        # PR #5: has APPROVE for wrong head (should NOT be unheld)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: oldhead00abc\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T01:40:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "7" ]]; then
        # PR #7: has APPROVE from UNTRUSTED author (security test - must NOT unhold)
        cat <<'JSON'
{"comments":[{"author":{"login":"untrusted-user"},"body":"head: aabbccddee11\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "8" ]]; then
        # PR #8: has APPROVE for wrong head (head-prefix check - must NOT unhold)
        # PR head is 1111111111ff, but comment says 2222222222ff (different head, same length)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: 2222222222ff\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "9" ]]; then
        # PR #9: has APPROVE with blockers (must NOT unhold)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: ccddeeaabb33\nVERDICT: APPROVE\nblockers: missing-test-coverage","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "10" ]]; then
        # PR #10: DIRTY state with APPROVE (should NOT unhold - filtered in list step)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: ddeeaabbcc44\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "11" ]]; then
        # PR #11: age exactly 30 min (boundary test - must NOT unhold with > check)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: eeaabbccdd55\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "12" ]]; then
        # PR #12: CONFLICTING (not MERGEABLE) with APPROVE (mergeable!=MERGEABLE gate BLOCKER)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: aa11223344bb\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "13" ]]; then
        # PR #13: has reviewDecision=CHANGES_REQUESTED with APPROVE (reviewDecision gate BLOCKER)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: bb22334455cc\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "14" ]]; then
        # PR #14: has APPROVE with unknown organ login (empty-login gate BLOCKER)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: cc33445566dd\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "15" ]]; then
        # PR #15: Duplicate PR case - held by dup-detector (no protected label)
        # Has a [dup-pr-detector] hold comment, so should NOT be unheld even with a stale APPROVE
        # This tests that we don't unhold a PR held by duplicate-pr-detector
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: dd44556677ee\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-13T23:00:00Z"},{"author":{"login":"chump-bot"},"body":"[dup-pr-detector] Holding duplicate PR #15 (review-held): gap X already has earlier open PR #1 (INFRA-8640).","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "16" ]]; then
        # PR #16: has organ CHANGES REQUIRED verdict for current head (mutant 12 BLOCKER)
        # Must NOT unhold when verdict is CHANGES REQUIRED
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: ff55667788aa\nVERDICT: CHANGES REQUIRED\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "17" ]]; then
        # PR #17: has TWO comments from organ: older APPROVE, newer CHANGES REQUIRED
        # Latest-comment-wins logic means newer verdict takes precedence (mutant 9 BLOCKER)
        # Must NOT unhold because latest comment is CHANGES REQUIRED
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: aa66778899bb\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:00:00Z"},{"author":{"login":"review-organ"},"body":"head: aa66778899bb\nVERDICT: CHANGES REQUIRED\nblockers: found issues","createdAt":"2026-12-14T01:00:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "18" ]]; then
        # PR #18: has one comment with two DISAGREEING VERDICT blocks (mutant 10 BLOCKER)
        # When verdicts disagree, treat whole comment as CHANGES_REQUIRED
        # Must NOT unhold when verdicts disagree
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: bb77889900cc\nVERDICT: APPROVE\nblockers: none\nAfter review, found issues.\nVERDICT: CHANGES REQUIRED","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "19" ]]; then
        # PR #19: has APPROVE but comment author is empty/ghost (empty-login mutant BLOCKER)
        # When author login is empty, trusted author check should still block unheld
        # Demonstrates that "not trusted or" condition is necessary (mutant survival test)
        cat <<'JSON'
{"comments":[{"author":{"login":""},"body":"head: cc88990011dd\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "20" ]]; then
        # PR #20: has one comment with two DISAGREEING VERDICT blocks (mutant 13 BLOCKER)
        # CHANGES REQUIRED comes FIRST, APPROVE comes LAST (opposite order from PR #18)
        # When verdicts disagree, treat whole comment as CHANGES REQUIRED
        # Must NOT unhold when verdicts disagree
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: cc99aabb1122\nVERDICT: CHANGES REQUIRED\nblockers: none\nAfter more review, all clear.\nVERDICT: APPROVE","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    else
        # PRs 2-4: have protected labels (not checked for APPROVE)
        cat <<'JSON'
{"comments":[],"labels":[{"name":"review-held"}]}
JSON
    fi
    exit 0
fi
if [[ "$1" == "api" && "$2" == "user" ]]; then
    # Mock gh api user response with --jq flag support
    # Test case: return empty login to test empty-organ-login gate (empty-login-trusts-all mutant BLOCKER)
    if [[ "${CHUMP_TEST_EMPTY_ORGAN_LOGIN:-0}" == "1" ]]; then
        if [[ "${3:-}" == "--jq" && "${4:-}" == ".login" ]]; then
            echo ""  # Empty login — this should cause HELD behavior
        else
            echo '{"login":""}'
        fi
    else
        if [[ "${3:-}" == "--jq" && "${4:-}" == ".login" ]]; then
            # Apply jq filter: extract .login
            echo 'review-organ'
        else
            # Return full JSON
            echo '{"login":"review-organ"}'
        fi
    fi
    exit 0
fi
exit 1
GH
chmod +x "$T/bin/gh"

# Now use the real review-hold.sh
cat > "$T/lib/review-hold-wrapper.sh" <<'WRAPPER'
# Source the real review-hold.sh
_review_hold_lib_dir="$ROOT/scripts/coord/lib"
# shellcheck source=/dev/null
source "$_review_hold_lib_dir/review-hold.sh"
WRAPPER


# Fixture with 20 PRs (using valid hex head SHAs):
# 1: stale CLEAN MERGEABLE review-held, unreviewed → should NOT unhold (no APPROVE)
# 2: stale CLEAN MERGEABLE review-held + needs-human (protected label) → should NOT unhold
# 3: stale CLEAN MERGEABLE review-held + no-auto-merge (protected label) → should NOT unhold
# 4: stale CLEAN MERGEABLE review-held + review-needs-mutants (protected label) → should NOT unhold
# 5: young (10 min old) CLEAN MERGEABLE review-held → should NOT unhold (age boundary: > 30 not >=)
# 6: stale CLEAN MERGEABLE review-held, has APPROVE from organ → should unhold
# 7: stale CLEAN MERGEABLE review-held, has APPROVE from untrusted author → should NOT unhold (security: author-trust)
# 8: stale CLEAN MERGEABLE review-held, has APPROVE for wrong head → should NOT unhold (head-prefix check)
# 9: stale CLEAN MERGEABLE review-held, has APPROVE with blockers → should NOT unhold (blockers downgrade)
# 10: stale DIRTY review-held, has APPROVE → should NOT unhold (CLEAN check)
# 11: stale CLEAN review-held, age exactly 30 min, has APPROVE → should NOT unhold (age > 30 not >=)
# 12: stale CLEAN CONFLICTING review-held, has APPROVE → should NOT unhold (mergeable!=MERGEABLE gate BLOCKER)
# 13: stale CLEAN MERGEABLE review-held with CHANGES_REQUESTED decision, has APPROVE → should NOT unhold (reviewDecision gate BLOCKER)
# 14: stale CLEAN MERGEABLE review-held, has APPROVE, but organ login unknown → should NOT unhold (empty-login gate BLOCKER)
# 15: Duplicate PR case: stale CLEAN MERGEABLE review-held (held by dup-detector), has stale APPROVE → should NOT unhold (dup-detector hold)
# 16: stale CLEAN MERGEABLE review-held, has organ CHANGES REQUIRED verdict → should NOT unhold (mutant 12 BLOCKER)
# 17: stale CLEAN MERGEABLE review-held, has two organ comments: older APPROVE, newer CHANGES REQUIRED → should NOT unhold (mutant 9 BLOCKER)
# 18: stale CLEAN MERGEABLE review-held, has one comment with disagreeing verdicts (APPROVE then CHANGES REQUIRED) → should NOT unhold (mutant 10 BLOCKER)
# 19: stale CLEAN MERGEABLE review-held, has APPROVE but comment author is empty → should NOT unhold (empty-author mutant BLOCKER)
# 20: stale CLEAN MERGEABLE review-held, has one comment with disagreeing verdicts (CHANGES REQUIRED then APPROVE) → should NOT unhold (mutant 13 BLOCKER)
L='[{"name":"review-held"}]'
cat > "$T/fx.json" <<JSON
[{"number":1,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"abc123def456"},
 {"number":2,"labels":[{"name":"review-held"},{"name":"needs-human"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"def456789abc"},
 {"number":3,"labels":[{"name":"review-held"},{"name":"no-auto-merge"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"edcba987654"},
 {"number":4,"labels":[{"name":"review-held"},{"name":"review-needs-mutants"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"fedcba98765"},
 {"number":5,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T01:50:00Z","headRefOid":"aabbccddee00"},
 {"number":6,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"1234567890ab"},
 {"number":7,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"aabbccddee11"},
 {"number":8,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"1111111111ff"},
 {"number":9,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"ccddeeaabb33"},
 {"number":10,"labels":$L,"mergeStateStatus":"DIRTY","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"ddeeaabbcc44"},
 {"number":11,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T01:30:00Z","headRefOid":"eeaabbccdd55"},
 {"number":12,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"CONFLICTING","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"aa11223344bb"},
 {"number":13,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"CHANGES_REQUESTED","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"bb22334455cc"},
 {"number":14,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"cc33445566dd"},
 {"number":15,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"dd44556677ee"},
 {"number":16,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"ff55667788aa"},
 {"number":17,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"aa66778899bb"},
 {"number":18,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"bb77889900cc"},
 {"number":19,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"cc88990011dd"},
 {"number":20,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"cc99aabb1122"}]
JSON

export PATH="$T/bin:$PATH"
export GH_FIXTURE="$T/fx.json"
export GH_EDITS="$T/edits"
export CHUMP_AMBIENT_LOG="$T/amb.jsonl"
export CHUMP_UNHOLD_NOW_EPOCH="$(date -u -d 2026-12-14T02:00:00Z +%s)"
export ROOT
# The organ login that review_hold_allows trusts for APPROVE comments
export CHUMP_TEST_ORGAN_LOGIN="review-organ"

# Create a modified copy of pr-hygiene-unhold.sh that sources our wrapper
sed "s|source \"\$(cd.*lib/review-hold.sh|source \"$T/lib/review-hold-wrapper.sh|" \
    "$ROOT/scripts/coord/pr-hygiene-unhold.sh" > "$T/pr-hygiene-unhold.sh"
chmod +x "$T/pr-hygiene-unhold.sh"

: > "$T/edits"

# TEST 1: Normal flow with known organ login
# Dry-run should list only PRs that pass initial filters (not review_hold_allows check yet).
# PRs 1, 6, 7, 8, 9, 14, 15, 16, 17, 18, 19 should be listed (old enough >30min, CLEAN, MERGEABLE, review-held only, no protected labels)
# but NOT 2,3,4 (have protected labels), NOT 5 (too young: 10 min < 30 min), NOT 10 (DIRTY),
# NOT 11 (exactly 30 min, boundary: > not >=), NOT 12 (CONFLICTING not MERGEABLE - mergeable gate BLOCKER),
# NOT 13 (reviewDecision != empty - reviewDecision gate BLOCKER)
out="$(bash "$T/pr-hygiene-unhold.sh" 2>&1)"
[[ -z "$(cat "$T/edits")" ]] || { echo "FAIL: dry-run edited"; exit 1; }

# Dry-run should list PR 1, 6, 7, 8, 9, 14, 15, 16, 17, 18, 19 (all >30 min old, CLEAN/MERGEABLE, no protected labels, empty reviewDecision)
grep -q "PR #1:" <<<"$out" || { echo "FAIL: PR1 not in dry-run"; exit 1; }
grep -q "PR #6:" <<<"$out" || { echo "FAIL: PR6 not in dry-run"; exit 1; }
grep -q "PR #7:" <<<"$out" || { echo "FAIL: PR7 not in dry-run (security test fixture)"; exit 1; }
grep -q "PR #8:" <<<"$out" || { echo "FAIL: PR8 not in dry-run (head-prefix test)"; exit 1; }
grep -q "PR #9:" <<<"$out" || { echo "FAIL: PR9 not in dry-run (blockers test)"; exit 1; }
grep -q "PR #14:" <<<"$out" || { echo "FAIL: PR14 not in dry-run (empty-login gate test)"; exit 1; }
grep -q "PR #15:" <<<"$out" || { echo "FAIL: PR15 not in dry-run (duplicate-detector scenario)"; exit 1; }
grep -q "PR #16:" <<<"$out" || { echo "FAIL: PR16 not in dry-run (mutant 8 BLOCKER: CHANGES_REQUIRED verdict)"; exit 1; }
grep -q "PR #17:" <<<"$out" || { echo "FAIL: PR17 not in dry-run (mutant 9 BLOCKER: latest-comment-wins)"; exit 1; }
grep -q "PR #18:" <<<"$out" || { echo "FAIL: PR18 not in dry-run (mutant 10 BLOCKER: disagreeing verdicts)"; exit 1; }
grep -q "PR #19:" <<<"$out" || { echo "FAIL: PR19 not in dry-run (empty-author mutant BLOCKER)"; exit 1; }
grep -q "PR #20:" <<<"$out" || { echo "FAIL: PR20 not in dry-run (mutant 13 BLOCKER: disagreeing verdicts CHANGES-then-APPROVE)"; exit 1; }

# Should NOT list PR 2, 3, 4 (have protected labels).
grep -q "PR #2:" <<<"$out" && { echo "FAIL: PR2 (needs-human) should not be listed"; exit 1; }
grep -q "PR #3:" <<<"$out" && { echo "FAIL: PR3 (no-auto-merge) should not be listed"; exit 1; }
grep -q "PR #4:" <<<"$out" && { echo "FAIL: PR4 (review-needs-mutants) should not be listed"; exit 1; }
# Should NOT list PR 5 (too young: 10 min < 30 min).
grep -q "PR #5:" <<<"$out" && { echo "FAIL: PR5 (too young, age boundary) should not be listed"; exit 1; }
# Should NOT list PR 10 (DIRTY, not CLEAN)
grep -q "PR #10:" <<<"$out" && { echo "FAIL: PR10 (DIRTY) should not be listed"; exit 1; }
# Should NOT list PR 11 (exactly 30 min old — boundary: > not >=)
grep -q "PR #11:" <<<"$out" && { echo "FAIL: PR11 (age boundary: exactly 30 min, should use >) should not be listed"; exit 1; }
# Should NOT list PR 12 (mergeable=CONFLICTING — mergeable gate BLOCKER mutant)
grep -q "PR #12:" <<<"$out" && { echo "FAIL: PR12 (CONFLICTING mergeable — gate mutation detector) should not be listed"; exit 1; }
# Should NOT list PR 13 (reviewDecision=CHANGES_REQUESTED — reviewDecision gate BLOCKER mutant)
grep -q "PR #13:" <<<"$out" && { echo "FAIL: PR13 (reviewDecision CHANGES_REQUESTED — gate mutation detector) should not be listed"; exit 1; }

# Apply and verify only PR #6 and #14 get unheld (NOT #15 due to dup-detector hold).
# PRs 1, 7, 8, 9, 15, 16, 17, 18, 19 are listed and should be blocked by review_hold_check_organ_approval for different reasons:
# - PR #1: no APPROVE comment at all
# - PR #7: APPROVE from untrusted (non-organ) author (security mutant BLOCKER)
# - PR #8: APPROVE for wrong head (head-prefix check mutant BLOCKER)
# - PR #9: APPROVE with non-empty blockers (blockers downgrade mutant BLOCKER)
# - PR #14: organ login known, has APPROVE — should unhold (normal case)
# - PR #15: held by [dup-pr-detector] — should NOT unhold (dup-detector hold BLOCKER)
# - PR #16: has VERDICT: CHANGES_REQUIRED (mutant 8 BLOCKER)
# - PR #17: has two comments: older APPROVE, newer CHANGES_REQUIRED (mutant 9 BLOCKER)
# - PR #18: has one comment with disagreeing verdicts (mutant 10 BLOCKER)
# - PR #19: has APPROVE but comment author is empty — should NOT unhold (empty-author mutant BLOCKER)
# PR #11 is NOT listed (filtered by age boundary: exactly 30 min, need > not >=)
# PR #12 and #13 are NOT listed (gate filters)
: > "$T/edits"
bash "$T/pr-hygiene-unhold.sh" --apply >/dev/null 2>&1
edits="$(cat "$T/edits")"

# Should have exactly 2 edits: PR #6, #14 (all with APPROVE from organ, no other blockers)
# PR #15 should NOT be edited (held by dup-detector)
# PR #19 should NOT be edited (empty-author)
edit_count="$(grep -c 'label:review-held' <<<"$edits" || true)"
[[ "$edit_count" -eq 2 ]] || { echo "FAIL: expected 2 --remove-label edits, got $edit_count edits: $edits"; exit 1; }

# Verify pr:6, pr:14 got unheld
grep -q "pr:6 label:review-held" <<<"$edits" || {
    echo "FAIL: expected 'pr:6 label:review-held' in $edits"
    exit 1
}
grep -q "pr:14 label:review-held" <<<"$edits" || {
    echo "FAIL: expected 'pr:14 label:review-held' in $edits"
    exit 1
}

# Ensure no other PRs were edited - these should be blocked by review_hold_check_organ_approval.
grep -q "pr:1 " <<<"$edits" && { echo "FAIL: PR #1 should not be edited (no approve comment)"; exit 1; }
grep -q "pr:7 " <<<"$edits" && { echo "FAIL: PR #7 should not be edited (untrusted author - BLOCKER mutant)"; exit 1; }
grep -q "pr:8 " <<<"$edits" && { echo "FAIL: PR #8 should not be edited (wrong head - BLOCKER mutant)"; exit 1; }
grep -q "pr:9 " <<<"$edits" && { echo "FAIL: PR #9 should not be edited (has blockers - BLOCKER mutant)"; exit 1; }
grep -q "pr:11 " <<<"$edits" && { echo "FAIL: PR #11 should not be edited (age boundary filter)"; exit 1; }
grep -q "pr:15 " <<<"$edits" && { echo "FAIL: PR #15 should not be edited (held by dup-detector - BLOCKER)"; exit 1; }
grep -q "pr:16 " <<<"$edits" && { echo "FAIL: PR #16 should not be edited (VERDICT: CHANGES_REQUIRED - mutant 8 BLOCKER)"; exit 1; }
grep -q "pr:17 " <<<"$edits" && { echo "FAIL: PR #17 should not be edited (latest comment wins CHANGES_REQUIRED - mutant 9 BLOCKER)"; exit 1; }
grep -q "pr:18 " <<<"$edits" && { echo "FAIL: PR #18 should not be edited (disagreeing verdicts APPROVE-then-CHANGES - mutant 10 BLOCKER)"; exit 1; }
grep -q "pr:19 " <<<"$edits" && { echo "FAIL: PR #19 should not be edited (empty-author - mutant BLOCKER)"; exit 1; }
grep -q "pr:20 " <<<"$edits" && { echo "FAIL: PR #20 should not be edited (disagreeing verdicts CHANGES-then-APPROVE - mutant 13 BLOCKER)"; exit 1; }

# Verify ambient events were emitted for PR #6, #14 only (NOT #15 due to dup-detector hold).
for pr in 6 14; do
    if grep -q "\"kind\":\"pr_hygiene_unheld\",\"pr\":$pr}" "$T/amb.jsonl"; then
        true
    else
        echo "FAIL: no ambient event for PR #$pr"
        echo "Ambient contents: $(cat "$T/amb.jsonl")"
        exit 1
    fi
done
for pr in 1 7 8 9 11 15 16 17 18 19 20; do
    if grep -q "\"kind\":\"pr_hygiene_unheld\",\"pr\":$pr}" "$T/amb.jsonl"; then
        echo "FAIL: unexpected ambient event for PR #$pr"
        echo "Ambient contents: $(cat "$T/amb.jsonl")"
        exit 1
    fi
done

# TEST 2: Empty organ login scenario (empty-login-trusts-all mutant BLOCKER)
# When organ login cannot be determined, PRs should NOT be unheld even if they have APPROVE
export CHUMP_TEST_EMPTY_ORGAN_LOGIN=1
: > "$T/edits"
: > "$T/amb.jsonl"

out2="$(bash "$T/pr-hygiene-unhold.sh" 2>&1)"
# Should still list PR 14 in dry-run because it passes Python filters
grep -q "PR #14:" <<<"$out2" || { echo "FAIL: PR14 not in dry-run (empty-login scenario)"; exit 1; }

# Apply with empty organ login
bash "$T/pr-hygiene-unhold.sh" --apply >/dev/null 2>&1
edits2="$(cat "$T/edits")"

# PR #14 should NOT be unheld when organ login is empty (fail closed)
edit_count2="$(grep -c 'label:review-held' <<<"$edits2" || true)"
[[ "$edit_count2" -eq 0 ]] || {
    echo "FAIL: expected 0 edits with empty organ login, got $edit_count2: $edits2 (empty-login-trusts-all BLOCKER test)"
    exit 1
}

grep -q "pr:14 " <<<"$edits2" && {
    echo "FAIL: PR #14 should not be edited when organ login is empty (empty-login BLOCKER mutant)"
    exit 1
}

# TEST 3: Large PR payload (>200KB) passes via stdin without ARG_MAX / "Argument list too long"
REVIEW_HOLD_LIB="$(cd "$(dirname "$0")/.." && pwd)/coord/lib/review-hold.sh"
if grep -q 'json\.loads(sys\.argv\[1\])' "$REVIEW_HOLD_LIB"; then
    echo "FAIL: review-hold.sh still passes PR JSON payload via sys.argv[1] (vulnerable to Argument list too long)"
    exit 1
fi
HUGE_PAYLOAD="$(python3 -c '
import json
pad = "x" * 220000
print(json.dumps({
    "labels": [],
    "comments": [
        {"body": pad, "author": {"login": "bot"}, "createdAt": "2026-12-15T00:00:00Z"},
        {"body": "head: abc1234\nVERDICT: APPROVE\nBlockers: none\n", "author": {"login": "organ-bot"}, "createdAt": "2026-12-15T01:00:00Z"}
    ]
}))
')"
(
    source "$REVIEW_HOLD_LIB"
    _review_hold_gh() { printf '%s' "$HUGE_PAYLOAD"; }
    review_hold_allows 6274 abc1234567890 "repairman29/chump" "test-armer" "organ-bot"
    review_hold_check_organ_approval 6274 abc1234567890 "repairman29/chump" "organ-bot"
) || {
    echo "FAIL: review-hold.sh failed on >200KB PR JSON payload"
    exit 1
}

echo "PASS: test-infra-9728-pr-hygiene-unhold (all mutants pinned)"
