#!/usr/bin/env bash
# audit-path-pinned-gates.sh — CREDIBLE-237 AC4/AC6 sweep.
#
# Classifies every scripts/ci/test-*.sh that references a hardcoded Rust source
# path (src/**.rs, crates/*/src/**.rs) used as a REAL repo file:
#   LOCATION-PINNED   greps a real-repo src path (breaks/lies if code moves)
#   DANGLING          pinned path no longer exists in the repo (and the script
#                     does not create it as a fixture) -> positive asserts
#                     false-FAIL, NEGATIVE asserts false-PASS (vacuous)
#   VACUOUS-RISK      DANGLING + the script contains a negative assertion
#                     (`! grep`, `grep -q .. && fail`, `if grep -q ..; then fail`)
#                     with no existence precondition (ensure_target_exists / -e / -f)
# Fixture paths (script writes the path itself: printf/cat >/touch/mkdir/echo >)
# are ignored.
#
# Usage: audit-path-pinned-gates.sh [--strict] [--list]
#   --strict  exit 1 if any VACUOUS-RISK gate exists (the AC6 guard)
#   --list    print per-gate classification (default prints counts only)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
STRICT=0; LIST=0
for a in "$@"; do case "$a" in --strict) STRICT=1;; --list) LIST=1;; esac; done

pinned=0; dangling=0; vacuous=0
for f in scripts/ci/test-*.sh; do
  [[ "$f" == *fixture* || "$f" == *audit-path-pinned* ]] && continue
  paths=$(grep -v '^[[:space:]]*#' "$f" | grep -oE '(crates/[A-Za-z0-9_-]+/)?src/[A-Za-z0-9_/]+\.rs' | sort -u || true)
  [[ -z "$paths" ]] && continue
  has_neg=0
  grep -v '^[[:space:]]*#' "$f" | grep -qE '(! *grep|grep .*(&&|\|\|) *(fail|exit 1)|if +grep .*; *then *fail)' && has_neg=1
  has_guard=0
  grep -qE 'ensure_target_exists|\[\[ *! *-[ef] |\[\[ *-[ef] ' "$f" && has_guard=1
  for p in $paths; do
    # fixture: script itself creates this path
    if grep -qE "(>|touch|mkdir -p|tee|cp .*)[^|]*${p//./\\.}|write.*${p//./\\.}" "$f" \
       && grep -qE '(mktemp|TMP|tmp|fixture|FIXTURE)' "$f"; then continue; fi
    if [[ ! -e "$p" ]]; then
      pinned=$((pinned+1)); dangling=$((dangling+1))
      cls=DANGLING
      if (( has_neg && ! has_guard )); then cls=VACUOUS-RISK; vacuous=$((vacuous+1)); fi
      (( LIST )) && printf '%-14s %s  %s\n' "$cls" "$f" "$p"
    else
      pinned=$((pinned+1))
      (( LIST )) && printf '%-14s %s  %s\n' "LOCATION-PINNED" "$f" "$p"
    fi
  done
done
echo "audit-path-pinned-gates: location-pinned refs=$pinned dangling=$dangling vacuous-risk=$vacuous"
if (( STRICT && vacuous > 0 )); then
  echo "FAIL: $vacuous negative-assertion gate(s) pin a missing path without an existence guard" >&2
  exit 1
fi
