#!/usr/bin/env bash
# test-ci-health-gate.sh — INFRA-8050: gate must fail-closed when gh is blind
# and must trip pipeline_jam on a mostly-BLOCKED live queue.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="$REPO_ROOT/scripts/coord/ci-health-gate.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"
fail() { echo "FAIL $*"; exit 1; }
cat > "$BIN/chump" <<'S'
#!/usr/bin/env bash
echo '{"slos":[{"id":"L1-SLO-1","breached":false}]}'
S
cat > "$BIN/gh" <<'S'
#!/usr/bin/env bash
case "${GH_STUB:-fail}" in
  fail) echo "populate the GH_TOKEN environment variable" >&2; exit 4;;
  blocked) echo '[{"mergeStateStatus":"BLOCKED"},{"mergeStateStatus":"BLOCKED"},{"mergeStateStatus":"BLOCKED"},{"mergeStateStatus":"DIRTY"}]';;
  empty) echo '[]';;
esac
S
chmod +x "$BIN/chump" "$BIN/gh"
run() { # $1=stub ; leaves $TMP/out
  rm -f "$TMP/paused"; : > "$TMP/amb"
  env PATH="$BIN:$PATH" GH_STUB="$1" CHUMP_AMBIENT_LOG="$TMP/amb" CHUMP_FLEET_PAUSE_FILE="$TMP/paused" \
    CHUMP_CI_HEALTH_CONSEC_FILE="$TMP/consec" CHUMP_CI_HEALTH_NO_CACHE=1 bash "$GATE" > "$TMP/out" 2>&1
}
run fail
grep -q 'healthy — blocked_pct' "$TMP/out" && fail "errored gh reported healthy"
grep -q '"kind":"ci_health_gate_blind"' "$TMP/amb" || fail "no blind event on gh error"
echo ok "gh error -> blind, not healthy"
# blind must not clear a prior pause
echo '{"reason":"pipeline_jam"}' > "$TMP/paused"; : > "$TMP/amb"; echo 1 > "$TMP/consec"
env PATH="$BIN:$PATH" GH_STUB=fail CHUMP_AMBIENT_LOG="$TMP/amb" CHUMP_FLEET_PAUSE_FILE="$TMP/paused" \
  CHUMP_CI_HEALTH_NO_CACHE=1 CHUMP_CI_HEALTH_CONSEC_FILE="$TMP/consec" bash "$GATE" >/dev/null 2>&1
[[ -f "$TMP/paused" ]] || fail "blind run cleared prior pause"
echo ok "blind keeps pause"
run blocked
[[ -f "$TMP/paused" ]] && grep -q pipeline_jam "$TMP/paused" || fail "75% blocked did not trip pipeline_jam"
echo ok "blocked queue -> pipeline_jam"
run empty
grep -q 'healthy — blocked_pct=0%' "$TMP/out" || fail "genuinely empty queue should be healthy"
echo ok "genuine empty -> healthy"
echo PASS
