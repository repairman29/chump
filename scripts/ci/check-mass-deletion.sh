#!/usr/bin/env bash
# check-mass-deletion.sh — CREDIBLE-027 + CREDIBLE-038: mass-deletion / scratch-commit guard.
#
# Three checks:
#   A. Vague commit titles: any commit whose subject is one of the known
#      scratch-commit patterns ('first', 'init', 'wip', 'unrelated change',
#      'INFRA-X', 'edit gap_store', etc.) is flagged.
#      Catches rogue fixture commits on production branches.
#
#   B. Net deletions: PR diff vs base deletes >100 lines from files whose
#      paths are NOT mentioned in the PR title/body or recent commit messages.
#      Catches accidental mass-wipes (PR #1441: 378k lines gone).
#
#   C. File-count-blast (CREDIBLE-038): PR title prefix is a narrow-scope
#      marker (chore(gaps): or docs:) but the diff touches files OUTSIDE
#      the expected directory for that prefix. Catches cross-cutting changes
#      disguised under a narrow title (e.g. "chore(gaps): ..." + src/ edits).
#
#      Expected paths by prefix:
#        chore(gaps): → docs/gaps/
#        docs:        → docs/
#
#      Allow-list: PR label 'cross-cutting-acknowledged' bypasses rule C.
#
# Exit: 0 = clean, 1 = violations found (unless --warn-only).
#
# Usage (local dev):
#   bash scripts/ci/check-mass-deletion.sh [--base <branch>] [--warn-only]
#
# Usage (CI — run from repo root with GITHUB_BASE_REF set):
#   bash scripts/ci/check-mass-deletion.sh

set -euo pipefail

# shellcheck source=lib/gate-emit.sh
source "$(dirname "$0")/lib/gate-emit.sh" 2>/dev/null || true
gate_emit_start "CREDIBLE-027" "$*"

pass() { printf '[PASS] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
info() { printf '[INFO] %s\n' "$*"; }

WARN_ONLY=0
BASE_BRANCH="${GITHUB_BASE_REF:-main}"
# Parse args without indirect expansion (portable bash 3)
prev_arg=""
for arg in "$@"; do
    case "$arg" in
        --warn-only) WARN_ONLY=1 ;;
        --base|--repo-root) ;;
    esac
    [[ "$prev_arg" == "--base" ]] && BASE_BRANCH="$arg"
    prev_arg="$arg"
done
# Default to pwd (so CI can cd to repo root first, and tests can cd to fixture repo)
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$REPO_ROOT"

VIOLATIONS=0
report_violation() {
    fail "$1"
    VIOLATIONS=$((VIOLATIONS + 1))
}

# ── Resolve merge base ────────────────────────────────────────────────────────
MERGE_BASE="$(git merge-base HEAD "origin/${BASE_BRANCH}" 2>/dev/null \
    || git merge-base HEAD "${BASE_BRANCH}" 2>/dev/null \
    || git rev-parse "origin/${BASE_BRANCH}" 2>/dev/null \
    || echo "")"
if [[ -z "$MERGE_BASE" ]]; then
    warn "Could not compute merge base against $BASE_BRANCH — skipping checks"
    exit 0
fi
info "Checking diff against merge base $MERGE_BASE (${BASE_BRANCH})"

# ── Check 1: Vague commit titles ─────────────────────────────────────────────
VAGUE_PATTERNS="^(first|init|wip|unrelated change|INFRA-X|edit gap_store|test|fix|asdf|temp|tmp|placeholder)$"
COMMITS_IN_PR="$(git log --pretty=format:%s "${MERGE_BASE}..HEAD" 2>/dev/null || true)"
vague_found=()
while IFS= read -r subject; do
    [[ -z "$subject" ]] && continue
    # Match exact vague titles or subjects that are just "Co-Authored-By" trailers
    lower="$(echo "$subject" | tr '[:upper:]' '[:lower:]' | sed 's/[[:space:]]*$//')"
    if echo "$lower" | grep -qE "^(first|init|wip|unrelated change|infra-x|edit gap_store|asdf|temp|tmp|placeholder)$"; then
        vague_found+=("$subject")
    fi
done <<< "$COMMITS_IN_PR"

