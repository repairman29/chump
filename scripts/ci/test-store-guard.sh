#!/usr/bin/env bash
# RESILIENT-2283 receipts: resolver guard, canary, lint (with mutants).
set -uo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok(){ echo "  PASS: $*"; PASS=$((PASS+1)); }; bad(){ echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
T="$(mktemp -d -p /tmp)"; trap 'rm -rf "$T"' EXIT
# AC1: linked worktree under /tmp-ish + CHUMP_TEST=1 -> scratch, not hub
mkdir -p "$T/hub/.git/worktrees/w" "$T/wt/sub"
echo "../.." >"$T/hub/.git/worktrees/w/commondir" ; echo "gitdir: $T/hub/.git/worktrees/w" >"$T/wt/.git"
run(){ ( unset CHUMP_STATE_DB; export HOME="$T/h"; mkdir -p "$HOME"; . "${1:-$R/scripts/coord/lib/state-store.sh}"; chump_state_db "$T/wt" 2>/dev/null ); }
got="$(CHUMP_TEST=1 run)"
[[ "$got" == "$T/wt/.chump/state.db" ]] && ok "CHUMP_TEST=1 linked worktree -> scratch store" || bad "got $got"
got="$(CHUMP_TEST= run)"
[[ "$got" == "$T/wt/.chump/state.db" ]] && ok "/tmp root -> scratch store" || bad "tmp root got $got"
# mutant: guard removed -> canonical returned -> must be detected
sed 's/_chump_store_guard=1/_chump_store_guard=/g' "$R/scripts/coord/lib/state-store.sh" >"$T/mut.sh"
got="$(CHUMP_TEST=1 run "$T/mut.sh")"
[[ "$got" == "$T/hub/.chump/state.db" ]] && ok "MUTANT guard removed -> canonical -> KILLED" || bad "mutant survived: $got"
# AC4: canary
AMB="$T/amb.jsonl"; : >"$AMB"; echo a >"$T/db"
export CHUMP_AMBIENT_LOG="$AMB"
bash "$R/scripts/coord/store-replaced-canary.sh" --db "$T/db" --stamp "$T/st"
echo bb >"$T/db.new"; mv "$T/db.new" "$T/db"
bash "$R/scripts/coord/store-replaced-canary.sh" --db "$T/db" --stamp "$T/st" 2>/dev/null
grep -q '"kind":"store_replaced"' "$AMB" && ok "canary emits store_replaced on inode change" || bad "no store_replaced"
# AC3: lint
printf '%s\n' 'sqlite3 "$HOME/chump/.chump/state.db" "x"' >"$T/test-bad.sh"  # lint-ok fixture text
printf 'sqlite3 "$TMP/state.db" "x"\n' >"$T/test-good.sh"
bash "$R/scripts/ci/lint-test-store-paths.sh" "$T/test-bad.sh" 2>/dev/null && bad "lint passed bad" || ok "lint fails canonical-path test"
bash "$R/scripts/ci/lint-test-store-paths.sh" "$T/test-good.sh" && ok "lint passes scratch test" || bad "lint failed good"
echo "=== test-store-guard: $PASS passed, $FAIL failed ==="; [[ $FAIL -eq 0 ]]
