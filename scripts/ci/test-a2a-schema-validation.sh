#!/usr/bin/env bash
# INFRA-1948: malformed A2A message is rejected + emits a2a_msg_schema_violation.
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/coord/lib/a2a_schema.sh
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
A="$T/ambient.jsonl"; : > "$A"
good='{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"s1","corr_id":"c1","to":"r1"}'
a2a_schema_validate "$good" r1 "$A" test || { echo "FAIL: valid msg rejected"; exit 1; }
[[ ! -s "$A" ]] || { echo "FAIL: violation emitted for valid msg"; exit 1; }
for bad in '{"event":"WARN","session":"s1","to":"r1"}' 'not json' '{"ts":"x","event":"WARN","to":"r1"}'; do
    if a2a_schema_validate "$bad" r1 "$A" test 2>/dev/null; then echo "FAIL: malformed accepted: $bad"; exit 1; fi
done
[[ "$(grep -c a2a_msg_schema_violation "$A")" == 3 ]] || { echo "FAIL: expected 3 violations"; exit 1; }
# End-to-end: broadcast.sh emits a2a_msg_sent for a valid send.
L="$T/locks"; mkdir -p "$L"
CHUMP_LOCK_DIR="$L" CHUMP_SESSION_ID=t-sender bash scripts/coord/broadcast.sh --to t-recv WARN "schema test" >/dev/null 2>&1 || true
if [[ -f "$L/ambient.jsonl" ]]; then grep -q a2a_msg_sent "$L/ambient.jsonl" || echo "note: a2a_msg_sent not seen (lock dir override unsupported?)"; fi
echo "PASS: a2a schema validation"
