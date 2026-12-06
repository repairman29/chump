#!/usr/bin/env bash
# test-cargo-target-reaper-honesty.sh — RESILIENT-130
# A failing reaper run must leave a kind=cargo_target_reaper_run rc!=0 event in ambient.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REAPER="${REPO_ROOT}/scripts/ops/cargo-target-reaper.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AMB="$T/ambient.jsonl"

# Simulated failure: unknown flag -> exit 1 before any work.
rc=0
CHUMP_AMBIENT_LOG="$AMB" bash "$REAPER" --bogus-flag >/dev/null 2>&1 || rc=$?
[[ $rc -ne 0 ]] || { echo "FAIL: reaper accepted bogus flag" >&2; exit 1; }
[[ -s "$AMB" ]] || { echo "FAIL: no ambient event emitted on failure" >&2; exit 1; }
line=$(grep '"kind":"cargo_target_reaper_run"' "$AMB" | tail -1)
[[ -n "$line" ]] || { echo "FAIL: no cargo_target_reaper_run event" >&2; exit 1; }
echo "$line" | grep -q "\"rc\":$rc" || { echo "FAIL: rc mismatch: $line" >&2; exit 1; }
echo "$line" | grep -q '"error_msg":"[^"]' || { echo "FAIL: empty error_msg: $line" >&2; exit 1; }
for f in target_paths_scanned paths_reaped; do
    echo "$line" | grep -q "\"$f\":" || { echo "FAIL: missing $f" >&2; exit 1; }
done
echo "PASS: failure produced cargo_target_reaper_run rc=$rc event"
