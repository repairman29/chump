#!/usr/bin/env bash
# test-infra-2170.sh — chump gap reserve --external-repo refuses without Mode-D marker,
# and succeeds with --mode-d flag.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Source discover-chump-bin.sh to find the binary built from this PR (INFRA-2170 fix)
source "$SCRIPT_DIR/lib/discover-chump-bin.sh"
if [[ ! -x "$CHUMP_BIN" ]]; then
    CHUMP_BIN="$(command -v chump || true)"
fi
[[ -x "$CHUMP_BIN" ]] || { echo "SKIP: no chump binary"; exit 0; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cd "$TMP" && git init -q .

# TEST 1: refuse without Mode-D marker
set +e
out="$("$CHUMP_BIN" gap reserve --domain INFRA --title "t2170 guard" --priority P2 --external-repo acme/widget 2>&1)"
rc=$?
set -e
if [[ $rc -eq 0 ]]; then echo "FAIL: reserve succeeded without Mode-D marker"; exit 1; fi
if [[ "$out" == *"unknown flag"* ]]; then echo "SKIP: binary predates INFRA-2170"; exit 0; fi
grep -q "Mode-D" <<<"$out" || { echo "FAIL: no Mode-D refusal message: $out"; exit 1; }
echo "PASS: INFRA-2170 guard refuses external-repo without Mode-D marker"

# TEST 2: succeed with Mode-D marker (positive test case)
set +e
gap_id="$("$CHUMP_BIN" gap reserve --domain INFRA --title "t2170 guard positive" --priority P2 --external-repo acme/widget --mode-d --quiet 2>&1)"
rc=$?
set -e
if [[ $rc -ne 0 ]]; then echo "FAIL: reserve failed WITH Mode-D marker: $gap_id"; exit 1; fi
if [[ -z "$gap_id" ]]; then echo "FAIL: Mode-D reserve did not return a gap ID"; exit 1; fi
echo "PASS: INFRA-2170 guard allows external-repo WITH --mode-d flag (returned $gap_id)"
