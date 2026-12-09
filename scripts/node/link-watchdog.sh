#!/usr/bin/env bash
# link-watchdog.sh — RESILIENT-2284: Wi-Fi-only hub link watchdog (node organ).
#
# closetjunky (sole hub) rides an Intel 3160 that stalls ("Not associated and
# the time event is over already") and never re-associates by itself. Run every
# 30 s by wifi-link-watchdog.timer. Escalation ladder (consecutive failures):
#   >=2 (~60 s)  restart the supervisor: netplan-wpa-<if> (netplan/networkd) or
#                NetworkManager, then networkctl reconfigure
#   >=4 (~120 s) reload the driver (modprobe -r iwlmvm iwlwifi; modprobe iwlwifi)
#                then restart the supervisor; capped at CHUMP_LW_MAX_RELOADS
#                (default 3) per rolling hour — over the cap we refuse + page.
# Healthy = wired default route with carrier, OR wifi default route with
# carrier + gateway ping. Never touches tailscale or netplan files.
#
# Modes: (none) act | --check (report health, exit 0 healthy/1 not) | --dry-run
#        (log what would run, run nothing mutating).
# Events (ambient.jsonl): link_watchdog_recovered, link_watchdog_exhausted.
# Test seams: CHUMP_LW_{IP,PING,SYSTEMCTL,NETWORKCTL,MODPROBE,SYSFS,STATE_DIR,NOW,AMBIENT}.
set -uo pipefail

IP="${CHUMP_LW_IP:-ip}"
PING="${CHUMP_LW_PING:-ping}"
SYSTEMCTL="${CHUMP_LW_SYSTEMCTL:-systemctl}"
NETWORKCTL="${CHUMP_LW_NETWORKCTL:-networkctl}"
MODPROBE="${CHUMP_LW_MODPROBE:-modprobe}"
SYSFS="${CHUMP_LW_SYSFS:-/sys/class/net}"
STATE_DIR="${CHUMP_LW_STATE_DIR:-/var/lib/chump-link-watchdog}"
MAX_RELOADS="${CHUMP_LW_MAX_RELOADS:-3}"
WPA_AT="${CHUMP_LW_WPA_AT:-2}"
RELOAD_AT="${CHUMP_LW_RELOAD_AT:-4}"
AMBIENT="${CHUMP_LW_AMBIENT:-${CHUMP_REPO_ROOT:-.}/.chump-locks/ambient.jsonl}"
NOW="${CHUMP_LW_NOW:-$(date +%s)}"

MODE=act
case "${1:-}" in
  --check) MODE=check ;;
  --dry-run) MODE=dry ;;
  "") ;;
  *) echo "usage: $0 [--check|--dry-run]" >&2; exit 2 ;;
esac

log(){ logger -t wifi-watchdog -- "$*" 2>/dev/null || true; printf 'wifi-watchdog: %s\n' "$*" >&2; }
_emit(){ # kind k=v...
  local kind="$1"; shift; local extra="" kv
  for kv in "$@"; do extra+=",\"${kv%%=*}\":\"${kv#*=}\""; done
  [ "$MODE" = act ] || return 0
  mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null || true
  printf '{"ts":"%s","kind":"%s","emitter":"link-watchdog"%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$kind" "$extra" >> "$AMBIENT" 2>/dev/null || true
}
run(){ # mutating command wrapper
  if [ "$MODE" = dry ]; then log "DRY-RUN: $*"; return 0; fi
  log "run: $*"; "$@" >/dev/null 2>&1 || true
}

