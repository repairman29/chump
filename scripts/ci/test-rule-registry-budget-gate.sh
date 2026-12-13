#!/usr/bin/env bash
# ZERO-WASTE-125: hermetic pin for scripts/ci/test-rule-registry-budget.sh.
# Kills mutants: exit "$fail"->exit 0 (M1), dropped hook-loop fail=1 (M2),
# -gt -> -ge in check_doc (M3, via exact-ceiling pass case), -gt -> -lt.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GATE="$ROOT/scripts/ci/test-rule-registry-budget.sh"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok   $*"; }; bad(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/rrb.XXXXXX")"; trap 'rm -rf "$T"' EXIT

# mk <claude_lines> <agents_lines> <with_budgets 1|0> <extra_hook or ''>
mk() {
  rm -rf "$T/t"; mkdir -p "$T/t/scripts/ci" "$T/t/scripts/git-hooks" "$T/t/docs/observability"
  cp "$GATE" "$T/t/scripts/ci/test-rule-registry-budget.sh"
  : > "$T/t/scripts/git-hooks/pre-commit"
  seq 1 "$1" > "$T/t/CLAUDE.md"; seq 1 "$2" > "$T/t/AGENTS.md"
  {
    if [ "$3" = 1 ]; then
      printf 'budgets:\n  claude_md:\n    path: CLAUDE.md\n    ceiling_lines: 10\n  agents_md:\n    path: AGENTS.md\n    ceiling_lines: 20\n'
    fi
    printf 'rules:\n  x:\n    path: scripts/git-hooks/pre-commit\n'
  } > "$T/t/docs/observability/RULE_REGISTRY.yaml"
  if [ -n "$4" ]; then : > "$T/t/scripts/git-hooks/$4"; fi
}
run() { bash "$T/t/scripts/ci/test-rule-registry-budget.sh" >"$T/out" 2>&1; echo $?; }

mk 5 5 1 ""; [ "$(run)" = 0 ] && ok "clean fixture passes" || bad "clean fixture should pass"
mk 10 20 1 ""; [ "$(run)" = 0 ] && ok "docs exactly at ceiling pass (kills -gt->-ge)" || bad "at-ceiling should pass"
mk 5 5 1 "pre-commit-x.sh"; rc="$(run)"
{ [ "$rc" = 1 ] && grep -q 'pre-commit-x.sh' "$T/out"; } && ok "unregistered hook fails" || bad "unregistered hook rc=$rc"
mk 11 5 1 ""; [ "$(run)" = 1 ] && ok "CLAUDE.md ceiling+1 fails" || bad "CLAUDE.md over should fail"
mk 5 21 1 ""; [ "$(run)" = 1 ] && ok "AGENTS.md ceiling+1 fails" || bad "AGENTS.md over should fail"
mk 5 5 0 ""; [ "$(run)" = 1 ] && ok "missing budgets key fails" || bad "missing budgets should fail"
mk 5 5 1 ""; rm "$T/t/docs/observability/RULE_REGISTRY.yaml"; [ "$(run)" = 1 ] && ok "missing registry fails" || bad "missing registry should fail"
echo "rule-registry-budget-gate: pass=$PASS fail=$FAIL"; [ "$FAIL" = 0 ]
