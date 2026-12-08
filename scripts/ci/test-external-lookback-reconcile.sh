#!/usr/bin/env bash
# test-external-lookback-reconcile.sh — ZERO-WASTE-161
# Stub repo with a merged PR 'Closes PRODUCT-9999' → gap folded with receipt and
# never dispatched; gap with no hit is still dispatched.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass(){ echo "[PASS] $1"; PASS=$((PASS+1)); }
fail(){ echo "[FAIL] $1"; FAIL=$((FAIL+1)); }

cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "pr" ]; then
  echo '[{"number":42,"title":"Closes PRODUCT-9999","body":"","mergedAt":"2026-12-01T00:00:00Z","headRefName":"x"},{"number":43,"title":"unrelated PRODUCT-99990","body":"","mergedAt":"2026-12-02T00:00:00Z","headRefName":"y"}]'
else echo '[]'; fi
STUB
cat > "$TMP/chump" <<'STUB'
#!/usr/bin/env bash
echo "$@" >> "$CHUMP_STUB_LOG"
STUB
chmod +x "$TMP/gh" "$TMP/chump"
export CHUMP_STUB_LOG="$TMP/chump.log"; : > "$CHUMP_STUB_LOG"

AC='the gap is fixed and tested'
cat > "$TMP/gaps.json" <<JSON
[
 {"id":"PRODUCT-9999","status":"open","priority":"P1","effort":"s","domain":"PRODUCT","depends_on":"[]","skills_required":"external_repo:acme/widget","acceptance_criteria":"$AC","title":"fix thing"},
 {"id":"PRODUCT-8888","status":"open","priority":"P1","effort":"s","domain":"PRODUCT","depends_on":"[]","skills_required":"external_repo:acme/widget","acceptance_criteria":"$AC","title":"other thing"}
]
JSON
LEDGER="$TMP/locks/hits.json"
GH_BIN="$TMP/gh" CHUMP_BIN="$TMP/chump" python3 "$REPO_ROOT/scripts/coord/external-lookback-reconcile.py" \
  --apply --gaps-json "$TMP/gaps.json" --ledger "$LEDGER" >/dev/null

grep -q 'gap set PRODUCT-9999 --status already_satisfied --closed-pr 42' "$CHUMP_STUB_LOG" \
  && pass "hit folded already_satisfied with PR receipt" || fail "hit not folded"
grep -q 'PRODUCT-9999 --notes .*PR #42' "$CHUMP_STUB_LOG" \
  && pass "evidence note written" || fail "no evidence note"
grep -q 'PRODUCT-8888' "$CHUMP_STUB_LOG" && fail "no-hit gap was touched (or prefix false-positive)" || pass "no-hit gap untouched"

# Picker: ledger hit refused (status still open), no-hit gap dispatched.
out="$(GAP_JSON_FILE="$TMP/gaps.json" CHUMP_LOCK_DIR="$TMP/locks2" EXTERNAL_LOOKBACK_HITS_FILE="$LEDGER" \
  CHUMP_EXTERNAL_REPO_PICK_OK=1 CHUMP_SESSION_ID="t-$$" CHUMP_REBALANCE=0 WORKER_INDEX=1 WORKER_ID=1 \
  FLEET_PRIORITY_FILTER="P0,P1" FLEET_DOMAIN_FILTER="PRODUCT" FLEET_EFFORT_FILTER="xs,s,m" \
  python3 "$REPO_ROOT/scripts/dispatch/_pick_and_claim_gap.py" 2>"$TMP/err" || true)"
case "$out" in *PRODUCT-8888*) pass "no-hit gap dispatched";; *) fail "no-hit gap not dispatched: '$out' $(cat "$TMP/err")";; esac
case "$out" in *PRODUCT-9999*) fail "hit gap was dispatched";; *) pass "hit gap refused";; esac
grep -q 'skip PRODUCT-9999.*PR #42' "$TMP/err" && pass "skip logged with PR" || fail "skip not logged"

echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
