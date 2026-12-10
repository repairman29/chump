#!/usr/bin/env bash
# mutants-organ-tick.sh — RESILIENT-2219: the mutant-capable reviewer the
# review organ (scripts/dispatch/review-organ-tick.sh, CREDIBLE-1542/1600) has
# been waiting for since it shipped. mutant_record_satisfies() already knows how
# to ACCEPT a record (CREDIBLE-1600/1603); nothing ever produced one, so every
# gate-file PR sat on review-needs-mutants forever (12 of 24 open PRs at filing
# time). This organ closes that loop end to end.
#
# ONE bounded tick. For each open PR labeled `review-needs-mutants` (or an
# explicit --pr):
#   (a) compute the PR-diff STABLE patch-id exactly as the review organ does
#       (`gh pr diff | git patch-id --stable`) — the record is keyed on this,
#       never on the head sha (CREDIBLE-1603: a rebase that doesn't change the
#       diff must not force a re-run);
#   (b) skip if a record for this EXACT patch-id, authored by this organ's own
#       trusted login, already exists (idempotent — never re-run mutants on an
#       unchanged diff);
#   (c) intersect the PR's touched files with the ship-gate-file globs
#       (scripts/coord/lib/ship-gate-files.sh, the SAME list the review organ
#       holds on) AND filter to files cargo-mutants can actually mutate
#       (*.rs under crates/). Most gate files are shell/YAML/workflow —
#       cargo-mutants has nothing to say about those; if the intersection is
#       empty, this organ cannot produce a record and leaves the PR held (no
#       regression — it was already held);
#   (d) `git fetch` the PR head into a throwaway local ref, run
#       `cargo mutants` scoped to just those files, bounded by a wall-clock
#       budget (`timeout`), never a background/open-ended run;
#   (e) read cargo-mutants' own result lists (mutants.out/{caught,missed,
#       timeout,unviable}.txt) — never guess from free-form stdout — and post
#       ONE comment in the exact marker shape mutant_record_satisfies() parses:
#       a line naming the record, `head: <sha>`, `patch-id: <id>`, and one line
#       per real mutant ending `KILLED` (caught) or `SURVIVED` (missed/timeout).
#       unviable mutants are never real mutants and are dropped;
#   (f) if cargo-mutants is absent, errors, or produces zero real mutants, post
#       NOTHING — fail closed, exactly like the review organ's own "NOT RUN"
#       hold. A record is a positive claim; an absent claim leaves the status
#       quo (held), never a false pass.
#
# This organ never posts a VERDICT line and never arms/merges anything — it
# only supplies the record. The review organ still runs its own model review
# and arms on model APPROVE *plus* this record (CREDIBLE-1600), never the
# record alone.
#
# SHIPPED DISABLED: paired with chump-mutants-organ.{service,timer}; no organ
# manifest line enables it. Rendering + enabling is the operator's step — one
# organ per fleet, same as chump-review-organ. There is no env off-switch — the
# timer not being installed IS the off state (HARD RULES: no CHUMP_* kill
# switch is a new bypass-class env var without operator-reviewed allowlisting).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
cd "$REPO_ROOT" || { echo "[mutants-organ] cannot cd repo root" >&2; exit 1; }

# ── CLI args (the test seam; the unit passes NONE of these). ──
SELF_LOGIN=""
REPO=""
CARGO_MUTANTS_BIN="cargo-mutants"
BUDGET_SECS=900          # wall-clock cap per PR (15 min) — a CLI arg, never env.
declare -a ONLY_PRS=()
while (( $# )); do
    case "$1" in
        --self-login)       SELF_LOGIN="${2:-}"; shift 2 ;;
        --repo)             REPO="${2:-}"; shift 2 ;;
        --pr)                ONLY_PRS+=("${2:-}"); shift 2 ;;
        --cargo-mutants-bin) CARGO_MUTANTS_BIN="${2:-}"; shift 2 ;;
        --budget-secs)       BUDGET_SECS="${2:-}"; shift 2 ;;
        -h|--help)           sed -n '2,40p' "$0"; exit 0 ;;
        *)                   echo "[mutants-organ] unknown argument '$1'" >&2; exit 2 ;;
    esac
done

# shellcheck source=scripts/coord/lib/ship-gate-files.sh
source "$REPO_ROOT/scripts/coord/lib/ship-gate-files.sh"

AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null || true
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { printf '[mutants-organ %s] %s\n' "$(ts)" "$*"; }
json_str() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }
emit() { printf '%s\n' "$1" >> "$AMBIENT" 2>/dev/null || true; }
# scanner-anchor: "kind":"mutants_organ_tick"
# scanner-anchor: "kind":"mutant_record_posted"

