#!/usr/bin/env bash
# MISSION-164: triage board routing/validation, intake gate, weekly report.
set -uo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok(){ echo "  PASS: $*"; PASS=$((PASS+1)); }; bad(){ echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
command -v jq >/dev/null || { echo "SKIP: jq"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; mkdir -p "$T/bin"
export CHUMP_TRIAGE_DIR="$T/tri" CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_INTAKE_LEDGER="$T/tri/ledger.jsonl"
cat >"$T/bin/gh" <<'G'
#!/usr/bin/env bash
echo "gh $*" >>"$T/calls.log"
G
cat >"$T/bin/chump" <<'G'
#!/usr/bin/env bash
echo "chump $*" >>"$T/calls.log"
G
chmod +x "$T/bin/"*; export T PATH="$T/bin:$PATH"
cat >"$T/agent.sh" <<'A'
#!/usr/bin/env bash
cat >/dev/null
echo '{"decision":"KILL","rationale":"no outcome","answers":{"q1_outcome":"none","q2_harm_if_unmerged":"no evidence","q3_superseded":"no","q4_repair_cost":"3 failures same signature","q5_shrinkable":"no","q6_plumbing_or_user":"plumbing"}}'
A
cat >"$T/badagent.sh" <<'A'
#!/usr/bin/env bash
cat >/dev/null; echo '{"decision":"MAYBE","answers":{"q1_outcome":"x"}}'
A
chmod +x "$T"/*.sh
B="$R/scripts/coord/pr-triage-board.sh"

# AC1: 3 failed repairs -> routed to board, no needs-human label
"$B" should-triage --held-hours 0 --failed-repairs 3 --dirty-hours 0 && ok "3 repairs triggers triage" || bad "trigger"
"$B" should-triage --held-hours 1 --failed-repairs 0 --dirty-hours 1 && bad "false trigger" || ok "healthy PR not triaged"
CHUMP_TRIAGE_AGENT_CMD="$T/agent.sh" "$B" route --pr 77 --gap X-1 --failed-repairs 3 >"$T/out" 2>&1
grep -q '"kind":"pr_triage_routed"' "$T/amb.jsonl" && ok "routed event emitted" || bad "no routed event"
grep -q 'needs-human' "$T/calls.log" "$T/amb.jsonl" 2>/dev/null && bad "needs-human applied" || ok "no needs-human"
grep -q 'delete-branch' "$T/calls.log" && bad "branch deleted" || ok "branch kept"
# AC2: output parses to a decision with all 6 answers
[[ "$(cat "$T/out")" == KILL ]] && ok "decision KILL" || bad "decision: $(cat "$T/out")"
jq -e '.answers|length==6' "$T"/tri/digest-*.jsonl >/dev/null && ok "digest has 6 answers" || bad "digest answers"
grep -q 'chump gap close X-1 --not-a-bug' "$T/calls.log" && ok "KILL closes gap" || bad "gap not closed"
CHUMP_TRIAGE_AGENT_CMD="$T/badagent.sh" "$B" route --pr 78 >/dev/null 2>&1; [[ $? -eq 4 ]] && ok "invalid agent output rejected" || bad "invalid accepted"
grep -q 'gh pr close 78' "$T/calls.log" && bad "closed on invalid output" || ok "no action on invalid output"
"$B" route --pr 79 >/dev/null 2>&1; [[ $? -eq 3 ]] && ok "no agent -> rc 3 (caller falls back)" || bad "rc"
# AC3: intake parks gap without outcome
G="$R/scripts/coord/intake-gate.sh"; printf 'OUT-1\n' >"$T/outs"; export CHUMP_INTAKE_KNOWN_OUTCOMES="$T/outs"
"$G" check --gap N-1 --title t --evidence "alert foo" >/dev/null 2>&1; [[ $? -eq 10 ]] && ok "no outcome -> parked" || bad "not parked"
"$G" is-dispatchable --gap N-1 && bad "parked gap dispatchable" || ok "parked gap not dispatchable"
"$G" check --gap N-2 --title t --outcome OUT-1 --evidence "alert foo" >/dev/null 2>&1 && ok "justified gap passes" || bad "justified failed"
"$G" check --gap N-3 --outcome OUT-1 >/dev/null 2>&1; [[ $? -eq 10 ]] && ok "no evidence -> parked" || bad "evidence gate"
# AC5: report
"$R/scripts/coord/triage-intake-report.sh" | jq -e '.gaps_filed==3 and .rejected_at_intake==2 and .late_kills==1' >/dev/null && ok "weekly report" || bad "report"
echo "=== $PASS passed, $FAIL failed ==="; [[ $FAIL -eq 0 ]]
