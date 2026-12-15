#!/usr/bin/env bash
# ZERO-WASTE-125 AC3: hermetic coverage for the weekly beat
# (scripts/dispatch/rule-prune-cycle-beat.sh) that closes PASSED proposal ->
# consensus_result -> `chump gap reserve` into one scheduled loop.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BEAT="$ROOT/scripts/dispatch/rule-prune-cycle-beat.sh"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok   $*"; }; bad(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/rpcbeat.XXXXXX")"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/locks"

cat > "$T/bin/chump" <<'EOF'
#!/usr/bin/env bash
# gap-reserve stub used both by the --propose step's `chump rules audit`
# probe (no CHUMP_BIN set there — irrelevant) and --on-passed --file-gap.
echo '{"id":"ZERO-WASTE-8888"}'
EOF
chmod +x "$T/bin/chump"
: > "$T/broadcast.log"
cat > "$T/bin/broadcast.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$T/broadcast.log"
EOF
chmod +x "$T/bin/broadcast.sh"

cat > "$T/locks/ambient.jsonl" <<'SEED'
{"ts":"2026-12-01T00:00:00Z","event":"FEEDBACK","kind":"proposal","corr_id":"corr-1","subject":"rule-prune:ci-arm-policy"}
{"ts":"2026-12-01T00:00:01Z","kind":"consensus_result","corr_id":"corr-1","verdict":"PASSED"}
{"ts":"2026-12-01T00:00:00Z","event":"FEEDBACK","kind":"proposal","corr_id":"corr-2","subject":"rule-prune:ci-event-registry-coverage"}
{"ts":"2026-12-01T00:00:01Z","kind":"consensus_result","corr_id":"corr-2","verdict":"FAILED"}
SEED

OUT="$(CHUMP_BIN="$T/bin/chump" CHUMP_BROADCAST_BIN="$T/bin/broadcast.sh" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" \
  RULE_PRUNE_WINDOW=30d bash "$BEAT" 2>&1)"

printf '%s' "$OUT" | grep -q 'PASSED corr_id=corr-1 rule_id=ci-arm-policy' \
  && ok "PASSED proposal (ci-arm-policy) gets actioned" || bad "expected ci-arm-policy action, got: $OUT"
printf '%s' "$OUT" | grep -q 'rule_id=ci-event-registry-coverage' \
  && bad "FAILED proposal (ci-event-registry-coverage) should NOT be actioned" \
  || ok "FAILED proposal correctly skipped"
grep -q '"filed_gap_id":"ZERO-WASTE-8888"' "$T/locks/ambient.jsonl" \
  && ok "deletion gap id ZERO-WASTE-8888 recorded in ambient" || bad "missing filed_gap_id in ambient after beat run"

# Idempotency: a second tick over the same ambient log must not re-file.
OUT2="$(CHUMP_BIN="$T/bin/chump" CHUMP_BROADCAST_BIN="$T/bin/broadcast.sh" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" \
  RULE_PRUNE_WINDOW=30d bash "$BEAT" 2>&1)"
printf '%s' "$OUT2" | grep -q '0 deletion gap(s) filed this tick' \
  && ok "second tick is idempotent (0 new deletions filed)" || bad "second tick re-filed a deletion: $OUT2"

# No ambient log yet -> must exit 0 and do nothing destructive.
rm -f "$T/locks/ambient-missing.jsonl"
CHUMP_BIN="$T/bin/chump" CHUMP_BROADCAST_BIN="$T/bin/broadcast.sh" CHUMP_AMBIENT_LOG="$T/locks/ambient-missing.jsonl" \
  RULE_PRUNE_WINDOW=30d bash "$BEAT" >/dev/null 2>&1
[ $? -eq 0 ] && ok "missing ambient log degrades to a clean no-op (exit 0)" || bad "missing ambient log should still exit 0"

echo "rule-prune-cycle-beat: pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