GH() { if declare -F chump_gh >/dev/null 2>&1; then chump_gh "$@"; else gh "$@"; fi; }

# ORGAN_LOGIN — must be the SAME trusted login the review organ reads
# (--self-login / `gh api user`), or every record this organ posts is a
# forgery in the review organ's eyes and is ignored (fail closed, by design).
ORGAN_LOGIN="$SELF_LOGIN"
if [[ -z "$ORGAN_LOGIN" ]]; then
    ORGAN_LOGIN="$(CHUMP_GH_CALL_CRITICALITY=background GH api user --jq '.login' 2>/dev/null || true)"
fi

# pr_diff_patch_id <pr> — identical computation to review-organ-tick.sh's
# helper of the same name; keep them byte-identical in behavior so a record
# this organ posts always matches what the review organ expects.
pr_diff_patch_id() {
    local pr="$1" id=""
    id="$(GH pr diff "$pr" ${REPO:+--repo "$REPO"} 2>/dev/null | git patch-id --stable 2>/dev/null | awk 'NR==1{print $1}')" || true
    printf '%s' "$id"
}

# already_recorded <pr> <patch-id> — exit 0 when this organ's own trusted
# login already posted a record for this exact patch-id (idempotency — never
# re-run mutants on an unchanged diff just because the tick fired again).
already_recorded() {
    local pr="$1" pid="$2" payload
    [[ -n "$ORGAN_LOGIN" && -n "$pid" ]] || return 1
    payload="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json comments 2>/dev/null || true)"
    [[ -n "$payload" ]] || return 1
    EXPECT_PID="$pid" TRUSTED_AUTHOR="$ORGAN_LOGIN" python3 -c '
import json, os, re, sys
try:
    d = json.loads(sys.argv[1])
except Exception:
    sys.exit(1)
expect = (os.environ.get("EXPECT_PID","") or "").strip().lower()
trusted = (os.environ.get("TRUSTED_AUTHOR","") or "").strip().lower()
pidmark = re.compile(r"^[ \t]*patch-id:[ \t]*([0-9a-fA-F]{12,40})", re.I | re.M)
mutline = re.compile(r"\b(KILLED|SURVIVED)\b")
for c in d.get("comments") or []:
    b = c.get("body","") if isinstance(c, dict) else str(c)
    author = ""
    if isinstance(c, dict):
        a = c.get("author") or {}
        if isinstance(a, dict):
            author = (a.get("login") or "")
    if author.strip().lower() != trusted:
        continue
    pm = pidmark.search(b or "")
    if not pm:
        continue
    if not expect.startswith(pm.group(1).lower()):
        continue
    if not mutline.search(b or ""):
        continue
    sys.exit(0)
sys.exit(1)
' "$payload"
}

# mutatable_gate_files <pr> — prints (one per line) the touched files that are
# BOTH a declared ship gate (CHUMP_SHIP_GATE_GLOBS) AND something cargo-mutants
# can act on (a *.rs file under crates/). Most gate files are shell/YAML —
# cargo-mutants has nothing to say about a workflow or a git hook, so those are
# never candidates here; the review organ's own model review covers them.
mutatable_gate_files() {
    local pr="$1" files f glob matched
    files="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json files --jq '.files[].path' 2>/dev/null)" || return 1
    [[ -n "$files" ]] || return 1
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in
            *.rs) : ;;
            *) continue ;;
        esac
        matched=0
        for glob in "${CHUMP_SHIP_GATE_GLOBS[@]}"; do
            # shellcheck disable=SC2254  # intentional glob match, not literal
            case "$f" in
                $glob) matched=1; break ;;
            esac
        done
        [[ "$matched" -eq 1 ]] && printf '%s\n' "$f"
    done <<< "$files"
}

# diffline_gate_files <pr> — RESILIENT-2332: touched ship-gate files that are NOT
# *.rs (shell/YAML/workflow/hooks). cargo-mutants has nothing to say about them;
# diff-line-mutants.sh mutates their added lines instead.
diffline_gate_files() {
    local pr="$1" files f glob
    files="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json files --jq '.files[].path' 2>/dev/null)" || return 1
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in *.rs) continue ;; esac
        for glob in "${CHUMP_SHIP_GATE_GLOBS[@]}"; do
            # shellcheck disable=SC2254
            case "$f" in $glob) printf '%s\n' "$f"; break ;; esac
        done
    done <<< "$files"
}

