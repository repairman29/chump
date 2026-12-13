#!/usr/bin/env bash
# INFRA-2046 AC6: smoke test for `chump cron health` — missing StartInterval
# detected+named, stale last-run flagged, healthy unit passes, exit codes pinned.
# Wraps the synthetic-fixture unit tests in crates/chump-cron/src/health.rs
# and in src/lib.rs (cmd_health exit-code pinning tests).
# Exit-code and gate mutations (cmd_health always Ok(0), CRON_HEALTH_FAIL deletion,
# launchd missing-description/missing-program deletion) are caught by these tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
PATH="$HOME/.cargo/bin:$PATH"
cargo test -p chump-cron infra2046_ 2>&1 | tee /tmp/test-chump-cron-health.$$.log
# Anchored grep to avoid matching "17 passed" or "27 passed"
grep -q "test result: ok\. 9 passed" /tmp/test-chump-cron-health.$$.log
rm -f /tmp/test-chump-cron-health.$$.log
echo "ok: chump cron health smoke"
