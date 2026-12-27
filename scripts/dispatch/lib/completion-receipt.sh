#!/usr/bin/env bash
# completion-receipt.sh: Completion-Receipt Model Lock plumbing (m-ch1mlock).
#
# Sourced by worker.sh (stamps the receipt each cycle) and bot-merge.sh (refuses
# to ship a rejected one). All policy lives in ../_resolve_model.py.
#
# CHUMP_COMPLETION_RECEIPT carries the one-line receipt JSON from the worker to
# the ship path. It is set by the worker only; manual ships leave it unset.

_COMPLETION_RECEIPT_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/_resolve_model.py"

# Honour the fleet gh throttle when the caller has sourced it.
_completion_receipt_gh() {
    if declare -F chump_gh >/dev/null 2>&1; then
        CHUMP_GH_CALL_CRITICALITY=background chump_gh "$@"
    else
        gh "$@"
    fi
}

# completion_receipt_local_rail <base_url>
# Rail name for a chump-local run. Loopback and Ollama-port endpoints are local
# silicon; anything else is a hosted provider.
completion_receipt_local_rail() {
    case "${1:-}" in
        *ollama*|*:1143[0-9]*|*//localhost[:/]*|*//localhost|*//127.*|*//\[::1\]*) printf 'local_ollama' ;;
        *) printf 'chump-local' ;;
    esac
}

# completion_receipt_verify [receipt]: prints the verdict; rc=0 only if accepted.
completion_receipt_verify() {
    printf '%s' "${1:-${CHUMP_COMPLETION_RECEIPT:-}}" | python3 "$_COMPLETION_RECEIPT_PY" receipt-verify
}

# completion_receipt_stamp <rail> <model_id>
# Exports CHUMP_COMPLETION_RECEIPT for GAP_ID (looked up in $gap_json). If the
# stamp cannot be built the receipt becomes '{}', which verification rejects, so
# a previous cycle's receipt never leaks and a failure never ships unstamped.
completion_receipt_stamp() {
    local _node="${CHUMP_RECEIPT_NODE:-${CHUMP_NODE_ID:-$(hostname -s 2>/dev/null || hostname)}}"
    CHUMP_COMPLETION_RECEIPT="$(printf '%s' "${gap_json:-}" | GAP_ID="${GAP_ID:-}" \
        python3 "$_COMPLETION_RECEIPT_PY" receipt-stamp \
        --node "$_node" --rail "${1:-}" --model-id "${2:-}" 2>/dev/null)" \
        || CHUMP_COMPLETION_RECEIPT='{}'
    export CHUMP_COMPLETION_RECEIPT
}

# completion_receipt_stamp_pr <pr_number|pr_url>
# Writes the receipt line into the PR body (idempotent). Covers PRs the agent
# opened with plain `gh pr create`. A rejected receipt also disarms auto-merge.
completion_receipt_stamp_pr() {
    [[ -n "${CHUMP_COMPLETION_RECEIPT:-}" && -n "${1:-}" ]] || return 0
    local _path _body _new _rc=0
    if [[ "$1" =~ ^https?://[^/]+/([^/]+/[^/]+)/pull/([0-9]+) ]]; then
        _path="repos/${BASH_REMATCH[1]}/pulls/${BASH_REMATCH[2]}"
    elif [[ "$1" =~ ^[0-9]+$ ]]; then
        _path="repos/{owner}/{repo}/pulls/$1"
    else
        return 1
    fi
    if ! completion_receipt_verify >/dev/null 2>&1; then
        _completion_receipt_gh pr merge "$1" --disable-auto >/dev/null 2>&1 || true
        _rc=1
    fi
    _body="$(_completion_receipt_gh api "$_path" --jq '.body // ""' 2>/dev/null)" || return 1
    _new="$(printf '%s' "$_body" | python3 "$_COMPLETION_RECEIPT_PY" receipt-upsert \
        --receipt "$CHUMP_COMPLETION_RECEIPT")" || return 1
    if [[ "$_new" != "$_body" ]]; then
        _completion_receipt_gh api -X PATCH "$_path" -f body="$_new" >/dev/null 2>&1 || return 1
    fi
    return "$_rc"
}
