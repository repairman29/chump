#!/usr/bin/env bash
# MISSION-164: triage board + intake gate tests.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
command -v jq >/dev/null || { echo "SKIP: jq missing"; exit 0; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
export CHUMP_REPO_ROOT="$TMP" CHUMP_TRIAGE_DIR="$TMP/triage" CHUMP_INTAKE_DIR="$TMP/intake" \
       CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl" TMP
cat >"$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "gh $*" >>"$TMP/events.log"
GH
cat >"$TMP/bin/chump" <<'CH'
#!/usr/bin/env bash
if [[ "$1 $2" == "gap show" ]]; then
  case "$3" in
    G-NOOUT) echo '{"id":"G-NOOUT","title":"Some idea","created_at":1900000000,"outcome_id":null,"evidence":null}' ;;
    G-OK)    echo '{"id":"G-OK","title":"Real work","created_at":1900000000,"outcome_id":"PHASE-R","evidence":"alert X"}' ;;
    G-OLD)   echo '{"id":"G-OLD","title":"Legacy","created_at":1,"outcome_id":null,"evidence":null}' ;;
  esac
  exit 0
fi
echo "chump $*" >>"$TMP/events.log"; exit 0
CH
chmod +x "$TMP/bin/"*
export PATH="$TMP/bin:$PATH"
BOARD="$REPO_ROOT/scripts/coord/pr-triage-board.sh"
GATE="$REPO_ROOT/scripts/coord/intake-gate.sh"

echo "[1] 3 failed repairs -> routed to triage, not needs-human (organ wiring)"
grep -q 'pr-triage-board.sh" route' "$REPO_ROOT/scripts/dispatch/review-organ-tick.sh" \
  && ok "breaker routes to triage board" || bad "breaker not wired to triage board"
: >"$TMP/events.log"
bash "$BOARD" route 77 --reason "repair circuit breaker: 3/3" --gap G-OK --attempts 3 >/dev/null
grep -q '"kind":"pr_routed_to_triage"' "$TMP/ambient.jsonl" && ok "pr_routed_to_triage emitted" || bad "no routed event"
grep -q "needs-human" "$TMP/events.log" "$TMP/ambient.jsonl" && bad "needs-human applied" || ok "no needs-human label"
grep -q "gh pr comment 77" "$TMP/events.log" && ok "structured comment posted" || bad "no comment"

echo "[2] triage output parses: one of LAND/SHRINK/DEFER/KILL with 6 answers"
f="$TMP/triage/answers-77.txt"
d="$(bash "$BOARD" parse "$f")"; [[ "$d" =~ ^(LAND|SHRINK|DEFER|KILL)$ ]] && ok "decision=$d" || bad "bad decision '$d'"
for q in 1 2 3 4 5 6; do grep -q "^Q$q:" "$f" || bad "missing Q$q"; done
sed '/^Q4:/d' "$f" > "$TMP/bad1.txt"; bash "$BOARD" parse "$TMP/bad1.txt" >/dev/null 2>&1 && bad "accepted missing Q4" || ok "rejects missing answer"
sed 's/^DECISION:.*/DECISION: MAYBE/' "$f" > "$TMP/bad2.txt"; bash "$BOARD" parse "$TMP/bad2.txt" >/dev/null 2>&1 && bad "accepted bad decision" || ok "rejects invalid decision"
ls "$TMP"/triage/digest-*.jsonl >/dev/null 2>&1 && jq -e .decision "$TMP"/triage/digest-*.jsonl >/dev/null && ok "daily digest jsonl written" || bad "no digest"

echo "[3] grandfathered gap without outcome is LAND (not KILL)"
: >"$TMP/events.log"
bash "$BOARD" route 79 --reason "repair exhausted" --gap G-OLD --attempts 3 >/dev/null
grep -q "DECISION: LAND" "$TMP/triage/answers-79.txt" && ok "legacy gap without outcome -> LAND (not KILL)" || bad "legacy gap got wrong decision: $(cat "$TMP/triage/answers-79.txt" | grep DECISION)"
grep -qx "gh pr close 79" "$TMP/events.log" && bad "legacy gap PR was closed (should stay LAND)" || ok "legacy gap PR not closed"

echo "[4] no-outcome gap is KILLed by triage and parked at intake"
: >"$TMP/events.log"
bash "$BOARD" route 78 --reason t --gap G-NOOUT --attempts 3 | grep -q KILL && ok "no outcome => KILL" || bad "no outcome not KILL"
grep -q "gh pr close 78" "$TMP/events.log" && ! grep -q "delete-branch" "$TMP/events.log" && ok "closed, branch kept" || bad "close wrong"
# MUTANT: drop --not-a-bug from chump gap close in KILL branch
grep -q "chump gap close.*--not-a-bug" "$TMP/events.log" && ok "gap closed with --not-a-bug (KILL mutant check)" || bad "KILL did not close gap with --not-a-bug"
bash "$GATE" check G-NOOUT >/dev/null; rc=$?
[[ $rc == 3 ]] && ok "gap without outcome parked (rc 3)" || bad "rc=$rc"
bash "$GATE" is-parked G-NOOUT && ok "is-parked => not dispatched" || bad "not parked"
bash "$GATE" check G-OK >/dev/null && ! bash "$GATE" is-parked G-OK && ok "justified gap passes" || bad "G-OK blocked"
bash "$GATE" check G-OLD >/dev/null && ok "legacy gap grandfathered" || bad "legacy parked"
grep -q 'intake-gate.sh" check' "$REPO_ROOT/scripts/dispatch/worker.sh" && ok "worker consults gate before dispatch" || bad "worker not wired"

echo "[5] worker skips parked gaps, dispatches valid ones"
# Simulate a pick that should be skipped (gap is parked)
bash "$GATE" is-parked G-NOOUT && {
  if ! bash "$GATE" check G-NOOUT >/dev/null 2>&1; then
    ok "parked gap check returns non-zero"
  else
    bad "parked gap check should fail"
  fi
} || bad "gap not parked but should be"
# Valid gap should pass
bash "$GATE" check G-OK >/dev/null 2>&1 && ok "valid gap passes check" || bad "valid gap failed check"

echo "[6] weekly report"
bash "$GATE" report | jq -e '.rejected_at_intake>=1 and .prs_killed_late>=1' >/dev/null && ok "weekly intake-vs-late-kill report" || bad "report wrong"

echo "passed=$PASS failed=$FAIL"
(( FAIL == 0 ))
