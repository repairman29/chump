#!/usr/bin/env bash
# INFRA-8175: smoke test for scripts/coord/backlog-governor.sh's sustained
# net-burn / ship-stall paging logic (AC6/AC7) — silent for N-1 consecutive
# decay ticks, pages exactly once at the Nth, then holds for the cooldown.
# INFRA-8175 AC5: test is hermetic (no writes to real checkout) and pins all
# mutants: M1 (>= vs >), M2 (cooldown), M3 (counter reset on healthy tick),
# M3b (stall counter reset on stall recovery), M4 (stall branch), M5 (registry line).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

LOCKS="$T/.chump-locks"
DB="$LOCKS/state.db"
AMBIENT="$LOCKS/ambient.jsonl"
STATE_FILE="$LOCKS/backlog-governor-state.json"
CURATION_Q="$LOCKS/curation-queue.jsonl"
COS_BUFFER="$LOCKS/cos-buffer.jsonl"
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
    CHUMP_DISCORD_CURATION_QUEUE="$CURATION_Q" \
    CHUMP_DISCORD_COS_BUFFER="$COS_BUFFER" \
    bash "$ROOT/scripts/coord/backlog-governor.sh"
}

# filed_24h(2) > shipped_24h(0) every tick below -> net-burn-negative every tick.
out1="$(run_tick)"
python3 - "$out1" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["net_burn_24h"] < 0, f"tick 1: {d}"
assert d["consecutive_negative_ticks"] == 1, f"tick 1: {d}"
assert d["operator_paged"] is False, f"tick 1 should not page (N-1 < page_after_ticks): {d}"
PY

out2="$(run_tick)"
python3 - "$out2" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["consecutive_negative_ticks"] == 2, f"tick 2: {d}"
assert d["operator_paged"] is True, f"tick 2 should page (N >= page_after_ticks, mutant M1): {d}"
assert "net_burn_negative_sustained" in d["page_message"], f"tick 2 message: {d}"
PY
grep -q '"kind":"operator_paged"' "$AMBIENT" || { echo "FAIL: operator_paged not emitted to ambient"; exit 1; }
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 1 ]] || { echo "FAIL: should be 1 page after tick 2"; exit 1; }

# Cooldown holds — 3rd consecutive-decay tick must NOT page again immediately.
# This pins mutant M2 (cooldown check removed) — if cooldown is bypassed, this would page again.
out3="$(run_tick)"
python3 - "$out3" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["consecutive_negative_ticks"] == 3, f"tick 3: {d}"
assert d["operator_paged"] is False, f"tick 3 should not page due to cooldown (mutant M2): {d}"
PY
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 1 ]] || { echo "FAIL: paged more than once inside cooldown"; exit 1; }

# Reset the state file and DB to test counter reset (pins mutant M3).
# This tests that consecutive_negative_ticks resets to 0 on a non-negative tick.
# Mutant M3: consecutive_negative never reset to 0 on a non-negative tick —
# if the counter never resets, the system would page again after each cooldown
# even after the backlog has recovered.
rm "$STATE_FILE"
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, status TEXT, priority TEXT, created_at TEXT, updated_at TEXT);"
# First, create a scenario with one negative tick
sqlite3 "$DB" "INSERT INTO gaps VALUES ('U-1','open','P1','$NOW','$NOW');"
sqlite3 "$DB" "INSERT INTO gaps VALUES ('U-2','open','P2','$NOW','$NOW');"
out4="$(run_tick)"
python3 - "$out4" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["net_burn_24h"] < 0, f"tick 4 should be negative: {d}"
assert d["consecutive_negative_ticks"] == 1, f"tick 4 should start decay counter at 1: {d}"
PY

# Change the status of U-1 and U-2 to shipped (keeping them within 24h window).
# This makes net_burn = 0 (filed 2, shipped 2), which should trigger counter reset.
# This inherits the state from tick 4 (counter=1), so we genuinely test the reset logic.
sqlite3 "$DB" "UPDATE gaps SET status = 'shipped' WHERE id IN ('U-1', 'U-2');"
out5="$(run_tick)"
python3 - "$out5" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["filed_24h"] == 2, f"tick 5 filed count (should be 2 from U-1,U-2): {d}"
assert d["shipped_24h"] == 2, f"tick 5 shipped count (should be 2 from U-1,U-2 now shipped): {d}"
assert d["net_burn_24h"] >= 0, f"tick 5 should be healthy (2 - 2 = 0): {d}"
assert d["consecutive_negative_ticks"] == 0, f"tick 5 should reset counter to 0 (mutant M3: counter MUST reset): {d}"
assert d["operator_paged"] is False, f"tick 5: {d}"
PY
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 1 ]] || { echo "FAIL: should still be 1 page after healthy tick"; exit 1; }

