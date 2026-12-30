#!/usr/bin/env bash
# scripts/ci/test-link-watchdog.sh — RESILIENT-2284
#
# Receipt test for scripts/node/link-watchdog.sh's escalation ladder. Stubs
# ip/ping/systemctl/modprobe/nmcli/networkctl on PATH and fakes
# /sys/class/net via NET_SYSFS_DIR so no root, no real hardware, and no
# real network are needed. Asserts:
#   1. healthy (wired)  -> no action, no state file fail_count
#   2. healthy (wifi, gateway ping ok) -> no action
#   3. unhealthy, fail_count reaches 2 -> wpa restart fires, no driver reload
#   4. unhealthy, fail_count reaches 4 -> driver reload fires (modprobe -r + modprobe)
#   5. a 4th reload attempt within the rolling hour is REFUSED (cap=3) and
#      emits link_watchdog_exhausted
#   6. recovery (healthy again) resets fail_count to 0 and emits
#      link_watchdog_recovered
#
# Mutant coverage (per RESILIENT-2284 AC1):
#   - cap removed            -> scenario 5 would reload a 4th time; test fails
#   - ladder order swapped   -> scenario 4 would fire wpa-restart instead of
#                                driver-reload; test fails
#   - wired-healthy check dropped -> scenario 1 would be misclassified
#                                unhealthy (ping attempted on a wired iface
#                                with no gateway stub); test fails

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WATCHDOG="$REPO_ROOT/scripts/node/link-watchdog.sh"
[[ -f "$WATCHDOG" ]] || { echo "FAIL: $WATCHDOG not found"; exit 1; }
bash -n "$WATCHDOG" || { echo "FAIL: link-watchdog.sh bash -n"; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { echo "  ok: $1"; pass=$((pass+1)); }
bad() { echo "  FAIL: $1"; fail=$((fail+1)); }

STUB="$TMP/bin"; mkdir -p "$STUB"
CALLS="$TMP/calls.log"
: > "$CALLS"

cat > "$STUB/ip" <<EOF
#!/usr/bin/env bash
echo "ip \$*" >> "$CALLS"
if [[ "\$1 \$2 \$3" == "route show default" ]]; then
  cat "$TMP/route_output" 2>/dev/null
fi
exit 0
EOF
cat > "$STUB/ping" <<EOF
#!/usr/bin/env bash
echo "ping \$*" >> "$CALLS"
exit "\$(cat "$TMP/ping_rc" 2>/dev/null || echo 0)"
EOF
cat > "$STUB/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$CALLS"
[[ "\$1 \$2" == "is-active --quiet" ]] && exit 1
if [[ "\$1" == "list-unit-files" ]]; then
  cat "$TMP/legacy_unit_files" 2>/dev/null
  exit 0
fi
exit 0
EOF
cat > "$STUB/nmcli" <<EOF
#!/usr/bin/env bash
echo "nmcli \$*" >> "$CALLS"
exit 0
EOF
cat > "$STUB/modprobe" <<EOF
#!/usr/bin/env bash
echo "modprobe \$*" >> "$CALLS"
exit 0
EOF
cat > "$STUB/networkctl" <<EOF
#!/usr/bin/env bash
echo "networkctl \$*" >> "$CALLS"
exit 0
EOF
chmod +x "$STUB"/*

SYSFS="$TMP/sysfs"
STATE_FILE="$TMP/state"
RELOAD_LOG="$TMP/reloads"
REBOOT_LOG="$TMP/reboots"
AMBIENT="$TMP/ambient.jsonl"

run_wd() { # mode
  rm -f "$CALLS"; : > "$CALLS"
  PATH="$STUB:$PATH" \
  NET_SYSFS_DIR="$SYSFS" \
  STATE_FILE="$STATE_FILE" \
  RELOAD_LOG_FILE="$RELOAD_LOG" \
  REBOOT_LOG_FILE="$REBOOT_LOG" \
  AMBIENT_FILE="$AMBIENT" \
  NOTIFY_OPERATOR_LIB="/nonexistent" \
  bash "$WATCHDOG" "$@"
}

fail_count() { grep -o 'fail_count=[0-9]*' "$STATE_FILE" 2>/dev/null | cut -d= -f2; }

# ── Scenario 1: healthy wired iface ─────────────────────────────────────────
echo "== 1: wired, carrier up, default route -> HEALTHY, no action =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$AMBIENT"
mkdir -p "$SYSFS/eth0"
echo 1 > "$SYSFS/eth0/carrier"
echo "default via 10.0.0.1 dev eth0" > "$TMP/route_output"
run_wd >/dev/null
grep -q "wpa\|modprobe\|nmcli" "$CALLS" 2>/dev/null && bad "wired-healthy fired an action" || ok "wired-healthy: no action taken"
[[ -z "$(fail_count)" || "$(fail_count)" == "0" ]] && ok "wired-healthy: no fail_count recorded" || bad "unexpected fail_count: $(fail_count)"

# ── Scenario 2: healthy wifi iface (gateway ping ok) ────────────────────────
echo "== 2: wifi, carrier up, default route, gateway ping ok -> HEALTHY =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$AMBIENT"
mkdir -p "$SYSFS/wlan0/phy80211"
echo 1 > "$SYSFS/wlan0/carrier"
echo "default via 10.0.0.1 dev wlan0" > "$TMP/route_output"
echo 0 > "$TMP/ping_rc"
run_wd >/dev/null
grep -q "modprobe" "$CALLS" 2>/dev/null && bad "wifi-healthy fired driver reload" || ok "wifi-healthy: no driver reload"
grep -q "ping" "$CALLS" 2>/dev/null && ok "wifi-healthy: gateway ping was checked" || bad "wifi-healthy: ping never attempted"

# ── Scenario 3: wifi unhealthy, fails 1 and 2 -> wpa restart at 2, no reload ─
echo "== 3: wifi fails x2 -> wpa restart fires, no driver reload =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$AMBIENT"
mkdir -p "$SYSFS/wlan0/phy80211"
echo 1 > "$SYSFS/wlan0/carrier"
echo "default via 10.0.0.1 dev wlan0" > "$TMP/route_output"
echo 1 > "$TMP/ping_rc"   # gateway unreachable -> unhealthy
run_wd >/dev/null; [[ "$(fail_count)" == "1" ]] || bad "fail 1: expected fail_count=1, got $(fail_count)"
run_wd >/dev/null
[[ "$(fail_count)" == "2" ]] && ok "fail 2: fail_count=2" || bad "fail 2: expected fail_count=2, got $(fail_count)"
(grep -q "systemctl restart netplan-wpa" "$CALLS" || grep -q "networkctl reconfigure" "$CALLS") \
  && ok "fail 2: wpa restart fired" || bad "fail 2: wpa restart did not fire"
grep -q "modprobe" "$CALLS" && bad "fail 2: driver reload fired too early" || ok "fail 2: no driver reload"

# ── Scenario 4: continue to fail 4 -> driver reload fires (ladder order) ────
echo "== 4: wifi fails x4 -> driver reload fires, ladder order correct =="
run_wd >/dev/null   # fail 3
run_wd >/dev/null   # fail 4
[[ "$(fail_count)" == "4" ]] && ok "fail 4: fail_count=4" || bad "fail 4: expected fail_count=4, got $(fail_count)"
grep -q "modprobe -r iwlmvm iwlwifi" "$CALLS" && ok "fail 4: driver unloaded" || bad "fail 4: driver was not unloaded"
grep -q "modprobe iwlwifi" "$CALLS" && ok "fail 4: driver reloaded" || bad "fail 4: driver was not reloaded"
grep -q '"kind":"link_watchdog_exhausted"' "$AMBIENT" 2>/dev/null && bad "fail 4: exhausted fired on the FIRST reload (cap not yet hit)" || ok "fail 4: cap not yet exhausted"

# ── Scenario 5: cap (3/hour) -> a 4th reload attempt is REFUSED ────────────
echo "== 5: 2 more escalations (still failing) -> cap hits at reload #4, refused =="
run_wd >/dev/null   # fail 5 -> still >= 4 threshold, 2nd reload attempt
run_wd >/dev/null   # fail 6 -> 3rd reload attempt
run_wd >/dev/null   # fail 7 -> 4th reload attempt: CAP EXCEEDED, must be refused
reload_count="$(wc -l < "$RELOAD_LOG" 2>/dev/null || echo 0)"
[[ "$reload_count" -le 3 ]] && ok "cap holds: at most 3 reloads recorded (got $reload_count)" || bad "cap violated: $reload_count reloads recorded"
grep -q '"kind":"link_watchdog_exhausted"' "$AMBIENT" 2>/dev/null && ok "exhausted event emitted once cap hit" || bad "no link_watchdog_exhausted event emitted"

# ── Scenario 6: recovery resets fail_count and emits recovered ─────────────
echo "== 6: recovery -> fail_count resets to 0, link_watchdog_recovered emitted =="
echo 0 > "$TMP/ping_rc"   # gateway reachable again
run_wd >/dev/null
[[ "$(fail_count)" == "0" ]] && ok "recovery: fail_count reset to 0" || bad "recovery: fail_count not reset (got $(fail_count))"
grep -q '"kind":"link_watchdog_recovered"' "$AMBIENT" 2>/dev/null && ok "recovery: link_watchdog_recovered emitted" || bad "recovery: no link_watchdog_recovered event"

# ── Scenario 7: --check reports health without acting ──────────────────────
echo "== 7: --check never acts =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$AMBIENT"
mkdir -p "$SYSFS/wlan0/phy80211"
echo 1 > "$SYSFS/wlan0/carrier"
echo "default via 10.0.0.1 dev wlan0" > "$TMP/route_output"
echo 1 > "$TMP/ping_rc"
out="$(run_wd --check)"
echo "$out" | grep -q "UNHEALTHY" && ok -- "--check reports UNHEALTHY" || bad "--check did not report UNHEALTHY: $out"
[[ -z "$(fail_count)" ]] && ok -- "--check: no state file written" || bad "--check wrote state (got $(fail_count))"
grep -q "wpa\|modprobe" "$CALLS" && bad "--check took an action" || ok -- "--check took no action"

## ── Scenario 8: legacy /home/jeff/wifi-watchdog stopgap is retired ─────────
echo "== 8: legacy wifi-watchdog stopgap present -> disabled + stopped (AC4) =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$AMBIENT"
mkdir -p "$SYSFS/eth0"
echo 1 > "$SYSFS/eth0/carrier"
echo "default via 10.0.0.1 dev eth0" > "$TMP/route_output"
printf 'wifi-watchdog.service enabled\nwifi-watchdog.timer enabled\n' > "$TMP/legacy_unit_files"
run_wd >/dev/null
grep -q "systemctl disable --now wifi-watchdog.service" "$CALLS" && ok "legacy wifi-watchdog.service disabled" || bad "legacy wifi-watchdog.service was not disabled"
grep -q "systemctl disable --now wifi-watchdog.timer" "$CALLS" && ok "legacy wifi-watchdog.timer disabled" || bad "legacy wifi-watchdog.timer was not disabled"

echo "== 9: no legacy stopgap present -> retirement is a no-op =="
rm -f "$TMP/legacy_unit_files"
run_wd >/dev/null
grep -q "systemctl disable --now wifi-watchdog" "$CALLS" && bad "retirement fired with no legacy unit present" || ok "no-op: nothing to retire"

echo "== 10: wireless deadman reboot fires once after reloads exhausted + threshold, notifies operator, then 6h cap blocks 2nd =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$REBOOT_LOG" "$AMBIENT" "$TMP/notified.log"
mkdir -p "$SYSFS/wlan0/phy80211"
echo 1 > "$SYSFS/wlan0/carrier"
echo "default via 192.0.2.1 dev wlan0" > "$TMP/route_output"
echo 1 > "$TMP/ping_rc"
cat > "$TMP/notify-stub.sh" <<EOF
notify_operator() { printf '%s\n' "\$*" >> "$TMP/notified.log"; }
EOF
now_s="$(date -u +%s)"
printf '%s\n%s\n%s\n' "$now_s" "$now_s" "$now_s" > "$RELOAD_LOG"
printf 'fail_count=29\nescalated=1\n' > "$STATE_FILE"
NOTIFY_OPERATOR_LIB="$TMP/notify-stub.sh" DEADMAN_REBOOT_THRESHOLD=30 PATH="$STUB:$PATH" \
  NET_SYSFS_DIR="$SYSFS" STATE_FILE="$STATE_FILE" RELOAD_LOG_FILE="$RELOAD_LOG" \
  REBOOT_LOG_FILE="$REBOOT_LOG" AMBIENT_FILE="$AMBIENT" bash "$WATCHDOG" >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && ok "deadman reboot: systemctl reboot fired at fail_count=30" || bad "deadman reboot did not fire"
grep -q "deadman reboot triggered" "$TMP/notified.log" 2>/dev/null && ok "deadman reboot: notify_operator invoked" || bad "deadman reboot: notify_operator did not run"
grep -q '"kind":"link_watchdog_deadman_reboot"' "$AMBIENT" 2>/dev/null && ok "deadman reboot: ambient event emitted" || bad "deadman reboot: missing ambient event"
[[ "$(fail_count)" == "0" ]] && ok "deadman reboot: fail_count reset to 0 before reboot" || bad "deadman reboot: fail_count not reset (got $(fail_count))"
reboot_count="$(wc -l < "$REBOOT_LOG" 2>/dev/null | tr -d ' ')"
[[ "$reboot_count" == "1" ]] && ok "deadman reboot: recorded 1 timestamp" || bad "deadman reboot: expected 1 record, got $reboot_count"

# Even if fail_count climbs back to 30 inside the 6h window (including torn/unterminated timestamp), a 2nd reboot MUST be refused
: > "$AMBIENT"
printf '%s' "$now_s" > "$REBOOT_LOG"
printf 'fail_count=29\nescalated=1\n' > "$STATE_FILE"
DEADMAN_REBOOT_THRESHOLD=30 run_wd >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && bad "deadman reboot: 6h cooldown violated on torn timestamp" || ok "deadman reboot: 6h cooldown held even on unterminated timestamp"
grep -q '"kind":"link_watchdog_exhausted"' "$AMBIENT" 2>/dev/null && ok "deadman cooldown: fell through to exhausted alert" || bad "deadman cooldown: missing exhausted alert"

echo "== 11: wired link and dual-homed healthy wired NIC NEVER trigger deadman reboot =="
rm -rf "$SYSFS" "$STATE_FILE" "$RELOAD_LOG" "$REBOOT_LOG" "$AMBIENT"
mkdir -p "$SYSFS/eth0/device"
echo 0 > "$SYSFS/eth0/carrier"
echo "default via 192.0.2.1 dev eth0" > "$TMP/route_output"
printf '%s\n%s\n%s\n' "$now_s" "$now_s" "$now_s" > "$RELOAD_LOG"
printf 'fail_count=35\nescalated=1\n' > "$STATE_FILE"
DEADMAN_REBOOT_THRESHOLD=30 run_wd >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && bad "wired link triggered deadman reboot" || ok "wired link never triggers deadman reboot"

# Dual-homed: wlan0 is default route & broken, but physical eth0 has carrier=1 -> refuse reboot
rm -rf "$SYSFS" "$REBOOT_LOG"
mkdir -p "$SYSFS/wlan0/phy80211" "$SYSFS/eth0/device"
echo 1 > "$SYSFS/wlan0/carrier"
echo 1 > "$SYSFS/eth0/carrier"
echo "default via 192.0.2.1 dev wlan0" > "$TMP/route_output"
printf 'fail_count=29\nescalated=1\n' > "$STATE_FILE"
DEADMAN_REBOOT_THRESHOLD=30 run_wd >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && bad "dual-homed healthy eth0 still rebooted" || ok "dual-homed healthy wired NIC refused reboot"

echo "== 12: corrupt or unwritable REBOOT_LOG_FILE fails closed (never reboots) =="
rm -rf "$SYSFS" "$REBOOT_LOG" "$AMBIENT"
mkdir -p "$SYSFS/wlan0/phy80211"
echo 1 > "$SYSFS/wlan0/carrier"
echo "default via 192.0.2.1 dev wlan0" > "$TMP/route_output"
printf 'garbage_corrupt_line\n' > "$REBOOT_LOG"
printf 'fail_count=29\nescalated=1\n' > "$STATE_FILE"
DEADMAN_REBOOT_THRESHOLD=30 run_wd >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && bad "corrupt reboot log failed open!" || ok "corrupt reboot log failed closed"

printf 'torn_garbage_no_newline' > "$REBOOT_LOG"
printf 'fail_count=29\nescalated=1\n' > "$STATE_FILE"
DEADMAN_REBOOT_THRESHOLD=30 run_wd >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && bad "unterminated corrupt reboot log failed open!" || ok "unterminated corrupt reboot log failed closed"

rm -rf "$REBOOT_LOG"
mkdir -p "$REBOOT_LOG"  # directory at REBOOT_LOG_FILE path -> unwritable as file!
printf 'fail_count=29\nescalated=1\n' > "$STATE_FILE"
DEADMAN_REBOOT_THRESHOLD=30 run_wd >/dev/null
grep -q "^systemctl reboot$" "$CALLS" && bad "unwritable reboot log failed open!" || ok "unwritable reboot log failed closed"
rm -rf "$REBOOT_LOG"

echo
echo "=== $pass passed, $fail failed ==="
[[ "$fail" -eq 0 ]]
