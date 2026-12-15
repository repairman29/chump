#!/usr/bin/env bash
# INFRA-8175: smoke test for scripts/coord/backlog-governor.sh's sustained
# net-burn / ship-stall paging logic (AC6/AC7) — silent for N-1 consecutive
# decay ticks, pages exactly once at the Nth, then holds for the cooldown.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

LOCKS="$T/.chump-locks"
DB="$LOCKS/state.db"
AMBIENT="$LOCKS/ambient.jsonl"
STATE_FILE="$LOCKS/backlog-governor-state.json"
mkdir -p "$LOCKS"

sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, status TEXT, priority TEXT, created_at TEXT, updated_at TEXT);"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sqlite3 "$DB" "INSERT INTO gaps VALUES ('T-1','open','P1','$NOW','$NOW');"
sqlite3 "$DB" "INSERT INTO gaps VALUES ('T-2','open','P2','$NOW','$NOW');"

run_tick() {
  env -u CHUMP_STORE_API_URL \
    REPO_ROOT="$ROOT" \
    CHUMP_LOCKS_DIR="$LOCKS" \
    CHUMP_STATE_DB="$DB" \
    CHUMP_AMBIENT_LOG="$AMBIENT" \
    CHUMP_BACKLOG_GOVERNOR_STATE_FILE="$STATE_FILE" \
    CHUMP_BACKLOG_GOVERNOR_PAGE_AFTER_TICKS=2 \
    CHUMP_BACKLOG_GOVERNOR_PAGE_COOLDOWN_SECS=21600 \
    bash "$ROOT/scripts/coord/backlog-governor.sh"
}

# filed_24h(2) > shipped_24h(0) every tick below -> net-burn-negative every tick.
out1="$(run_tick)"
python3 - "$out1" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["net_burn_24h"] < 0, d
assert d["consecutive_negative_ticks"] == 1, d
assert d["operator_paged"] is False, d
PY

out2="$(run_tick)"
python3 - "$out2" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["consecutive_negative_ticks"] == 2, d
assert d["operator_paged"] is True, d
assert "net_burn_negative_sustained" in d["page_message"], d
PY
grep -q '"kind":"operator_paged"' "$AMBIENT" || { echo "FAIL: operator_paged not emitted to ambient"; exit 1; }

# Cooldown holds — 3rd consecutive-decay tick must NOT page again immediately.
out3="$(run_tick)"
python3 - "$out3" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["consecutive_negative_ticks"] == 3, d
assert d["operator_paged"] is False, d
PY
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 1 ]] || { echo "FAIL: paged more than once inside cooldown"; exit 1; }

echo "PASS: backlog-governor sustained-decay paging"
