#!/usr/bin/env bash
# test-infra-2170.sh — chump gap reserve --external-repo refuses without Mode-D marker.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CHUMP="${CHUMP_BIN:-$(command -v chump || true)}"
[[ -x "$CHUMP" ]] || { echo "SKIP: no chump binary"; exit 0; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cd "$TMP" && git init -q .
set +e
out="$(env -u CHUMP_MODE_D "$CHUMP" gap reserve --domain INFRA --title "t2170 guard" --priority P2 --external-repo acme/widget 2>&1)"
rc=$?
set -e
if [[ $rc -eq 0 ]]; then echo "FAIL: reserve succeeded without Mode-D marker"; exit 1; fi
if [[ "$out" == *"unknown flag"* ]]; then echo "SKIP: binary predates INFRA-2170"; exit 0; fi
grep -q "Mode-D" <<<"$out" || { echo "FAIL: no Mode-D refusal message: $out"; exit 1; }
echo "PASS: INFRA-2170 guard refuses external-repo without Mode-D marker"
