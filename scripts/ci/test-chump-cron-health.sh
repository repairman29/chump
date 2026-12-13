#!/usr/bin/env bash
# INFRA-2046 AC6: smoke test for `chump cron health` — missing StartInterval
# detected+named, stale last-run flagged, healthy unit passes.
# Wraps the synthetic-fixture unit tests in crates/chump-cron/src/health.rs.
set -euo pipefail
cd "$(dirname "$0")/../.."
PATH="$HOME/.cargo/bin:$PATH"
cargo test -p chump-cron infra2046_ 2>&1 | tee /tmp/test-chump-cron-health.$$.log
grep -q "3 passed" /tmp/test-chump-cron-health.$$.log
rm -f /tmp/test-chump-cron-health.$$.log
echo "ok: chump cron health smoke"
