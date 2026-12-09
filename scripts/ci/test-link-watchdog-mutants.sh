#!/usr/bin/env bash
# test-link-watchdog-mutants.sh — RESILIENT-2284: each mutant of link-watchdog.sh must be KILLED
# by test-link-watchdog.sh; the unmutated script must pass.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../node/link-watchdog.sh"; T="$HERE/test-link-watchdog.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
bash "$T" >/dev/null 2>&1 || { echo "FAIL: baseline test fails"; bash "$T"; exit 1; }
echo "ok - baseline passes"
rc=0
mut() { # name sed-expr
  sed -E "$2" "$SRC" > "$W/$1.sh"
  cmp -s "$SRC" "$W/$1.sh" && { echo "FAIL: mutant $1 did not change the source"; rc=1; return; }
  if LW_MUTANT=1 LW_MUTANT_SRC="$W/$1.sh" bash "$T" >/dev/null 2>&1; then echo "FAIL: mutant $1 SURVIVED"; rc=1; else echo "ok - mutant $1 KILLED"; fi
}
mut cap 's/if \(\( n >= MAX_RELOADS \)\); then/if (( n >= 9999 )); then/'
mut order 's/\(\( fails >= 4 \)\) && \(\( \(fails - 4\) % 4 == 0 \)\)/(( fails >= 2 )) \&\& (( (fails - 2) % 4 == 0 ))/'
mut wired 's/if carrier "\$WIRED" && \[\[ "\$dd" == "\$WIRED" \]\]; then/if false; then/'
exit $rc
