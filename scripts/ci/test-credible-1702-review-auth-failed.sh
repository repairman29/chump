#!/usr/bin/env bash
# scripts/ci/test-credible-1702-review-auth-failed.sh — CREDIBLE-1702 AC3.
#
# review-organ-tick.sh must NEVER turn an auth outage (expired/invalid OAuth
# token or API key) into a real `VERDICT: CHANGES REQUIRED` — that posts a
# false negative review on a PR and dispatches a repair for a problem the
# author cannot fix. Instead it must emit kind=review_auth_failed and post NO
# verdict comment at all, in both failure shapes:
#   (a) the reviewer exits non-zero and the auth refusal is in its output;
#   (b) `claude -p` exits 0 but prints the auth refusal to stdout with no
#       VERDICT block (the shape that used to fall through to the "no VERDICT
#       block -> treating as CHANGES REQUIRED" default).
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home" "$TMP/co"
export TMP HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_REPAIR_STAMP_DIR="$TMP/stamps" CHUMP_CI_REPAIR_STAMP_DIR="$TMP/cistamps" \
       CHUMP_REPAIR_FAIL_DIR="$TMP/fail" CHUMP_REPAIR_LOG_DIR="$TMP/rlogs"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"

mk_pr() {
    local n="$1" sha
    sha="$(printf '%040x' "$n")"
    python3 -c '
import json, sys
n, sha, t = sys.argv[1], sys.argv[2], sys.argv[3]
d = {"isDraft": False, "isCrossRepository": False, "headRefOid": sha,
     "author": {"login": "dev"}, "headRefName": f"chump/resilient-{n}-x", "labels": [],
     "title": f"PR {n}", "body": "", "autoMergeRequest": None, "mergeStateStatus": "CLEAN",
     "files": [{"path": "docs/x.md"}], "comments": [],
     "statusCheckRollup": [{"name": "verified", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
json.dump(d, open(t, "w"))
' "$n" "$sha" "$TMP/data/$n.json"
    printf '%s' "$n"
}

cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") cat "$TMP/data/list"; exit 0 ;;
  "pr diff") echo "diff --git a/x b/x"; echo "+line"; exit 0 ;;
  "pr comment") echo "comment $3" >>"$TMP/events.log"; exit 0 ;;
  "pr merge") echo "merge $3" >>"$TMP/events.log"; exit 0 ;;
  "pr edit") exit 0 ;;
  "label create") exit 0 ;;
  "pr view")
    n="$3"; f="$TMP/data/$n.json"; [[ -f "$f" ]] || exit 1
    jq=""; while (( $# )); do [[ "$1" == --jq ]] && jq="$2"; shift; done
    if [[ -n "$jq" ]]; then jq -r "$jq" "$f"; else cat "$f"; fi; exit 0 ;;
esac
exit 0
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
exit 0
CH
chmod +x "$TMP/bin/"*

ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"

echo "[case a] reviewer exits non-zero with an auth refusal in its output"
n="$(mk_pr 2001)"; printf '%s\n' "$n" > "$TMP/data/list"
cat >"$TMP/bin/claude" <<'CL'
#!/usr/bin/env bash
echo "API Error: 401 {\"type\":\"authentication_error\",\"message\":\"OAuth token has expired\"}"
exit 1
CL
chmod +x "$TMP/bin/claude"
PATH="$TMP/bin:$PATH" bash "$ORGAN" --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" \
    >"$TMP/tick_a.out" 2>&1
grep -q '"kind":"review_auth_failed"' "$TMP/ambient.jsonl" \
    && ok "(a) emits review_auth_failed" || bad "(a) no review_auth_failed event: $(cat "$TMP/ambient.jsonl")"
grep -q '"kind":"pr_review_verdict"' "$TMP/ambient.jsonl" \
    && bad "(a) must NOT post a verdict on an auth failure" || ok "(a) posts no verdict (no pr_review_verdict event)"
grep -qE '^comment ' "$TMP/events.log" \
    && bad "(a) must NOT comment on the PR for an auth failure" || ok "(a) no PR comment posted"

echo "[case b] claude exits 0 but prints an auth refusal with no VERDICT block"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
n="$(mk_pr 2002)"; printf '%s\n' "$n" > "$TMP/data/list"
cat >"$TMP/bin/claude" <<'CL'
#!/usr/bin/env bash
echo "Please run /login to authenticate (invalid bearer token)"
exit 0
CL
chmod +x "$TMP/bin/claude"
PATH="$TMP/bin:$PATH" bash "$ORGAN" --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" \
    >"$TMP/tick_b.out" 2>&1
grep -q '"kind":"review_auth_failed"' "$TMP/ambient.jsonl" \
    && ok "(b) emits review_auth_failed (exit-0 auth refusal, no VERDICT block)" \
    || bad "(b) no review_auth_failed event: $(cat "$TMP/ambient.jsonl")"
grep -q '"kind":"pr_review_verdict".*"verdict":"CHANGES_REQUIRED"' "$TMP/ambient.jsonl" \
    && bad "(b) must not default to CHANGES REQUIRED on an auth refusal" \
    || ok "(b) does not default to CHANGES REQUIRED"
grep -qE '^comment ' "$TMP/events.log" \
    && bad "(b) must NOT comment on the PR for an auth failure" || ok "(b) no PR comment posted"

echo "[control] a genuine CHANGES REQUIRED (no auth signature) still posts a real verdict"
: >"$TMP/events.log"; : >"$TMP/ambient.jsonl"
n="$(mk_pr 2003)"; printf '%s\n' "$n" > "$TMP/data/list"
cat >"$TMP/bin/claude" <<'CL'
#!/usr/bin/env bash
printf 'VERDICT: CHANGES REQUIRED\nblockers: fix the thing\nmutants: none\n'
exit 0
CL
chmod +x "$TMP/bin/claude"
PATH="$TMP/bin:$PATH" bash "$ORGAN" --checkout "$TMP/co" --self-login organbot --claude-bin "$TMP/bin/claude" \
    >"$TMP/tick_c.out" 2>&1
grep -q '"kind":"review_auth_failed"' "$TMP/ambient.jsonl" \
    && bad "(control) must not emit review_auth_failed for a real review" \
    || ok "(control) no review_auth_failed for a real CHANGES REQUIRED"
grep -q '"kind":"pr_review_verdict".*"verdict":"CHANGES_REQUIRED"' "$TMP/ambient.jsonl" \
    && ok "(control) a real CHANGES REQUIRED still posts a verdict" \
    || bad "(control) expected a real pr_review_verdict CHANGES_REQUIRED: $(cat "$TMP/ambient.jsonl")"

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" -eq 0 ]]
