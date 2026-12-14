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
        # PR #6: has organ APPROVE for this head
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: 1234567\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T00:30:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "1" ]]; then
        # PR #1: unreviewed (no comments)
        cat <<'JSON'
{"comments":[],"labels":[{"name":"review-held"}]}
JSON
    elif [[ "$pr" == "5" ]]; then
        # PR #5: has stale APPROVE (from before head changed)
        cat <<'JSON'
{"comments":[{"author":{"login":"review-organ"},"body":"head: abc\nVERDICT: APPROVE\nblockers: none","createdAt":"2026-12-14T01:40:00Z"}],"labels":[{"name":"review-held"}]}
JSON
    else
        # PRs 2-4: have review-needs-mutants or needs-human (not checked for APPROVE)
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


# Fixture with 6 PRs (using valid hex head SHAs):
# 1: stale CLEAN MERGEABLE review-held, unreviewed → should NOT unhold (no APPROVE)
# 2: stale CLEAN MERGEABLE review-held + needs-human (protected label) → should NOT unhold
# 3: stale CLEAN MERGEABLE review-held + no-auto-merge (protected label) → should NOT unhold
# 4: stale CLEAN MERGEABLE review-held + review-needs-mutants (protected label) → should NOT unhold
# 5: young (10 min old) CLEAN MERGEABLE review-held → should NOT unhold (age boundary: > 30 not >=)
# 6: stale CLEAN MERGEABLE review-held, has APPROVE → should unhold
L='[{"name":"review-held"}]'
cat > "$T/fx.json" <<JSON
[{"number":1,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"abc123def45"},
 {"number":2,"labels":[{"name":"review-held"},{"name":"needs-human"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"def456789abc"},
 {"number":3,"labels":[{"name":"review-held"},{"name":"no-auto-merge"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"ghi789012def"},
 {"number":4,"labels":[{"name":"review-held"},{"name":"review-needs-mutants"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"jkl012345ghi"},
 {"number":5,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T01:50:00Z","headRefOid":"mno345678jkl"},
 {"number":6,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z","headRefOid":"1234567890ab"}]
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

# Dry-run should list PRs 1 & 6 as candidates (before review_hold_allows check).
out="$(bash "$T/pr-hygiene-unhold.sh" 2>&1 | head -50)"
[[ -z "$(cat "$T/edits")" ]] || { echo "FAIL: dry-run edited"; exit 1; }
# Dry-run lists PRs 1 and 6 (old enough, CLEAN, MERGEABLE, review-held only).
grep -q "PR #1:" <<<"$out" || { echo "FAIL: PR1 not in dry-run"; exit 1; }
grep -q "PR #6:" <<<"$out" || { echo "FAIL: PR6 not in dry-run"; exit 1; }
# Should NOT list PR 2, 3, 4 (have protected labels).
grep -q "PR #2:" <<<"$out" && { echo "FAIL: PR2 (needs-human) should not be listed"; exit 1; }
grep -q "PR #3:" <<<"$out" && { echo "FAIL: PR3 (no-auto-merge) should not be listed"; exit 1; }
grep -q "PR #4:" <<<"$out" && { echo "FAIL: PR4 (review-needs-mutants) should not be listed"; exit 1; }
# Should NOT list PR 5 (too young: 10 min < 30 min).
grep -q "PR #5:" <<<"$out" && { echo "FAIL: PR5 (too young, age boundary) should not be listed"; exit 1; }

# Apply and verify only PR #6 gets unheld (review_hold_allows passes).
: > "$T/edits"
bash "$T/pr-hygiene-unhold.sh" --apply >/dev/null 2>&1
edits="$(cat "$T/edits")"

# Should have exactly 1 edit: PR #6's review-held label removed.
edit_count="$(echo "$edits" | wc -l)"
[[ "$edit_count" -eq 1 ]] || { echo "FAIL: expected 1 edit, got $edit_count"; exit 1; }

# Verify it's pr:6 label:review-held (not pr:1, and not an --add-label mutation).
grep -q "pr:6 label:review-held" <<<"$edits" || {
    echo "FAIL: expected 'pr:6 label:review-held', got '$edits'"
    exit 1
}

# Verify ambient event was emitted.
grep -q '"kind":"pr_hygiene_unheld","pr":6' "$T/amb.jsonl" || {
    echo "FAIL: no ambient event for PR #6"
    exit 1
}

echo "PASS: test-infra-9728-pr-hygiene-unhold"
