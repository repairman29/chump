#!/usr/bin/env bash
# test-fleet-doctor-config-drift-heal.sh — EFFECTIVE-1891
#
# A live ~/.chump/providers.env-style override with the model-escalation ladder
# REVERSED (paid-first) must be self-healed to the tracked cheapest-first value
# by fleet-doctor-strict.sh's tracked-config-drift check, so the check passes.
#   1. reversed ladder in live *.env  -> pass, file rewritten, .drift-bak kept,
#      secrets / other lines untouched.
#   2. CHUMP_CONFIG_DRIFT_HEAL=0      -> still fails, file untouched.
#   3. drift in a *.sh launcher       -> never rewritten, still fails.
# Fails without the change (no heal => check stays "fail").
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
DOCTOR="$REPO_ROOT/scripts/coord/fleet-doctor-strict.sh"
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[[ -f "$DOCTOR" ]] || fail "fleet-doctor-strict.sh missing"

T="$(mktemp -d -t test-drift-heal-XXXXXX)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/tracked" "$T/live"

export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1090
source "$DOCTOR"
last_status() { printf '%s' "${STATUSES[-1]:-}"; }

CHEAP="deepseek/deepseek-v4-flash,deepseek/deepseek-v4-pro"
REV="deepseek/deepseek-v4-pro,deepseek/deepseek-v4-flash"
printf 'CHUMP_MODEL_ESCALATION_LADDER=%s\n' "$CHEAP" > "$T/tracked/ladder.env"

write_live() {
    printf 'OPENROUTER_API_KEY=sk-secret\nCHUMP_MODEL_ESCALATION_LADDER=%s\nOTHER=1\n' "$REV" > "$1"
}
run_check() {
    CHUMP_CONFIG_DRIFT_TRACKED_GLOB="$T/tracked/*.env" \
    CHUMP_CONFIG_DRIFT_LIVE_GLOB="$1" \
    CHUMP_AMBIENT_LOG="$T/amb.jsonl" \
        check_tracked_config_drift
}

# 1. heal
write_live "$T/live/providers.env"
run_check "$T/live/providers.env"
[[ "$(last_status)" == "pass" ]] || fail "reversed ladder not healed (status=$(last_status))"
grep -qx "CHUMP_MODEL_ESCALATION_LADDER=$CHEAP" "$T/live/providers.env" || fail "ladder not rewritten"
grep -qx "OPENROUTER_API_KEY=sk-secret" "$T/live/providers.env" || fail "other line clobbered"
grep -qx "OTHER=1" "$T/live/providers.env" || fail "other line clobbered"
[[ -f "$T/live/providers.env.drift-bak" ]] || fail "no backup"
pass "reversed ladder healed to cheapest-first"

# 2. opt-out
write_live "$T/live/providers.env"
CHUMP_CONFIG_DRIFT_HEAL=0 run_check "$T/live/providers.env"
[[ "$(last_status)" == "fail" ]] || fail "opt-out should still fail"
grep -qx "CHUMP_MODEL_ESCALATION_LADDER=$REV" "$T/live/providers.env" || fail "opt-out modified file"
pass "CHUMP_CONFIG_DRIFT_HEAL=0 leaves drift in place"

# 3. launcher never rewritten
printf '#!/usr/bin/env bash\nexport CHUMP_MODEL_ESCALATION_LADDER=%s\n' "$REV" > "$T/live/node1-worker-run.sh"
run_check "$T/live/node1-worker-run.sh"
[[ "$(last_status)" == "fail" ]] || fail "launcher drift should fail"
grep -q "$REV" "$T/live/node1-worker-run.sh" || fail "launcher was rewritten"
pass "launcher scripts are never rewritten"

# 4. two drifted vars in ONE .env: .drift-bak must hold BOTH original values
printf 'CHUMP_MODEL_ESCALATION_LADDER=%s\nCHUMP_TWO_VAR=orig2\n' "$REV" > "$T/live/two.env"
printf 'CHUMP_MODEL_ESCALATION_LADDER=%s\nCHUMP_TWO_VAR=tracked2\n' "$CHEAP" > "$T/tracked/ladder.env"
run_check "$T/live/two.env"
[[ "$(last_status)" == "pass" ]] || fail "two-var file not healed (status=$(last_status))"
grep -qx "CHUMP_MODEL_ESCALATION_LADDER=$REV" "$T/live/two.env.drift-bak" || fail "backup lost first var's original"
grep -qx "CHUMP_TWO_VAR=orig2" "$T/live/two.env.drift-bak" || fail "backup lost second var's original"
grep -Eq '"kind": ?"tracked_config_drift_healed"' "$T/amb.jsonl" || fail "no healed ambient event"
grep -q "orig2" "$T/amb.jsonl" || fail "healed event lacks old values"
pass "one backup per file holds all original values; healed event emitted"

# 5. launcher drifts var X, .env drifts var Y: heal fixes Y, re-scan must still FAIL on X
printf 'CHUMP_VAR_X=goodx\nCHUMP_VAR_Y=goody\n' > "$T/tracked/ladder.env"
mkdir -p "$T/l5"
printf 'CHUMP_VAR_Y=bady\n' > "$T/l5/a.env"
printf '#!/usr/bin/env bash\nexport CHUMP_VAR_X=badx\n' > "$T/l5/b-worker-run.sh"
run_check "$T/l5/b-worker-run.sh $T/l5/a.env"
[[ "$(last_status)" == "fail" ]] || fail "launcher+env drift must still fail after heal (re-scan)"
grep -qx "CHUMP_VAR_Y=goody" "$T/l5/a.env" || fail "env var not healed"
grep -q "badx" "$T/l5/b-worker-run.sh" || fail "launcher rewritten"
pass "re-scan after heal keeps launcher drift failing"
