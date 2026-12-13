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
# No gaps should be filed, no emit
T3="$(mktemp -d)"; trap "trap - EXIT; rm -rf '$T' '$T2' '$T3'" EXIT
: > "$T3/gaps"; : > "$T3/log" "$T3/ambient.jsonl"
export CHUMP_AMBIENT_LOG="$T3/ambient.jsonl" CHUMP_WEDGE_AUTOFILE_DIR="$T3/state"
export CHUMP_WIZARD_DAEMON_DRY_RUN=1 CHUMP_WEDGE_AUTOFILE_MAX_PER_HOUR=5 CHUMP_WIZARD_TEST_CHUMP="$T3/chump"
ev3='{"ts":"2026-12-13T10:00:00Z","kind":"wedge_class_detected","signature_hash":"sig3333333333333333","failing_test_name":"dryrun_test","first_error_line":"dryrun_err","occurrence_count":1,"sample_pr_numbers":["3"]}'
echo "$ev3" > "$T3/ambient.jsonl"
cat > "$T3/chump" <<STUB3
#!/usr/bin/env bash
case "\$1 \$2" in
  "gap list") cat "$T3/gaps" 2>/dev/null || true ;;
  "gap reserve") t=""; while [ \$# -gt 0 ]; do [ "\$1" = --title ] && t="\$2"; shift; done
     echo "ERROR: dry-run should not call reserve!" >&2; exit 1 ;;
  "gap set") echo "ERROR: dry-run should not call set!" >&2; exit 1 ;;
esac
STUB3
chmod +x "$T3/chump"
bash "$ROOT/scripts/coord/wizard-step7-wedge-autofile.sh" || true
# No gaps should be filed
[ ! -s "$T3/gaps" ] || { echo "FAIL: dry-run test: should have no gaps, got $(cat "$T3/gaps")"; exit 1; }
# No emit
[ "$(grep -c '"kind":"wedge_auto_filed"' "$T3/ambient.jsonl")" = 0 ] || { echo "FAIL: dry-run test: should have no emit"; exit 1; }

echo "PASS: wizard step7 smoke"
