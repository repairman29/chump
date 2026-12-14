#!/usr/bin/env bash
# test-fleet-brief-slo-honesty.sh — CREDIBLE-120
# fleet-brief.sh must print "SLO BREACH" (not "fleet looks healthy") when SLOs are breached.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/repo/.chump-locks"; : > "$TMP/repo/.chump-locks/ambient.jsonl"
run() { CHUMP_REPO_ROOT="$TMP/repo" CHUMP_AMBIENT_LOG="$TMP/repo/.chump-locks/ambient.jsonl" "$@" bash "$REPO_ROOT/scripts/dispatch/fleet-brief.sh" 2>/dev/null || true; }

OUT="$(run env CHUMP_SLO_BREACH_COUNT_OVERRIDE=2)"
echo "$OUT" | grep -q "SLO BREACH: 2 breached" || { echo "FAIL: no SLO BREACH banner"; echo "$OUT"; exit 1; }
! echo "$OUT" | grep -q "fleet looks healthy" || { echo "FAIL: 'healthy' printed during breach"; exit 1; }

printf '{"slo_breaches": 3}\n' > "$TMP/slo.json"
OUT="$(run env CHUMP_SLO_STATE_FILE="$TMP/slo.json")"
echo "$OUT" | grep -q "SLO BREACH: 3 breached" || { echo "FAIL: state-file breach not shown"; exit 1; }
echo "PASS: fleet-brief SLO honesty"
