#!/usr/bin/env bash
# scripts/coord/triage-intake-report.sh — MISSION-164 (B/5): weekly report.
# gaps filed (intake verdicts) | rejected at intake (parked) | PRs killed late
# (triage KILL/DEFER/SHRINK decisions; late kills = intake misses). Emits JSON.
# Rust-First-Bypass: read-only jq aggregation over jsonl ledgers.
# USAGE: triage-intake-report.sh [--days 7]   ENV: CHUMP_TRIAGE_DIR, CHUMP_INTAKE_LEDGER
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DIR="${CHUMP_TRIAGE_DIR:-$REPO_ROOT/.chump-locks/triage}"
LEDGER="${CHUMP_INTAKE_LEDGER:-$DIR/intake-ledger.jsonl}"
DAYS=7; [[ "${1:-}" == --days ]] && DAYS="${2:-7}"
SINCE="$(date -u -d "-$DAYS days" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-"${DAYS}"d +%Y-%m-%dT%H:%M:%SZ)"
filed="[]"; [[ -f "$LEDGER" ]] && filed="$(jq -sc --arg s "$SINCE" '[.[]|select(.ts>=$s)]' "$LEDGER")"
dec="[]"; ls "$DIR"/digest-*.jsonl >/dev/null 2>&1 && dec="$(cat "$DIR"/digest-*.jsonl | jq -sc --arg s "$SINCE" '[.[]|select(.ts>=$s)]')"
jq -nc --arg since "$SINCE" --argjson f "$filed" --argjson d "$dec" '{
  kind:"triage_intake_weekly_report", since:$since,
  gaps_filed: ($f|length),
  rejected_at_intake: ([$f[]|select(.verdict=="parked")]|length),
  prs_triaged: ($d|length),
  late_kills: ([$d[]|select(.decision=="KILL" or .decision=="DEFER" or .decision=="SHRINK")]|length),
  by_decision: ($d|group_by(.decision)|map({(.[0].decision):length})|add // {})}'