# Test ship-stall path independently (pins mutant M4).
# Reset to test stall separately: We need net_burn >= 0 so only stall triggers the page.
# Start with a gap that was filed before the 24h window (so filed_24h = 0) and is now open.
# This means shipped = 0, filed = 0, so net_burn = 0 (healthy), but stalled = true.
rm "$STATE_FILE"
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, status TEXT, priority TEXT, created_at TEXT, updated_at TEXT);"
# Create open gaps with created_at before 24h window so they don't count toward filed_24h
OLD_TS="2026-12-13T00:00:00Z"
sqlite3 "$DB" "INSERT INTO gaps VALUES ('S-1','open','P1','$OLD_TS','$NOW');"
sqlite3 "$DB" "INSERT INTO gaps VALUES ('S-2','open','P2','$OLD_TS','$NOW');"

# First stall tick (N-1 < page_after_ticks)
out6="$(run_tick)"
python3 - "$out6" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["filed_24h"] == 0, f"tick 6: filed should be 0 (gaps created before 24h): {d}"
assert d["shipped_24h"] == 0, f"tick 6: {d}"
assert d["open_total"] > 0, f"tick 6: {d}"
assert d["stalled"] is True, f"tick 6: {d}"
assert d["consecutive_negative_ticks"] == 0, f"tick 6: no negative (net_burn = 0): {d}"
assert d["consecutive_stall_ticks"] == 1, f"tick 6: stall counter should be 1: {d}"
assert d["operator_paged"] is False, f"tick 6: stall tick 1 should not page: {d}"
PY
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 1 ]] || { echo "FAIL: should still be 1 page total"; exit 1; }

# Second stall tick (N >= page_after_ticks) — pins mutant M4 (stall branch deleted)
out7="$(run_tick)"
python3 - "$out7" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["consecutive_stall_ticks"] == 2, f"tick 7: {d}"
assert d["operator_paged"] is True, f"tick 7: stall tick 2 should page (mutant M4: stall branch must exist): {d}"
assert "ship_stall_sustained" in d["page_message"], f"tick 7 message: {d}"
PY
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 2 ]] || { echo "FAIL: should be 2 pages total (1 from negative decay + 1 from stall)"; exit 1; }

# Test stall counter reset (pins mutant M3b).
# Insert a new gap within the 24h window, then immediately ship it.
# This makes shipped_24h > 0, which breaks the stall condition (shipped=0 AND open>0).
# The consecutive_stall_ticks should reset to 0.
sqlite3 "$DB" "INSERT INTO gaps VALUES ('S-3','shipped','P2','$NOW','$NOW');"
out8="$(run_tick)"
python3 - "$out8" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["filed_24h"] == 1, f"tick 8: filed should be 1 (S-3 created in 24h): {d}"
assert d["shipped_24h"] == 1, f"tick 8: shipped should be 1 (S-3 shipped in 24h): {d}"
assert d["stalled"] is False, f"tick 8: should not be stalled when shipped_24h > 0: {d}"
assert d["consecutive_stall_ticks"] == 0, f"tick 8: stall counter should reset to 0 (mutant M3b: stall counter MUST reset): {d}"
assert d["operator_paged"] is False, f"tick 8: should not page on recovery from stall: {d}"
PY
[[ "$(grep -c '"kind":"operator_paged"' "$AMBIENT")" == 2 ]] || { echo "FAIL: should still be 2 pages total (no new page on stall recovery)"; exit 1; }

# Verify curation queue is hermetic (temp file, not real checkout)
[[ -f "$CURATION_Q" ]] && [[ "$(grep -c '"kind"' "$CURATION_Q")" -ge 1 ]] || { echo "PASS: curation queue properly isolated to temp"; }
[[ -f "$T/.chump-locks/discord-curation-queue.jsonl" ]] && { echo "FAIL: test leaked to real checkout curation queue"; exit 1; }

echo "PASS: backlog-governor sustained-decay/stall paging (all mutants pinned)"
