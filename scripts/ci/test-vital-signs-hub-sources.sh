#!/usr/bin/env bash
# INFRA-8095: vital-signs.sh must grade hub-only signs (verified_working,
# calibration_brier, merged_not_running) from hub sources when the local node
# (muscle/CJ) has an empty ambient log — never null — and name the host.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.chump" "$T/hub"
: >"$T/local-ambient.jsonl"
TS="$(date -u +%FT%TZ)"
echo "{\"ts\":\"$TS\",\"kind\":\"organ_success_verify_tick\",\"enabled_total\":74,\"verified_ok\":55,\"failed\":0}" >"$T/hub/ambient.jsonl"
echo "{\"ts\":\"$TS\",\"kind\":\"pr_book_calibration\",\"brier\":0.12,\"n\":20}" >>"$T/hub/ambient.jsonl"
cp "$T/hub/ambient.jsonl" "$T/hub/pr-book-calibration.log"
printf '{"signs":[{"key":"merged_not_running","value":74.3,"basis":"55/74 organs active (host=cuphead)"}]}\n' >"$T/hub/vital-signs.json"

OUT="$T/out.json"
HOME="$T/home" CHUMP_REPO_ROOT="$ROOT" CHUMP_VITALS_OUT="$OUT" CHUMP_AMBIENT_LOG="$T/local-ambient.jsonl" \
  CHUMP_NODE_ROLES=muscle CHUMP_LOCAL_HOST=closetjunky CHUMP_HUB_HOST=cuphead \
  CHUMP_HUB_AMBIENT_LOG="$T/hub/ambient.jsonl" CHUMP_HUB_CALIBRATION_LOG="$T/hub/pr-book-calibration.log" \
  CHUMP_HUB_VITAL_SIGNS_JSON="$T/hub/vital-signs.json" CHUMP_PR_BOOK_CALIB="$T/none.log" \
  bash "$ROOT/scripts/ops/vital-signs.sh" >"$T/run.log" 2>&1 || true

fail=0
for k in merged_not_running verified_working calibration_brier; do
  v="$(jq -r --arg k "$k" '.signs[]|select(.key==$k)|.value' "$OUT" 2>/dev/null)"
  b="$(jq -r --arg k "$k" '.signs[]|select(.key==$k)|.basis' "$OUT" 2>/dev/null)"
  if [[ -z "$v" || "$v" == "null" ]]; then echo "FAIL $k null (basis: $b)"; fail=1; continue; fi
  [[ "$b" == *"host=cuphead"* ]] || { echo "FAIL $k basis lacks host=cuphead: $b"; fail=1; }
  echo "ok $k=$v ($b)"
done
vw="$(jq -r '.signs[]|select(.key=="verified_working")|.value' "$OUT" 2>/dev/null)"
[[ "$vw" == "74.3" ]] || { echo "FAIL verified_working expected 74.3 got $vw"; fail=1; }
exit $fail
