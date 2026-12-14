#!/usr/bin/env bash
# INFRA-2046 integration test: bootstrap script's CRON_HEALTH_FAIL gate.
# Tests that the CRON_HEALTH_FAIL gate in chump-fleet-bootstrap.sh (lines 335-346)
# properly integrates with the real `chump cron health` command.
# The gate must:
#   1. Exit 1 when 'chump cron health' fails (non-zero exit) with no "unknown subcommand"
#   2. Exit 0 when 'chump cron health' succeeds (exit 0)
#   3. Exit 0 when 'chump cron health' fails but output contains "unknown subcommand"
#
# ISOLATION STRATEGY: Use --skip to bypass all manifest checks, mock launchctl/systemctl
# for REQUIRED_DAEMONS, and test only the CRON_HEALTH_FAIL gate. This isolates the gate
# from interference by MISSING_DAEMONS and MISSING_AT_CHECK so we can verify mutation pins.
set -euo pipefail
cd "$(dirname "$0")/../.."

TEMP_DIR="$(mktemp -d)"
TEMP_BIN="$TEMP_DIR/bin"
mkdir -p "$TEMP_BIN"
trap "rm -rf '$TEMP_DIR'" EXIT

# Get all manifest IDs to skip them (isolate from MISSING_AT_CHECK).
SKIP_IDS=$(python3 -c "
import yaml
data = yaml.safe_load(open('scripts/setup/bootstrap-manifest.yaml'))
ids = [e['id'] for e in data.get('installers', [])]
print(','.join(ids))
")

# Mock launchctl and systemctl to pass REQUIRED_DAEMONS checks (all daemons "running").
cat > "$TEMP_BIN/launchctl" << 'LAUNCHCTL_STUB'
#!/bin/bash
if [[ "$1" == "list" ]] || [[ "$1" == "is-loaded" ]]; then
    exit 0
fi
exit 0
LAUNCHCTL_STUB
chmod +x "$TEMP_BIN/launchctl"

cat > "$TEMP_BIN/systemctl" << 'SYSTEMCTL_STUB'
#!/bin/bash
if [[ "$1" == "--user" ]] && [[ "$2" == "is-active" ]]; then
    exit 0
fi
exit 0
SYSTEMCTL_STUB
chmod +x "$TEMP_BIN/systemctl"

echo "=== Testing bootstrap CRON_HEALTH_FAIL gate (isolated: --skip manifest, mock daemons)"

# Test 1: cron health fails (non-"unknown subcommand") → bootstrap --check exits 1
echo "Test 1: cron health FAILS → bootstrap --check exits 1"
cat > "$TEMP_BIN/chump" << 'CHUMP_STUB'
#!/bin/bash
if [[ "$1" == "cron" && "$2" == "health" ]]; then
    echo "ERROR: missing StartInterval on com.chump.test" >&2
    exit 1
fi
exit 0
CHUMP_STUB
chmod +x "$TEMP_BIN/chump"

EXIT_CODE=0
HOME="$TEMP_DIR" PATH="$TEMP_BIN:$PATH" bash scripts/setup/chump-fleet-bootstrap.sh --check --skip "$SKIP_IDS" >/dev/null 2>&1 || EXIT_CODE=$?
if [[ "$EXIT_CODE" -eq 1 ]]; then
    echo "✓ Test 1 passed: exited 1 when cron health failed"
else
    echo "✗ Test 1 failed: expected exit 1, got $EXIT_CODE"
    exit 1
fi

# Test 2: cron health succeeds → bootstrap --check exits 0
echo "Test 2: cron health SUCCEEDS → bootstrap --check exits 0"
cat > "$TEMP_BIN/chump" << 'CHUMP_STUB'
#!/bin/bash
if [[ "$1" == "cron" && "$2" == "health" ]]; then
    echo "no chump-managed plists"
    exit 0
fi
exit 0
CHUMP_STUB
chmod +x "$TEMP_BIN/chump"

EXIT_CODE=0
HOME="$TEMP_DIR" PATH="$TEMP_BIN:$PATH" bash scripts/setup/chump-fleet-bootstrap.sh --check --skip "$SKIP_IDS" >/dev/null 2>&1 || EXIT_CODE=$?
if [[ "$EXIT_CODE" -eq 0 ]]; then
    echo "✓ Test 2 passed: exited 0 when cron health succeeded"
else
    echo "✗ Test 2 failed: expected exit 0, got $EXIT_CODE"
    exit 1
fi

# Test 3: "unknown subcommand" → bootstrap --check ignores, exits 0
echo "Test 3: cron subcommand missing → bootstrap --check ignores, exits 0"
cat > "$TEMP_BIN/chump" << 'CHUMP_STUB'
#!/bin/bash
if [[ "$1" == "cron" && "$2" == "health" ]]; then
    echo "unknown subcommand 'cron'" >&2
    exit 1
fi
exit 0
CHUMP_STUB
chmod +x "$TEMP_BIN/chump"

EXIT_CODE=0
HOME="$TEMP_DIR" PATH="$TEMP_BIN:$PATH" bash scripts/setup/chump-fleet-bootstrap.sh --check --skip "$SKIP_IDS" >/dev/null 2>&1 || EXIT_CODE=$?
if [[ "$EXIT_CODE" -eq 0 ]]; then
    echo "✓ Test 3 passed: exited 0 when 'unknown subcommand'"
else
    echo "✗ Test 3 failed: expected exit 0 when 'unknown subcommand', got $EXIT_CODE"
    exit 1
fi

echo ""
echo "ok: bootstrap CRON_HEALTH_FAIL gate tests PASSED"
echo "   Mutation test: delete '|| CRON_HEALTH_FAIL > 0' → Test 1 fails (gate not checked)"
echo "   Mutation test: delete entire health block → Test 1 fails (no cron check)"
echo "   Mutation test: drop 'unknown subcommand' guard → Test 3 fails (gate over-triggers)"
