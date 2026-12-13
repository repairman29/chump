#!/usr/bin/env bash
# INFRA-2046 integration test: bootstrap script's CRON_HEALTH_FAIL gate.
# Tests that:
# 1. bootstrap --check exits 0 when chump cron health succeeds
# 2. bootstrap --check exits 1 when chump cron health fails (excluding unknown-subcommand)
# 3. bootstrap --check ignores "unknown subcommand" errors (backward compat)
set -euo pipefail
cd "$(dirname "$0")/../.."

TEMP_DIR="$(mktemp -d)"
trap "rm -rf '$TEMP_DIR'" EXIT

# Test 1: Mock chump command that returns success
TEST_STUB="$TEMP_DIR/chump-success"
cat > "$TEST_STUB" << 'EOF'
#!/bin/bash
if [[ "$*" == "cron health" ]]; then
  echo "OK"
  exit 0
fi
exit 1
EOF
chmod +x "$TEST_STUB"

echo "Test 1: bootstrap --check with healthy chump cron"
PATH="$TEMP_DIR:$PATH" bash scripts/setup/chump-fleet-bootstrap.sh --check
echo "✓ Test 1 passed: bootstrap --check exited 0 with healthy cron"

# Test 2: Mock chump command that fails (simulating unhealthy cron)
TEST_STUB2="$TEMP_DIR/chump-fail"
cat > "$TEST_STUB2" << 'EOF'
#!/bin/bash
if [[ "$*" == "cron health" ]]; then
  echo "FAIL: missing schedule"
  exit 1
fi
exit 1
EOF
chmod +x "$TEST_STUB2"

echo "Test 2: bootstrap --check with unhealthy chump cron"
rm "$TEST_STUB"
mv "$TEST_STUB2" "$TEST_STUB"
PATH="$TEMP_DIR:$PATH" bash scripts/setup/chump-fleet-bootstrap.sh --check 2>/dev/null && {
  echo "✗ Test 2 failed: bootstrap --check should exit 1 on unhealthy cron"
  exit 1
} || true
echo "✓ Test 2 passed: bootstrap --check exited 1 with unhealthy cron"

# Test 3: Mock chump command that returns "unknown subcommand"
TEST_STUB3="$TEMP_DIR/chump-unknown"
cat > "$TEST_STUB3" << 'EOF'
#!/bin/bash
if [[ "$*" == "cron health" ]]; then
  echo "unknown subcommand 'health'"
  exit 1
fi
exit 1
EOF
chmod +x "$TEST_STUB3"

echo "Test 3: bootstrap --check ignores 'unknown subcommand' error"
rm "$TEST_STUB"
mv "$TEST_STUB3" "$TEST_STUB"
PATH="$TEMP_DIR:$PATH" bash scripts/setup/chump-fleet-bootstrap.sh --check
echo "✓ Test 3 passed: bootstrap --check exited 0 ignoring unknown subcommand"

echo ""
echo "ok: bootstrap --check CRON_HEALTH_FAIL gate tests passed"
