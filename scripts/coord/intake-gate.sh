#!/usr/bin/env bash
# scripts/coord/intake-gate.sh — MISSION-164 (B): upstream work-worth gate.
# Same questions as the PR triage board (Q1 outcome fit, Q2 harm-if-skipped
# evidence, Q3 duplicate, Q6 plumbing budget) applied at gap reserve / decompose
# / mission-intake time. Failures are PARKED as 'unjustified' (append-only
# ledger), not dispatched. Gates are never weakened: this only adds a filter.
#
# Rust-First-Bypass: small jq/jsonl glue; the canonical gap store is untouched.
#
# USAGE
#   intake-gate.sh check --gap ID [--title T] [--outcome O] [--evidence E] [--duplicate-of ID] [--plumbing]
#       rc 0 = justified (dispatchable), rc 10 = parked 'unjustified'
#   intake-gate.sh is-dispatchable --gap ID   rc 0 unless the ledger's latest verdict is parked
# ENV  CHUMP_INTAKE_LEDGER (default .chump-locks/triage/intake-ledger.jsonl)
#      CHUMP_PLUMBING_BUDGET_PCT (30)  CHUMP_INTAKE_PLUMBING_PCT (current plumbing share; default 0)
#      CHUMP_INTAKE_KNOWN_OUTCOMES  file with one valid outcome id per line (optional; else `chump outcome list`)
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LEDGER="${CHUMP_INTAKE_LEDGER:-$REPO_ROOT/.chump-locks/triage/intake-ledger.jsonl}"
command -v jq >/dev/null || { echo "jq required" >&2; exit 2; }
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

outcome_known() {
    local o="$1"
    if [[ -n "${CHUMP_INTAKE_KNOWN_OUTCOMES:-}" ]]; then grep -qxF "$o" "$CHUMP_INTAKE_KNOWN_OUTCOMES"; return; fi
    command -v chump >/dev/null 2>&1 || return 0   # cannot verify -> do not park on infra absence
    chump outcome list 2>/dev/null | awk '{print $1}' | grep -qxF "$o"
}

cmd_check() {
    local gap="" title="" outcome="" evidence="" dup="" plumbing=0
    while (( $# )); do case "$1" in
        --gap) gap="$2"; shift 2 ;; --title) title="$2"; shift 2 ;; --outcome) outcome="$2"; shift 2 ;;
        --evidence) evidence="$2"; shift 2 ;; --duplicate-of) dup="$2"; shift 2 ;;
        --plumbing) plumbing=1; shift ;; *) shift ;; esac; done
    [[ -n "$gap" ]] || { echo "--gap required" >&2; return 2; }
    local fails=()
    [[ -n "$outcome" ]] && outcome_known "$outcome" || fails+=("Q1: no ranked-outcome mapping")
    [[ -n "${evidence//[[:space:]]/}" ]] || fails+=("Q2: no concrete harm-if-skipped evidence")
    [[ -z "$dup" ]] || fails+=("Q3: duplicates/superseded by $dup")
    if (( plumbing )) && (( ${CHUMP_INTAKE_PLUMBING_PCT:-0} >= ${CHUMP_PLUMBING_BUDGET_PCT:-30} )); then
        fails+=("Q6: plumbing budget exhausted")
    fi
    mkdir -p "$(dirname "$LEDGER")" 2>/dev/null
    local verdict=justified reasons="[]"
    if (( ${#fails[@]} )); then verdict=parked; reasons="$(printf '%s\n' "${fails[@]}" | jq -R . | jq -sc .)"; fi
    jq -nc --arg ts "$(ts)" --arg g "$gap" --arg t "$title" --arg v "$verdict" --argjson r "$reasons" \
        '{ts:$ts,kind:"intake_verdict",gap:$g,title:$t,verdict:$v,status:(if $v=="parked" then "unjustified" else "ok" end),reasons:$r}' >>"$LEDGER"
    if [[ "$verdict" == parked ]]; then echo "PARKED unjustified: $gap — ${fails[*]}" >&2; return 10; fi
    echo "justified: $gap"
}

cmd_is_dispatchable() {
    local gap=""; while (( $# )); do case "$1" in --gap) gap="$2"; shift 2 ;; *) shift ;; esac; done
    [[ -f "$LEDGER" ]] || return 0
    local v; v="$(jq -r --arg g "$gap" 'select(.gap==$g) | .verdict' "$LEDGER" 2>/dev/null | tail -n1)"
    [[ "$v" != parked ]]
}

sub="${1:-}"; shift || true
case "$sub" in
    check) cmd_check "$@" ;;
    is-dispatchable) cmd_is_dispatchable "$@" ;;
    *) sed -n 2,16p "${BASH_SOURCE[0]}"; exit 2 ;;
esac
