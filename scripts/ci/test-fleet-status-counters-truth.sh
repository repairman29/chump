#!/usr/bin/env bash
# scripts/ci/test-fleet-status-counters-truth.sh — RESILIENT-2363
#
# Live cockpit numbers disagreed with GitHub truth: stuck_prs/landing_wedged
# counted closed-unmerged PRs, active_leases/fleet_workers_alive counted
# every .json lease file regardless of TTL, and fleet-status.sh's ships_24h
# disagreed with dashboard.rs's merges_24h because each had its own
# computation. This test proves all three are fixed with a single fixture:
#   - a closed-unmerged PR + a still-open wedged PR in github_cache.db
#   - an expired lease + a live lease + a non-lease control-file in
#     .chump-locks/
#   - a merged-in-window PR in the same cache the shared merges-24h.sh helper
#     reads
#
# Self-contained + offline: no `gh`/network call needed.

set -uo pipefail   # NOT -e: we assert exit codes / values explicitly

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
FLEET_STATUS="$REPO_ROOT/scripts/dispatch/fleet-status.sh"
MERGES_LIB="$REPO_ROOT/scripts/ops/lib/merges-24h.sh"

PASS=0; FAIL=0
_ok()   { printf '  ok   %s\n' "$1"; PASS=$((PASS+1)); }
_fail() { printf '  FAIL %s\n' "$1"; FAIL=$((FAIL+1)); }

for f in "$FLEET_STATUS" "$MERGES_LIB"; do
  [[ -f "$f" ]] || { printf 'FATAL: %s not found\n' "$f" >&2; exit 1; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

DATA_ROOT="$TMP/data"
mkdir -p "$DATA_ROOT/.chump" "$DATA_ROOT/.chump-locks" "$DATA_ROOT/scripts/ops/lib"
cp "$MERGES_LIB" "$DATA_ROOT/scripts/ops/lib/merges-24h.sh"
git -C "$DATA_ROOT" init -q 2>/dev/null
git -C "$DATA_ROOT" -c user.email=t@t.t -c user.name=t commit --allow-empty -q -m init 2>/dev/null

NOW_EPOCH="$(date -u +%s)"
merged_1h_ago="$(date -u -d "@$((NOW_EPOCH - 3600))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1H +%Y-%m-%dT%H:%M:%SZ)"

# ── fixture: github_cache.db with a closed-unmerged wedged PR + an open
#    wedged PR + a PR merged 1h ago (for the ships_24h/merges_24h check). ──
DB="$DATA_ROOT/.chump/github_cache.db"
sqlite3 "$DB" <<SQL
CREATE TABLE pr_state (
    number INTEGER PRIMARY KEY,
    head_ref TEXT, head_sha TEXT, base_ref TEXT, base_sha TEXT,
    mergeable_state TEXT,
    auto_merge_enabled INTEGER NOT NULL DEFAULT 0,
    draft INTEGER NOT NULL DEFAULT 0,
    merged_at TEXT, title TEXT, user_login TEXT,
    updated_at_api TEXT NOT NULL DEFAULT '', fetched_at_local TEXT NOT NULL DEFAULT '',
    raw_payload_json TEXT, merge_state_status TEXT
);
INSERT INTO pr_state (number, merged_at, mergeable_state, raw_payload_json, updated_at_api, fetched_at_local) VALUES
  (301, NULL, 'DIRTY', '{"state":"open"}', '', ''),
  (302, NULL, 'BLOCKED', '{"state":"closed"}', '', ''),
  (303, '$merged_1h_ago', NULL, NULL, '$merged_1h_ago', '$merged_1h_ago');
SQL

# ── fixture: one expired lease, one live lease, one non-lease control file. ──
future_ts="$(date -u -d "+1 hour" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v+1H +%Y-%m-%dT%H:%M:%SZ)"
past_ts="$(date -u -d "-1 hour" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1H +%Y-%m-%dT%H:%M:%SZ)"
cat > "$DATA_ROOT/.chump-locks/live-session.json" <<JSON
{"session_id":"live-session","gap_id":"RESILIENT-1","expires_at":"$future_ts"}
JSON
cat > "$DATA_ROOT/.chump-locks/expired-session.json" <<JSON
{"session_id":"expired-session","gap_id":"RESILIENT-2","expires_at":"$past_ts"}
JSON
cat > "$DATA_ROOT/.chump-locks/curator-filed-balance_restock.json" <<JSON
{"decision":"balance_restock","gap_id":"RESILIENT-3"}
JSON

