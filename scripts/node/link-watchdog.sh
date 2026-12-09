#!/usr/bin/env bash
# link-watchdog.sh — Wi-Fi-only hub link watchdog node organ (RESILIENT-2284, ASK-089).
# Promoted from the hand-written closetjunky stopgap (wifi-watchdog).
#
# Every tick (timer, 30 s):
#   healthy = wired carrier + default route via wired
#          OR wifi carrier + default route via wifi + gateway ping answers
#   fails>=2 (~60 s)  STEP A: restart the wpa unit (netplan-wpa-<if> | wpa_supplicant@<if> |
#                     NetworkManager) + reconfigure the link (networkctl | nmcli)
#   fails>=4 (~120 s) STEP B: reload iwlmvm/iwlwifi then STEP A; capped at MAX_RELOADS/hour
#   healthy again     counters reset; emits link_watchdog_recovered
#   cap exhausted     emits link_watchdog_exhausted (once per outage) -> pages via Discord
# Never touches tailscale or netplan files, never reboots.
#
# Usage: link-watchdog.sh [--check|--dry-run]
# Env (test seams): LW_IFACE LW_WIRED LW_STATE_DIR LW_SYS_NET LW_MAX_RELOADS LW_SLEEP LW_EMIT LW_NOW
set -uo pipefail
IFACE="${LW_IFACE:-}"
WIRED="${LW_WIRED:-enp3s0}"
STATE_DIR="${LW_STATE_DIR:-/run/link-watchdog}"
SYS_NET="${LW_SYS_NET:-/sys/class/net}"
MAX_RELOADS="${LW_MAX_RELOADS:-3}"
SLEEP="${LW_SLEEP:-sleep}"
EMIT="${LW_EMIT:-$(dirname "${BASH_SOURCE[0]}")/../dev/ambient-emit.sh}"
TAG=link-watchdog
MODE=run
case "${1:-}" in
  --check) MODE=check ;; --dry-run) MODE=dry ;; "") ;;
  *) echo "usage: $0 [--check|--dry-run]" >&2; exit 2 ;;
esac
log() { logger -t "$TAG" -- "$*" 2>/dev/null || true; [[ "$MODE" != run ]] && echo "[$TAG] $*"; return 0; }
emit() { [[ "$MODE" == run ]] || return 0; [[ -x "$EMIT" || -f "$EMIT" ]] && bash "$EMIT" "$@" >/dev/null 2>&1 || true; }

