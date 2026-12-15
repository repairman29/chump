#!/usr/bin/env bash
# mutants-organ-tick.sh — RESILIENT-2219 / RESILIENT-2332: the mutant-capable
# reviewer the review organ (scripts/dispatch/review-organ-tick.sh,
# CREDIBLE-1542/1600) has been waiting for since it shipped.
# mutant_record_satisfies() already knows how to ACCEPT a record
# (CREDIBLE-1600/1603); this organ closes that loop end to end.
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
#       holds on):
#       - for Rust gate files (*.rs under crates/), `git fetch` the PR head
#         into a throwaway local worktree and run `cargo mutants` scoped to
#         those files, bounded by a wall-clock budget (`timeout`). Read
#         cargo-mutants' own result lists (mutants.out/{caught,missed,
#         timeout,unviable}.txt) — never guess from free-form stdout;
#       - RESILIENT-2332: for non-Rust ship-gate files (shell/YAML/git-hooks,
#         e.g. scripts/coord/bot-merge.sh, .github/workflows/*.yml) OR when
#         `cargo mutants` ran cleanly on a Rust gate file and found zero
#         mutatable functions (e.g. static table rows in preflight.rs), run
#         the bounded deterministic diff-line mutant runner
#         (scripts/dispatch/_diff_line_mutants.py) against the PR's candidate
#         `scripts/ci/test-*.sh` scripts inside an isolated worktree. If
#         `cargo mutants` itself errored or is absent on a Rust gate file,
#         NEVER fall back — fail closed;
#   (d) post ONE comment in the exact marker shape mutant_record_satisfies()
#       parses: a line naming the record, `head: <sha>`, `patch-id: <id>`, and
#       one line per real mutant ending `KILLED` (caught) or `SURVIVED`
#       (missed/timeout). Unviable mutants are never real mutants and dropped;
#   (e) if the runner is absent, errors, baseline fails, no candidate tests
#       exist, or zero real mutants are produced, post NOTHING — fail closed,
#       exactly like the review organ's own "NOT RUN" hold. A record is a
#       positive claim; an absent claim leaves the status quo (held), never a
#       false pass.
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
DIFF_LINE_MUTANTS_BIN="$SELF_DIR/_diff_line_mutants.py"
BUDGET_SECS=900          # wall-clock cap per PR (15 min) — a CLI arg, never env.
DIFF_BUDGET_SECS=300     # wall-clock cap per PR for diff-line runner (5 min) — CLI arg, never env.
declare -a ONLY_PRS=()
while (( $# )); do
    case "$1" in
        --self-login)            SELF_LOGIN="${2:-}"; shift 2 ;;
        --repo)                  REPO="${2:-}"; shift 2 ;;
        --pr)                    ONLY_PRS+=("${2:-}"); shift 2 ;;
        --cargo-mutants-bin)     CARGO_MUTANTS_BIN="${2:-}"; shift 2 ;;
        --diff-line-mutants-bin) DIFF_LINE_MUTANTS_BIN="${2:-}"; shift 2 ;;
        --budget-secs)           BUDGET_SECS="${2:-}"; shift 2 ;;
        --diff-budget-secs)      DIFF_BUDGET_SECS="${2:-}"; shift 2 ;;
        -h|--help)               sed -n '2,48p' "$0"; exit 0 ;;
        *)                       echo "[mutants-organ] unknown argument '$1'" >&2; exit 2 ;;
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

# ship_gate_files <pr> — prints (one per line) ALL touched files matching
# CHUMP_SHIP_GATE_GLOBS (Rust, shell, git hooks, workflows).
ship_gate_files() {
    local pr="$1" files f glob matched
    files="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json files --jq '.files[].path' 2>/dev/null)" || return 1
    [[ -n "$files" ]] || return 1
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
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

# mutatable_gate_files <pr> — prints (one per line) the touched files that are
# BOTH a declared ship gate (CHUMP_SHIP_GATE_GLOBS) AND something cargo-mutants
# can act on (a *.rs file).
mutatable_gate_files() {
    local pr="$1" f
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in
            *.rs) printf '%s\n' "$f" ;;
        esac
    done < <(ship_gate_files "$pr")
}

# checkout_pr_worktree <pr> <head-ref> — fetches the PR head into FETCH_HEAD
# (without touching origin/* refs) and checks out an isolated detached worktree.
checkout_pr_worktree() {
    local pr="$1" head_ref="$2" worktree
    worktree="$(mktemp -d "${TMPDIR:-/tmp}/mutants-organ.XXXXXX")" || return 1
    if ! git fetch -q origin "$head_ref" 2>/dev/null; then
        if ! git fetch -q origin "pull/${pr}/head" 2>/dev/null; then
            rm -rf "$worktree"; return 1
        fi
    fi
    if ! git worktree add -q --detach "$worktree" FETCH_HEAD 2>/dev/null; then
        rm -rf "$worktree"; return 1
    fi
    printf '%s' "$worktree"
}

