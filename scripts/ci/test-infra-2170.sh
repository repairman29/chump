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

# INFRA-2170 / INFRA-9819: Isolate test from any fleet server / host DB env vars
# (CHUMP_GAP_SERVER, CHUMP_GAP_SERVER_MODE, CHUMP_STORE_API_URL, CHUMP_GAP_API_URL,
# CHUMP_STATE_DB) to prevent leaking test gaps into the canonical store when TEST 2
# creates a real gap with --mode-d.
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL CHUMP_STORE_BACKEND CHUMP_TEAM_URL CHUMP_STORE_SHADOW CHUMP_STATE_DB 2>/dev/null || true
export CHUMP_REPO="$TMP" CHUMP_HOME="$TMP"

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

# TEST 3: canonical-route guard — refuse without Mode-D marker (INFRA-2170 canonical
# path coverage: ensures guard check at gap_modes.rs ~190 is not accidentally deleted).
# Set CHUMP_GAP_SERVER_MODE=canonical to trigger the canonical route. The guard check
# runs before any server connection attempt, so it fires even if the server is unreachable.
set +e
out="$(CHUMP_GAP_SERVER_MODE=canonical CHUMP_GAP_SERVER=http://127.0.0.1:1 "$CHUMP_BIN" gap reserve --domain INFRA --title "t2170 canonical guard" --priority P2 --external-repo acme/widget 2>&1)"
rc=$?
set -e
# Expect exit code 2 (refusal) and Mode-D message before any server connect attempt
if [[ $rc -ne 2 ]]; then echo "FAIL: canonical route did not exit with code 2: rc=$rc, out=$out"; exit 1; fi
grep -q "Mode-D" <<<"$out" || { echo "FAIL: no Mode-D refusal on canonical path: $out"; exit 1; }
echo "PASS: INFRA-2170 guard refuses external-repo without Mode-D marker (canonical route)"
