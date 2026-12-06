#!/usr/bin/env bash
# unit-failed-heal.sh — RESILIENT-1603. Consumer for kind=fleet_health_unit_failed
# (duty-officer T1 action, docs/process/PLAYBOOK_REGISTRY.yaml).
#
# For every chump unit currently `failed`: reset-failed + restart (first strike).
# If the same unit was already struck before (state file) and is failed again,
# file ONE gap for it (second strike) instead of whispering into a suppressed notify.
#
# Env (test hooks): CHUMP_UNIT_HEAL_SYSTEMCTL (default "systemctl"; also tries --user),
#   CHUMP_UNIT_HEAL_STATE (strike file), CHUMP_UNIT_HEAL_GAP_CMD (default "chump gap reserve"),
#   CHUMP_UNIT_HEAL_DRY=1 (no gap filing), CHUMP_AMBIENT_LOG.
set -uo pipefail
SC="${CHUMP_UNIT_HEAL_SYSTEMCTL:-systemctl}"
STATE="${CHUMP_UNIT_HEAL_STATE:-${HOME:-/tmp}/.chump/unit-heal-strikes.txt}"
AMBIENT="${CHUMP_AMBIENT_LOG:-.chump-locks/ambient.jsonl}"
GAP_CMD="${CHUMP_UNIT_HEAL_GAP_CMD:-chump gap reserve}"
mkdir -p "$(dirname "$STATE")" "$(dirname "$AMBIENT")" 2>/dev/null || true
touch "$STATE" 2>/dev/null || true

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# scanner-anchor: "kind":"unit_failed_healed"
# scanner-anchor: "kind":"unit_failed_gap_filed"
emit() { printf '{"ts":"%s","kind":"%s","unit":"%s","detail":"%s"}\n' "$(ts)" "$1" "$2" "$3" >> "$AMBIENT" 2>/dev/null || true; }

units() {
  { $SC list-units 'chump-*' --state=failed --no-legend --plain 2>/dev/null
    $SC --user list-units 'chump-*' --state=failed --no-legend --plain 2>/dev/null; } \
    | awk '{print $1}' | grep -E '^chump-' | sort -u
}

rc=0
while read -r u; do
  [[ -z "$u" ]] && continue
  if grep -qxF "$u" "$STATE" 2>/dev/null; then
    # second strike: failed again after a prior restart -> file a gap (once per unit)
    if grep -qxF "gap:$u" "$STATE" 2>/dev/null; then continue; fi
    if [[ "${CHUMP_UNIT_HEAL_DRY:-0}" != "1" ]]; then
      $GAP_CMD --domain RESILIENT --title "RESILIENT: chump unit $u failed again after auto-restart (unit-failed-heal second strike)" >/dev/null 2>&1 || rc=1
    fi
    echo "gap:$u" >> "$STATE"
    emit unit_failed_gap_filed "$u" "second failure after reset-failed+restart"
  else
    $SC reset-failed "$u" >/dev/null 2>&1; $SC restart "$u" >/dev/null 2>&1
    $SC --user reset-failed "$u" >/dev/null 2>&1; $SC --user restart "$u" >/dev/null 2>&1
    echo "$u" >> "$STATE"
    emit unit_failed_healed "$u" "reset-failed+restart"
  fi
done < <(units)
exit $rc
