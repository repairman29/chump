#!/usr/bin/env bash
# scripts/coord/scoreboard-dark-watcher.sh — INFRA-8108 AC4
#
# Self-alarm when the KPI scoreboard goes dark: origin/main is still advancing
# (new commits within the window) but no kind=gap_shipped event has landed in
# ambient.jsonl for > N hours. Emits kind=scoreboard_dark (debounced per
# CHUMP_SCOREBOARD_DARK_DEBOUNCE_H, default 6h).
#
# scanner-anchor: "kind":"scoreboard_dark"
#
# Env: CHUMP_SCOREBOARD_DARK_HOURS (default 6), CHUMP_SCOREBOARD_DARK_MIN_COMMITS (3),
#      CHUMP_SCOREBOARD_DARK_DEBOUNCE_H (6), CHUMP_SCOREBOARD_DARK_DISABLED,
#      CHUMP_SCOREBOARD_DARK_REF (origin/main), CHUMP_AMBIENT_PATH / CHUMP_AMBIENT_LOG.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AMBIENT="${CHUMP_AMBIENT_PATH:-${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}}"
HOURS="${CHUMP_SCOREBOARD_DARK_HOURS:-6}"
MIN_COMMITS="${CHUMP_SCOREBOARD_DARK_MIN_COMMITS:-3}"
DEBOUNCE_H="${CHUMP_SCOREBOARD_DARK_DEBOUNCE_H:-6}"
REF="${CHUMP_SCOREBOARD_DARK_REF:-origin/main}"
[[ -n "${CHUMP_SCOREBOARD_DARK_DISABLED:-}" ]] && exit 0
command -v jq >/dev/null 2>&1 || { echo "[scoreboard-dark] jq missing" >&2; exit 0; }

now=$(date -u +%s)
cutoff=$((now - HOURS * 3600))
commits=$(git -C "$REPO_ROOT" log "$REF" --since="@$cutoff" --format=%H 2>/dev/null | wc -l | tr -d ' ')
[[ "${commits:-0}" -ge "$MIN_COMMITS" ]] || { echo "[scoreboard-dark] ok: only $commits commits in ${HOURS}h"; exit 0; }

mkdir -p "$(dirname "$AMBIENT")"
[[ -f "$AMBIENT" ]] || : > "$AMBIENT"
last_iso=$(tail -n 50000 "$AMBIENT" | jq -Rr 'fromjson? | select(.kind=="gap_shipped") | .ts' 2>/dev/null | sort | tail -1)
last_ts=0
if [[ -n "$last_iso" ]]; then
    last_ts=$(jq -n --arg ts "$last_iso" '$ts | fromdateiso8601' 2>/dev/null || echo 0)
fi
if [[ "$last_ts" -ge "$cutoff" ]]; then
    echo "[scoreboard-dark] ok: gap_shipped seen at $last_iso"; exit 0
fi

# Debounce: skip if we already alarmed recently.
prev_iso=$(tail -n 50000 "$AMBIENT" | jq -Rr 'fromjson? | select(.kind=="scoreboard_dark") | .ts' 2>/dev/null | sort | tail -1)
if [[ -n "$prev_iso" ]]; then
    prev_ts=$(jq -n --arg ts "$prev_iso" '$ts | fromdateiso8601' 2>/dev/null || echo 0)
    [[ $((now - prev_ts)) -lt $((DEBOUNCE_H * 3600)) ]] && { echo "[scoreboard-dark] debounced"; exit 0; }
fi

printf '{"ts":"%s","kind":"scoreboard_dark","hours":%s,"main_commits":%s,"last_gap_shipped":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$HOURS" "$commits" "${last_iso:-never}" >> "$AMBIENT"
echo "[scoreboard-dark] ALARM: $commits commits on $REF in ${HOURS}h but no gap_shipped (last: ${last_iso:-never})" >&2
exit 0
