#!/usr/bin/env bash
# test-cloud-status-audit.sh — RESILIENT-2227 (RESILIENT-1466 AC5/AC7): prove
# cloud-status-audit.sh detects JetStream-off / CLOUD-stream-missing /
# fleet-recorder-dark and emits kind=cloud_status_decay; passes when healthy.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
AUDIT="$ROOT/scripts/coord/cloud-status-audit.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/locks"
fail=0
ok()  { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

mk_nats() { # $1=jetstream(1/0) $2=cloud stream(1/0)
  cat > "$T/bin/nats" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"account info"*) [ "$1" = 1 ] && echo "JetStream Account Information" ; exit 0 ;;
  *"stream info CLOUD"*) exit $([ "$2" = 1 ] && echo 0 || echo 1) ;;
esac
STUB
  chmod +x "$T/bin/nats"
}
mk_systemctl() { # $1=active(1/0)
  cat > "$T/bin/systemctl" <<STUB
#!/usr/bin/env bash
case "\$1" in
  list-unit-files) echo "chump-fleet-recorder.service enabled" ;;
  is-active) exit $([ "$1" = 1 ] && echo 0 || echo 1) ;;
esac
STUB
  chmod +x "$T/bin/systemctl"
}
run() { : > "$T/locks/ambient.jsonl"
  PATH="$T/bin:$PATH" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" bash "$AUDIT" >"$T/out" 2>&1; echo $?; }

mk_nats 1 1; mk_systemctl 1
[ "$(run)" = 0 ] && ok "healthy -> exit 0" || bad "healthy should exit 0"

mk_nats 0 0
rc=$(run); [ "$rc" = 1 ] && grep -q jetstream-off "$T/out" && grep -q cloud_status_decay "$T/locks/ambient.jsonl" \
  && ok "jetstream off -> exit 1 + ambient event" || bad "jetstream-off not detected"

mk_nats 1 0
rc=$(run); [ "$rc" = 1 ] && grep -q cloud-stream-missing "$T/out" && ok "CLOUD stream missing detected" || bad "cloud-stream-missing not detected"

mk_nats 1 1; mk_systemctl 0
rc=$(run); [ "$rc" = 1 ] && grep -q fleet-recorder-dark "$T/out" && ok "recorder dark detected" || bad "fleet-recorder-dark not detected"

CLOUD_AUDIT_SKIP_RECORDER=1 PATH="$T/bin:$PATH" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" bash "$AUDIT" >/dev/null 2>&1 \
  && ok "SKIP_RECORDER bypasses probe" || bad "SKIP_RECORDER ignored"

exit $fail