# run_diff_line_mutants <head-ref> <file...> — prints "<desc> KILLED|SURVIVED"
# lines (nothing when no covering test / baseline red / zero viable mutants).
run_diff_line_mutants() {
    local head_ref="$1"; shift
    local runner="$SELF_DIR/diff-line-mutants.sh" worktree out
    [[ -x "$runner" ]] || return 1
    git fetch -q origin "$head_ref" 2>/dev/null || return 1
    worktree="$(mktemp -d "${TMPDIR:-/tmp}/mutants-organ-dl.XXXXXX")" || return 1
    if ! git worktree add -q --detach "$worktree" FETCH_HEAD 2>/dev/null; then
        rm -rf "$worktree"; return 1
    fi
    local fa=() f
    for f in "$@"; do fa+=(--file "$f"); done
    git fetch -q origin main 2>/dev/null || true
    out="$("$runner" --root "$worktree" --base "$(git merge-base FETCH_HEAD origin/main 2>/dev/null || echo origin/main)" \
        --budget-secs "$BUDGET_SECS" "${fa[@]}" 2>/dev/null)"
    git worktree remove --force "$worktree" >/dev/null 2>&1 || true
    [[ -n "$out" ]] || return 1
    printf '%s\n' "$out"
}

# run_cargo_mutants <head-ref> <file1> [file2 ...] — runs cargo-mutants scoped
# to the given files against the given ref, bounded by BUDGET_SECS wall clock.
# Prints the path to mutants.out on success, prints nothing and returns
# non-zero when the binary is absent, the run errors, or the budget expires.
run_cargo_mutants() {
    local head_ref="$1"; shift
    local -a files=("$@")
    command -v "$CARGO_MUTANTS_BIN" >/dev/null 2>&1 || { log "cargo-mutants binary absent — cannot produce a record"; return 1; }

    local worktree
    worktree="$(mktemp -d "${TMPDIR:-/tmp}/mutants-organ.XXXXXX")" || return 1
    # scoped fetch of just the PR head; no refspec writes into origin's own ref namespace.
    if ! git fetch -q origin "$head_ref" 2>/dev/null; then
        rm -rf "$worktree"; return 1
    fi
    if ! git worktree add -q --detach "$worktree" FETCH_HEAD 2>/dev/null; then
        rm -rf "$worktree"; return 1
    fi

    local -a file_args=()
    local f
    for f in "${files[@]}"; do file_args+=(--file "$f"); done

    local rc=0
    (
        cd "$worktree" || exit 1
        timeout "${BUDGET_SECS}"s "$CARGO_MUTANTS_BIN" --workspace "${file_args[@]}" --no-shuffle -- --test-threads=4 \
            >"$worktree/.mutants-organ.stdout.log" 2>&1
    )
    rc=$?
    # cargo-mutants exits non-zero when any mutant survives — that is EXPECTED
    # output, not a run failure. Only treat as "cannot produce a record" when
    # its own result lists never materialized at all.
    if [[ ! -f "$worktree/mutants.out/caught.txt" && ! -f "$worktree/mutants.out/missed.txt" ]]; then
        log "cargo-mutants produced no result lists in $worktree (rc=$rc) — cannot produce a record"
        git worktree remove --force "$worktree" >/dev/null 2>&1 || true
        return 1
    fi
    printf '%s' "$worktree"
}

# build_record_lines <mutants.out dir> — prints one "<desc> KILLED|SURVIVED"
# line per REAL mutant (unviable mutants are not real mutants — dropped).
# Timeouts count as SURVIVED (the test suite did not demonstrably catch it).
build_record_lines() {
    local out="$1" f
    if [[ -f "$out/caught.txt" ]]; then
        while IFS= read -r f; do [[ -n "$f" ]] && printf '%s KILLED\n' "$f"; done < "$out/caught.txt"
    fi
    if [[ -f "$out/missed.txt" ]]; then
        while IFS= read -r f; do [[ -n "$f" ]] && printf '%s SURVIVED\n' "$f"; done < "$out/missed.txt"
    fi
    if [[ -f "$out/timeout.txt" ]]; then
        while IFS= read -r f; do [[ -n "$f" ]] && printf '%s SURVIVED (timeout)\n' "$f"; done < "$out/timeout.txt"
    fi
}

