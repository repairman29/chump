#!/usr/bin/env bash
# cj-ram-pressure-alarm.sh — RESILIENT-1599: warn BEFORE a RAM-exhaustion freeze.
# OOM-killer logs don't survive a hard freeze, so alarm on MemAvailable while
# the box is still alive. Appends a durable line to the alarm log, emits an
# ambient event, and (if set) pings CHUMP_RAM_ALARM_URL. Run from a 1-min timer.
# Env: CHUMP_RAM_WARN_MB (default 700), CHUMP_MEMINFO (test override),
#      CHUMP_RAM_ALARM_LOG (default ~/.chump/ram-pressure.log),
#      CHUMP_AMBIENT (default .chump-locks/ambient.jsonl)
set -uo pipefail
WARN_MB="${CHUMP_RAM_WARN_MB:-700}"
MEMINFO="${CHUMP_MEMINFO:-/proc/meminfo}"
LOG="${CHUMP_RAM_ALARM_LOG:-$HOME/.chump/ram-pressure.log}"
AMB="${CHUMP_AMBIENT:-.chump-locks/ambient.jsonl}"
avail_kb=$(awk '/^MemAvailable:/{print $2}' "$MEMINFO")
[ -n "$avail_kb" ] || exit 0
avail_mb=$((avail_kb / 1024))
if [ "$avail_mb" -lt "$WARN_MB" ]; then
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  top=$(ps -eo comm,rss --sort=-rss 2>/dev/null | sed -n '2p' | tr -d '"')
  mkdir -p "$(dirname "$LOG")" "$(dirname "$AMB")" 2>/dev/null
  echo "$ts LOW_RAM avail_mb=$avail_mb warn_mb=$WARN_MB top=[$top]" >> "$LOG"
  printf '{"ts":"%s","kind":"ram_pressure","host":"%s","avail_mb":%d,"warn_mb":%d}\n' \
    "$ts" "$(hostname)" "$avail_mb" "$WARN_MB" >> "$AMB"
  [ -z "${CHUMP_RAM_ALARM_URL:-}" ] || curl -fsS -m 5 -d "LOW_RAM $(hostname) avail=${avail_mb}MB" "$CHUMP_RAM_ALARM_URL" >/dev/null 2>&1
  echo "ALARM avail_mb=$avail_mb"; exit 1
fi
echo "ok avail_mb=$avail_mb"