# default route -> "GW IF" (first line)
route=$("$IP" -o route show default 2>/dev/null | head -n1)
gw=$(awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1)}' <<<"$route")
dev=$(awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' <<<"$route")
is_wireless(){ [ -d "$SYSFS/$1/wireless" ] || [ -d "$SYSFS/$1/phy80211" ]; }
carrier(){ [ "$(cat "$SYSFS/$1/carrier" 2>/dev/null)" = 1 ]; }

wifi_if="$dev"
if [ -z "$wifi_if" ] || ! is_wireless "$wifi_if"; then
  wifi_if=""
  for d in "$SYSFS"/*; do [ -e "$d" ] && is_wireless "$(basename "$d")" && { wifi_if=$(basename "$d"); break; }; done
fi

healthy=0; why=""
if [ -z "$dev" ]; then why="no default route"
elif ! is_wireless "$dev"; then
  if carrier "$dev"; then healthy=1; why="wired $dev carrier+route"; else why="wired $dev no carrier"; fi
elif ! carrier "$dev"; then why="wifi $dev no carrier"
elif [ -z "$gw" ]; then why="wifi $dev no gateway"
elif "$PING" -c1 -W2 "$gw" >/dev/null 2>&1; then healthy=1; why="wifi $dev gateway $gw reachable"
else why="wifi $dev gateway $gw unreachable"; fi

if [ "$MODE" = check ]; then echo "$([ $healthy = 1 ] && echo healthy || echo unhealthy): $why"; [ $healthy = 1 ]; exit; fi

mkdir -p "$STATE_DIR" 2>/dev/null || { log "cannot create $STATE_DIR"; exit 0; }
A="$STATE_DIR/acted"; F="$STATE_DIR/fails"; R="$STATE_DIR/reloads"; X="$STATE_DIR/exhausted"; D="$STATE_DIR/down_since"
fails=$(cat "$F" 2>/dev/null || echo 0)

if [ $healthy = 1 ]; then
  if [ "$fails" -ge "$WPA_AT" ] || [ -e "$A" ]; then
    since=$(cat "$D" 2>/dev/null || echo "$NOW")
    log "recovered after ${fails} failed checks ($((NOW - since))s down): $why"
    _emit "link_watchdog_recovered" "fails=$fails" "down_secs=$((NOW - since))" "iface=${dev}"
  fi
  [ "$MODE" = dry ] || { echo 0 > "$F"; rm -f "$X" "$D" "$A"; }
  exit 0
fi

fails=$((fails + 1))
if [ "$MODE" = act ]; then echo "$fails" > "$F"; [ -s "$D" ] || [ "$fails" -ne 1 ] || echo "$NOW" > "$D"; fi
log "unhealthy ($why) fails=$fails"

restart_supervisor(){
  if "$SYSTEMCTL" is-active --quiet NetworkManager 2>/dev/null; then
    run "$SYSTEMCTL" restart NetworkManager
  elif [ -n "$wifi_if" ]; then
    run "$SYSTEMCTL" restart "netplan-wpa-$wifi_if.service"
    run "$NETWORKCTL" reconfigure "$wifi_if"
  fi
}

if [ "$fails" -ge "$RELOAD_AT" ]; then
  # prune reload stamps older than 1h, then enforce the cap
  recent=""
  [ -f "$R" ] && recent=$(awk -v n="$NOW" 'n-$1<3600' "$R")
  count=$(printf '%s' "$recent" | grep -c . || true)
  if [ "$count" -ge "$MAX_RELOADS" ]; then
    log "driver reload REFUSED: $count reloads in the last hour (cap $MAX_RELOADS)"
    if [ ! -e "$X" ]; then
      _emit "link_watchdog_exhausted" "reloads_1h=$count" "cap=$MAX_RELOADS" "fails=$fails" "iface=${wifi_if}"
      [ "$MODE" = dry ] || : > "$X"
    fi
    exit 0
  fi
  if [ "$MODE" = act ]; then { [ -n "$recent" ] && printf '%s\n' "$recent"; echo "$NOW"; } > "$R"; fi
  run "$MODPROBE" -r iwlmvm iwlwifi
  run "$MODPROBE" iwlwifi
  restart_supervisor
  # restart the ladder: next reload attempt is a full 4 checks (~120 s) away
  [ "$MODE" = dry ] || { echo 0 > "$F"; : > "$A"; }
elif [ "$fails" -ge "$WPA_AT" ]; then
  restart_supervisor
  [ "$MODE" = dry ] || : > "$A"
fi
exit 0
