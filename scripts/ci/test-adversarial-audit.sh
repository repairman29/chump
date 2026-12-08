#!/usr/bin/env bash
# scripts/ci/test-adversarial-audit.sh — RESILIENT-2257 AC5.
# Synthetic fixture: PR #101 approved 5x on 5 heads (never merged) + a unit failed 2h.
# Asserts the report names both, two gaps are filed, nothing else is touched, and
# two mutants (loop threshold removed, unit-failure read removed) are KILLED.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/ops/adversarial-audit.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "ok - $1"; }; bad() { echo "FAIL - $1"; fail=1; }

NOW=1800000000
mkdir -p "$T/fx"
echo "$NOW" >"$T/fx/now_epoch"
for i in 1 2 3 4 5; do printf '101\thead%07d\tAPPROVE\t2026-12-08T0%d:00:00Z\t0\n' "$i" "$i"; done >"$T/fx/verdicts.tsv"
printf '102\tabc1234\tAPPROVE\t2026-12-08T01:00:00Z\t1\n' >>"$T/fx/verdicts.tsv"
printf 'chump-fleet-clone-index.service\tfailed\t%d\n' $((NOW-7200)) >"$T/fx/units.tsv"
printf '#!/usr/bin/env bash\necho "$@" >>"%s/chump.log"; echo "RESILIENT-%s"\n' "$T" '9${RANDOM}' >"$T/chump-stub"
chmod +x "$T/chump-stub"
printf '#!/usr/bin/env bash\necho "$@" >>"%s/ask.log"\n' "$T" >"$T/ask-stub"; chmod +x "$T/ask-stub"

run() { bash "$1" --fixture "$T/fx" --out-dir "$T/out" --chump-bin "$T/chump-stub" --ask-cmd "$T/ask-stub" --no-llm --date 2026-12-08 >/dev/null 2>&1; }

run "$SCRIPT"
R="$T/out/2026-12-08.md"
[[ -f "$R" ]] && ok "report written" || bad "report missing"
grep -q '#101' "$R" && grep -q 'approve loop' "$R" && ok "report names the approve loop" || bad "approve loop not named"
grep -q 'chump-fleet-clone-index.service' "$R" && ok "report names the failed unit" || bad "failed unit not named"
grep -q '^## FOUND' "$R" && grep -q '^## RETIRE' "$R" && ok "FOUND and RETIRE sections" || bad "sections missing"
grep -q '#102' "$R" && bad "merged PR #102 wrongly flagged" || ok "merged PR not flagged"
n="$(grep -c 'gap reserve' "$T/chump.log")"; [[ "$n" == 2 ]] && ok "two gaps filed" || bad "expected 2 gap reserves, got $n"
grep -q 'COMMAND:.*OUTPUT:.*THEORY:.*ALT:' "$T/chump.log" && ok "evidence carries COMMAND/OUTPUT/THEORY/ALT" || bad "evidence shape"
grep -q -- '--force' "$T/chump.log" && bad "dedup guard bypassed with --force" || ok "similarity guard left on"
[[ "$(wc -l <"$T/ask.log")" == 1 ]] && ok "exactly one RETIRE ask" || bad "expected one ask"
grep -q 'chump-fleet-clone-index.service' "$T/out/2026-12-08.md" && ok "retire lists the dead unit"

# Mutants: each must make the fixture assertions fail (KILLED).
mutant() { # name sed-expr expected-grep-that-must-vanish
    sed -E "$2" "$SCRIPT" >"$T/mut.sh"
    cmp -s "$SCRIPT" "$T/mut.sh" && { bad "mutant $1 did not change the script"; return; }
    rm -rf "$T/out"; : >"$T/chump.log"
    run "$T/mut.sh"
    if grep -q "$3" "$T/out/2026-12-08.md" 2>/dev/null; then bad "mutant $1 SURVIVED"; else ok "mutant $1 KILLED"; fi
}
mutant loop-threshold 's/^LOOP_MIN_APPROVES = 3 .*/LOOP_MIN_APPROVES = 999999/' 'approve loop'
mutant unit-failure-read 's/^UNIT_FAIL_MIN_AGE_S = 3600 .*/UNIT_FAIL_MIN_AGE_S = 999999999999/' 'clone-index'

exit $fail
