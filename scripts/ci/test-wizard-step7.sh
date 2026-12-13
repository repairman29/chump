#!/usr/bin/env bash
# INFRA-2068: smoke test for wizard-daemon Step 7 (wedge auto-file) using a stub chump.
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
echo "PASS: wizard step7 smoke"