if [[ ${#vague_found[@]} -gt 0 ]]; then
    for v in "${vague_found[@]}"; do
        report_violation "Vague commit title detected: '$v' — use a descriptive imperative subject"
    done
else
    pass "No vague commit titles"
fi

# ── Check 2: Mass deletions from unrelated files ──────────────────────────────
# Resolve PR number explicitly so CI detached-HEAD checkouts don't silently fail
# bare `gh pr view` (same CREDIBLE-1483 pattern as check-pr-scope.sh).
_pr_num_md="${PR_NUMBER:-}"
if [[ -z "$_pr_num_md" && -n "${GITHUB_EVENT_PATH:-}" && -f "${GITHUB_EVENT_PATH:-}" ]] \
    && command -v jq &>/dev/null; then
    _pr_num_md="$(jq -r '.pull_request.number // empty' "$GITHUB_EVENT_PATH" 2>/dev/null || true)"
fi

# Collect PR context: title + body from gh CLI / event payload if available, else commit messages
PR_CONTEXT=""
PR_TITLE_FROM_INFO=""
if [[ -n "${PR_BODY_OVERRIDE:-}" ]]; then
    PR_CONTEXT="$(printf '%s %s' "${PR_TITLE_OVERRIDE:-${PR_TITLE:-}}" "$PR_BODY_OVERRIDE" | tr '[:upper:]' '[:lower:]')"
elif command -v gh &>/dev/null; then
    PR_INFO=""
    if [[ -n "$_pr_num_md" && -n "${GITHUB_REPOSITORY:-}" ]]; then
        PR_INFO="$(gh pr view "$_pr_num_md" --repo "$GITHUB_REPOSITORY" --json title,body 2>/dev/null || true)"
    fi
    if [[ -z "$PR_INFO" ]]; then
        # Bare fallback — works locally against a branch with an open PR.
        PR_INFO="$(gh pr view --json title,body 2>/dev/null || true)"
    fi
    if [[ -n "$PR_INFO" ]]; then
        PR_CONTEXT="$(python3 -c "
import json,sys
d = json.loads(sys.stdin.read())
print((d.get('title','') + ' ' + d.get('body','')).lower())
" <<< "$PR_INFO" 2>/dev/null || true)"
        PR_TITLE_FROM_INFO="$(python3 -c "
import json,sys
d = json.loads(sys.stdin.read())
print(d.get('title',''))
" <<< "$PR_INFO" 2>/dev/null || true)"
    fi
fi
if [[ -z "$PR_CONTEXT" && -n "${GITHUB_EVENT_PATH:-}" && -f "${GITHUB_EVENT_PATH:-}" ]]; then
    PR_CONTEXT="$(python3 -c "
import json,sys
pr = json.load(open(sys.argv[1])).get('pull_request') or {}
txt = (pr.get('title') or '') + ' ' + (pr.get('body') or '')
print(txt.strip().lower())
" "$GITHUB_EVENT_PATH" 2>/dev/null || true)"
fi
# Fallback: use commit messages as context
if [[ -z "$PR_CONTEXT" ]]; then
    PR_CONTEXT="$(git log --pretty=format:"%s %b" "${MERGE_BASE}..HEAD" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
fi
PR_CONTEXT_NORM="${PR_CONTEXT//-/_}"
# Space-padded alphanumeric word stream for boundary-safe short-token matching
# (prevents e.g. dir2="ci" from matching inside "specific"). Single fork total.
PR_CONTEXT_WORDS=" $(printf '%s' "$PR_CONTEXT" | tr -cs 'a-z0-9' ' ') "

# Resolve PR title once so both Check 2 (Revert PR exemption) and Check C use it.
PR_TITLE_FOR_C="${PR_TITLE_OVERRIDE:-${PR_TITLE:-${PR_TITLE_ENV:-$PR_TITLE_FROM_INFO}}}"
if [[ -z "$PR_TITLE_FOR_C" ]] && command -v gh &>/dev/null; then
    if [[ -n "$_pr_num_md" && -n "${GITHUB_REPOSITORY:-}" ]]; then
        PR_TITLE_FOR_C="$(gh pr view "$_pr_num_md" --repo "$GITHUB_REPOSITORY" --json title -q .title 2>/dev/null || true)"
    fi
    if [[ -z "$PR_TITLE_FOR_C" ]]; then
        PR_TITLE_FOR_C="$(gh pr view --json title -q .title 2>/dev/null || true)"
    fi
fi
if [[ -z "$PR_TITLE_FOR_C" && -n "${GITHUB_EVENT_PATH:-}" && -f "${GITHUB_EVENT_PATH:-}" ]] \
    && command -v jq &>/dev/null; then
    PR_TITLE_FOR_C="$(jq -r '.pull_request.title // empty' "$GITHUB_EVENT_PATH" 2>/dev/null || true)"
fi
_pr_title_explicit=0
if [[ -n "$PR_TITLE_FOR_C" ]]; then
    _pr_title_explicit=1
else
    PR_TITLE_FOR_C="$(git log --pretty=format:%s "${MERGE_BASE}..HEAD" 2>/dev/null | head -1 || true)"
fi

# INFRA-5744 / m-5c284262: an explicit Revert PR exempts Rule B, but a stray
# "Revert debug print" commit inside a multi-commit feature PR must NEVER
# disable the mass-deletion guard (pr-1441-revert-word). Require either an
# explicit PR title starting with Revert, or every commit in the PR to be a Revert.
_commit_count_b="$(git log --pretty=format:%s "${MERGE_BASE}..HEAD" 2>/dev/null \
    | grep -c . || true)"
_revert_count_b="$(git log --pretty=format:%s "${MERGE_BASE}..HEAD" 2>/dev/null \
    | grep -icE "^revert" || true)"
has_revert_commit_b=0
if [[ "$_pr_title_explicit" -eq 1 ]] && printf '%s\n' "$PR_TITLE_FOR_C" | grep -iqE '^revert([(:[:space:]]|$)'; then
    has_revert_commit_b=1
elif [[ "$_commit_count_b" -gt 0 && "$_revert_count_b" -eq "$_commit_count_b" ]]; then
    has_revert_commit_b=1
fi

# Get all files with their net line-count change (deletions - insertions, per file).
# Flag a file if net deletions > THRESHOLD and its path is not mentioned in PR context.
# Also accumulate aggregate unmentioned net deletions across smaller files so a PR
# cannot wipe >AGGREGATE_THRESHOLD lines across hundreds of small files silently
# (pr-1147-silent).
THRESHOLD=100
AGGREGATE_THRESHOLD=1000
flagged_files=()
total_flagged_deletions=0
unmentioned_total_del=0
unmentioned_file_count=0
unmentioned_sample_files=()

if [[ "$has_revert_commit_b" -eq 1 ]]; then
    pass "Explicit Revert commit detected — mass-deletion check N/A"
else
# The loop body uses shell builtins only. It used to fork a dozen processes per
# file, which took minutes on the 1,910-file wipe (#1441) this check exists for.
# `echo "$PR_CONTEXT" | grep -q` could also miss a mention: under pipefail, a
# match early in a long PR body kills echo with SIGPIPE and fails the pipeline.
while IFS=$'\t' read -r insertions deletions filepath lower_path; do
    # Skip binary files and empty entries
    [[ -z "$filepath" || "$insertions" == "-" ]] && continue
    ins="${insertions:-0}"
    del="${deletions:-0}"
    # net deletion = del - ins; ignore net-neutral or net-positive files
    net_del=$(( del - ins ))
    [[ "$net_del" -le 0 ]] && continue

    # Check if the file path (or its directory stem) appears in PR context.
    # Strip path to full filename, basename stem, and first two directory components.
    fname="${lower_path##*/}"
    base="${fname%.*}"
    if [[ "$lower_path" == */* ]]; then
        dir1="${lower_path%%/*}"
        _rest="${lower_path#*/}"
        if [[ "$_rest" == */* ]]; then
            dir2="${_rest%%/*}"
        else
            dir2=""
        fi
    else
        dir1=""
        dir2=""
    fi

    mentioned=0
    for token in "$fname" "$base" "$dir1" "$dir2"; do
        [[ -z "$token" ]] && continue
        if [[ ${#token} -lt 5 && "$token" =~ ^[a-z0-9]+$ ]]; then
            # Short alphanumeric tokens (e.g. "ci", "src", "web", "book") must
            # match on word boundaries so "ci" does not match "specific".
            if [[ "$PR_CONTEXT_WORDS" == *" $token "* ]]; then
                mentioned=1
                break
            fi
        elif [[ "$PR_CONTEXT" == *"$token"* ]]; then
            mentioned=1
            break
        fi
    done

    # Match hyphen/underscore-normalized crate/module stems (e.g. directory
    # `crates/chump-belief-state/src/lib.rs` matches `belief_state` in PR #465).
    if [[ "$mentioned" -eq 0 ]]; then
        base_norm="${base//-/_}"
        dir2_norm="${dir2//-/_}"
        dir2_stem="${dir2_norm#chump_}"
        for token in "$base_norm" "$dir2_norm"; do
            if [[ ${#token} -ge 5 && "$PR_CONTEXT_NORM" == *"$token"* ]]; then
                mentioned=1
                break
            fi
        done
        if [[ "$mentioned" -eq 0 && "$dir2_stem" != "$dir2_norm" && ${#dir2_stem} -ge 5 ]]; then
            if [[ "$PR_CONTEXT_NORM" == *"$dir2_stem"* ]]; then
                mentioned=1
            fi
        fi
    fi

    # INFRA-8033: the exact-basename check above misses PRs whose commit
    # message describes a deletion in prose ("remove obsolete root-bootstrap
    # test") without quoting the full hyphenated filename
    # (test-resilient-1097-organ-deploy-bootstrap.sh) — that's what tripped
    # pr-hygiene on #4854/INFRA-7895 mid-rescue even though the PR body
    # (once opened) did mention the deletion. Fall back to matching any
    # single significant word (>=5 chars, skipping the generic "test"
    # prefix) from the basename — a deletion is "unrelated" only when NONE
    # of its distinguishing words show up anywhere in context.
    if [[ "$mentioned" -eq 0 && -n "$base" ]]; then
        IFS='-_' read -r -a base_words <<< "$base"
        for word in "${base_words[@]}"; do
            [[ "$word" == "test" || ${#word} -lt 5 ]] && continue
            if [[ "$PR_CONTEXT" == *"$word"* ]]; then
                mentioned=1
                break
            fi
        done
    fi

    if [[ "$mentioned" -eq 0 ]]; then
        unmentioned_total_del=$((unmentioned_total_del + net_del))
        unmentioned_file_count=$((unmentioned_file_count + 1))
        if [[ ${#unmentioned_sample_files[@]} -lt 5 ]]; then
            unmentioned_sample_files+=("$filepath (net -${net_del} lines)")
        fi
        if [[ "$net_del" -gt "$THRESHOLD" ]]; then
            flagged_files+=("$filepath (net -${net_del} lines)")
            total_flagged_deletions=$((total_flagged_deletions + net_del))
        fi
    fi
done < <(git diff --numstat "${MERGE_BASE}..HEAD" 2>/dev/null \
    | awk -F'\t' -v OFS='\t' '{ print $1, $2, $3, tolower($3) }' || true)
fi

if [[ ${#flagged_files[@]} -gt 0 ]]; then
    report_violation "Mass deletion from files not mentioned in PR title/body (threshold: ${THRESHOLD} lines):"
    for f in "${flagged_files[@]}"; do
        fail "  $f"
    done
    fail "  Total unrelated deletions: $total_flagged_deletions lines"
    fail "  If intentional, mention the affected paths in the PR body."
elif [[ "$unmentioned_total_del" -gt "$AGGREGATE_THRESHOLD" ]]; then
    report_violation "Mass deletion from files not mentioned in PR title/body (${unmentioned_file_count} files, net -${unmentioned_total_del} lines; aggregate threshold: ${AGGREGATE_THRESHOLD} lines):"
    for f in "${unmentioned_sample_files[@]}"; do
        fail "  $f"
    done
    fail "  If intentional, mention the affected paths or directories in the PR body."
else
    pass "No mass unrelated deletions (threshold: ${THRESHOLD} lines/file, ${AGGREGATE_THRESHOLD} aggregate)"
fi

# ── Check C: File-count-blast under narrow-scope title (CREDIBLE-038) ────────
# Narrow-scope title prefixes and their expected root directories.
NARROW_TITLE_PREFIX=""
EXPECTED_PATH_PREFIX=""

if grep -qE "^chore\(gaps\):" <<< "$PR_TITLE_FOR_C"; then
    NARROW_TITLE_PREFIX="chore(gaps):"
    EXPECTED_PATH_PREFIX="docs/gaps/"
elif grep -qE "^docs:" <<< "$PR_TITLE_FOR_C"; then
    NARROW_TITLE_PREFIX="docs:"
    EXPECTED_PATH_PREFIX="docs/"
fi

if [[ -n "$NARROW_TITLE_PREFIX" ]]; then
    # Check allow-list: 'cross-cutting-acknowledged' label bypasses rule C
    CROSS_CUTTING_OK=0
    LABELS=""
    if command -v gh &>/dev/null; then
        if [[ -n "$_pr_num_md" && -n "${GITHUB_REPOSITORY:-}" ]]; then
            LABELS="$(gh pr view "$_pr_num_md" --repo "$GITHUB_REPOSITORY" --json labels -q '.labels[].name' 2>/dev/null || true)"
        fi
        if [[ -z "$LABELS" ]]; then
            LABELS="$(gh pr view --json labels -q '.labels[].name' 2>/dev/null || true)"
        fi
    fi
    if [[ -z "$LABELS" && -n "${GITHUB_EVENT_PATH:-}" && -f "${GITHUB_EVENT_PATH:-}" ]] \
        && command -v jq &>/dev/null; then
        LABELS="$(jq -r '.pull_request.labels[]?.name // empty' "$GITHUB_EVENT_PATH" 2>/dev/null || true)"
    fi
    if [[ -n "$LABELS" ]] && grep -qxF "cross-cutting-acknowledged" <<< "$LABELS"; then
        CROSS_CUTTING_OK=1
    fi

    if [[ "$CROSS_CUTTING_OK" -eq 0 ]]; then
        blast_files=()
        while IFS= read -r filepath; do
            [[ -z "$filepath" ]] && continue
            # Match allowed paths per narrow prefix (aligned with check-pr-scope.sh Rule A).
            in_scope=0
            if [[ "$NARROW_TITLE_PREFIX" == "chore(gaps):" ]]; then
                case "$filepath" in
                    docs/gaps/*|docs/gaps.yaml|docs/*.md|.chump/state.sql) in_scope=1 ;;
                esac
            elif [[ "$NARROW_TITLE_PREFIX" == "docs:" ]]; then
                case "$filepath" in
                    docs/*|book/*) in_scope=1 ;;
                    *.md) [[ "$filepath" != */* ]] && in_scope=1 ;;
                esac
            fi
            if [[ "$in_scope" -eq 0 ]]; then
                blast_files+=("$filepath")
            fi
        done < <(git diff --name-only "${MERGE_BASE}..HEAD" 2>/dev/null || true)

        if [[ ${#blast_files[@]} -gt 0 ]]; then
            report_violation "CREDIBLE-038: title prefix '${NARROW_TITLE_PREFIX}' promises narrow scope (${EXPECTED_PATH_PREFIX}**) but diff includes ${#blast_files[@]} out-of-scope file(s):"
            for f in "${blast_files[@]}"; do
                fail "  $f"
            done
            fail "  If intentional, add PR label 'cross-cutting-acknowledged' or change the title prefix."
            # Emit ambient event
            local_ambient="${CHUMP_AMBIENT_LOG:-.chump-locks/ambient.jsonl}"
            if [[ -d "$(dirname "$local_ambient")" ]] || mkdir -p "$(dirname "$local_ambient")" 2>/dev/null; then
                ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
                printf '{"ts":"%s","kind":"pr_scope_violation","rule":"file_count_blast","title_prefix":"%s","out_of_scope_count":%d}\n' \
                    "$ts" "$NARROW_TITLE_PREFIX" "${#blast_files[@]}" >> "$local_ambient" 2>/dev/null || true
            fi
        else
            pass "Rule C: all files within expected scope for title '${NARROW_TITLE_PREFIX}'"
        fi
    else
        pass "Rule C bypassed: cross-cutting-acknowledged label present"
    fi
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
if [[ "$VIOLATIONS" -eq 0 ]]; then
    echo "CREDIBLE-027/CREDIBLE-038: all mass-deletion checks passed."
    gate_emit_result "CREDIBLE-027" "pass" "" ""
    exit 0
elif [[ "$WARN_ONLY" -eq 1 ]]; then
    warn "CREDIBLE-027/CREDIBLE-038: $VIOLATIONS violation(s) found (warn-only mode — not blocking)"
    gate_emit_result "CREDIBLE-027" "pass" "warn-only" "$VIOLATIONS violation(s) demoted to warning"
    exit 0
else
    fail "CREDIBLE-027/CREDIBLE-038: $VIOLATIONS violation(s) found. Fix before pushing."
    fail "How to bypass cleanly: mention the affected file paths in the PR title/body (Rule A/B), add label 'cross-cutting-acknowledged' (Rule C), or use --warn-only for local dry-runs; there is no blanket bypass — the gate demotes automatically once the mention/label is present"
    gate_emit_result "CREDIBLE-027" "fail" "mass-deletion" "$VIOLATIONS mass-deletion violation(s)"
    exit 1
fi
