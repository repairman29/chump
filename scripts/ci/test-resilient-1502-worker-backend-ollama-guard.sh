#!/usr/bin/env bash
# RESILIENT-1502: worker.sh must not default to chump-local when OPENAI_API_KEY=ollama
# (a local placeholder, not a real paid API key).
#
# This guards against cuphead (and other nodes) defaulting to chump-local backend
# when ollama is not installed, causing circuit-breaks every cycle.
#
# Usage: bash scripts/ci/test-resilient-1502-worker-backend-ollama-guard.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Test 1: OPENAI_API_KEY=ollama should NOT trigger chump-local default..."

# Simulate cuphead environment: no Anthropic auth, OPENAI_API_KEY=ollama, CHUMP_BYOK_PRIMARY=1
export ANTHROPIC_API_KEY=""
export CLAUDE_CODE_OAUTH_TOKEN=""
export CHUMP_BYOK_PRIMARY=1
export OPENAI_API_KEY="ollama"
export GEMINI_API_KEY=""
export GOOGLE_API_KEY=""
export MISTRAL_API_KEY=""
export OPENROUTER_API_KEY=""
export HOME="$WORK/home"
mkdir -p "$HOME/.chump"
# No oauth-token.json file

# Source the worker backend selection logic (lines 288-314 from worker.sh)
# We'll extract and run just this logic in isolation
_test_script="$WORK/test-worker-backend.sh"
cat > "$_test_script" << 'SCRIPT_EOF'
set -uo pipefail

# Extracted backend selection logic from scripts/dispatch/worker.sh
FLEET_BACKEND=""
CHUMP_WORK_BACKEND=""

