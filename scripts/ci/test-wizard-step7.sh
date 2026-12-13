#!/usr/bin/env bash
# INFRA-2068: smoke test for wizard-daemon Step 7 (wedge auto-file) using a stub chump.
# Tests: (1) basic filing + dedup, (2) rate-limit refusal, (3) dry-run refusal
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_REPO_ROOT="$T" CHUMP_WEDGE_AUTOFILE_DIR="$T/state"
export CHUMP_WIZARD_TEST_CHUMP="$T/chump" CHUMP_WEDGE_AUTOFILE_OUTCOME=OUT-1
: > "$T/gaps"; : > "$T/log"
cat > "$T/chump" <<STUB
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") cat "$T/gaps" ;;
  "gap reserve") t=""; while [ \$# -gt 0 ]; do [ "\$1" = --title ] && t="\$2"; shift; done
     echo "INFRA-9001 — \$t (P1/xs)" >> "$T/gaps"; echo INFRA-9001 ;;
  "gap set") echo "\$*" >> "$T/log" ;;
esac
STUB
chmod +x "$T/chump"

# Test 1: basic filing + dedup
ev='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"abc123def456abcd","failing_test_name":"fake_test","first_error_line":"boom X","occurrence_count":3,"sample_pr_numbers":["11","12"]}'
echo "$ev" > "$CHUMP_AMBIENT_LOG"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh"
grep -q 'sig abc123def456abcd' "$T/gaps" || { echo "FAIL: gap not filed"; exit 1; }
grep -q '"kind":"wedge_auto_filed".*"gap_id":"INFRA-9001"' "$CHUMP_AMBIENT_LOG" || { echo "FAIL: no emit"; exit 1; }
grep -q 'wedge_auto_filed: true' "$T/log" || { echo "FAIL: notes tag"; exit 1; }
grep -q 'Reproduce failing signature via fixture: boom X' "$T/log" || { echo "FAIL: AC stub"; exit 1; }
echo "$ev" >> "$CHUMP_AMBIENT_LOG"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh"
[ "$(wc -l < "$T/gaps")" = 1 ] || { echo "FAIL: duplicate gap created"; exit 1; }
grep -q 'auto_refile_count: +1' "$T/log" || { echo "FAIL: dedup note missing"; exit 1; }
[ "$(grep -c '"kind":"wedge_auto_filed"' "$CHUMP_AMBIENT_LOG")" = 1 ] || { echo "FAIL: extra emit"; exit 1; }

# Test 2: rate-limit refusal — MAX_PER_HOUR=1 with two distinct signatures
# Only the first should file; second hits the rate limit
T2="$(mktemp -d)"; trap "trap - EXIT; rm -rf '$T' '$T2'" EXIT
: > "$T2/gaps"; : > "$T2/log" "$T2/ambient.jsonl"
export CHUMP_AMBIENT_LOG="$T2/ambient.jsonl" CHUMP_WEDGE_AUTOFILE_DIR="$T2/state"
export CHUMP_WEDGE_AUTOFILE_MAX_PER_HOUR=1 CHUMP_WIZARD_TEST_CHUMP="$T2/chump"
ev1='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"sig1111111111111111","failing_test_name":"test1","first_error_line":"err1","occurrence_count":1,"sample_pr_numbers":["1"]}'
ev2='{"ts":"2026-12-13T10:00:01Z","kind":"wedge_class_detected","signature_hash":"sig2222222222222222","failing_test_name":"test2","first_error_line":"err2","occurrence_count":1,"sample_pr_numbers":["2"]}'
echo -e "$ev1\n$ev2" > "$T2/ambient.jsonl"
cat > "$T2/chump" <<STUB2
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") cat "$T2/gaps" 2>/dev/null || true ;;
  "gap reserve") t=""; while [ \$# -gt 0 ]; do [ "\$1" = --title ] && t="\$2"; shift; done
     gid="INFRA-\$(printf '%05d' \$((RANDOM % 100000)))"; echo "\$gid — \$t (P1/xs)" >> "$T2/gaps"; echo "\$gid" ;;
  "gap set") echo "\$*" >> "$T2/log" ;;
esac
STUB2
chmod +x "$T2/chump"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh"
# Exactly one gap should be filed (rate limit blocks the second)
[ "$(wc -l < "$T2/gaps")" = 1 ] || { echo "FAIL: rate-limit test: expected 1 gap, got $(wc -l < "$T2/gaps")"; exit 1; }
# Exactly one emit
[ "$(grep -c '"kind":"wedge_auto_filed"' "$T2/ambient.jsonl")" = 1 ] || { echo "FAIL: rate-limit test: expected 1 emit, got $(grep -c '"kind":"wedge_auto_filed"' "$T2/ambient.jsonl")"; exit 1; }

