#!/usr/bin/env bash
# RESILIENT-270: transport fallback ladder wiring (stubbed curl — asserts the
# fall-through + failure recording logic only; real delivery is documented as
# VERIFIED/UNVERIFIED in docs/process/OPERATOR_NOTIFY_TRANSPORTS.md).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok(){ echo "  PASS: $1"; PASS=$((PASS+1)); }
bad(){ echo "  FAIL: $1"; FAIL=$((FAIL+1)); }
mkdir -p "$T/bin"
# curl stub: discord URLs fail (HTTP 500), telegram succeeds (200).
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
args="$*"
if [[ "$args" == *api.telegram.org* ]]; then printf '200'; exit 0; fi
if [[ "$args" == *"-w"* ]]; then printf '500'; exit 0; fi
printf '{"message":"down"}'; exit 0
STUB
chmod +x "$T/bin/curl"
export PATH="$T/bin:$PATH" CHUMP_AMBIENT_LOG="$T/amb.jsonl" \
  CHUMP_OPERATOR_AUTOPOST_DM=1 CHUMP_NOTIFY_KIND=test_transport_ladder \
  CHUMP_NOTIFY_RATE_LOG="$T/rate.log" CHUMP_NOTIFY_CURATE=0 \
  DISCORD_TOKEN=x CHUMP_READY_DM_USER_ID=1 TELEGRAM_BOT_TOKEN=y TELEGRAM_CHAT_ID=2
bash "$ROOT/scripts/coord/lib/notify-operator.sh" "hi" 2>"$T/err"; rc=$?
[[ $rc -eq 0 ]] && ok "falls through to telegram, exit 0" || bad "rc=$rc"
grep -q operator_transport_failed "$T/amb.jsonl" && ok "discord failure recorded" || bad "no failed event"
grep -q operator_transport_fallback "$T/amb.jsonl" && ok "fallback recorded" || bad "no fallback event"
: > "$T/amb.jsonl"
CHUMP_NOTIFY_TRANSPORTS=discord CHUMP_NOTIFY_KIND=test_transport_ladder \
  CHUMP_NOTIFY_RATE_LOG="$T/rate.log" CHUMP_NOTIFY_CURATE=0 \
  bash "$ROOT/scripts/coord/lib/notify-operator.sh" "hi" 2>/dev/null; rc=$?
[[ $rc -eq 1 ]] && ok "all rungs failed -> exit 1" || bad "exhausted rc=$rc"
grep -q operator_transport_exhausted "$T/amb.jsonl" && ok "exhausted recorded" || bad "no exhausted event"
echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
