#!/usr/bin/env bash
# scripts/ci/test-store-resolver-guard.sh — RESILIENT-2283 receipts.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
LIB="$REPO_ROOT/scripts/coord/lib/state-store.sh"
FH="$TMP/home"; mkdir -p "$FH/chump/.chump"; git init -q "$FH/chump"
CANON="$FH/chump/.chump/state.db"; echo seed >"$CANON"
resolve() { ( cd "$FH/chump" && HOME="$FH" CHUMP_SANDBOX_STORE_DIR="$TMP/scratch" env -u CHUMP_STATE_DB "$@" bash -c ". '$LIB'; chump_state_db '$FH/chump'" 2>"$TMP/err" ); }
# AC1: CHUMP_TEST=1 -> scratch, logged once; plain -> canonical
[[ "$(resolve CHUMP_TEST=1)" == "$TMP/scratch/state.db" ]] && ok "CHUMP_TEST=1 gets scratch store" || bad "CHUMP_TEST=1 got canonical"
grep -q "store guard" "$TMP/err" && ok "guard logged" || bad "guard not logged"
[[ "$(resolve CHUMP_X=1)" == "$CANON" ]] && ok "non-test caller still resolves canonical" || bad "regression: canonical not resolved"
# mutant: guard removed -> canonical returned -> test would write it
sed 's/_chump_store_caller_is_scratch; then/false; then/' "$LIB" >"$TMP/mut.sh"
m="$( cd "$FH/chump" && HOME="$FH" CHUMP_TEST=1 env -u CHUMP_STATE_DB bash -c ". '$TMP/mut.sh'; chump_state_db '$FH/chump'" 2>/dev/null )"
[[ "$m" == "$CANON" ]] && ok "mutant (guard removed) hands out canonical -> KILLED by assertion above" || bad "mutant not detected"
# AC2: sandbox preamble fails when canonical changes
cat >"$TMP/t.sh" <<EOT
export CHUMP_CANONICAL_STORE="$CANON"
. "$REPO_ROOT/scripts/ci/lib/sandbox-store.sh"; sandbox_store_arm
[[ "\${T_MUTATE:-}" == 1 ]] && { rm -f "$CANON"; echo new >"$CANON"; }
exit 0
EOT
bash "$TMP/t.sh"; [[ $? -eq 0 ]] && ok "preamble passes when canonical untouched" || bad "preamble false positive"
T_MUTATE=1 bash "$TMP/t.sh" 2>/dev/null; [[ $? -eq 97 ]] && ok "preamble fails (97) when canonical replaced" || bad "preamble missed replace"
# AC3: lint
printf 'rm -f "$HOM''E/chump/.chump/state.db"\n' >"$TMP/test-bad.sh"; printf 'rm -f "$TMP/x/.chump/state.db"\n' >"$TMP/test-good.sh"
bash "$REPO_ROOT/scripts/ci/lint-test-store-paths.sh" "$TMP/test-bad.sh" 2>/dev/null && bad "lint passed bad script" || ok "lint fails script touching canonical"
bash "$REPO_ROOT/scripts/ci/lint-test-store-paths.sh" "$TMP/test-good.sh" 2>/dev/null && ok "lint passes scratch script" || bad "lint false positive"
bash "$REPO_ROOT/scripts/ci/lint-test-store-paths.sh" >/dev/null 2>&1 && ok "lint clean over repo tests" || bad "lint flags repo tests"
# AC4: canary
export CHUMP_CANONICAL_STORE="$CANON" CHUMP_AMBIENT_LOG="$TMP/amb.jsonl" CHUMP_STORE_CANARY_NO_PAGE=1
bash "$REPO_ROOT/scripts/coord/store-canary.sh"
echo replaced >"$CANON.new"; mv "$CANON.new" "$CANON"
bash "$REPO_ROOT/scripts/coord/store-canary.sh"
grep -q '"kind":"store_replaced"' "$TMP/amb.jsonl" 2>/dev/null && ok "canary emits store_replaced on inode change" || bad "canary silent"
echo "passed=$PASS failed=$FAIL"; [[ $FAIL -eq 0 ]]
