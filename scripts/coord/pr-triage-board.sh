#!/usr/bin/env bash
# scripts/coord/pr-triage-board.sh — MISSION-164 (A): stuck-PR triage board.
#
# Jeff rejected escalating stuck PRs to needs-human. A triage agent (a different
# model/session from author + review organ) answers a fixed 6-question form and
# the board applies exactly one decision: LAND | SHRINK | DEFER | KILL.
# Closes are reversible (reason comment, branch kept). Never merges, never
# weakens a gate: LAND only records a repair-priority bump.
#
# Rust-First-Bypass: gh+jq glue around an external agent command; no canonical-state mutation beyond append-only jsonl.
#
# USAGE
#   pr-triage-board.sh should-triage --held-hours H --failed-repairs N --dirty-hours H
#       rc 0 = trigger (held>=24h | repairs>=2 | dirty>=48h), rc 1 = no
#   pr-triage-board.sh validate [FILE|-]   # triage JSON -> prints decision, rc 0 iff valid
#   pr-triage-board.sh route --pr N [--gap ID] [--failed-repairs N] [--reason R]
#       rc 0 = board decided + applied; rc 3 = no triage agent (caller falls back); rc 4 = bad agent output
# ENV
#   CHUMP_TRIAGE_AGENT_CMD   command: prompt on stdin, JSON on stdout (e.g. a `claude -p` wrapper)
#   CHUMP_TRIAGE_DIR         digest dir (default .chump-locks/triage)
#   CHUMP_AMBIENT_LOG        ambient stream
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TRIAGE_DIR="${CHUMP_TRIAGE_DIR:-$REPO_ROOT/.chump-locks/triage}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
HELD_H="${CHUMP_TRIAGE_HELD_HOURS:-24}"; REPAIRS_N="${CHUMP_TRIAGE_MIN_REPAIRS:-2}"; DIRTY_H="${CHUMP_TRIAGE_DIRTY_HOURS:-48}"
command -v jq >/dev/null || { echo "jq required" >&2; exit 2; }
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
emit() { mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null; printf '%s\n' "$1" >>"$AMBIENT" 2>/dev/null || true; }

QUESTIONS=(q1_outcome q2_harm_if_unmerged q3_superseded q4_repair_cost q5_shrinkable q6_plumbing_or_user)

cmd_should_triage() {
    local held=0 rep=0 dirty=0
    while (( $# )); do case "$1" in
        --held-hours) held="$2"; shift 2 ;; --failed-repairs) rep="$2"; shift 2 ;;
        --dirty-hours) dirty="$2"; shift 2 ;; *) shift ;; esac; done
    (( held >= HELD_H || rep >= REPAIRS_N || dirty >= DIRTY_H ))
}

# validate: one decision, all 6 answers non-empty strings.
cmd_validate() {
    local src="${1:--}" j
    j="$(cat "$src" 2>/dev/null)" || return 1
    printf '%s' "$j" | jq -e --argjson qs "$(printf '%s\n' "${QUESTIONS[@]}" | jq -R . | jq -s .)" '
        (.decision | IN("LAND","SHRINK","DEFER","KILL")) and
        (.answers | type == "object") and
        ([ $qs[] as $q | (.answers[$q] | type == "string" and (gsub("\\s";"") | length > 0)) ] | all)' >/dev/null 2>&1 \
        || { echo "invalid triage output" >&2; return 1; }
    printf '%s' "$j" | jq -r '.decision'
}

prompt_for() {  # pr gap reason repairs
    cat <<P
You are the PR triage board (independent of the PR author and the review organ).
PR #$1 gap=${2:-none} routed because: $3 (failed repairs: $4).
Answer ALL six questions, then pick exactly one decision.
q1_outcome: which ranked outcome (OUTCOMES) does this serve? None = strong close signal.
q2_harm_if_unmerged: concrete evidence (alert/bug/metric) of what breaks if it never merges.
q3_superseded: duplicated/superseded by a merged or open PR or gap?
q4_repair_cost: repair attempts so far; recurring failure signature?
q5_shrinkable: can it be cut to a smaller PR that lands?
q6_plumbing_or_user: factory plumbing or user-facing outcome (30% plumbing budget)?
Reply with ONLY JSON: {"decision":"LAND|SHRINK|DEFER|KILL","rationale":"...","answers":{"q1_outcome":"...",...all six keys}}
P
}

