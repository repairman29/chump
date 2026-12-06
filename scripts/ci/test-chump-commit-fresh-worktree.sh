#!/usr/bin/env bash
# INFRA-3389: chump-commit.sh must not silently abort in a fresh worktree whose
# local .chump/state.db is empty (0-byte placeholder).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$ROOT/scripts/coord/chump-commit.sh"
fail=0
grep -q '_state_db="${MAIN_REPO:-\$REPO_ROOT}/.chump/state.db"' "$S" || { echo "FAIL: _state_db not resolved via MAIN_REPO"; fail=1; }
grep -q '\[\[ -s "\$_state_db" \]\]' "$S" || { echo "FAIL: empty state.db not skipped"; fail=1; }
# Behavioral: the exact prefix-lookup pipeline survives an empty db under strict mode.
command -v sqlite3 >/dev/null || { echo "SKIP behavioral (no sqlite3)"; exit $fail; }
d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
: > "$d/state.db"
out=$(bash -c 'set -euo pipefail; _p=$( (sqlite3 "$1" "SELECT DISTINCT substr(id,1,instr(id,\"-\")-1) FROM gaps;" 2>/dev/null | tr "\n" "|" | sed "s/|\$//") || true); echo "survived[$_p]"' _ "$d/state.db")
[[ "$out" == "survived[]" ]] || { echo "FAIL: pipeline aborted on empty db: $out"; fail=1; }
[[ $fail -eq 0 ]] && echo "PASS: test-chump-commit-fresh-worktree" || exit 1
