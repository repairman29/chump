#!/usr/bin/env bash
# test-rca-ack.sh (INFRA-2018) — SessionStart nag appears until `chump ack-rca` is run.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="${CHUMP_BIN:-$ROOT/target/debug/chump}"
[[ -x "$BIN" ]] || BIN="$(command -v chump || true)"
[[ -x "$BIN" ]] || { echo "SKIP: no chump binary"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_LOCKS_DIR="$T/locks" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" CHUMP_SESSION_ID="rca-test-sess"
mkdir -p "$CHUMP_LOCKS_DIR"; : > "$CHUMP_AMBIENT_LOG"
export CHUMP_A2A_INBOX_INJECT=0 CHUMP_SHIP_ASSIST_HOOK=0
digest() { bash "$ROOT/scripts/coord/ambient-context-inject.sh" SessionStart 2>/dev/null; }
digest | grep -q 'chump ack-rca 2026-05-24' || { echo "FAIL: nag missing before ack"; exit 1; }
"$BIN" ack-rca 2026-05-24 --note smoke >/dev/null
[[ -f "$CHUMP_LOCKS_DIR/acks/rca-test-sess_2026-05-24.json" ]] || { echo "FAIL: ack file missing"; exit 1; }
if digest | grep -q 'chump ack-rca 2026-05-24'; then echo "FAIL: nag persists after ack"; exit 1; fi
CHUMP_LOCKS_DIR="$CHUMP_LOCKS_DIR" bash "$ROOT/scripts/dev/rca-ack-status.sh" | grep -q rca-test-sess || { echo "FAIL: status"; exit 1; }
echo "PASS: test-rca-ack"