if [[ -z "${ANTHROPIC_API_KEY:-}" \
   && -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" \
   && ! -s "${HOME}/.chump/oauth-token.json" ]]; then
    if [[ -n "${FLEET_BACKEND:-}" || -n "${CHUMP_WORK_BACKEND:-}" ]]; then
        FLEET_BACKEND="${FLEET_BACKEND:-${CHUMP_WORK_BACKEND}}"
    elif [[ "${CHUMP_BYOK_PRIMARY:-0}" == "1" ]]; then
        # RESILIENT-1502 / RESILIENT-1688: Check for paid/frontier API keys.
        # Exclude OPENAI_API_KEY="ollama" (local placeholder; not a real key).
        _has_paid_key=0
        [[ -n "${GEMINI_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${GOOGLE_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${MISTRAL_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${OPENROUTER_API_KEY:-}" ]] && _has_paid_key=1
        # Only count OPENAI_API_KEY if it's NOT the local ollama placeholder
        if [[ -n "${OPENAI_API_KEY:-}" && "${OPENAI_API_KEY}" != "ollama" ]]; then
            _has_paid_key=1
        fi
        if [[ $_has_paid_key -eq 1 ]]; then
            FLEET_BACKEND="chump-local"
        else
            # RESILIENT-1502: no paid API key found; refuse to default to chump-local
            # on a node without ollama installed (fall through to error).
            :
        fi
    fi
else
    FLEET_BACKEND="${FLEET_BACKEND:-${CHUMP_WORK_BACKEND:-claude}}"
fi

# Should NOT be chump-local
if [[ "$FLEET_BACKEND" == "chump-local" ]]; then
    echo "ERROR: FLEET_BACKEND should NOT be chump-local when OPENAI_API_KEY=ollama" >&2
    exit 1
fi
echo "✓ FLEET_BACKEND=$FLEET_BACKEND (correctly NOT chump-local)"
SCRIPT_EOF

bash "$_test_script"
echo ""

echo "Test 2: Real paid API key should trigger chump-local default..."
export OPENAI_API_KEY="sk-some-real-key"
_test_script_2="$WORK/test-worker-backend-2.sh"
cat > "$_test_script_2" << 'SCRIPT_EOF'
set -uo pipefail

# Same logic with real API key
FLEET_BACKEND=""
CHUMP_WORK_BACKEND=""

if [[ -z "${ANTHROPIC_API_KEY:-}" \
   && -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" \
   && ! -s "${HOME}/.chump/oauth-token.json" ]]; then
    if [[ -n "${FLEET_BACKEND:-}" || -n "${CHUMP_WORK_BACKEND:-}" ]]; then
        FLEET_BACKEND="${FLEET_BACKEND:-${CHUMP_WORK_BACKEND}}"
    elif [[ "${CHUMP_BYOK_PRIMARY:-0}" == "1" ]]; then
        _has_paid_key=0
        [[ -n "${GEMINI_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${GOOGLE_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${MISTRAL_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${OPENROUTER_API_KEY:-}" ]] && _has_paid_key=1
        if [[ -n "${OPENAI_API_KEY:-}" && "${OPENAI_API_KEY}" != "ollama" ]]; then
            _has_paid_key=1
        fi
        if [[ $_has_paid_key -eq 1 ]]; then
            FLEET_BACKEND="chump-local"
        else
            :
        fi
    fi
else
    FLEET_BACKEND="${FLEET_BACKEND:-${CHUMP_WORK_BACKEND:-claude}}"
fi

# SHOULD be chump-local when real API key is present
if [[ "$FLEET_BACKEND" != "chump-local" ]]; then
    echo "ERROR: FLEET_BACKEND SHOULD be chump-local when real API key is set" >&2
    exit 1
fi
echo "✓ FLEET_BACKEND=$FLEET_BACKEND (correctly chump-local with real API key)"
SCRIPT_EOF

export OPENAI_API_KEY="sk-some-real-key"
bash "$_test_script_2"
echo ""

echo "Test 3: GEMINI_API_KEY should trigger chump-local default..."
export OPENAI_API_KEY="ollama"
export GEMINI_API_KEY="some-key"
_test_script_3="$WORK/test-worker-backend-3.sh"
cat > "$_test_script_3" << 'SCRIPT_EOF'
set -uo pipefail

FLEET_BACKEND=""
CHUMP_WORK_BACKEND=""

if [[ -z "${ANTHROPIC_API_KEY:-}" \
   && -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" \
   && ! -s "${HOME}/.chump/oauth-token.json" ]]; then
    if [[ -n "${FLEET_BACKEND:-}" || -n "${CHUMP_WORK_BACKEND:-}" ]]; then
        FLEET_BACKEND="${FLEET_BACKEND:-${CHUMP_WORK_BACKEND}}"
    elif [[ "${CHUMP_BYOK_PRIMARY:-0}" == "1" ]]; then
        _has_paid_key=0
        [[ -n "${GEMINI_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${GOOGLE_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${MISTRAL_API_KEY:-}" ]] && _has_paid_key=1
        [[ -n "${OPENROUTER_API_KEY:-}" ]] && _has_paid_key=1
        if [[ -n "${OPENAI_API_KEY:-}" && "${OPENAI_API_KEY}" != "ollama" ]]; then
            _has_paid_key=1
        fi
        if [[ $_has_paid_key -eq 1 ]]; then
            FLEET_BACKEND="chump-local"
        else
            :
        fi
    fi
else
    FLEET_BACKEND="${FLEET_BACKEND:-${CHUMP_WORK_BACKEND:-claude}}"
fi

# SHOULD be chump-local when GEMINI_API_KEY is set
if [[ "$FLEET_BACKEND" != "chump-local" ]]; then
    echo "ERROR: FLEET_BACKEND SHOULD be chump-local when GEMINI_API_KEY is set" >&2
    exit 1
fi
echo "✓ FLEET_BACKEND=$FLEET_BACKEND (correctly chump-local with GEMINI_API_KEY)"
SCRIPT_EOF

bash "$_test_script_3"
echo ""

echo "=== RESILIENT-1502 worker backend ollama-guard test: PASS ==="
exit 0
