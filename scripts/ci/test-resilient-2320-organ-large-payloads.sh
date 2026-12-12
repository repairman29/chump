#!/usr/bin/env bash
# RESILIENT-2320 (review-organ follow-up): the organ's python helpers must read
# gh JSON from stdin, never argv. A payload over Linux MAX_ARG_STRLEN (128 KB per
# argument) fails exec with "Argument list too long". verified_green then can't
# report green, and current_head_verdict / approved_patch_id lose the verdict.
# Lifts the REAL functions out of review-organ-tick.sh and feeds them >160 KB payloads.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
printf '#!/usr/bin/env bash\ncat "$PAYLOAD"\n' >"$TMP/bin/gh"; chmod +x "$TMP/bin/gh"
HEAD=0123456789abcdef0123456789abcdef01234567
python3 - "$TMP" "$HEAD" <<'PY'
import json, sys
t, head = sys.argv[1], sys.argv[2]
pad = "x" * 160
runs = [{"name": f"job-{i}-{pad}", "status": "COMPLETED", "conclusion": "SUCCESS", "workflowName": "CI",
         "detailsUrl": "https://github.com/o/r/actions/runs/200/job/%d" % i} for i in range(900)]
runs.append({"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS", "workflowName": "CI",
             "detailsUrl": "https://github.com/o/r/actions/runs/200/job/9999"})
json.dump({"headRefOid": head, "statusCheckRollup": runs}, open(f"{t}/roll.json", "w"))
noise = [{"body": "comment %d %s" % (i, "y" * 900), "author": {"login": "someone"},
          "createdAt": "2026-01-01T00:00:00Z"} for i in range(200)]
noise.append({"body": "VERDICT: APPROVE\nhead: %s\npatch-id: %s\nVERDICT: APPROVE" % (head, "ab" * 20),
              "author": {"login": "organbot"}, "createdAt": "2026-01-02T00:00:00Z"})
json.dump({"comments": noise}, open(f"{t}/comments.json", "w"))
PY
for f in roll comments; do
    sz=$(wc -c <"$TMP/$f.json")
    (( sz > 160000 )) && ok "$f fixture is $sz bytes (> 128 KB MAX_ARG_STRLEN)" || bad "$f fixture only $sz bytes"
done
{ echo 'GH() { gh "$@"; }'; echo "REPO_ROOT='$REPO_ROOT'"; echo "REPO=''"
  echo "ORGAN_LOGIN=organbot"; echo "GATE_LIST_VERSION=''"
  for fn in verified_green current_head_verdict approved_patch_id; do
      awk "/^${fn}\\(\\) \\{/,/^\\}/" "$ORGAN"; done; } >"$TMP/fns.sh"
run() { ( export PATH="$TMP/bin:$PATH" PAYLOAD="$1"; shift; . "$TMP/fns.sh"; "$@" ) 2>"$TMP/err"; }

out="$(run "$TMP/roll.json" bash -c '. "$0"; verified_green 1 '"$HEAD"'; echo "rc=$? $VG_REASON"' "$TMP/fns.sh" | tail -n1)"
[[ "$out" == "rc=0 green" ]] && ok "verified_green: 901-check green rollup -> green" || bad "verified_green got '$out' ($(head -c 200 "$TMP/err"))"
out="$(run "$TMP/comments.json" current_head_verdict 1 "$HEAD")"
[[ "$out" == APPROVE ]] && ok "current_head_verdict: organ APPROVE found among 200 large comments" || bad "current_head_verdict got '$out' ($(head -c 200 "$TMP/err"))"
out="$(run "$TMP/comments.json" approved_patch_id 1)"
[[ "$out" == "$(printf 'ab%.0s' {1..20})" ]] && ok "approved_patch_id: patch-id read from a large comments payload" || bad "approved_patch_id got '$out'"
grep -qi 'argument list too long' "$TMP/err" && bad "E2BIG seen" || ok "no 'Argument list too long'"
# Static guard: covers the call sites that can't be lifted standalone (CI-red
# classifier, labels check, mutant-record lookup).
if grep -n 'json.loads\?(sys.argv' "$ORGAN"; then bad "review-organ-tick.sh still parses JSON from argv"
else ok "review-organ-tick.sh parses no JSON from argv"; fi
echo "PASS=$PASS FAIL=$FAIL"; [[ $FAIL -eq 0 ]]