# run_cargo_mutants <pr> <head-ref> <file1> [file2 ...] — runs cargo-mutants
# scoped to the given files against the given ref, bounded by BUDGET_SECS wall
# clock. Prints the path to the worktree (containing mutants.out) on success;
# prints nothing and returns non-zero when the binary is absent, the run errors,
# or the budget expires.
run_cargo_mutants() {
    local pr="$1" head_ref="$2"; shift 2
    local -a files=("$@")
    command -v "$CARGO_MUTANTS_BIN" >/dev/null 2>&1 || { log "cargo-mutants binary absent — cannot produce a record" >&2; return 1; }

    local worktree
    worktree="$(checkout_pr_worktree "$pr" "$head_ref")" || return 1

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
        log "cargo-mutants produced no result lists in $worktree (rc=$rc) — cannot produce a record" >&2
        git worktree remove --force "$worktree" >/dev/null 2>&1 || rm -rf "$worktree"
        return 1
    fi
    printf '%s' "$worktree"
}

# diff_line_test_scripts <pr> <worktree> <gate-file1> [gate-file2 ...] —
# discovers candidate `scripts/ci/test-*.sh` scripts for RESILIENT-2332:
#   1. every `scripts/ci/test-*.sh` touched by the PR and present in worktree;
#   2. targeted fast structural gate tests when a known core gate is touched:
#      - crates/chump-preflight/src/preflight.rs -> test-preflight-ci-parity.sh
#      - scripts/coord/bot-merge.sh (when PR touched no test-*.sh) -> test-arm-policy.sh
#      - scripts/git-hooks/* (when PR touched no test-*.sh) -> test-pre-push-preflight-hook.sh
#      - .github/workflows/* (when PR touched no test-*.sh) -> test-chump-gap-reserve-acceptance-criteria.sh
diff_line_test_scripts() {
    local pr="$1" worktree="$2"; shift 2
    local -a gates=("$@")
    local files f g
    local -a candidates=()
    local pr_test_count=0

    files="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json files --jq '.files[].path' 2>/dev/null || true)"
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in
            scripts/ci/test-*.sh)
                if [[ -f "$worktree/$f" ]]; then
                    candidates+=("$f")
                    pr_test_count=$((pr_test_count + 1))
                fi
                ;;
        esac
    done <<< "$files"

    for g in "${gates[@]}"; do
        case "$g" in
            crates/chump-preflight/src/preflight.rs)
                [[ -f "$worktree/scripts/ci/test-preflight-ci-parity.sh" ]] \
                    && candidates+=("scripts/ci/test-preflight-ci-parity.sh")
                ;;
            scripts/coord/bot-merge.sh)
                if (( pr_test_count == 0 )) && [[ -f "$worktree/scripts/ci/test-arm-policy.sh" ]]; then
                    candidates+=("scripts/ci/test-arm-policy.sh")
                fi
                ;;
            scripts/git-hooks/*)
                if (( pr_test_count == 0 )) && [[ -f "$worktree/scripts/ci/test-pre-push-preflight-hook.sh" ]]; then
                    candidates+=("scripts/ci/test-pre-push-preflight-hook.sh")
                fi
                ;;
            .github/workflows/*)
                if (( pr_test_count == 0 )) && [[ -f "$worktree/scripts/ci/test-chump-gap-reserve-acceptance-criteria.sh" ]]; then
                    candidates+=("scripts/ci/test-chump-gap-reserve-acceptance-criteria.sh")
                fi
                ;;
        esac
    done

    # Deduplicate preserving order.
    local seen="" c
    for c in "${candidates[@]}"; do
        case "|$seen|" in
            *"|$c|"*) continue ;;
            *) seen="${seen}|$c"; printf '%s\n' "$c" ;;
        esac
    done
}

# run_diff_line_mutants <pr> <head-ref> <lines-file> <gate-file1> [...] —
# RESILIENT-2332: runs deterministic diff-line mutations inside an isolated
# worktree against the PR's candidate test scripts and writes KILLED/SURVIVED
# lines to <lines-file>. Returns 0 only when the runner exits 0 and emits at
# least one mutant line; fails closed otherwise.
run_diff_line_mutants() {
    local pr="$1" head_ref="$2" lines_file="$3"; shift 3
    local -a gates=("$@")
    (( ${#gates[@]} > 0 )) || return 1
    if [[ ! -r "$DIFF_LINE_MUTANTS_BIN" ]]; then
        log "PR #$pr: diff-line mutant runner missing ($DIFF_LINE_MUTANTS_BIN) — fail closed"
        return 1
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        log "PR #$pr: python3 missing — cannot run diff-line mutants"
        return 1
    fi

    local diff_file err_file worktree=""
    diff_file="$(mktemp)"
    err_file="$(mktemp)"
    if ! GH pr diff "$pr" ${REPO:+--repo "$REPO"} > "$diff_file" 2>/dev/null || [[ ! -s "$diff_file" ]]; then
        log "PR #$pr: empty or unreadable PR diff — fail closed"
        rm -f "$diff_file" "$err_file"
        return 1
    fi

    worktree="$(checkout_pr_worktree "$pr" "$head_ref")" || {
        log "PR #$pr: could not checkout PR worktree for diff-line mutants — fail closed"
        rm -f "$diff_file" "$err_file"
        return 1
    }

    local -a tests=()
    mapfile -t tests < <(diff_line_test_scripts "$pr" "$worktree" "${gates[@]}")
    if (( ${#tests[@]} == 0 )); then
        log "PR #$pr: no candidate scripts/ci/test-*.sh for diff-line mutation — stays held (fail closed)"
        git worktree remove --force "$worktree" >/dev/null 2>&1 || rm -rf "$worktree"
        rm -f "$diff_file" "$err_file"
        return 1
    fi

    local eff_budget="$DIFF_BUDGET_SECS"
    if (( BUDGET_SECS < eff_budget )); then
        eff_budget="$BUDGET_SECS"
    fi

    local -a py_args=(
        --worktree "$worktree"
        --diff-file "$diff_file"
        --budget-secs "$eff_budget"
    )
    local g t
    for g in "${gates[@]}"; do py_args+=(--gate-file "$g"); done
    for t in "${tests[@]}"; do py_args+=(--test-script "$t"); done

    local rc=0
    python3 "$DIFF_LINE_MUTANTS_BIN" "${py_args[@]}" > "$lines_file" 2>"$err_file" || rc=$?
    if (( rc != 0 )) || [[ ! -s "$lines_file" ]]; then
        local diag
        diag="$(tr '\n' ' ' < "$err_file" | cut -c1-300)"
        log "PR #$pr: diff-line mutant runner produced no record (rc=$rc): ${diag:-no output}"
        : > "$lines_file"
        rc=1
    fi

    git worktree remove --force "$worktree" >/dev/null 2>&1 || rm -rf "$worktree"
    rm -f "$diff_file" "$err_file"
    return "$rc"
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

    mapfile -t all_gate_files < <(ship_gate_files "$pr")
    if (( ${#all_gate_files[@]} == 0 )); then
        log "PR #$pr: no ship-gate file touched — nothing this organ needs to mutate; skip"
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

    mapfile -t gate_rs_files < <(mutatable_gate_files "$pr")
    lines_file="$(mktemp)"

    if (( ${#gate_rs_files[@]} > 0 )); then
        log "PR #$pr: running cargo-mutants on ${gate_rs_files[*]} (budget ${BUDGET_SECS}s)"
        cm_rc=0
        mutants_out="$(run_cargo_mutants "$pr" "$head_ref" "${gate_rs_files[@]}")" || cm_rc=$?
        if (( cm_rc != 0 )) || [[ -z "$mutants_out" ]] || [[ ! -d "$mutants_out/mutants.out" ]]; then
            # cargo-mutants errored or is absent on a Rust gate file — fail closed,
            # never bypass cargo-mutants via the diff-line fallback.
            rm -f "$lines_file"
            SKIPPED=$((SKIPPED + 1))
            continue
        fi
        build_record_lines "$mutants_out/mutants.out" > "$lines_file"
        git worktree remove --force "$mutants_out" >/dev/null 2>&1 || rm -rf "$mutants_out"

        if [[ ! -s "$lines_file" ]]; then
            log "PR #$pr: cargo-mutants ran cleanly with zero real mutants — falling back to diff-line runner (RESILIENT-2332)"
            run_diff_line_mutants "$pr" "$head_ref" "$lines_file" "${all_gate_files[@]}" || true
        fi
    else
        log "PR #$pr: non-Rust ship-gate file(s) (${all_gate_files[*]}) — running diff-line mutant runner (RESILIENT-2332)"
        run_diff_line_mutants "$pr" "$head_ref" "$lines_file" "${all_gate_files[@]}" || true
    fi

    if [[ ! -s "$lines_file" ]]; then
        log "PR #$pr: zero real mutants produced — no record posted"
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
