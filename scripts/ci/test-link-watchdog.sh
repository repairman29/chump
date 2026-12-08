#!/usr/bin/env bash
# test-link-watchdog.sh — RESILIENT-2284 receipt for scripts/node/link-watchdog.sh.
# Stubs ip/ping/systemctl/networkctl/modprobe; asserts healthy->no action,
# 2 fails->wpa restart, 4 fails->driver reload, 4th reload/hour refused,
# recovery resets counters + emits event; then proves 3 mutants are KILLED.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REAL="$ROOT/scripts/node/link-watchdog.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

mk_stubs(){
  cat > "$T/ip" <<'S'
#!/usr/bin/env bash
cat "$LW_ROUTE" 2>/dev/null
S
  cat > "$T/ping" <<'S'
#!/usr/bin/env bash
[ "$(cat "$LW_PING" 2>/dev/null)" = ok ]
S
  for c in systemctl networkctl modprobe; do
    cat > "$T/$c" <<S
#!/usr/bin/env bash
echo "$c \$*" >> "\$LW_CALLS"
[ "$c" = systemctl ] && [ "\$1" = is-active ] && exit 1
exit 0
S
  done
  chmod +x "$T"/ip "$T"/ping "$T"/systemctl "$T"/networkctl "$T"/modprobe
}
mk_stubs
mkdir -p "$T/sys/wlp4s0/wireless" "$T/sys/enp3s0"
export LW_ROUTE="$T/route" LW_PING="$T/pingrc" LW_CALLS="$T/calls"
export CHUMP_LW_IP="$T/ip" CHUMP_LW_PING="$T/ping" CHUMP_LW_SYSTEMCTL="$T/systemctl" \
  CHUMP_LW_NETWORKCTL="$T/networkctl" CHUMP_LW_MODPROBE="$T/modprobe" CHUMP_LW_SYSFS="$T/sys" \
  CHUMP_LW_STATE_DIR="$T/state" CHUMP_LW_AMBIENT="$T/ambient.jsonl"

fails=0
ok(){ echo "  ok   $1"; }
bad(){ echo "  FAIL $1"; fails=$((fails+1)); }
wifi_route(){ echo "default via 192.168.1.1 dev wlp4s0 proto dhcp" > "$LW_ROUTE"; echo 1 > "$T/sys/wlp4s0/carrier"; }
tick(){ CHUMP_LW_NOW="${1:-1000}" bash "$SCRIPT" 2>/dev/null; }
reset(){ rm -rf "$T/state" "$T/calls" "$T/ambient.jsonl"; : > "$T/calls"; }
calls(){ grep -c "$1" "$T/calls" 2>/dev/null || true; }

suite(){ # $1=script ; returns number of failed assertions
  SCRIPT="$1"; fails=0
  # 1 healthy -> no action
  reset; wifi_route; echo ok > "$LW_PING"; for i in 1 2 3; do tick; done
  [ ! -s "$T/calls" ] && ok healthy-no-action || bad healthy-no-action
  # 2 fails -> wpa restart, no reload
  reset; echo bad > "$LW_PING"; tick; tick
  [ "$(calls 'restart netplan-wpa-wlp4s0')" = 1 ] && [ "$(calls modprobe)" = 0 ] && ok two-fails-wpa || bad two-fails-wpa
  # 4 fails -> driver reload, wpa rung strictly before it
  reset; echo bad > "$LW_PING"; for i in 1 2 3 4; do tick; done
  [ "$(calls 'modprobe -r iwlmvm iwlwifi')" = 1 ] && ok four-fails-reload || bad four-fails-reload
  w=$(grep -n 'netplan-wpa' "$T/calls" | head -1 | cut -d: -f1); m=$(grep -n 'modprobe -r' "$T/calls" | head -1 | cut -d: -f1)
  [ -n "$w" ] && [ -n "$m" ] && [ "$w" -lt "$m" ] && ok ladder-order || bad ladder-order
  # 3 reloads in an hour allowed, 4th refused + exhausted event once
  reset; echo bad > "$LW_PING"; t=1000; for i in $(seq 1 16); do tick $t; t=$((t+30)); done
  n=$(calls 'modprobe -r'); [ "$n" = 3 ] && ok cap-3-reloads || bad "cap-3-reloads (got $n)"
  [ "$(grep -c link_watchdog_exhausted "$T/ambient.jsonl" 2>/dev/null)" = 1 ] && ok exhausted-event-once || bad exhausted-event-once
  # recovery resets counters and emits event
  echo ok > "$LW_PING"; tick 5000
  [ "$(cat "$T/state/fails")" = 0 ] && grep -q link_watchdog_recovered "$T/ambient.jsonl" && ok recovery-resets || bad recovery-resets
  # wired default route with carrier is healthy even if wifi is dead
  reset; echo "default via 10.0.0.1 dev enp3s0" > "$LW_ROUTE"; echo 1 > "$T/sys/enp3s0/carrier"; echo bad > "$LW_PING"
  for i in 1 2 3 4 5; do tick; done
  [ ! -s "$T/calls" ] && ok wired-healthy || bad wired-healthy
  # --dry-run mutates nothing
  reset; wifi_route; echo bad > "$LW_PING"; for i in 1 2 3 4; do CHUMP_LW_NOW=1000 bash "$SCRIPT" --dry-run 2>/dev/null; done
  [ ! -s "$T/calls" ] && ok dry-run-no-exec || bad dry-run-no-exec
  # --check exit codes
  wifi_route; echo ok > "$LW_PING"; bash "$SCRIPT" --check >/dev/null 2>&1 && ok check-healthy || bad check-healthy
  echo bad > "$LW_PING"; bash "$SCRIPT" --check >/dev/null 2>&1 && bad check-unhealthy || ok check-unhealthy
  return "$fails"
}

echo "== real script =="
suite "$REAL"; rc=$?
[ "$rc" = 0 ] || { echo "FAIL: real script failed $rc assertion(s)"; exit 1; }

mutant(){ # name sed-expr
  local m="$T/mutant-$1.sh"; sed "$2" "$REAL" > "$m"
  cmp -s "$m" "$REAL" && { echo "FAIL: mutant $1 did not change the script"; exit 1; }
  echo "== mutant: $1 =="
  suite "$m" >/dev/null 2>&1 && { echo "FAIL: mutant $1 SURVIVED"; exit 1; }
  echo "  KILLED $1"
}
mutant cap-removed 's/-ge "\$MAX_RELOADS"/-ge 99999/'
mutant ladder-swapped 's/WPA_AT="\${CHUMP_LW_WPA_AT:-2}"/WPA_AT="${CHUMP_LW_WPA_AT:-4}"/; s/RELOAD_AT="\${CHUMP_LW_RELOAD_AT:-4}"/RELOAD_AT="${CHUMP_LW_RELOAD_AT:-2}"/'
mutant wired-check-dropped 's/healthy=1; why="wired \$dev carrier+route"/why="wired $dev carrier+route"/'
echo "PASS: link-watchdog receipt (3 mutants killed)"
