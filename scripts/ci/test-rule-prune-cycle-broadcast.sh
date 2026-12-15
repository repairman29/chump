#!/usr/bin/env bash
# ZERO-WASTE-125 AC3: hermetic coverage for rule-prune-cycle.sh's real-side-effect
# flags — --broadcast (FEEDBACK kind=proposal via broadcast.sh) and --file-gap
# (chump gap reserve on --on-passed). Stubs both binaries so this test never
# touches the real ambient stream, a real gap server, or a real chump binary.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/coord/rule-prune-cycle.sh"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok   $*"; }; bad(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/rpcb.XXXXXX")"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/locks"

cat > "$T/bin/broadcast.sh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$RPCB_BROADCAST_LOG"
exit 0
EOF
chmod +x "$T/bin/broadcast.sh"

cat > "$T/bin/chump-ok" <<'EOF'
#!/usr/bin/env bash
echo '{"id":"ZERO-WASTE-9999"}'
EOF
chmod +x "$T/bin/chump-ok"

cat > "$T/bin/chump-fail" <<'EOF'
#!/usr/bin/env bash
echo "boom" >&2
exit 1
EOF
chmod +x "$T/bin/chump-fail"

export RPCB_BROADCAST_LOG="$T/broadcast.log"

# --propose --broadcast calls broadcast.sh once per delete candidate with
# "FEEDBACK proposal rule-prune:<id> ..." and records broadcast_sent:true.
: > "$RPCB_BROADCAST_LOG"
OUT="$(CHUMP_BROADCAST_BIN="$T/bin/broadcast.sh" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" \
  bash "$SCRIPT" --propose --broadcast --window 30d --registry "$ROOT/docs/observability/RULE_REGISTRY.yaml")"
N_CAND="$(printf '%s' "$OUT" | python3 -c 'import json,sys; print(json.load(sys.stdin)["candidates_count"])')"
N_CALLS="$(wc -l < "$RPCB_BROADCAST_LOG" | tr -d ' ')"
[ "$N_CALLS" = "$N_CAND" ] && ok "broadcast.sh called once per candidate ($N_CALLS)" || bad "expected $N_CAND broadcast calls, got $N_CALLS"
grep -q '^FEEDBACK proposal rule-prune:' "$RPCB_BROADCAST_LOG" && ok "broadcast argv shape is FEEDBACK proposal rule-prune:<id>" || bad "unexpected broadcast argv shape"
grep -q '"broadcast_sent":true' "$T/locks/ambient.jsonl" && ok "ambient record carries broadcast_sent:true" || bad "missing broadcast_sent:true in ambient"

# --propose WITHOUT --broadcast must never shell out.
: > "$RPCB_BROADCAST_LOG"
CHUMP_BROADCAST_BIN="$T/bin/broadcast.sh" CHUMP_AMBIENT_LOG="$T/locks/ambient2.jsonl" \
  bash "$SCRIPT" --propose --window 30d --registry "$ROOT/docs/observability/RULE_REGISTRY.yaml" >/dev/null
[ ! -s "$RPCB_BROADCAST_LOG" ] && ok "no --broadcast flag -> broadcast.sh never invoked" || bad "broadcast.sh invoked without --broadcast"

# --dry-run must never invoke broadcast.sh even with --broadcast set.
: > "$RPCB_BROADCAST_LOG"
CHUMP_BROADCAST_BIN="$T/bin/broadcast.sh" CHUMP_AMBIENT_LOG="$T/locks/ambient3.jsonl" \
  bash "$SCRIPT" --dry-run --propose --broadcast --window 30d --registry "$ROOT/docs/observability/RULE_REGISTRY.yaml" >/dev/null
[ ! -s "$RPCB_BROADCAST_LOG" ] && ok "--dry-run suppresses broadcast.sh" || bad "--dry-run still invoked broadcast.sh"
[ ! -f "$T/locks/ambient3.jsonl" ] && ok "--dry-run writes no ambient file" || bad "--dry-run wrote ambient.jsonl"

# --on-passed --file-gap calls chump gap reserve and captures the real gap id.
rm -f "$T/locks/ambient4.jsonl"
OUT4="$(CHUMP_BIN="$T/bin/chump-ok" CHUMP_AMBIENT_LOG="$T/locks/ambient4.jsonl" \
  bash "$SCRIPT" --on-passed ci-arm-policy --file-gap --window 30d --registry "$ROOT/docs/observability/RULE_REGISTRY.yaml")"
printf '%s' "$OUT4" | grep -q '"deletions_filed":\["ZERO-WASTE-9999"\]' && ok "--file-gap captures real filed gap id" || bad "deletions_filed missing real gap id: $OUT4"
grep -q '"filed_gap_id":"ZERO-WASTE-9999"' "$T/locks/ambient4.jsonl" && ok "ambient record carries filed_gap_id" || bad "missing filed_gap_id in ambient"

# chump gap reserve failing must degrade to the rule id, not crash the cycle.
rm -f "$T/locks/ambient5.jsonl"
OUT5="$(CHUMP_BIN="$T/bin/chump-fail" CHUMP_AMBIENT_LOG="$T/locks/ambient5.jsonl" \
  bash "$SCRIPT" --on-passed ci-arm-policy --file-gap --window 30d --registry "$ROOT/docs/observability/RULE_REGISTRY.yaml")"
printf '%s' "$OUT5" | grep -q '"deletions_filed":\["ci-arm-policy"\]' && ok "chump gap reserve failure degrades to rule id" || bad "unexpected deletions_filed on reserve failure: $OUT5"

# --on-passed on a protected-floor rule must still refuse, even with --file-gap.
set +e
CHUMP_BIN="$T/bin/chump-ok" CHUMP_AMBIENT_LOG="$T/locks/ambient6.jsonl" \
  bash "$SCRIPT" --on-passed never-push-to-main --file-gap --window 30d --registry "$ROOT/docs/observability/RULE_REGISTRY.yaml" >/dev/null 2>&1
RC=$?
set -e
[ "$RC" = 3 ] && ok "protected-floor rule refused even with --file-gap (rc=3)" || bad "expected rc=3 refusal, got rc=$RC"

echo "rule-prune-cycle-broadcast: pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
