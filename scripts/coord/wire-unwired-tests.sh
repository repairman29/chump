#!/usr/bin/env bash
# scripts/coord/wire-unwired-tests.sh — ZERO-WASTE-164: mechanical census-shrink fixer.
#
# Rule (CREDIBLE-1514): a new scripts/ci test is wired or it is deleted. Fleet PRs
# keep arriving red on the census shrink-only gate because the worker adds a test
# without wiring it, and a model repair repeats the miss. The wiring is
# deterministic from the file name, so this needs NO model.
#
# What it does, in a checkout of the PR head:
#   1. finds scripts/ci/test-*.sh that are unwired AND not on the base census's
#      unwired list (exactly the set the census-shrink gate names);
#   2. appends each to scripts/ci/preflight-extra.d/<GAP>.txt (the
#      union-merge preflight wiring list the census counts as wired — no edit to
#      the hardcoded preflight.rs array, never conflicts with parallel PRs);
#   3. commits "<GAP>: wire unwired scripts/ci tests ..." and (--push / --pr) pushes.
#
# USAGE
#   wire-unwired-tests.sh [--dir DIR] [--gap ID] [--base-ref REF] [--push] [--dry-run]
#   wire-unwired-tests.sh --pr N [--gap ID] [--repo SLUG]   # temp worktree + push
# EXIT  0 wired (and committed/pushed)   3 nothing to wire (caller falls back)
#       2 usage/env error                4 still unwired after the edit
set -euo pipefail

DIR=""; GAP=""; BASE_REF="${CHUMP_CENSUS_BASE_REF:-origin/main}"; PUSH=0; DRY=0; PR=""; REPO=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dir) DIR="$2"; shift 2 ;;
        --gap) GAP="$2"; shift 2 ;;
        --base-ref) BASE_REF="$2"; shift 2 ;;
        --push) PUSH=1; shift ;;
        --dry-run) DRY=1; shift ;;
        --pr) PR="$2"; shift 2 ;;
        --repo) REPO="$2"; shift 2 ;;
        -h|--help) sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d;s/^# \{0,1\}//'; exit 0 ;;
        *) echo "wire-unwired-tests: unknown arg: $1" >&2; exit 2 ;;
    esac
done

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLEAN_WT=""; TMP=""
cleanup() {
    [[ -n "$CLEAN_WT" ]] && git -C "$SELF_ROOT" worktree remove --force "$CLEAN_WT" >/dev/null 2>&1 || true
    [[ -n "$TMP" ]] && rm -rf "$TMP" || true
}
trap cleanup EXIT

infer_gap_from_branch() {
    grep -oiE '(zero-waste|infra|resilient|credible|effective|meta|doc|fleet|mission|product)-[0-9]+' <<<"$1" | head -1 | tr a-z A-Z || true
}

PUSH_REF="HEAD"
if [[ -n "$PR" ]]; then
    command -v gh >/dev/null || { echo "wire-unwired-tests: gh required for --pr" >&2; exit 2; }
    branch="$(gh pr view "$PR" ${REPO:+--repo "$REPO"} --json headRefName --jq .headRefName)"
    [[ -n "$branch" ]] || { echo "wire-unwired-tests: no head branch for PR #$PR" >&2; exit 2; }
    [[ -n "$GAP" ]] || GAP="$(infer_gap_from_branch "$branch")"
    git -C "$SELF_ROOT" fetch origin "$branch" "${BASE_REF#origin/}" --quiet
    CLEAN_WT="$(mktemp -d "${TMPDIR:-/tmp}/wire-unwired.XXXXXX")"
    git -C "$SELF_ROOT" worktree add --detach "$CLEAN_WT" "origin/$branch" --quiet
    DIR="$CLEAN_WT"; PUSH=1; PUSH_REF="HEAD:refs/heads/$branch"
fi
DIR="${DIR:-$SELF_ROOT}"
[[ -d "$DIR/scripts/ci" ]] || { echo "wire-unwired-tests: $DIR is not a chump checkout" >&2; exit 2; }
command -v python3 >/dev/null || { echo "wire-unwired-tests: python3 required" >&2; exit 2; }
if [[ -z "$GAP" ]]; then
    head_branch="$(git -C "$DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    [[ -n "$head_branch" && "$head_branch" != "HEAD" ]] && GAP="$(infer_gap_from_branch "$head_branch")"
