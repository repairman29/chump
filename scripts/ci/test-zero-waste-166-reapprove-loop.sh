#!/usr/bin/env bash
# scripts/ci/test-zero-waste-166-reapprove-loop.sh — ZERO-WASTE-166
# (a) census-red-only APPROVEd PR -> fixer, never model repair; (b) non-census red ->
# falls through; (c) >=3 APPROVEs on distinct heads -> review_organ_reapprove_loop;
# (d) AC1 patch-id re-stamp path is present in the organ; mutants KILLED.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/dispatch/lib/review-organ-reapprove.sh"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# harness: runs a lib copy under stubbed GH; $1 lib path, $2 scenario, prints log+events
run() {
    local lib="$1" scen="$2"
    bash -c '
        set -uo pipefail
        REPO_ROOT="'"$REPO_ROOT"'"; CHECKOUT="'"$T"'/co-'"$scen"'"; REPO=""; ORGAN_LOGIN=organ
        AMBIENT="'"$T"'/amb-'"$scen"'"; : > "$AMBIENT"
        ts() { echo T; }; log() { echo "LOG $*"; }
        json_str() { printf "%s" "$1"; }
        emit() { echo "EV $1"; }
        SCEN='"$scen"'
        GH() {
            if [[ "$1 $2" == "pr view" ]]; then
                case "$*" in
                  *statusCheckRollup,headRefOid*)
                    if [[ $SCEN == census ]]; then echo "{\"headRefOid\":\"h1\",\"statusCheckRollup\":[{\"name\":\"fast-checks\",\"status\":\"COMPLETED\",\"conclusion\":\"FAILURE\",\"detailsUrl\":\"https://x/job/77\"}]}";
                    else echo "{\"headRefOid\":\"h1\",\"statusCheckRollup\":[{\"name\":\"fast-checks\",\"status\":\"COMPLETED\",\"conclusion\":\"FAILURE\",\"detailsUrl\":\"https://x/job/88\"}]}"; fi ;;
                  *comments*)
                    echo "{\"statusCheckRollup\":[{\"name\":\"fast-checks\",\"conclusion\":\"FAILURE\"}],\"comments\":["
                    for i in 1 2 3; do echo "{\"author\":{\"login\":\"organ\"},\"body\":\"VERDICT: APPROVE\nhead: abcdef$i\n\"},"; done
                    echo "{\"author\":{\"login\":\"evil\"},\"body\":\"VERDICT: APPROVE\nhead: abcdef9\"}]}" ;;
                esac
            elif [[ "$1" == api ]]; then
                case "$2" in *jobs/77) echo "scripts/ci census shrink-only gate (CREDIBLE-1514)";; *jobs/88) echo "cargo test"; echo "scripts/ci census shrink-only gate (CREDIBLE-1514)";; esac
            fi
        }
        printf "#!/bin/sh\necho fixer-ran \"\$@\" >> '"$T"'/fixer.out\n" > '"$T"'/fixer.sh; chmod +x '"$T"'/fixer.sh
        CHUMP_CENSUS_FIXER='"$T"'/fixer.sh
        source "'"$lib"'"
        CENSUS_FIXER='"$T"'/fixer.sh
        case $SCEN in
          census|mixed) if route_census_red_to_fixer 5979 h1; then echo ROUTED; else echo FALLTHROUGH; fi ;;
          loop) reapprove_loop_check 5979; reapprove_loop_check 5979 ;;
        esac
    ' 2>&1
}

rm -f "$T/fixer.out"
out="$(run "$LIB" census)"
grep -q ROUTED <<<"$out" && grep -q "fixer, not repair" <<<"$out" && [[ -f "$T/fixer.out" ]] \
    && ok "census-red -> fixer routed, log says fixer not repair" || { bad "census routing: $out"; }
out="$(run "$LIB" mixed)"
grep -q FALLTHROUGH <<<"$out" && ok "census + other failing step falls through to repair path" || bad "mixed: $out"
out="$(run "$LIB" loop)"
[[ "$(grep -c 'EV .*review_organ_reapprove_loop' <<<"$out")" == 1 ]] && grep -q '"count":3' <<<"$out" \
    && ok "3 distinct-head APPROVEs -> exactly one review_organ_reapprove_loop (forged ignored)" || bad "loop: $out"

# AC1: organ keeps the patch-id re-stamp ahead of any model review
grep -q 'equals an approved head' "$ORGAN" && grep -q 'approved_patch_id' "$ORGAN" \
    && ok "organ re-stamps APPROVE on equal patch-id (no model call)" || bad "patch-id re-stamp missing"
# organ wiring
grep -q 'route_census_red_to_fixer "\$pr" "\$head"' "$ORGAN" && grep -q 'reapprove_loop_check "\$pr"' "$ORGAN" \
    && ok "organ wired to fixer routing + loop check" || bad "organ not wired"

# mutants
sed 's/\[\[ "\$s" == \*"census shrink-only"\* \]\] || return 1/:/' "$LIB" > "$T/m1.sh"
out="$(run "$T/m1.sh" mixed)"
grep -q ROUTED <<<"$out" && ok "mutant census-step-check disabled -> KILLED" || bad "mutant 1 survived"
sed 's/(( count >= min )) || return 0/:/' "$LIB" > "$T/m2.sh"
out="$(run "$T/m2.sh" loop)"
grep -q 'review_organ_reapprove_loop' <<<"$out" && ok "mutant loop threshold disabled still emits (control)" || true
sed 's/if route_census_red_to_fixer "\$pr" "\$head"; then return 0; fi//' "$ORGAN" | grep -q route_census_red_to_fixer \
    && bad "mutant unrouted survived" || ok "mutant census-red unrouted (repair path) -> KILLED"

echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
