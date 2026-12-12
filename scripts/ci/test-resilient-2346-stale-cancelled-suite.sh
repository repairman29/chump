#!/usr/bin/env bash
# RESILIENT-2346: review organ ignores superseded older workflow runs on the same head.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
cat "$ROLL_FILE"
GH
chmod +x "$TMP/bin/gh"
# Pull verified_green out of the tick script so the real classifier is exercised.
{ echo 'GH() { gh "$@"; }'; echo "REPO_ROOT='$REPO_ROOT'"; echo "REPO=''"
  awk '/^verified_green\(\) \{/,/^\}/' "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"; } >"$TMP/vg.sh"
ck() { # name conclusion runid
  printf '{"name":"%s","status":"COMPLETED","conclusion":"%s","workflowName":"CI","detailsUrl":"https://github.com/o/r/actions/runs/%s/job/1"}' "$1" "$2" "$3"; }
vg() { # json -> VG_REASON/rc
  printf '{"headRefOid":"abc","statusCheckRollup":[%s]}' "$1" >"$TMP/roll.json"
  ( export ROLL_FILE="$TMP/roll.json" PATH="$TMP/bin:$PATH"; . "$TMP/vg.sh"; verified_green 1 abc; echo "rc=$? $VG_REASON" ) 2>&1 | tail -n1; }
r="$(vg "$(ck verified FAILURE 100),$(ck verified SUCCESS 200)")"
[[ "$r" == "rc=0 green" ]] && ok "(a) older cancelled-suite failure + newer success -> green" || bad "(a) got $r"
r="$(vg "$(ck verified FAILURE 100)")"
[[ "$r" == rc=1* ]] && ok "(b) only run failing -> red" || bad "(b) got $r"
r="$(vg "$(ck verified SUCCESS 100),$(ck verified FAILURE 200)")"
[[ "$r" == "rc=1 red" ]] && ok "(c) newer failing, older success -> red" || bad "(c) got $r"
echo "PASS=$PASS FAIL=$FAIL"; [[ $FAIL -eq 0 ]]