cmd_route() {
    local pr="" gap="" reps=0 reason="stuck"
    while (( $# )); do case "$1" in
        --pr) pr="$2"; shift 2 ;; --gap) gap="$2"; shift 2 ;;
        --failed-repairs) reps="$2"; shift 2 ;; --reason) reason="$2"; shift 2 ;; *) shift ;; esac; done
    [[ -n "$pr" ]] || { echo "--pr required" >&2; return 2; }
    mkdir -p "$TRIAGE_DIR" 2>/dev/null
    # Routing is recorded BEFORE any agent runs: never needs-human, always the board.
    emit "$(jq -nc --arg ts "$(ts)" --argjson pr "$pr" --arg gap "$gap" --argjson n "$reps" --arg r "$reason" \
        '{ts:$ts,kind:"pr_triage_routed",pr:$pr,gap:$gap,failed_repairs:$n,reason:$r,label:null}')"
    [[ -n "${CHUMP_TRIAGE_AGENT_CMD:-}" ]] || { echo "no CHUMP_TRIAGE_AGENT_CMD" >&2; return 3; }
    local out dec
    out="$(prompt_for "$pr" "$gap" "$reason" "$reps" | bash -c "$CHUMP_TRIAGE_AGENT_CMD" 2>/dev/null)" || return 3
    dec="$(printf '%s' "$out" | cmd_validate -)" || return 4
    local rationale comment branch=""
    rationale="$(printf '%s' "$out" | jq -r '.rationale // ""')"
    comment="$(printf '%s' "$out" | jq -r --arg d "$dec" --arg rs "$reason" '
        "### PR triage board (MISSION-164) — decision: **\($d)**\n\nRouted: \($rs)\n\n" +
        (.answers | to_entries | map("- **\(.key)**: \(.value)") | join("\n")) +
        "\n\nRationale: \(.rationale // "n/a")\n\nCloses are reversible: the branch is kept; reopen to undo."')"
    case "$dec" in
        LAND)
            gh pr comment "$pr" --body "$comment" >/dev/null 2>&1 || true
            mkdir -p "$TRIAGE_DIR"; printf '%s\n' "$pr" >>"$TRIAGE_DIR/land-priority.txt" ;;
        SHRINK|DEFER|KILL)
            gh pr close "$pr" --comment "$comment" >/dev/null 2>&1 \
                || echo "WARN: close of #$pr failed" >&2
            if [[ -n "$gap" ]]; then
                case "$dec" in
                    SHRINK) chump gap set "$gap" --status open >/dev/null 2>&1 || true
                            chump gap reserve --domain MISSION --priority P2 --effort s \
                                --title "Narrower slice of $gap (triage SHRINK of PR #$pr)" --quiet >/dev/null 2>&1 || true ;;
                    DEFER)  chump gap set "$gap" --status open >/dev/null 2>&1 || true ;;
                    KILL)   chump gap close "$gap" --not-a-bug --reason "triage KILL PR #$pr: $rationale" >/dev/null 2>&1 || true ;;
                esac
            fi ;;
    esac
    # Daily digest (jsonl) + ambient event. Only L3 / strategic calls ever page Jeff.
    jq -nc --arg ts "$(ts)" --argjson pr "$pr" --arg gap "$gap" --arg d "$dec" --arg rs "$rationale" \
        --argjson a "$(printf '%s' "$out" | jq -c '.answers')" \
        '{ts:$ts,kind:"pr_triage_decision",pr:$pr,gap:$gap,decision:$d,rationale:$rs,answers:$a}' \
        | tee -a "$TRIAGE_DIR/digest-$(date -u +%Y-%m-%d).jsonl" >>"$AMBIENT" 2>/dev/null
    echo "$dec"
}

sub="${1:-}"; shift || true
case "$sub" in
    should-triage) cmd_should_triage "$@" ;;
    validate) cmd_validate "$@" ;;
    route) cmd_route "$@" ;;
    *) sed -n 2,22p "${BASH_SOURCE[0]}"; exit 2 ;;
esac
