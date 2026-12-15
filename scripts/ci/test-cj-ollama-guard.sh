#!/usr/bin/env bash
# RESILIENT-1599: test ollama cap drop-in + RAM-pressure alarm.
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
grep -q '^MemoryMax=5G' scripts/ops/systemd/ollama-memory-cap.conf || { echo FAIL cap; exit 1; }
grep -q '^MemorySwapMax=0' scripts/ops/systemd/ollama-memory-cap.conf || { echo FAIL swap; exit 1; }
OLLAMA_DROPIN_DIR="$T/d" OLLAMA_SKIP_SYSTEMCTL=1 bash scripts/setup/cj-ollama-guard.sh install >/dev/null || { echo FAIL install; exit 1; }
OLLAMA_DROPIN_DIR="$T/d" bash scripts/setup/cj-ollama-guard.sh check >/dev/null || { echo FAIL check; exit 1; }
# Test DRIFT detection: modify the drop-in file and verify check catches it
printf x >> "$T/d/memory-cap.conf"
OLLAMA_DROPIN_DIR="$T/d" bash scripts/setup/cj-ollama-guard.sh check >/dev/null && { echo FAIL drift; exit 1; }
printf 'MemAvailable:  204800 kB\n' > "$T/low"; printf 'MemAvailable: 4096000 kB\n' > "$T/hi"
export CHUMP_RAM_ALARM_LOG="$T/log" CHUMP_AMBIENT="$T/amb"
CHUMP_MEMINFO="$T/hi" bash scripts/ops/cj-ram-pressure-alarm.sh >/dev/null || { echo FAIL hi; exit 1; }
CHUMP_MEMINFO="$T/low" bash scripts/ops/cj-ram-pressure-alarm.sh >/dev/null && { echo FAIL low-noalarm; exit 1; }
grep -q ram_pressure "$T/amb" && grep -q LOW_RAM "$T/log" || { echo FAIL emit; exit 1; }
echo PASS
