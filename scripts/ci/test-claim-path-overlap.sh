#!/usr/bin/env bash
# INFRA-2434: smoke test for claim-time path-overlap-with-open-PR gate.
# Runs the unit tests covering overlap detection (mock open PR via stub `gh`),
# block message, --allow-overlap parsing, and ambient event shape.
set -euo pipefail
cd "$(dirname "$0")/../.."
PATH="$HOME/.cargo/bin:$PATH"
cargo test -p chump-atomic-claim --lib -- path_overlap overlap_outcome 2>&1 | tail -20
echo "test-claim-path-overlap: OK"