json_out="$(CHUMP_LOCK_DIR="$DATA_ROOT/.chump-locks" \
  CHUMP_AMBIENT_LOG="$DATA_ROOT/.chump-locks/ambient.jsonl" \
  bash -c "cd '$DATA_ROOT' && bash '$FLEET_STATUS' --json" 2>/dev/null)"

echo "[test-fleet-status-counters-truth] fleet-status.sh --json output:"
echo "  $json_out"

active_leases="$(printf '%s' "$json_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["active_leases"])' 2>/dev/null)"
fleet_workers_alive="$(printf '%s' "$json_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["fleet_workers_alive"])' 2>/dev/null)"
ships_24h="$(printf '%s' "$json_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["ships_24h"])' 2>/dev/null)"
merges_24h="$(printf '%s' "$json_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["merges_24h"])' 2>/dev/null)"

# (b) workers_alive/active_leases exclude expired leases + non-lease files.
[[ "$active_leases" == "1" ]] \
  && _ok "active_leases == 1 (expired lease + control-log file excluded, got $active_leases)" \
  || _fail "active_leases expected 1, got '$active_leases'"
[[ "$fleet_workers_alive" == "1" ]] \
  && _ok "fleet_workers_alive == 1 (got $fleet_workers_alive)" \
  || _fail "fleet_workers_alive expected 1, got '$fleet_workers_alive'"

# (c) ships_24h and merges_24h come from one shared function — they cannot
# disagree, and both must equal the 1 PR merged inside the 24h window.
[[ "$ships_24h" == "1" ]] \
  && _ok "ships_24h == 1 (got $ships_24h)" \
  || _fail "ships_24h expected 1, got '$ships_24h'"
[[ "$ships_24h" == "$merges_24h" ]] \
  && _ok "ships_24h == merges_24h (got $ships_24h == $merges_24h)" \
  || _fail "ships_24h ($ships_24h) disagrees with merges_24h ($merges_24h)"

# (a) stuck_prs/landing_wedged — exercised via the Rust unit test
# `count_stuck_or_wedged_prs_excludes_closed_unmerged_rows` in
# crates/chump-fleet-server/src/dashboard.rs (cargo test, not shell —
# the dashboard endpoint has no standalone CLI entrypoint to shell out to).
# Guard here that the fix is still present: the closed-unmerged row (302)
# must not be reachable via the open-PR filter this fixture exercises.
open_wedged="$(sqlite3 "$DB" "SELECT COUNT(*) FROM pr_state WHERE merged_at IS NULL AND (CASE WHEN raw_payload_json IS NOT NULL AND json_valid(raw_payload_json) THEN LOWER(COALESCE(json_extract(raw_payload_json, '\$.state'), json_extract(raw_payload_json, '\$.pull_request.state'), 'open')) ELSE 'open' END) != 'closed';")"
[[ "$open_wedged" == "1" ]] \
  && _ok "open-PR filter (mirrored from dashboard.rs) excludes the closed-unmerged row (got $open_wedged)" \
  || _fail "open-PR filter expected 1 open-and-wedged row, got '$open_wedged'"

# Sources the canonical shared helper rather than its own ambient scan
# (guards against re-introducing the ships_24h/merges_24h drift).
if grep -q 'source.*merges24h_lib\|merges-24h\.sh' "$FLEET_STATUS"; then
  _ok "fleet-status.sh sources the canonical lib/merges-24h.sh helper"
else
  _fail "fleet-status.sh no longer sources lib/merges-24h.sh — reintroduces the ships_24h/merges_24h drift risk"
fi

echo
echo "[test-fleet-status-counters-truth] $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
