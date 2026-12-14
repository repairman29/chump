#!/usr/bin/env bash
# CREDIBLE-081: smoke test for scripts/dev/fleet-wire-leaderboard.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
A="$T/ambient.jsonl"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
{
  # sess-a: 6 WARN broadcasts, no acks -> streak 6
  for i in 1 2 3 4 5 6; do
    echo "{\"ts\":\"$NOW\",\"event\":\"WARN\",\"session\":\"sess-a\",\"corr_id\":\"w$i\"}"
  done
  # sess-b: 2 DONE broadcasts; first acked by sess-c, second acked only by itself
  echo "{\"ts\":\"$NOW\",\"event\":\"DONE\",\"session\":\"sess-b\",\"corr_id\":\"d1\"}"
  echo "{\"ts\":\"$NOW\",\"kind\":\"reply\",\"session\":\"sess-c\",\"parent_corr_id\":\"d1\"}"
  echo "{\"ts\":\"$NOW\",\"event\":\"DONE\",\"session\":\"sess-b\",\"corr_id\":\"d2\"}"
  echo "{\"ts\":\"$NOW\",\"kind\":\"self\",\"session\":\"sess-b\",\"corr_id\":\"d2\"}"
} > "$A"
before="$(md5sum "$A")"
OUT="$(CHUMP_AMBIENT_LOG="$A" bash "$ROOT/scripts/dev/fleet-wire-leaderboard.sh" --json)"
[[ "$before" == "$(md5sum "$A")" ]] || { echo "FAIL: read tool mutated ambient"; exit 1; }
python3 - "$OUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1]); r = {x["subject"]: x for x in d["rows"]}
w, n = r["chump.events.warn"], r["chump.events.done"]
assert (w["emits_24h"], w["unique_emitters"], w["consumer_acks_24h"], w["zero_consumer_streak_24h"]) == (6, 1, 0, 6), w
assert w["status"] == "ZERO_CONSUMER", w
assert (n["emits_24h"], n["consumer_acks_24h"], n["zero_consumer_streak_24h"]) == (2, 1, 1), n
assert n["status"] == "OK", n
assert len(d["alerts"]) == 1 and d["alerts"][0]["sender"] == "sess-a"
PY
CHUMP_FLEET_WIRE_ALERT_EMIT=1 CHUMP_AMBIENT_LOG="$A" bash "$ROOT/scripts/dev/fleet-wire-leaderboard.sh" >/dev/null
grep -q '"kind": "fleet_wire_zero_consumer"' "$A" || { echo "FAIL: alert not emitted"; exit 1; }
CHUMP_FLEET_WIRE_ALERT_EMIT=1 CHUMP_AMBIENT_LOG="$A" bash "$ROOT/scripts/dev/fleet-wire-leaderboard.sh" >/dev/null
[[ "$(grep -c fleet_wire_zero_consumer "$A")" == 1 ]] || { echo "FAIL: alert not deduped"; exit 1; }
echo "PASS: fleet-wire-leaderboard"
