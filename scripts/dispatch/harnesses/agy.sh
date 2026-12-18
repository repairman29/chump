#!/usr/bin/env bash
# RESILIENT-1443 / INFRA-8660: Antigravity (Google AI Ultra 20x) harness.
# Spawns via the 'agy' CLI (CHUMP_AGY_BIN override -> ~/.local/bin/agy -> agy)
# with normalized Gemini 4 / Antigravity model IDs and the inline briefing prompt.
if [[ -n "${CHUMP_AGY_BIN:-}" && -x "${CHUMP_AGY_BIN}" ]]; then
    HARNESS_SPAWN_PROGRAM="${CHUMP_AGY_BIN}"
elif [[ -n "${HOME:-}" && -x "${HOME}/.local/bin/agy" ]]; then
    HARNESS_SPAWN_PROGRAM="${HOME}/.local/bin/agy"
else
    HARNESS_SPAWN_PROGRAM="agy"
fi
HARNESS_SPAWN_MODE="agy-prompt"
HARNESS_GIT_EMAIL=""    # inherit repo default identity
HARNESS_GIT_NAME=""
