#!/usr/bin/env bash
# test-cargo-target-reaper-honesty.sh — RESILIENT-130
# A failing cargo-target-reaper run must leave a kind=cargo_target_reaper_run
# event with rc!=0 and a non-empty error_msg in ambient.jsonl (no silent exit).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REAPER="${REPO_ROOT}/scripts/ops/cargo-target-reaper.sh"

pass() { echo "  ✓ $*"; }
fail() { echo "  ✗ $*" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
AMB="${TMP}/ambient.jsonl"

echo "=== test-cargo-target-reaper-honesty.sh ==="

# Simulated failure: unknown flag -> exit 1 before any work.
set +e
CHUMP_AMBIENT_LOG="$AMB" bash "$REAPER" --bogus-flag >/dev/null 2>&1
rc=$?
set -e
[[ $rc -ne 0 ]] || fail "expected non-zero exit from bogus flag"
pass "reaper exited non-zero (rc=$rc)"

[[ -s "$AMB" ]] || fail "no ambient event written on failed run"
line=$(grep '"kind":"cargo_target_reaper_run"' "$AMB" | tail -1)
[[ -n "$line" ]] || fail "no kind=cargo_target_reaper_run event"
pass "cargo_target_reaper_run event emitted"

echo "$line" | grep -Eq '"rc":[1-9]' || fail "event rc is not non-zero: $line"
echo "$line" | grep -q '"error_msg":"[^"]\+"' || fail "event error_msg empty: $line"
echo "$line" | grep -q '"target_paths_scanned":' || fail "missing target_paths_scanned"
echo "$line" | grep -q '"paths_reaped":' || fail "missing paths_reaped"
pass "event carries rc!=0, error_msg, target_paths_scanned, paths_reaped"

# --help path (rc 0) should also emit an rc=0 run event.
: > "$AMB"
CHUMP_AMBIENT_LOG="$AMB" bash "$REAPER" --help >/dev/null 2>&1 || true
grep -q '"kind":"cargo_target_reaper_run","rc":0' "$AMB" || fail "no rc=0 event on success path"
pass "success path emits rc=0 event"

echo "=== PASS ==="
