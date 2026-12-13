#!/usr/bin/env bash
# scripts/coord/intake-gate.sh — MISSION-164 (B): upstream work-worth gate.
#
# Runs triage questions 1 (ranked outcome), 2 (harm-if-skipped evidence),
# 3 (duplicate), 6 (plumbing vs user-facing) at gap intake. A gap failing Q1 or
# Q2 is PARKED as 'unjustified' and the worker will not dispatch it.
#
#   intake-gate.sh check <GAP-ID>   rc 0 = passes / grandfathered, rc 3 = parked
#   intake-gate.sh is-parked <GAP-ID>   rc 0 = parked (do not dispatch)
#   intake-gate.sh report [--days N]    weekly: filed / rejected at intake / late kills
#
# State: $CHUMP_INTAKE_DIR (default .chump-locks/intake): log.jsonl, parked/<GAP>.
# Gaps created before CHUMP_INTAKE_EPOCH are grandfathered (legacy backlog).
set -uo pipefail
ROOT="${CHUMP_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
DIR="${CHUMP_INTAKE_DIR:-$ROOT/.chump-locks/intake}"
TRIAGE_DIR="${CHUMP_TRIAGE_DIR:-$ROOT/.chump-locks/triage}"
EPOCH="${CHUMP_INTAKE_EPOCH:-1796959715}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
need_jq() { command -v jq >/dev/null || { echo "intake-gate: jq required" >&2; exit 2; }; }

cmd_check() {
  need_jq
  local gap="${1:?gap id}" j outcome evidence created title plumbing=false reasons=()
  j="$(chump gap show "$gap" --json 2>/dev/null)" || { echo "intake-gate: cannot read $gap" >&2; return 0; }
  outcome="$(jq -r '.outcome_id // ""' <<<"$j")"
  evidence="$(jq -r '.evidence // ""' <<<"$j")"
  created="$(jq -r '.created_at // 0' <<<"$j")"
  title="$(jq -r '.title // ""' <<<"$j")"
  [[ "$created" =~ ^[0-9]+$ ]] || created=0
  if (( created < EPOCH )); then echo "intake: $gap grandfathered (pre-gate)"; return 0; fi
  [[ "$title" =~ ^(INFRA|RESILIENT|ZERO-WASTE|META)[-:\ ] || "$title" =~ ^(RESILIENT|ZERO-WASTE|INFRA): ]] && plumbing=true
  [[ -z "$outcome" || "$outcome" == null ]] && reasons+=("Q1: no ranked outcome mapping")
  [[ -z "$evidence" || "$evidence" == null ]] && reasons+=("Q2: no concrete harm-if-skipped evidence")
  # Q3 duplicate: exact (case-insensitive) title match with another open gap.
  local dup
  dup="$(chump gap list --status open --json 2>/dev/null | jq -r --arg id "$gap" --arg t "$title" \
        '[.[]? | select(.id != $id and ((.title // "")|ascii_downcase) == ($t|ascii_downcase)) | .id] | first // ""' 2>/dev/null)"
  [[ -n "$dup" ]] && reasons+=("Q3: duplicate of $dup")
  mkdir -p "$DIR/parked"
  local verdict=pass
  (( ${#reasons[@]} > 0 )) && verdict=unjustified
  printf '{"ts":"%s","kind":"gap_intake_check","gap":"%s","verdict":"%s","plumbing":%s,"reasons":%s}\n' \
    "$(ts)" "$gap" "$verdict" "$plumbing" "$(printf '%s\n' "${reasons[@]:-}" | jq -R . | jq -sc 'map(select(length>0))')" >> "$DIR/log.jsonl"
  if [[ "$verdict" == pass ]]; then rm -f "$DIR/parked/$gap"; echo "intake: $gap passes"; return 0; fi
  printf '%s\n' "${reasons[@]}" > "$DIR/parked/$gap"
  printf '{"ts":"%s","kind":"gap_parked_unjustified","gap":"%s"}\n' "$(ts)" "$gap" >> "$AMBIENT" 2>/dev/null || true
  echo "intake: $gap PARKED unjustified: ${reasons[*]}"
  return 3
}

cmd_is_parked() { [[ -f "$DIR/parked/${1:?gap id}" ]]; }

cmd_report() {
  need_jq
  local days=7 since
  [[ "${1:-}" == --days ]] && days="${2:-7}"
  since="$(date -u -d "-${days} days" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-"${days}"d +%Y-%m-%dT%H:%M:%SZ)"
  local filed=0 rejected=0 late=0 plumb=0
  if [[ -f "$DIR/log.jsonl" ]]; then
    filed="$(jq -sr --arg s "$since" '[.[]|select(.ts>=$s)]|length' "$DIR/log.jsonl")"
    rejected="$(jq -sr --arg s "$since" '[.[]|select(.ts>=$s and .verdict=="unjustified")]|length' "$DIR/log.jsonl")"
    plumb="$(jq -sr --arg s "$since" '[.[]|select(.ts>=$s and .plumbing==true)]|length' "$DIR/log.jsonl")"
  fi
  if compgen -G "$TRIAGE_DIR/digest-*.jsonl" >/dev/null; then
    late="$(cat "$TRIAGE_DIR"/digest-*.jsonl | jq -sr --arg s "$since" '[.[]|select(.ts>=$s and .decision=="KILL")]|length')"
  fi
  mkdir -p "$DIR"
  local out="$DIR/weekly-$(date -u +%Y-%m-%d).json"
  jq -n --arg since "$since" --argjson filed "$filed" --argjson rej "$rejected" --argjson late "$late" --argjson plumb "$plumb" \
    '{since:$since,gaps_filed:$filed,rejected_at_intake:$rej,prs_killed_late:$late,late_kills_are_intake_misses:true,plumbing_gaps:$plumb}' | tee "$out"
}

case "${1:-}" in
  check) shift; cmd_check "$@" ;;
  is-parked) shift; cmd_is_parked "$@" ;;
  report) shift; cmd_report "$@" ;;
  *) echo "usage: intake-gate.sh check|is-parked|report" >&2; exit 2 ;;
esac
