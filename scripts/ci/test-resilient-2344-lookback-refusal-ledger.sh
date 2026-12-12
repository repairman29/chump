#!/usr/bin/env bash
# RESILIENT-2344: hub look-back refusal ledger. First refusal fails the tick; an
# identical repeat WARNs and exits 0; a different refusal fails again; the
# link-pr uses the merge sha and ship is retried after it.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl" \
       CHUMP_REVIEW_ORGAN_LOOKBACK_LEDGER="$TMP/ledger.txt"
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") [[ "$*" == *"--state merged"* ]] && printf '6043\tchump/resilient-2344-x\theadsha\tmergesha\n'; exit 0 ;;
esac
exit 0
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
[[ "$1" == gap ]] || exit 0
case "$2" in
  show) echo "status: open" ;;
  link-pr) echo "link-pr $*" >>"$TMP/calls.log" ;;
  ship) echo "ship" >>"$TMP/calls.log"; cat "$TMP/refusal" >&2; [[ -s "$TMP/refusal" ]] && exit 1 ;;
esac
exit 0
CH
chmod +x "$TMP/bin/"*
tick() { PATH="$TMP/bin:$PATH" bash "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" --checkout "$TMP/co" --self-login organbot >"$TMP/out" 2>&1; }

echo "no outcome_id" >"$TMP/refusal"
tick; rc=$?; [[ $rc -ne 0 ]] && ok "first refusal fails tick" || bad "first refusal rc=$rc"
grep -q -- '--sha mergesha' "$TMP/calls.log" && ok "link-pr called with merge sha" || bad "link-pr not given merge sha"
[[ "$(tail -n1 "$TMP/calls.log")" == ship ]] && ok "ship retried after link-pr" || bad "ship not after link-pr"
tick; rc=$?; [[ $rc -eq 0 ]] && grep -q 'WARN.*already reported' "$TMP/out" && ok "identical repeat: exit 0 + WARN" || bad "repeat rc=$rc"
echo "different reason" >"$TMP/refusal"
tick; rc=$?; [[ $rc -ne 0 ]] && ok "different refusal fails tick" || bad "different refusal rc=$rc"
echo "PASS=$PASS FAIL=$FAIL"; [[ $FAIL -eq 0 ]]