default_dev() { ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1; }
dd=$(default_dev)
# Auto-detect the wireless iface: explicit env, else any /sys/class/net/*/wireless.
if [[ -z "$IFACE" ]]; then
  for d in "$SYS_NET"/*; do [[ -d "$d/wireless" ]] && { IFACE="$(basename "$d")"; break; }; done
fi
[[ -n "$IFACE" ]] || { echo "[$TAG] no wireless interface; nothing to watch" >&2; exit 0; }

mkdir -p "$STATE_DIR" 2>/dev/null || { STATE_DIR="${TMPDIR:-/tmp}/link-watchdog-$(id -u)"; mkdir -p "$STATE_DIR"; }
FAILS_F="$STATE_DIR/fails"; RELOADS_F="$STATE_DIR/reloads"; EXH_F="$STATE_DIR/exhausted"
fails=$(cat "$FAILS_F" 2>/dev/null || echo 0); [[ "$fails" =~ ^[0-9]+$ ]] || fails=0

carrier() { [[ "$(cat "$SYS_NET/$1/carrier" 2>/dev/null)" == 1 ]]; }
gateway_for() { ip -4 route show default dev "$1" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via") print $(i+1)}' | head -1; }

healthy=0; status_line=""
if carrier "$WIRED" && [[ "$dd" == "$WIRED" ]]; then
  healthy=1; status_line="wired $WIRED up, default via wired"
elif carrier "$IFACE" && [[ "$dd" == "$IFACE" ]]; then
  gw=$(gateway_for "$IFACE")
  if [[ -n "$gw" ]] && ping -c1 -W2 -I "$IFACE" "$gw" >/dev/null 2>&1; then
    healthy=1; status_line="wifi $IFACE up, gateway $gw answers"
  else status_line="wifi $IFACE carrier up but gateway ${gw:-none} does not answer"; fi
else
  status_line="no usable link: $IFACE carrier=$(cat "$SYS_NET/$IFACE/carrier" 2>/dev/null || echo ?) default_dev=${dd:-none}"
fi

if [[ "$MODE" == check ]]; then
  echo "[$TAG] $status_line (consecutive fails so far: $fails)"; [[ $healthy == 1 ]]; exit $?
fi

if [[ $healthy == 1 ]]; then
  if (( fails > 0 )); then
    log "recovered after $fails failed checks: $status_line"
    emit link_watchdog_recovered iface="$IFACE" fails="$fails" seconds_down=$((fails * 30))
  fi
  echo 0 > "$FAILS_F"; rm -f "$EXH_F"
  exit 0
fi

fails=$((fails + 1)); [[ "$MODE" == dry ]] || echo "$fails" > "$FAILS_F"
log "unhealthy ($fails consecutive): $status_line"
do_or_say() { if [[ "$MODE" == dry ]]; then log "DRY-RUN would: $*"; else log "running: $*"; "$@" 2>&1 | logger -t "$TAG" 2>/dev/null; fi; return 0; }

reloads_last_hour() {
  local now cutoff n=0 t
  now="${LW_NOW:-$(date +%s)}"; cutoff=$((now - 3600))
  [[ -f "$RELOADS_F" ]] || { echo 0; return; }
  while read -r t; do [[ "$t" =~ ^[0-9]+$ ]] && (( t >= cutoff )) && n=$((n + 1)); done < "$RELOADS_F"
  echo "$n"
}

step_a() {
  if systemctl cat "netplan-wpa-${IFACE}.service" >/dev/null 2>&1; then
    do_or_say systemctl restart "netplan-wpa-${IFACE}.service"
  elif systemctl cat "wpa_supplicant@${IFACE}.service" >/dev/null 2>&1; then
    do_or_say systemctl restart "wpa_supplicant@${IFACE}.service"
  elif systemctl cat NetworkManager.service >/dev/null 2>&1; then
    do_or_say systemctl restart NetworkManager.service
  fi
  if command -v networkctl >/dev/null 2>&1; then do_or_say networkctl reconfigure "$IFACE"
  elif command -v nmcli >/dev/null 2>&1; then do_or_say nmcli device reapply "$IFACE"; fi
}

if (( fails >= 4 )) && (( (fails - 4) % 4 == 0 )); then
  n=$(reloads_last_hour)
  if (( n >= MAX_RELOADS )); then
    log "STEP B refused: $n driver reloads in the last hour (cap $MAX_RELOADS); still down, needs a human"
    if [[ ! -f "$EXH_F" ]]; then
      [[ "$MODE" == dry ]] || date +%s > "$EXH_F"
      emit link_watchdog_exhausted iface="$IFACE" fails="$fails" reloads="$n" cap="$MAX_RELOADS"
    fi
  else
    log "STEP B: reloading iwlmvm/iwlwifi (reload $((n + 1)) of $MAX_RELOADS this hour)"
    [[ "$MODE" == dry ]] || echo "${LW_NOW:-$(date +%s)}" >> "$RELOADS_F"
    do_or_say modprobe -r iwlmvm iwlwifi
    [[ "$MODE" == dry ]] || $SLEEP 2
    do_or_say modprobe iwlwifi
    [[ "$MODE" == dry ]] || $SLEEP 5
    step_a
  fi
elif (( fails >= 2 )) && (( (fails - 2) % 4 == 0 )); then
  log "STEP A: restarting wpa + reconfiguring $IFACE"
  step_a
fi
exit 1
