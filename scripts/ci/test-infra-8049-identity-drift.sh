#!/usr/bin/env bash
# INFRA-8049: organ_unit_identity_drift flags /root-identity units on a non-root node.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/ops/lib/organ-unit-install-lib.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf '[Service]\nUser=root\nWorkingDirectory=/root/.chumpnode/repo\nExecStart=/bin/true\n' > "$T/bad.service"
printf '[Service]\nWorkingDirectory=/home/ubuntu/chump\n# /root/ in comment\nExecStart=/bin/true\n' > "$T/good.service"
r=""
organ_unit_identity_drift "$T/bad.service" ubuntu r || { echo "FAIL: bad not flagged"; exit 1; }
organ_unit_identity_drift "$T/good.service" ubuntu r && { echo "FAIL: good flagged"; exit 1; }
organ_unit_identity_drift "$T/bad.service" root r && { echo "FAIL: root node flagged"; exit 1; }
echo "PASS: test-infra-8049-identity-drift"