# post_record <pr> <head> <patch-id> <lines-file> — posts the comment in the
# exact marker shape mutant_record_satisfies() parses (CREDIBLE-1600).
post_record() {
    local pr="$1" head="$2" pid="$3" lines_file="$4" body_file
    body_file="$(mktemp)"
    {
        printf 'mutant-capable review record (CREDIBLE-1600)\n'
        printf 'head: %s\n' "$head"
        printf 'patch-id: %s\n' "$pid"
        cat "$lines_file"
    } > "$body_file"
    GH pr comment "$pr" ${REPO:+--repo "$REPO"} --body-file "$body_file" >/dev/null 2>&1
    local rc=$?
    rm -f "$body_file"
    return $rc
}

# ── discover candidate PRs ──
declare -a CANDIDATES=()
if (( ${#ONLY_PRS[@]} > 0 )); then
    CANDIDATES=("${ONLY_PRS[@]}")
else
    while IFS= read -r n; do
        [[ -n "$n" ]] && CANDIDATES+=("$n")
    done < <(CHUMP_GH_CALL_CRITICALITY=background GH pr list ${REPO:+--repo "$REPO"} \
        --state open --label review-needs-mutants --json number --jq '.[].number' 2>/dev/null)
fi

REVIEWED=0 POSTED=0 SKIPPED=0
for pr in "${CANDIDATES[@]}"; do
    [[ -n "$pr" ]] || continue
    REVIEWED=$((REVIEWED + 1))

    patch_id="$(pr_diff_patch_id "$pr")"
    if [[ -z "$patch_id" ]]; then
        log "PR #$pr: could not compute a patch-id — skip"
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    if already_recorded "$pr" "$patch_id"; then
        log "PR #$pr: already has a valid record for patch-id ${patch_id:0:12} — skip"
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    mapfile -t gate_rs_files < <(mutatable_gate_files "$pr")
    mapfile -t gate_other_files < <(diffline_gate_files "$pr")
    if (( ${#gate_rs_files[@]} == 0 && ${#gate_other_files[@]} == 0 )); then
        log "PR #$pr: no mutatable gate file touched — nothing this organ can mutate; stays held"
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    head_ref="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json headRefName --jq '.headRefName' 2>/dev/null)"
    head_sha="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json headRefOid --jq '.headRefOid' 2>/dev/null)"
    if [[ -z "$head_ref" || -z "$head_sha" ]]; then
        log "PR #$pr: could not resolve head ref/sha — skip"
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    lines_file="$(mktemp)"
    if (( ${#gate_rs_files[@]} > 0 )); then
        log "PR #$pr: running cargo-mutants on ${gate_rs_files[*]} (budget ${BUDGET_SECS}s)"
        mutants_out="$(run_cargo_mutants "$head_ref" "${gate_rs_files[@]}")"
        if [[ -n "$mutants_out" ]]; then
            build_record_lines "$mutants_out/mutants.out" >> "$lines_file"
            git worktree remove --force "$mutants_out" >/dev/null 2>&1 || true
        fi
    fi
    # RESILIENT-2332: non-Rust gate files (or a 0-mutant cargo run) fall back to
    # diff-line mutants over the added lines.
    if [[ ! -s "$lines_file" ]] && (( ${#gate_other_files[@]} > 0 )); then
        log "PR #$pr: diff-line mutants on ${gate_other_files[*]}"
        run_diff_line_mutants "$head_ref" "${gate_other_files[@]}" >> "$lines_file" || true
    fi

    if [[ ! -s "$lines_file" ]]; then
        log "PR #$pr: zero real mutants (cargo-mutants + diff-line) — no record posted"
        rm -f "$lines_file"
        SKIPPED=$((SKIPPED + 1))
        continue
    fi

    if post_record "$pr" "$head_sha" "$patch_id" "$lines_file"; then
        POSTED=$((POSTED + 1))
        emit "$(printf '{"ts":"%s","kind":"mutant_record_posted","pr":%s,"head":"%s","patch_id":"%s"}' \
            "$(ts)" "$pr" "$(json_str "$head_sha")" "$(json_str "$patch_id")")"
        log "PR #$pr: posted mutant-capable record for patch-id ${patch_id:0:12}"
    else
        log "PR #$pr: failed to post record comment"
        SKIPPED=$((SKIPPED + 1))
    fi
    rm -f "$lines_file"
done

emit "$(printf '{"ts":"%s","kind":"mutants_organ_tick","reviewed":%d,"posted":%d,"skipped":%d}' \
    "$(ts)" "$REVIEWED" "$POSTED" "$SKIPPED")"
log "tick done: reviewed=$REVIEWED posted=$POSTED skipped=$SKIPPED"
exit 0
