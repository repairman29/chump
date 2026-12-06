#!/usr/bin/env bash
# test-rot-reaper-approved-hold.sh — ZERO-WASTE-154 AC1
# A required-check-red PR with a current-head APPROVE must be HELD, never reaped.
# Depth tier: EDGE — drives the real reaper in --dry-run against a fixture.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REAPER="$REPO_ROOT/scripts/ops/rot-reaper.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FAIL=0
ok(){ echo "PASS: $*"; }; bad(){ echo "FAIL: $*"; FAIL=1; }
mkdir -p "$TMP/bin"
printf '#!/usr/bin/env bash\n[[ "$1" == "api" && "$2" == "user" ]] && { echo repairman29; exit 0; }\nexit 0\n' > "$TMP/bin/gh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/chump"
chmod +x "$TMP/bin"/*; export PATH="$TMP/bin:$PATH"
OLD="$(python3 -c "from datetime import datetime,timezone,timedelta;print((datetime.now(timezone.utc)-timedelta(hours=12)).strftime('%Y-%m-%dT%H:%M:%SZ'))")"
HF='[{"name":"cargo-test-required","status":"COMPLETED","conclusion":"FAILURE"},{"name":"verified","status":"COMPLETED","conclusion":"FAILURE"}]'
cat > "$TMP/prs.json" <<J
[
 {"number":401,"title":"ZERO-WASTE-901: approved but red","mergeStateStatus":"BLOCKED","mergeable":"MERGEABLE","createdAt":"$OLD","headRefName":"a","isDraft":false,"autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":$HF},
 {"number":402,"title":"ZERO-WASTE-902: unapproved and red","mergeStateStatus":"BLOCKED","mergeable":"MERGEABLE","createdAt":"$OLD","headRefName":"b","isDraft":false,"autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":$HF}
]
J
export CHUMP_ROT_REAPER_SPARE_STATE_DIR="$TMP/s" CHUMP_ROT_REAPER_FLAKE_COOLDOWN_DIR="$TMP/f"
out="$(CHUMP_ROT_REAPER_APPROVED_PRS="401" CHUMP_ROT_REAPER_PR_JSON="$TMP/prs.json" CHUMP_ROT_REAPER_REQUIRED_CHECKS=verified bash "$REAPER" --dry-run 2>&1)"
echo "$out"
echo "$out" | grep -qE 'PR #401 .*current-head APPROVE → HOLD' && ok "#401 approved held" || bad "#401 not held"
echo "$out" | grep -qE 'PR #401 .*→ REAP' && bad "#401 reaped" || ok "#401 not reaped"
echo "$out" | grep -qE 'PR #402 .*→ REAP' && ok "#402 unapproved still reaped" || bad "#402 not reaped"
exit $FAIL