# Test 3: dry-run refusal — CHUMP_WIZARD_DAEMON_DRY_RUN=1
# No gaps should be filed, no emit, no state write, and reserve/set should NOT be called
T3="$(mktemp -d)"; trap "trap - EXIT; rm -rf '$T' '$T2' '$T3'" EXIT
: > "$T3/gaps"; : > "$T3/log" "$T3/ambient.jsonl" "$T3/calls"
export CHUMP_AMBIENT_LOG="$T3/ambient.jsonl" CHUMP_WEDGE_AUTOFILE_DIR="$T3/state"
export CHUMP_WIZARD_DAEMON_DRY_RUN=1 CHUMP_WEDGE_AUTOFILE_MAX_PER_HOUR=5 CHUMP_WIZARD_TEST_CHUMP="$T3/chump"
ev3='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"sig3333333333333333","failing_test_name":"dryrun_test","first_error_line":"dryrun_err","occurrence_count":1,"sample_pr_numbers":["3"]}'
echo "$ev3" > "$T3/ambient.jsonl"
cat > "$T3/chump" <<STUB3
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") cat "$T3/gaps" 2>/dev/null || true ;;
  "gap reserve") echo "gap reserve called" >> "$T3/calls"; exit 1 ;;
  "gap set") echo "gap set called" >> "$T3/calls"; exit 1 ;;
esac
STUB3
chmod +x "$T3/chump"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh" || true
# No gaps should be filed
[ ! -s "$T3/gaps" ] || { echo "FAIL: dry-run test: should have no gaps, got $(cat "$T3/gaps")"; exit 1; }
# No emit
[ "$(grep -c '"kind":"wedge_auto_filed"' "$T3/ambient.jsonl")" = 0 ] || { echo "FAIL: dry-run test: should have no emit"; exit 1; }
# Most importantly: reserve and set should NOT have been called at all (guard must work)
[ ! -s "$T3/calls" ] || { echo "FAIL: dry-run test: reserve/set should not be called in dry-run mode, got $(cat "$T3/calls")"; exit 1; }
# State file should NOT be written in dry-run mode (cursor must not advance)
[ ! -f "$T3/state/state.json" ] || { echo "FAIL: dry-run test: state.json should not be written, found: $(cat "$T3/state/state.json")"; exit 1; }

# Test 4: outcome gate used when CHUMP_WEDGE_AUTOFILE_OUTCOME is set
# The script should pass --outcome to gap reserve when the env var is set
# and NOT set CHUMP_GAP_RESERVE_NO_OUTCOME
T4="$(mktemp -d)"; trap "trap - EXIT; rm -rf '$T' '$T2' '$T3' '$T4'" EXIT
: > "$T4/gaps"; : > "$T4/log" "$T4/ambient.jsonl"
export CHUMP_AMBIENT_LOG="$T4/ambient.jsonl" CHUMP_WEDGE_AUTOFILE_DIR="$T4/state"
export CHUMP_WEDGE_AUTOFILE_OUTCOME=OUT-123 CHUMP_WIZARD_TEST_CHUMP="$T4/chump"
unset CHUMP_WIZARD_DAEMON_DRY_RUN  # Clear from Test 3
ev4='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"sig4444444444444444","failing_test_name":"test4","first_error_line":"err4","occurrence_count":1,"sample_pr_numbers":["4"]}'
echo "$ev4" > "$T4/ambient.jsonl"
cat > "$T4/chump" <<STUB4
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") cat "$T4/gaps" 2>/dev/null || true ;;
  "gap reserve")
     if [ -n "\${CHUMP_GAP_RESERVE_NO_OUTCOME:-}" ]; then
       echo "ERROR: CHUMP_GAP_RESERVE_NO_OUTCOME should NOT be set when outcome is set!" >&2
       exit 1
     fi
     gid="INFRA-4001"; echo "INFRA-4001 — test4 (P1/xs)" >> "$T4/gaps"; echo "\$*" >> "$T4/log"; echo "\$gid"
     ;;
  "gap set") echo "\$*" >> "$T4/log" ;;
esac
STUB4
chmod +x "$T4/chump"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh"
# Verify --outcome OUT-123 was passed to gap reserve
grep -q 'gap reserve.*--outcome OUT-123' "$T4/log" || { echo "FAIL: outcome gate test: --outcome should be passed when CHUMP_WEDGE_AUTOFILE_OUTCOME is set"; exit 1; }
# Verify the gap was filed (confirms the env check passed)
grep -q 'INFRA-4001' "$T4/gaps" || { echo "FAIL: outcome gate test: gap should be filed"; exit 1; }

