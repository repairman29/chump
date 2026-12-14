#!/usr/bin/env bash
# scripts/ci/test-infra-2427-pipefail-race-sweep-pinned.sh — EFFECTIVE-1970
#
# INFRA-2427 (EFFECTIVE-1970 pinning test): pipefail-race-sweep gate cannot be bypassed.
#
# After INFRA-2427, there is no CHUMP_PREFLIGHT_SKIP_PIPEFAIL bypass and the
# pipefail-race-sweep step runs unconditionally in Scripts scope.
#
# This test verifies the pinning test embedded in crates/chump-preflight/src/preflight.rs::tests::infra_2427_pipefail_race_sweep_always_runs_unconditionally()
# runs successfully. That unit test catches:
#   - M1: If someone adds back the CHUMP_PREFLIGHT_SKIP_PIPEFAIL env check
#   - M1': If the step gets gated on a different env var
#   - M2: If steps.push() is removed
#   - M3: If the step name, script path, or GateKind is changed
#
# The bash test here verifies the Rust test runs; the Rust test itself exercises the actual gate code.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# Run the specific Rust unit test
# This test is named after the gate condition being pinned: pipefail-race-sweep must run unconditionally
cd "$REPO_ROOT"
cargo test --lib chump_preflight::tests::infra_2427_pipefail_race_sweep_always_runs_unconditionally -- --nocapture

echo "✓ INFRA-2427 pinning test passed: pipefail-race-sweep gate runs unconditionally"
exit 0
