#!/usr/bin/env bash
# test-blocked-retriage.sh — RESILIENT-2244 AC1/AC2/AC4 pins (stub chump, no state.db).
set -uo pipefail
cd "$(dirname "$0")/../.."
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "PASS $1"; }; bad(){ echo "FAIL $1"; fail=1; }

# AC1: an auto-block note always carries Block-Expires (no expiry-less block).
export REPO_ROOT="$T" CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_REPO="$T"
mkdir -p "$T/bin"
cat > "$T/bin/chump" <<'STUB'
#!/usr/bin/env bash
# stub: `gap set` logs args; `gap list --status X --json` serves $T/list-X.json
if [ "$1 $2" = "gap set" ]; then echo "$*" >> "$STUB_LOG"; exit 0; fi
if [ "$1 $2" = "gap list" ]; then cat "$STUB_DIR/list-$4.json"; exit 0; fi
exit 0
STUB
chmod +x "$T/bin/chump"; export STUB_LOG="$T/calls.log" STUB_DIR="$T" PATH="$T/bin:$PATH"
source scripts/dispatch/lib/offense-ledger.sh
offense_maybe_block GAP-A 3 timeout 124 10 >/dev/null 2>&1
grep -q 'status blocked' "$STUB_LOG" && grep -q 'Block-Expires: 20' "$STUB_LOG" && ok "AC1 block writes expiry" || bad "AC1 block writes expiry"
CHUMP_AUTO_BLOCK_TTL_DAYS=2 block_expiry_ts | grep -qE '^20[0-9-]+T' && ok "AC1 ttl env" || bad "AC1 ttl env"

# AC1: edit resets strikes.
mkdir -p "$T/docs/gaps" "$T/.chump-locks/offense"; offense_bump GAP-B >/dev/null; offense_bump GAP-B >/dev/null
sleep 1; touch "$T/docs/gaps/GAP-B.yaml"
[ "$(offense_bump GAP-B)" = 1 ] && ok "AC1 edit resets strikes" || bad "AC1 edit resets strikes"

# AC2: re-triage outcomes.
cat > "$T/list-blocked.json" <<'J'
[
 {"id":"P0-SMALL","priority":"P0","effort":"s","notes":"[2026-01-01T00:00:00Z] INFRA-3832 auto-block: 3 consecutive non-ship cycles (last kind=rc=1)"},
 {"id":"P1-BIG","priority":"P1","effort":"m","notes":"[2026-01-01T00:00:00Z] INFRA-3832 auto-block: 3 (last kind=rc=1). Block-Expires: 2026-01-08T00:00:00Z"},
 {"id":"P2-AGAIN","priority":"P2","effort":"s","notes":"[2026-01-01T00:00:00Z] INFRA-3832 auto-block: x\n[2026-02-01T00:00:00Z] RESILIENT-2244 retriage: reopened (re-pick once)\n[2026-02-09T00:00:00Z] INFRA-3832 auto-block: y"},
 {"id":"FRESH","priority":"P0","effort":"s","notes":"[2026-06-01T00:00:00Z] INFRA-3832 auto-block: z Block-Expires: 2099-01-01T00:00:00Z"},
 {"id":"HAND","priority":"P0","effort":"s","notes":"blocked by operator"}
]
J
export CHUMP_RETRIAGE_NOW=2026-06-02T00:00:00Z
plan="$(bash scripts/dispatch/blocked-retriage.sh)"
echo "$plan" | grep -q '^P0-SMALL.reopen' && echo "$plan" | grep -q '^P1-BIG.decompose' && echo "$plan" | grep -q '^P2-AGAIN.close' \
  && ! echo "$plan" | grep -q 'FRESH\|HAND' && [ "$(echo "$plan" | head -1 | cut -f1)" = P0-SMALL ] && ok "AC2 plan (P0 first, expiry, hand skipped)" || { echo "$plan"; bad "AC2 plan"; }
: > "$STUB_LOG"; bash scripts/dispatch/blocked-retriage.sh --apply >/dev/null 2>&1
grep -q 'P0-SMALL --status open' "$STUB_LOG" && grep -q 'P2-AGAIN --status wontfix' "$STUB_LOG" && grep -q 'decompose requested' "$STUB_LOG" && ok "AC2 apply writes notes" || bad "AC2 apply notes"
[ "$(grep -c '"kind":"blocked_retriage"' "$CHUMP_AMBIENT_LOG")" = 3 ] && grep -q '"kind":"decompose_request"' "$CHUMP_AMBIENT_LOG" && ok "AC2 ambient events" || bad "AC2 ambient events"

# AC4: gauge fails loud above 10%.
python3 -c "import json;print(json.dumps([{'id':'b%d'%i} for i in range(11)]))" > "$T/list-blocked.json"
python3 -c "import json;print(json.dumps([{'id':'o%d'%i} for i in range(89)]))" > "$T/list-open.json"
if bash scripts/dispatch/blocked-retriage.sh --gauge >/dev/null; then bad "AC4 should fail at 11%"; else ok "AC4 fails at 11%"; fi
python3 -c "import json;print(json.dumps([{'id':'o%d'%i} for i in range(99)]))" > "$T/list-open.json"
bash scripts/dispatch/blocked-retriage.sh --gauge >/dev/null && ok "AC4 passes at 10%" || bad "AC4 passes at 10%"
exit $fail
