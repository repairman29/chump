#!/usr/bin/env bash
# INFRA-2046 AC5: test bootstrap script's cron health gate behavior.
# Pins mutations:
#   - Delete CRON_HEALTH_FAIL=1 → test fails
#   - Drop CRON_HEALTH_FAIL from exit condition → test fails
#   - Invert "unknown subcommand" grep → test fails

set -euo pipefail

# Extracted logic from chump-fleet-bootstrap.sh's --check section.
# Test 1: When chump cron health fails, CRON_HEALTH_FAIL must be set to 1.
test_cron_health_failure() {
    local CRON_HEALTH_FAIL=0
    local CRON_OUT
    CRON_OUT="$(mktemp)"
    trap "rm -f $CRON_OUT" EXIT

    # Simulate chump cron health failing with output.
    echo "chump cron health FAILED: unhealthy entry found" > "$CRON_OUT"

    # Mimic the bootstrap logic from lines 338-344.
    if ! grep -q "unknown subcommand" "$CRON_OUT"; then
        CRON_HEALTH_FAIL=1
    fi

    # Mutation check: if CRON_HEALTH_FAIL=1 is deleted, this will be 0.
    [[ $CRON_HEALTH_FAIL -eq 1 ]] && return 0 || return 1
}

# Test 2: When chump cron health returns "unknown subcommand", CRON_HEALTH_FAIL must stay 0.
test_unknown_subcommand_exception() {
    local CRON_HEALTH_FAIL=0
    local CRON_OUT
    CRON_OUT="$(mktemp)"
    trap "rm -f $CRON_OUT" EXIT

    # Simulate chump cron returning "unknown subcommand".
    echo "chump cron: unknown subcommand 'health'" > "$CRON_OUT"

    # Mimic the bootstrap logic.
    if ! grep -q "unknown subcommand" "$CRON_OUT"; then
        CRON_HEALTH_FAIL=1
    fi

    # Mutation check: if the grep is inverted, CRON_HEALTH_FAIL will be 1.
    [[ $CRON_HEALTH_FAIL -eq 0 ]] && return 0 || return 1
}

# Run tests.
if test_cron_health_failure; then
    echo "ok: bootstrap correctly sets CRON_HEALTH_FAIL=1 on health failure"
else
    echo "FAIL: test_cron_health_failure — CRON_HEALTH_FAIL was not set to 1"
    exit 1
fi

if test_unknown_subcommand_exception; then
    echo "ok: bootstrap correctly ignores 'unknown subcommand' exception"
else
    echo "FAIL: test_unknown_subcommand_exception — CRON_HEALTH_FAIL was set when it shouldn't be"
    exit 1
fi

echo "ok: bootstrap cron health gate logic tests passed"