fi
EXTRA=""
restore_extra() { [[ -n "$EXTRA" ]] && { git -C "$DIR" checkout -- "$EXTRA" 2>/dev/null || rm -f "$DIR/$EXTRA"; }; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/wire-base.XXXXXX")"
base_json="$TMP/base.json"
git -C "$DIR" show "$BASE_REF:docs/observability/ci-test-census.json" > "$base_json" 2>/dev/null \
    || { echo "wire-unwired-tests: cannot read census json from $BASE_REF" >&2; exit 2; }

# Names of unwired tests not on the base unwired list, from a fresh (no-run) classification.
newly_unwired() {
    CHUMP_CENSUS_ROOT="$DIR" bash "$DIR/scripts/ci/census.sh" --no-run --out-dir "$1" >/dev/null 2>&1 \
        || { echo "wire-unwired-tests: census classification failed" >&2; return 2; }
    python3 -I - "$base_json" "$1/ci-test-census.json" <<'PY'
import json, sys
base = {t["name"] for t in json.load(open(sys.argv[1])).get("tests", []) if not t.get("wired")}
for t in json.load(open(sys.argv[2])).get("tests", []):
    if not t.get("wired") and t["name"] not in base:
        print(t["name"])
PY
}

# A failed classification must never read as "nothing to wire": capture the
# function's exit code (process substitution would drop it) and stop on it.
if ! newly_unwired "$TMP/live" > "$TMP/new.txt"; then
    echo "wire-unwired-tests: census classification failed before the edit — nothing changed" >&2
    exit 2
fi
mapfile -t NEW < "$TMP/new.txt"
if [[ ${#NEW[@]} -eq 0 ]]; then
    echo "wire-unwired-tests: no newly-unwired scripts/ci tests — nothing to wire"
    exit 3
fi
if [[ -z "$GAP" ]]; then
    echo "wire-unwired-tests: cannot wire ${#NEW[@]} newly-unwired test(s) without --gap <ID> or a gap-named branch (refusing to default to ZERO-WASTE-164)" >&2
    exit 2
fi
# RESILIENT-2334: one drop-in file per gap (conflict-free), not the shared legacy file.
EXTRA="scripts/ci/preflight-extra.d/$GAP.txt"
mkdir -p "$DIR/scripts/ci/preflight-extra.d"

echo "wire-unwired-tests: wiring ${#NEW[@]} test(s): ${NEW[*]}"
(( DRY )) && exit 0
[[ -f "$DIR/$EXTRA" ]] || : > "$DIR/$EXTRA"
if [[ -s "$DIR/$EXTRA" && -n "$(tail -c1 "$DIR/$EXTRA")" ]]; then printf '\n' >> "$DIR/$EXTRA"; fi
for n in "${NEW[@]}"; do
    printf '# %s: wired mechanically (census shrink-only, CREDIBLE-1514)\nscripts/ci/%s\n' "$GAP" "$n" >> "$DIR/$EXTRA"
done

if ! newly_unwired "$TMP/after" > "$TMP/left.txt"; then
    echo "wire-unwired-tests: census classification failed after the edit — not committing" >&2
    restore_extra
    exit 2
fi
mapfile -t LEFT < "$TMP/left.txt"
if [[ ${#LEFT[@]} -gt 0 ]]; then
    echo "wire-unwired-tests: still unwired after edit: ${LEFT[*]}" >&2
    restore_extra
    exit 4
fi

git -C "$DIR" add "$EXTRA"
git -C "$DIR" -c user.name="${GIT_AUTHOR_NAME:-chump-wire-fixer}" -c user.email="${GIT_AUTHOR_EMAIL:-wire-fixer@chump.local}" \
    commit -q -m "$GAP: wire ${#NEW[@]} unwired scripts/ci test(s) (census shrink-only fixer)

Mechanical, no model: ${NEW[*]}

Co-Authored-By: chump wire-unwired-tests.sh (mechanical, no model) <wire-fixer@chump.local>" -- "$EXTRA"
echo "wire-unwired-tests: committed $(git -C "$DIR" rev-parse --short HEAD)"
if (( PUSH )); then
    git -C "$DIR" push origin "$PUSH_REF"
    echo "wire-unwired-tests: pushed"
fi
