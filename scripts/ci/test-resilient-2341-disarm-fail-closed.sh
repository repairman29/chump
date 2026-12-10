#!/usr/bin/env bash
# RESILIENT-2341: review organ disarm_if_armed is fail-closed; arm path refuses review-held.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok   $*"; }; bad(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/r2341.XXXXXX")"; trap 'rm -rf "$T"' EXIT
SRC="${DISARM_SRC:-$ROOT/scripts/dispatch/review-organ-tick.sh}"

# Extract disarm_if_armed from the organ and run it with stubs.
awk '/^disarm_if_armed\(\) \{/{f=1} f{print} f&&/^}/{exit}' "$SRC" > "$T/fn.sh"
[[ -s "$T/fn.sh" ]] || { echo "FAIL: disarm_if_armed not found"; exit 1; }

run() { # <armed-probe: true|false|fail> <disable: ok|fail>
  : > "$T/calls"; : > "$T/events"
  PROBE="$1" DISABLE="$2" T="$T" bash -c '
    REPO=""; REVIEW_NEEDS_HUMAN_LABEL=needs-human
    log(){ echo "$*" >> "$T/log"; }; ts(){ echo T; }; emit(){ echo "$1" >> "$T/events"; }
    label_add(){ echo "LABEL $1 $2" >> "$T/calls"; }
    GH(){ case "$*" in
      *autoMergeRequest*) [[ $PROBE == fail ]] && return 1; echo $PROBE;;
      *--disable-auto*) echo "DISABLE $*" >> "$T/calls"; [[ $DISABLE == ok ]];;
    esac; }
    source "$T/fn.sh"; disarm_if_armed 77'
}
run true ok
grep -q 'DISABLE pr merge 77 --disable-auto' "$T/calls" && ok "armed + negative: --disable-auto invoked" || bad "no --disable-auto"
grep -q pr_disarmed_negative_verdict "$T/events" && ok "success event emitted" || bad "no success event"
run false ok
[[ ! -s "$T/calls" ]] && ok "not armed: no write" || bad "wrote when not armed"
run true fail
grep -q 'LABEL 77 needs-human' "$T/calls" && grep -q pr_disarm_failed "$T/events" && ok "disable fails: needs-human + pr_disarm_failed (fail-closed)" || bad "fail-open on disable failure"
run fail ok
grep -q 'DISABLE' "$T/calls" && ok "unreadable probe: still attempts disable (fail-closed)" || bad "unreadable probe skipped disable"

# Arm path refuses when review-held is present.
ARMPOL="$ROOT/scripts/coord/lib/arm-policy.sh"
mkdir -p "$T/bin"; cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$*" == *"pr view"* ]]; then echo '{"labels":[{"name":"review-held"}],"body":"","comments":[],"headRefOid":"abc1234"}'; exit 0; fi
exit 0
GH
chmod +x "$T/bin/gh"
if (PATH="$T/bin:$PATH" CHUMP_AMBIENT_LOG="$T/amb.jsonl" bash -c "source '$ARMPOL'; arm_policy_allows 77 test-armer" >/dev/null 2>&1); then
  bad "arm_policy_allows allowed a review-held PR"
else ok "arm path refuses review-held PR"; fi
echo "r2341: pass=$PASS fail=$FAIL"; [[ $FAIL == 0 ]]
