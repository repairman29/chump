#!/usr/bin/env bash
# RESILIENT-2316: covering-pr-state.sh refuses open PRs, accepts merged; reconciler
# reopens a terminal gap whose closed_pr is OPEN.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok(){ echo "  PASS: $*"; PASS=$((PASS+1)); }
bad(){ echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *pulls/100*) if [[ "$args" == *"--jq .state"* ]]; then echo open; else echo "open - chump/x-gap"; fi ;;
  *pulls/200*) if [[ "$args" == *"--jq .state"* ]]; then echo closed; else echo "closed 2026-12-09T00:00:00Z main"; fi ;;
  *) exit 1 ;;
esac
STUB
cat > "$TMP/bin/chump" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$TMP_CALLS"
[ "$1 $2" = "gap list" ] && echo '[{"id":"G-1","status":"already_satisfied","closed_pr":100},{"id":"G-2","status":"done","closed_pr":200}]'
exit 0
STUB
chmod +x "$TMP/bin/"*
export CHUMP_GH_BIN="$TMP/bin/gh"
S="$REPO_ROOT/scripts/dispatch/covering-pr-state.sh"
[ "$(bash "$S" 100 G-1)" = open ] && ok "open PR -> open (refuse close)" || bad "open PR"
[ "$(bash "$S" 200 G-2)" = merged ] && ok "merged PR -> merged (close ok)" || bad "merged PR"
[ "$(bash "$S" 999 G-3)" = unknown ] && ok "gh error -> unknown (refuse close)" || bad "unknown"
grep -q 'covering-pr-state.sh' "$REPO_ROOT/scripts/dispatch/worker.sh" && ok "worker.sh wired" || bad "worker.sh not wired"
export TMP_CALLS="$TMP/calls" PATH="$TMP/bin:$PATH"
: > "$TMP_CALLS"
( cd "$REPO_ROOT" && python3 scripts/coord/gap-doctor-reconcile.py --check-terminal-open-pr ) >"$TMP/out" 2>&1
grep -q "gap set G-1 --status open" "$TMP_CALLS" && ok "reconciler reopens G-1 (open PR)" || { bad "reopen G-1"; cat "$TMP/out"; }
grep -q "G-2" <(grep "gap set" "$TMP_CALLS") && bad "G-2 wrongly reopened" || ok "G-2 (merged PR) left closed"
echo "pass=$PASS fail=$FAIL"; [ "$FAIL" -eq 0 ]
