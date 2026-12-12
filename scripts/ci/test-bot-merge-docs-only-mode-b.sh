#!/usr/bin/env bash
# Pinning test for META-206: docs-only (.md) diffs demote bot-merge Mode A → Mode B.
# Covers every trigger, boundary, and ordering invariant:
#   1. docs-only (docs/a.md + README.md)  → routing mode=B + META-206 reason, no ready_to_ship (kills M1 drop `!`)
#   2. mixed (docs/a.md + src/lib.rs)     → routing mode=A, no META-206 (kills M1 + `&&`→`||`)
#   3. non-trailing .md (foo.md.sh)       → routing mode=A, no META-206 (kills M3 unanchored `\.md`)
#   4. empty diff ("")                    → routing mode=A, no META-206 (kills M2 drop `-n` + `&&`→`||`)
#   5. already Mode B (no --auto-merge)   → routing mode=B, preserves CREDIBLE-1580 reason, no META-206
#                                           (kills `==`→`!=` diff-line mutant + M4 reorder above CREDIBLE-1580)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BOT_MERGE="$ROOT/scripts/coord/bot-merge.sh"
PASS=0
FAIL=0

pass() { echo "[PASS] $*"; PASS=$((PASS + 1)); }
fail() { echo "[FAIL] $*" >&2; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-bm-meta206.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

ARM_MOCK="$TMP/bin"
ARM_REPO="$TMP/fake-repo"
ARM_HOME="$TMP/home"
mkdir -p "$ARM_MOCK" "$ARM_REPO/.git" "$ARM_REPO/.chump-locks" "$ARM_HOME/.chump"
echo 5 > "$ARM_HOME/.chump/AUTONOMY_LEVEL"
export FAKE_REPO="$ARM_REPO"

cat > "$ARM_MOCK/gh" <<'GHEOF'
#!/usr/bin/env bash
subcmd="${1:-}"; shift || true
_hasjq=0; for a in "$@"; do [[ "$a" == "--jq" ]] && _hasjq=1; done
case "$subcmd" in
  auth) exit 0 ;;
  pr)
    pr_cmd="${1:-}"; shift || true
    case "$pr_cmd" in
      view)   if [[ $_hasjq -eq 1 ]]; then printf '42\n'; else printf '{"number":42,"state":"OPEN","autoMergeRequest":null}\n'; fi ;;
      list)   printf '42\n' ;;
      merge)  [ -n "${ARM_ARMED_MARKER:-}" ] && : > "$ARM_ARMED_MARKER"; exit 0 ;;
      create) printf 'https://github.com/test/repo/pull/42\n'; exit 0 ;;
      *)      exit 0 ;;
    esac ;;
  api)
    case "$*" in
      *rate_limit*) if [[ $_hasjq -eq 1 ]]; then echo "4800 4900 9999999999"; else printf '{"resources":{"core":{"limit":5000,"remaining":4800,"reset":9999999999},"graphql":{"limit":5000,"remaining":4900,"reset":9999999999}}}\n'; fi ;;
      *pulls/*auto_merge*) if [ -n "${ARM_ARMED_MARKER:-}" ] && [ -f "${ARM_ARMED_MARKER:-}" ]; then echo 'true'; else echo 'false'; fi ;;
      *pulls/*state*) echo 'open' ;;
      *) echo '[]' ;;
    esac ;;
  *) exit 0 ;;
esac
GHEOF

cat > "$ARM_MOCK/chump" <<'CHEOF'
#!/usr/bin/env bash
[ -n "${CHUMP_REC_LOG:-}" ] && printf 'chump %s\n' "$*" >> "$CHUMP_REC_LOG"
case "${1:-} ${2:-}" in "gap show") echo 'status: open';; "gap list") echo '[]';; esac
exit 0
CHEOF

cat > "$ARM_MOCK/chump-coord" <<'CCEOF'
#!/usr/bin/env bash
exit 0
CCEOF

cat > "$ARM_MOCK/git" <<'GITEOF'
#!/usr/bin/env bash
cmd="${1:-}"; shift || true
case "$cmd" in
  rev-parse)
    case "$*" in
      *--abbrev-ref*)      printf 'chump/test-001-x\n' ;;
      *--show-toplevel*)   printf '%s\n' "$FAKE_REPO" ;;
      *--git-common-dir*)  printf '%s/.git\n' "$FAKE_REPO" ;;
      *)                   printf '%s\n' "$FAKE_REPO" ;;
    esac ;;
  remote) printf 'https://github.com/testorg/testrepo.git\n' ;;
  diff)
    case "$*" in
      *--quiet*) exit 0 ;;
      *) printf '%s\n' "${MOCK_GIT_DIFF_FILES:-}"; exit "${MOCK_GIT_DIFF_RC:-0}" ;;
    esac ;;
  log) echo "subject"; exit 0 ;;
  rev-list) echo "1"; exit 0 ;;
  *) exit 0 ;;
esac
GITEOF
chmod +x "$ARM_MOCK/gh" "$ARM_MOCK/chump" "$ARM_MOCK/chump-coord" "$ARM_MOCK/git"

_run_case() { # $1=label $2=diff-files $3=diff-rc [extra bot-merge flags...]
    local _lbl="$1" _df="$2" _rc="$3"; shift 3
    CASE_AMB="$TMP/$_lbl.ambient.jsonl"; : > "$CASE_AMB"
    CASE_CHUMP="$TMP/$_lbl.chump.log"; : > "$CASE_CHUMP"
    CASE_OUT="$TMP/$_lbl.out.log"; : > "$CASE_OUT"
    ( cd "$ARM_REPO" && HOME="$ARM_HOME" PATH="$ARM_MOCK:$PATH" \
        MOCK_GIT_DIFF_FILES="$_df" MOCK_GIT_DIFF_RC="$_rc" \
        REPO_ROOT="$ARM_REPO" MAIN_REPO="$ARM_REPO" \
        GITHUB_REPOSITORY=testorg/testrepo \
        ARM_ARMED_MARKER="$TMP/armed-$_lbl.marker" \
        CHUMP_AMBIENT_LOG="$CASE_AMB" CHUMP_REC_LOG="$CASE_CHUMP" \
        CHUMP_MERGE_PIPELINE_LOCK_FILE="$TMP/mpl-$_lbl.lock" \
        CHUMP_BOT_MERGE_MOCK_INTEGRATOR_HEALTH=1 \
        bash "$BOT_MERGE" --gap TEST-001 --dry-run --no-local-build "$@" ) >"$CASE_OUT" 2>&1 || true
}

# 1. Docs-only (.md) diff → demoted to Mode B with META-206 reason, never writes ready_to_ship.
_run_case "docs-only" $'docs/a.md\nREADME.md' 0 --auto-merge
if grep -q 'mode-a-docs-only-force-b' "$CASE_OUT" \
    && grep -q 'INFRA-2133: routing mode=B' "$CASE_OUT" \
    && grep -q 'META-206' "$CASE_OUT" \
    && ! grep -q 'ready_to_ship' "$CASE_CHUMP"; then
    pass "META-206: docs-only (.md) diff demotes Mode A→B with META-206 reason and skips ready_to_ship [M1]"
else
    fail "META-206: docs-only diff should route mode=B with META-206 (got: $(grep 'INFRA-2133: routing mode=' "$CASE_OUT" | head -1))"
fi

# 2–4. Mixed (.md + .rs), non-trailing .md (foo.md.sh), and empty diff → all stay Mode A without META-206.
for _c in "mixed:docs/a.md|src/lib.rs:M1,and-or" "unanchored:foo.md.sh:M3" "empty::M2,and-or"; do
    _lbl="${_c%%:*}"; _rest="${_c#*:}"
    _raw="${_rest%%:*}"; _mut="${_rest##*:}"
    _df="${_raw//|/$'\n'}"
    _run_case "$_lbl" "$_df" 0 --auto-merge
    if grep -q 'INFRA-2133: routing mode=A' "$CASE_OUT" \
        && ! grep -q 'META-206' "$CASE_OUT"; then
        pass "META-206: ${_lbl} diff stays Mode A without META-206 reason [${_mut}]"
    else
        fail "META-206: ${_lbl} diff should stay Mode A without META-206 (got: $(grep 'INFRA-2133: routing mode=' "$CASE_OUT" | head -1)) [${_mut}]"
    fi
done

# 5. Already Mode B (no --auto-merge → CREDIBLE-1580 demotes first) + docs-only diff:
#    META-206 must NOT overwrite _BM_MODE_REASON (kills `==`→`!=` diff-line mutant + M4 reorder).
_run_case "already-b" "docs/a.md" 0
if grep -q 'INFRA-2133: routing mode=B' "$CASE_OUT" \
    && ! grep -q 'META-206' "$CASE_OUT"; then
    pass "META-206: already-demoted Mode B (no --auto-merge) preserves earlier reason without META-206 [==!=,M4]"
else
    fail "META-206: already-demoted Mode B must preserve earlier reason without META-206 (got: $(grep 'INFRA-2133: routing mode=' "$CASE_OUT" | head -1)) [==!=,M4]"
fi

echo ""
echo "=== test-bot-merge-docs-only-mode-b: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
