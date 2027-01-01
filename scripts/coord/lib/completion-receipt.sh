#!/usr/bin/env bash
# completion-receipt.sh: worker plumbing for the Completion-Receipt Model Lock
# (m-ch1mlock). Sourced by scripts/dispatch/worker.sh and scripts/coord/bot-merge.sh.
# Policy lives in scripts/dispatch/_completion_receipt.py; this only moves text.
#
# The worker, not the agent, writes the receipt: it is stamped from the model the
# worker is about to spawn and re-applied to the PR after the agent exits.

_CR_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../dispatch" && pwd)/_completion_receipt.py"

# completion_receipt_begin <rail> <model_id>
# Exports CHUMP_COMPLETION_RECEIPT for this spawn. Reads GAP_ID and gap_json.
completion_receipt_begin() {
    CHUMP_COMPLETION_RECEIPT="$(printf '%s' "${gap_json:-}" | GAP_ID="${GAP_ID:-}" \
        python3 "$_CR_PY" stamp --rail "$1" --model-id "$2" \
        --node "${CHUMP_NODE_ID:-$(hostname -s 2>/dev/null || hostname)}")" \
        || CHUMP_COMPLETION_RECEIPT="Completion-Receipt: task_class=unknown"
    export CHUMP_COMPLETION_RECEIPT
}

# completion_receipt_verify: rc 0 when the current receipt may ship. Prints why.
completion_receipt_verify() {
    printf '%s\n' "${CHUMP_COMPLETION_RECEIPT:-}" | python3 "$_CR_PY" verify
}

# completion_receipt_body: PR body on stdin, same body carrying the receipt on
# stdout. Unchanged when no worker receipt is set (operator-run ships).
completion_receipt_body() {
    python3 "$_CR_PY" upsert
}

# completion_receipt_cloud_rail: rc 0 when src/provider_cascade.rs would refuse the
# local Ollama default because a cloud rail is configured and Ollama was not chosen.
completion_receipt_cloud_rail() {
    [[ "${OPENAI_API_KEY:-}" != sk-* ]] || return 0
    [[ "${CHUMP_WORK_BACKEND:-}" != "ollama" ]] || return 1
    [[ -z "${ANTHROPIC_API_KEY:-}${GEMINI_API_KEY:-}${GOOGLE_API_KEY:-}${MISTRAL_API_KEY:-}${CLAUDE_CODE_OAUTH_TOKEN:-}" ]] || return 0
    [[ "${CHUMP_AUTH_MODE:-}" != "oauth" ]] || return 0
    [[ ! -s "${CHUMP_OAUTH_TOKEN_FILE:-$HOME/.chump/oauth-token.json}" ]] || return 0
    case "${CHUMP_CASCADE_ENABLED:-}" in 0|false) return 1 ;; esac
    compgen -v CHUMP_PROVIDER_ | grep -E '^CHUMP_PROVIDER_[0-9]+_ENABLED$' \
        | while read -r v; do [[ "${!v}" != "1" ]] || echo on; done | grep -q on
}

# completion_receipt_local_target <pinned_model>
# Prints "<rail> <model_id>" for a chump-local spawn: the ladder's pinned model,
# else the first CHUMP_FREE_TIER_PROVIDERS entry (model@base:KEY), else OPENAI_MODEL.
completion_receipt_local_target() {
    local first="${CHUMP_FREE_TIER_PROVIDERS:-}" model="${1:-}" base rail="chump-local"
    first="${first%%,*}"
    if [[ -n "$first" ]]; then
        base="${first#*@}"
        model="${model:-${first%%@*}}"
    else
        base="${OPENAI_API_BASE:-}"
        model="${model:-${OPENAI_MODEL:-}}"
        if [[ -z "$base" ]]; then
            if completion_receipt_cloud_rail; then
                # The binary picks the rail's model at run time and ignores an Ollama
                # tag (name:size), so do not claim a model that will not run.
                case "$model" in *:*) model="" ;; esac
            else
                base="ollama"
            fi
        fi
    fi
    case "$base" in *ollama*|*:11434*|*:11435*) rail="local_ollama" ;; esac
    printf '%s %s\n' "$rail" "${model:-unresolved}"
}

# completion_receipt_settle <pr_url>
# Writes the worker's receipt into the PR body. A rejected receipt also gets an
# "Auto-merge: hold" line (honoured by arm-policy.sh) and is disarmed.
# rc 0 stamped and accepted, 1 rejected, 2 could not stamp.
completion_receipt_settle() {
    local url="${1:-}" amb="${CHUMP_AMBIENT_LOG:-${REPO_ROOT:-.}/.chump-locks/ambient.jsonl}"
    local path body reason verdict=0 stamped=0
    [[ -n "${CHUMP_COMPLETION_RECEIPT:-}" ]] || return 2
    [[ "$url" =~ ^https?://[^/]+/([^/]+/[^/]+)/pull/([0-9]+)$ ]] || return 2
    path="repos/${BASH_REMATCH[1]}/pulls/${BASH_REMATCH[2]}"
    reason="$(completion_receipt_verify)" || verdict=1
    if [[ "$verdict" -ne 0 ]]; then
        gh pr merge "$url" --disable-auto >/dev/null 2>&1 || true
        mkdir -p "$(dirname "$amb")" 2>/dev/null || true
        # scanner-anchor: "kind":"completion_receipt_rejected"
        printf '{"ts":"%s","kind":"completion_receipt_rejected","gap_id":"%s","pr_url":"%s","receipt":"%s","reason":"%s"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${GAP_ID:-}" "$url" "$CHUMP_COMPLETION_RECEIPT" "$reason" \
            >> "$amb" 2>/dev/null || true
    fi
    if body="$(gh api "$path" --jq '.body // ""' 2>/dev/null)" \
       && body="$(printf '%s' "$body" | completion_receipt_body)" \
       && gh api -X PATCH "$path" -f body="$body" >/dev/null 2>&1; then
        stamped=1
    fi
    [[ "$verdict" -eq 0 ]] || return 1
    [[ "$stamped" -eq 1 ]] || return 2
}
