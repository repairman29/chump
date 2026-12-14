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
    if [[ "${3:-}" == "--jq" && "${4:-}" == ".login" ]]; then
        # Apply jq filter: extract .login
        echo 'review-organ'
    else
        # Return full JSON
        echo '{"login":"review-organ"}'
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


# Fixture with 11 PRs (using valid hex head SHAs):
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
 {"number":11,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T01:30:00Z","headRefOid":"eeaabbccdd55"}]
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

# Dry-run should list only PRs that pass initial filters (not review_hold_allows check yet).
# PRs 1, 6, 7, 8, 9 should be listed (old enough >30min, CLEAN, MERGEABLE, review-held only, no protected labels)
# but NOT 2,3,4 (have protected labels), NOT 5 (too young: 10 min < 30 min), NOT 10 (DIRTY), NOT 11 (exactly 30 min, boundary: > not >=)
out="$(bash "$T/pr-hygiene-unhold.sh" 2>&1)"
[[ -z "$(cat "$T/edits")" ]] || { echo "FAIL: dry-run edited"; exit 1; }

# Dry-run should list PR 1, 6, 7, 8, 9 (all >30 min old, CLEAN/MERGEABLE, no protected labels)
grep -q "PR #1:" <<<"$out" || { echo "FAIL: PR1 not in dry-run"; exit 1; }
grep -q "PR #6:" <<<"$out" || { echo "FAIL: PR6 not in dry-run"; exit 1; }
grep -q "PR #7:" <<<"$out" || { echo "FAIL: PR7 not in dry-run (security test fixture)"; exit 1; }
grep -q "PR #8:" <<<"$out" || { echo "FAIL: PR8 not in dry-run (head-prefix test)"; exit 1; }
grep -q "PR #9:" <<<"$out" || { echo "FAIL: PR9 not in dry-run (blockers test)"; exit 1; }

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

# Apply and verify only PR #6 gets unheld.
# PRs 1, 7, 8, 9 are listed and should be blocked by review_hold_allows for different reasons:
# - PR #1: no APPROVE comment at all
# - PR #7: APPROVE from untrusted (non-organ) author (security mutant BLOCKER)
# - PR #8: APPROVE for wrong head (head-prefix check mutant BLOCKER)
# - PR #9: APPROVE with non-empty blockers (blockers downgrade mutant BLOCKER)
# PR #11 is NOT listed (filtered by age boundary: exactly 30 min, need > not >=)
: > "$T/edits"
bash "$T/pr-hygiene-unhold.sh" --apply >/dev/null 2>&1
edits="$(cat "$T/edits")"

# Should have exactly 1 edit: PR #6's review-held label removed.
edit_count="$(grep -c 'label:review-held' <<<"$edits" || true)"
[[ "$edit_count" -eq 1 ]] || { echo "FAIL: expected 1 --remove-label edit, got $edit_count edits: $edits"; exit 1; }

# Verify it's pr:6 label:review-held (not pr:1, 7, 8, 9).
grep -q "pr:6 label:review-held" <<<"$edits" || {
    echo "FAIL: expected 'pr:6 label:review-held', got '$edits'"
    exit 1
}

# Ensure no other PRs were edited - these should be blocked by review_hold_allows.
grep -q "pr:1 " <<<"$edits" && { echo "FAIL: PR #1 should not be edited (no approve comment)"; exit 1; }
grep -q "pr:7 " <<<"$edits" && { echo "FAIL: PR #7 should not be edited (untrusted author - BLOCKER mutant)"; exit 1; }
grep -q "pr:8 " <<<"$edits" && { echo "FAIL: PR #8 should not be edited (wrong head - BLOCKER mutant)"; exit 1; }
grep -q "pr:9 " <<<"$edits" && { echo "FAIL: PR #9 should not be edited (has blockers - BLOCKER mutant)"; exit 1; }
grep -q "pr:11 " <<<"$edits" && { echo "FAIL: PR #11 should not be edited (age boundary filter)"; exit 1; }

# Verify ambient event was emitted for PR #6 only.
grep -q '"kind":"pr_hygiene_unheld","pr":6' "$T/amb.jsonl" || {
    echo "FAIL: no ambient event for PR #6"
    exit 1
}
grep -q '"kind":"pr_hygiene_unheld","pr":1' "$T/amb.jsonl" && {
    echo "FAIL: unexpected ambient event for PR #1"
    exit 1
}

echo "PASS: test-infra-9728-pr-hygiene-unhold"
