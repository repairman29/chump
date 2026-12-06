#!/usr/bin/env bash
# CREDIBLE-1526: stubbed-gh test — ESCALATE labels the PR review-held; HELD list renders.
set -euo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$1 $2" in
  "pr diff") echo "scripts/git-hooks/pre-push" ;;
  "pr view") echo '{"files":[{"path":"scripts/git-hooks/pre-push"}]}'; ;;
esac
exit 0
STUB
chmod +x "$T/bin/gh"
export GH_LOG="$T/gh.log" CHUMP_AMBIENT_LOG="$T/amb.jsonl"
fail=0
PATH="$T/bin:$PATH" bash "$R/scripts/coord/code-reviewer-agent.sh" 5581 --post >/dev/null 2>&1 && rc=0 || rc=$?
[[ "$rc" == 2 ]] && echo "PASS: exit 2" || { echo "FAIL: rc=$rc"; fail=1; }
grep -q 'pr edit 5581 --add-label review-held' "$GH_LOG" && echo "PASS: label applied" || { echo "FAIL: no label"; fail=1; }
grep -q review_hold_applied "$T/amb.jsonl" && echo "PASS: event" || { echo "FAIL: no event"; fail=1; }
out="$(CHUMP_REVIEW_HELD_JSON='[{"number":5581,"title":"t","additions":3,"deletions":1,"changedFiles":2}]' bash "$R/scripts/coord/review-held-list.sh")"
[[ "$out" == *"#5581 +3/-1 in 2 files"* ]] && echo "PASS: held list" || { echo "FAIL: held list: $out"; fail=1; }
exit $fail
