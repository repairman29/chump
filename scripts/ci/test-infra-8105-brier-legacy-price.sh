#!/usr/bin/env bash
# test-infra-8105-brier-legacy-price.sh — INFRA-8105
# AC1 legacy 'price'-keyed ledger settles to a numeric Brier summary row.
# AC2 injected jq failure => settle exits non-zero, previous calib log untouched.
# AC3 (this file is the legacy-row fixture).
# AC4 vital-signs null basis names the specific cause (one case per branch).
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/infra8105.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "  PASS $*"; }
ko() { FAIL=$((FAIL+1)); echo "  FAIL $*"; }

NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
OLD="2020-01-01T00:00:00Z"
printf '%s\n' \
  "{\"ts\":\"$NOW\",\"pr\":1,\"sha\":\"a\",\"price\":0.9,\"state\":\"CLEAN\"}" \
  "{\"ts\":\"$NOW\",\"pr\":2,\"sha\":\"b\",\"price\":0.2,\"state\":\"CLEAN\"}" > "$TMP/ledger.jsonl"
echo '[{"number":1,"state":"MERGED"},{"number":2,"state":"CLOSED"}]' > "$TMP/out.json"

# AC1
out="$(PR_BOOK_LEDGER="$TMP/ledger.jsonl" PR_BOOK_CALIB="$TMP/calib.log" \
  PR_BOOK_OUTCOMES_FIXTURE="$TMP/out.json" CHUMP_AMBIENT_LOG="$TMP/amb.jsonl" \
  bash "$REPO_ROOT/scripts/coord/pr-book.sh" --settle 2>&1)"; rc=$?
if [[ $rc -eq 0 ]] && tail -n1 "$TMP/calib.log" | jq -e 'select(.kind=="pr_book_calibration") | (.brier|type)=="number"' >/dev/null 2>&1; then
  ok "AC1 legacy price ledger -> numeric brier row"
else ko "AC1 rc=$rc out=$out"; fi

# AC2: jq shim that fails => prior log preserved
echo "PREVIOUS" > "$TMP/calib.log"
mkdir -p "$TMP/bin"
REALJQ="$(command -v jq)"
cat > "$TMP/bin/jq" <<SH
#!/usr/bin/env bash
for a in "\$@"; do [[ "\$a" == *'\$latest'* ]] && exit 5; done
exec "$REALJQ" "\$@"
SH
chmod +x "$TMP/bin/jq"
PATH="$TMP/bin:$PATH" PR_BOOK_LEDGER="$TMP/ledger.jsonl" PR_BOOK_CALIB="$TMP/calib.log" \
  PR_BOOK_OUTCOMES_FIXTURE="$TMP/out.json" CHUMP_AMBIENT_LOG="$TMP/amb.jsonl" \
  bash "$REPO_ROOT/scripts/coord/pr-book.sh" --settle >"$TMP/ac2.out" 2>&1; rc=$?
if [[ $rc -ne 0 && "$(cat "$TMP/calib.log")" == "PREVIOUS" ]] && grep -q 'calibration_settle failed' "$TMP/ac2.out"; then
  ok "AC2 jq failure -> non-zero, calib log untouched"
else ko "AC2 rc=$rc log=$(cat "$TMP/calib.log")"; fi

# AC2b: fail ONLY the summary-validation jq (calibration.sh guard, program has
# $k) so calibration_settle reaches the guard; it must keep the prior log.
cat > "$TMP/bin/jq" <<SH
#!/usr/bin/env bash
for a in "\$@"; do [[ "\$a" == *'select(.kind == \$k)'* ]] && exit 5; done
exec "$REALJQ" "\$@"
SH
echo "PREVIOUS" > "$TMP/calib.log"
PATH="$TMP/bin:$PATH" PR_BOOK_LEDGER="$TMP/ledger.jsonl" PR_BOOK_CALIB="$TMP/calib.log" \
  PR_BOOK_OUTCOMES_FIXTURE="$TMP/out.json" CHUMP_AMBIENT_LOG="$TMP/amb.jsonl" \
  bash "$REPO_ROOT/scripts/coord/pr-book.sh" --settle >"$TMP/ac2b.out" 2>&1; rc=$?
if [[ $rc -ne 0 && "$(cat "$TMP/calib.log")" == "PREVIOUS" ]] && grep -q 'calibration_settle failed' "$TMP/ac2b.out"; then
  ok "AC2b summary-guard rejection -> calib log preserved"
else ko "AC2b rc=$rc log=$(head -c200 "$TMP/calib.log")"; fi

# AC4: per-branch null basis
vs() { # calib-setup ledger-setup -> basis
  CHUMP_VITALS_OUT="$TMP/v.json" CHUMP_PR_BOOK_CALIB="$TMP/c/calib.log" PR_BOOK_LEDGER="$TMP/c/ledger.jsonl" \
  CHUMP_HUB_STATE_DIR="$TMP/nohub" CHUMP_AMBIENT_LOG="$TMP/amb.jsonl" CHUMP_GH_REPO=none/none \
  bash "$REPO_ROOT/scripts/ops/vital-signs.sh" >/dev/null 2>&1
  jq -r '.signs[]|select(.key=="calibration_brier")|.basis' "$TMP/v.json" 2>/dev/null
}
mkdir -p "$TMP/c"; : > "$TMP/amb.jsonl"
rm -f "$TMP/c/"*
chk() { [[ "$(vs)" == "$1"* ]] && ok "AC4 $1" || ko "AC4 expected $1 got: $(vs)"; }
chk "missing_log"
: > "$TMP/c/calib.log"; chk "empty_crashed_log"
echo "{\"ts\":\"$NOW\",\"kind\":\"pr_book_calibration\",\"brier\":null,\"n\":0}" > "$TMP/c/calib.log"; chk "n=0_unresolved"
echo "{\"ts\":\"$OLD\",\"kind\":\"pr_book_calibration\",\"brier\":0.1,\"n\":2}" > "$TMP/c/calib.log"; chk "stale_summary"
echo "{\"ts\":\"$OLD\",\"pr\":1,\"p_merge\":0.5}" > "$TMP/c/ledger.jsonl"
echo "{\"ts\":\"$NOW\",\"kind\":\"pr_book_calibration\",\"brier\":0.1,\"n\":2}" > "$TMP/c/calib.log"; chk "stale_ledger"

echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