# Test 5: outcome gate bypass when CHUMP_WEDGE_AUTOFILE_OUTCOME is unset
# The script should use CHUMP_GAP_RESERVE_NO_OUTCOME=1 bypass when outcome is unset
T5="$(mktemp -d)"; trap "trap - EXIT; rm -rf '$T' '$T2' '$T3' '$T4' '$T5'" EXIT
: > "$T5/gaps"; : > "$T5/log" "$T5/ambient.jsonl"
export CHUMP_AMBIENT_LOG="$T5/ambient.jsonl" CHUMP_WEDGE_AUTOFILE_DIR="$T5/state"
unset CHUMP_WEDGE_AUTOFILE_OUTCOME CHUMP_WIZARD_DAEMON_DRY_RUN  # Clear from Test 3
export CHUMP_WIZARD_TEST_CHUMP="$T5/chump"
ev5='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"sig5555555555555555","failing_test_name":"test5","first_error_line":"err5","occurrence_count":1,"sample_pr_numbers":["5"]}'
echo "$ev5" > "$T5/ambient.jsonl"
cat > "$T5/chump" <<STUB5
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") cat "$T5/gaps" 2>/dev/null || true ;;
  "gap reserve")
     # Check if CHUMP_GAP_RESERVE_NO_OUTCOME is set in the environment
     if [ -z "\${CHUMP_GAP_RESERVE_NO_OUTCOME:-}" ]; then
       echo "ERROR: CHUMP_GAP_RESERVE_NO_OUTCOME should be set when outcome is unset!" >&2
       exit 1
     fi
     gid="INFRA-5001"
     echo "INFRA-5001 — test5 (P1/xs)" >> "$T5/gaps"
     echo "\$*" >> "$T5/log"
     echo "\$gid"
     ;;
  "gap set") echo "\$*" >> "$T5/log" ;;
esac
STUB5
chmod +x "$T5/chump"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh"
# Verify the gap was filed (the stub passed and the bypass env var was set)
grep -q 'INFRA-5001' "$T5/gaps" || { echo "FAIL: outcome bypass test: gap should be filed"; cat "$T5/gaps" 2>&1; exit 1; }

# Test 6: dry-run guard on duplicate path — dedup should NOT add a note in dry-run
T6="$(mktemp -d)"; trap "trap - EXIT; rm -rf '$T' '$T2' '$T3' '$T4' '$T5' '$T6'" EXIT
: > "$T6/gaps"; : > "$T6/log" "$T6/ambient.jsonl"
export CHUMP_AMBIENT_LOG="$T6/ambient.jsonl" CHUMP_WEDGE_AUTOFILE_DIR="$T6/state"
export CHUMP_WIZARD_TEST_CHUMP="$T6/chump" CHUMP_WIZARD_DAEMON_DRY_RUN=1
unset CHUMP_WEDGE_AUTOFILE_OUTCOME
# Pre-seed a gap with the full signature (16 chars) so dedup path is triggered
# Hash abcd1234efgh5678 matches sig abcd1234efgh5678 (first 16 chars per line 70 of wizard-step7-wedge-autofile.sh)
echo "INFRA-6000 — auto-filed wedge: test6 sig abcd1234efgh5678" > "$T6/gaps"
ev6='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"abcd1234efgh5678","failing_test_name":"test6","first_error_line":"err6","occurrence_count":1,"sample_pr_numbers":["6"]}'
echo "$ev6" > "$T6/ambient.jsonl"
cat > "$T6/chump" <<STUB6
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") echo "gap list called" >> "$T6/log"; cat "$T6/gaps" 2>/dev/null || true ;;
  "gap set") echo "gap set called in dry-run!" >> "$T6/log"; exit 1 ;;
esac
STUB6
chmod +x "$T6/chump"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh" || true
# Verify that dedup path was actually reached by checking that gap list was called
grep -q 'gap list called' "$T6/log" || { echo "FAIL: dedup dry-run test: gap list should be called to reach dedup path"; exit 1; }
# In dry-run, gap set should NOT be called (the dedup dry guard must work)
grep -q 'gap set called in dry-run' "$T6/log" && { echo "FAIL: dedup dry-run test: gap set should not be called in dry-run"; exit 1; } || true
# State file should NOT be written
[ ! -f "$T6/state/state.json" ] || { echo "FAIL: dedup dry-run test: state.json should not be written"; exit 1; }

echo "PASS: wizard step7 smoke"
