#!/usr/bin/env bash
# test-picker-skill-routing.sh — INFRA-1829
# Picker consults CapabilityManifest: a rust-skilled session wins a rust gap,
# a shell-only session is steered away; no match -> ambient event + fallback.
set -uo pipefail
PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CANON="$REPO_ROOT/scripts/dispatch/_pick_and_claim_gap.py"
TMP="$(mktemp -d -t skill-routing.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
LD="$TMP/.chump-locks"; mkdir -p "$LD/capabilities"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mf() { printf '{"schema_version":"chump-capability-v1","session_id":"%s","skills":%s,"heartbeat_at":"%s","ttl_seconds":300}\n' "$1" "$2" "$NOW"; }
mf sess-rust '["rust"]' > "$LD/capabilities/sess-rust.jsonl"
mf sess-shell '["shell"]' > "$LD/capabilities/sess-shell.jsonl"

cat > "$TMP/store.json" <<'JSON'
[
  {"id":"INFRA-OLDER","domain":"INFRA","priority":"P1","effort":"s","status":"open","created_at":1,
   "depends_on":"[]","acceptance_criteria":"[\"1. thing.\"]","title":"older plain","outcome_id":"O","skills_required":"[\"shell\"]","notes":"","description":""},
  {"id":"INFRA-NOMATCH","domain":"INFRA","priority":"P1","effort":"s","status":"open","created_at":3,
   "depends_on":"[]","acceptance_criteria":"[\"1. thing.\"]","title":"cobol gap","outcome_id":"O","skills_required":"[\"cobol\"]","notes":"","description":""},
  {"id":"INFRA-RUST","domain":"INFRA","priority":"P1","effort":"s","status":"open","created_at":2,
   "depends_on":"[]","acceptance_criteria":"[\"1. thing.\"]","title":"rust gap","outcome_id":"O","skills_required":"[\"rust\"]","notes":"","description":""}
]
JSON

run_list() { # $1 session, $2 extra env
  env GAP_JSON_FILE="$TMP/store.json" CHUMP_REPO="$TMP" CHUMP_LOCK_DIR="$LD" \
    CHUMP_AMBIENT_LOG="$LD/ambient.jsonl" CHUMP_REBALANCE=0 FLEET_MODEL=sonnet \
    WORKER_INDEX=1 WORKER_ID=t CHUMP_SESSION_ID="$1" CHUMP_FLEET_DRY_RUN=1 $2 python3 "$CANON"
}

# rust session: rust gap is a manifest match -> not demoted (but python gap has no match, older wins ties by age)
out="$(run_list sess-rust X=1)"
# shell session: rust gap demoted below the other gap
out2="$(run_list sess-shell X=1)"
[[ "$(head -1 <<<"$out2")" == "INFRA-OLDER" ]] && ok "shell session keeps shell gap first, rust gap steered away from rust gap" || fail "shell list: $out2"
# rust session: rust gap must rank first
[[ "$(head -1 <<<"$out")" == "INFRA-RUST" ]] && ok "rust session wins rust gap (shell gap demoted)" || fail "rust session rank: $out"
# bypass
out3="$(run_list sess-shell CHUMP_SKILL_ROUTING=0)"
[[ "$(head -1 <<<"$out3")" == "INFRA-OLDER" ]] && ok "bypass keeps age order" || fail "bypass: $out3"
# no match: python gap has no manifest -> ambient event
grep -q '"kind":"skill_routing_no_match".*INFRA-NOMATCH' "$LD/ambient.jsonl" && ok "no-match event emitted" || fail "no ambient event"

echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
