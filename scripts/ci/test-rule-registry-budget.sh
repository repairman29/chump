#!/usr/bin/env bash
# ZERO-WASTE-125 AC1+AC4: rulebook registry + doc-budget CI gate.
#  1. every scripts/git-hooks/pre-* hook must have a docs/observability/RULE_REGISTRY.yaml entry
#  2. the two agent-rule docs must be <= the registry's ratcheted ceiling
#     (one-in-one-out: lower the ceiling in the registry when you cut lines; never raise it)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REG="$ROOT/docs/observability/RULE_REGISTRY.yaml"
fail=0

[ -f "$REG" ] || { echo "FAIL: missing $REG"; exit 1; }

# 1. unregistered hooks
for f in "$ROOT"/scripts/git-hooks/pre-*; do
  [ -f "$f" ] || continue
  rel="scripts/git-hooks/$(basename "$f")"
  if ! grep -qE "^[[:space:]]+path:[[:space:]]*(\./)?${rel}[[:space:]]*$" "$REG"; then
    echo "FAIL: git hook $rel has no entry in docs/observability/RULE_REGISTRY.yaml"
    fail=1
  fi
done

# 2. doc budgets (ceiling comes from the registry `budgets:` block)
ceiling_for() { # $1 = budget key (claude_md|agents_md)
  awk -v k="$1:" '$1==k{f=1;next} f&&/ceiling_lines:/{print $2; exit} f&&/^[a-z]/{exit}' "$REG"
}
path_for() {
  awk -v k="$1:" '$1==k{f=1;next} f&&/path:/{print $2; exit} f&&/^[a-z]/{exit}' "$REG"
}
check_doc() { # $1 key
  local ceil lines p
  ceil="$(ceiling_for "$1")"
  p="$(path_for "$1")"
  [ -n "$ceil" ] && [ -n "$p" ] || { echo "FAIL: no budget for $1 in registry"; fail=1; return; }
  lines="$(wc -l < "$ROOT/$p")"
  if [ "$lines" -gt "$ceil" ]; then
    echo "FAIL: $p is $lines lines > ceiling $ceil (one-in-one-out: remove a rule before adding one)"
    fail=1
  else
    echo "ok: $p $lines <= $ceil"
  fi
}
check_doc claude_md
check_doc agents_md

exit "$fail"
