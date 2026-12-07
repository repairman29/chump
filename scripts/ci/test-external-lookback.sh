#!/usr/bin/env bash
# test-external-lookback.sh — ZERO-WASTE-161
set -euo pipefail
R="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/locks"
AC='the gap is fixed and tested'
cat > "$T/gaps.json" <<JSON
[
 {"id":"PRODUCT-9999","status":"open","priority":"P1","effort":"s","domain":"PRODUCT","depends_on":"[]","skills_required":"external_repo:acme/stub","acceptance_criteria":"$AC"},
 {"id":"PRODUCT-9998","status":"open","priority":"P1","effort":"s","domain":"PRODUCT","depends_on":"[]","skills_required":"external_repo:acme/stub","acceptance_criteria":"$AC"}
]
JSON
cat > "$T/fx.json" <<JSON
{"acme/stub":[{"number":42,"mergedAt":"2026-12-01T00:00:00Z","title":"Closes PRODUCT-9999","body":""}]}
JSON
printf '#!/bin/sh\necho "$@" >> %s/chump.log\n' "$T" > "$T/chump"; chmod +x "$T/chump"
export CHUMP_LOOKBACK_FIXTURE="$T/fx.json" GAP_JSON_FILE="$T/gaps.json"
out="$(CHUMP_BIN="$T/chump" python3 "$R/scripts/coord/external-lookback-reconcile.py")"
echo "$out" | grep -q 'PRODUCT-9999 -> already_satisfied.*PR #42' || { echo "[FAIL] no fold: $out"; exit 1; }
grep -q 'gap set PRODUCT-9999 --status already_satisfied' "$T/chump.log" || { echo "[FAIL] no set"; exit 1; }
grep -q 'PRODUCT-9998' "$T/chump.log" && { echo "[FAIL] folded unmatched"; exit 1; }
# picker: hit gap refused, clean gap dispatched
pick="$(CHUMP_EXTERNAL_REPO_PICK_OK=1 CHUMP_LOCK_DIR="$T/locks" CHUMP_SESSION_ID="t-$$" CHUMP_REBALANCE=0 \
  WORKER_INDEX=1 WORKER_ID=1 FLEET_PRIORITY_FILTER="P0,P1" FLEET_DOMAIN_FILTER="PRODUCT" FLEET_EFFORT_FILTER="xs,s,m" \
  python3 "$R/scripts/dispatch/_pick_and_claim_gap.py" 2>"$T/err" || true)"
echo "$pick" | grep -q 'PRODUCT-9999' && { echo "[FAIL] dispatched merged gap"; exit 1; }
echo "$pick" | grep -q 'PRODUCT-9998' || { echo "[FAIL] clean gap not dispatched: $pick $(cat "$T/err")"; exit 1; }
echo "[PASS] external look-back fold + picker refusal"
