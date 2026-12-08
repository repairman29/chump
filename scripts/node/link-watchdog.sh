#!/usr/bin/env bash
# link-watchdog.sh — Wi-Fi-only hub link watchdog node organ (RESILIENT-2284 / ASK-089).
#
# Every 30 s (wifi-link-watchdog.timer):
#   healthy = default route on a wired iface WITH carrier  -> nothing
#          OR default route on the wifi iface WITH carrier AND gateway pings
#   fails>=2 (>=60 s)  STEP A: restart wpa (netplan-wpa-<if>.service + networkctl reconfigure,
#                              or `nmcli device reconnect` on NetworkManager hosts)
#   fails>=4 (>=120 s) STEP B: reload iwlmvm/iwlwifi then STEP A — capped at
#                              LINK_WATCHDOG_MAX_RELOADS (3) per hour; the refused attempt emits
#                              link_watchdog_exhausted (pages once per episode)
#   healthy again      counters reset, link_watchdog_recovered emitted
# Never touches tailscale, netplan files or reboots.
#
# Usage: link-watchdog.sh [--check|--dry-run]   (--check: status, exit 0/1, no change)
# Logs: journalctl -t link-watchdog.  Tunables/test seams: LINK_WATCHDOG_{IFACE,SYSFS,STATE_DIR,
# MAX_RELOADS,SLEEP,NOTIFY,DRIVER_MODS}, CHUMP_AMBIENT_LOG. Binaries resolved via PATH.
set -uo pipefail

TAG=link-watchdog
SYSFS="${LINK_WATCHDOG_SYSFS:-/sys/class/net}"
MAX_RELOADS="${LINK_WATCHDOG_MAX_RELOADS:-3}"
SLP="${LINK_WATCHDOG_SLEEP:-1}"
DRIVER_MODS="${LINK_WATCHDOG_DRIVER_MODS:-iwlmvm iwlwifi}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${CHUMP_REPO_ROOT:-$(cd "$HERE/../.." && pwd)}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO/.chump-locks/ambient.jsonl}"
MODE=run
case "${1:-}" in
  --check) MODE=check ;; --dry-run) MODE=dry ;; "") ;;
  *) echo "usage: $0 [--check|--dry-run]" >&2; exit 2 ;;
esac

STATE_DIR="${LINK_WATCHDOG_STATE_DIR:-/run/link-watchdog}"
mkdir -p "$STATE_DIR" 2>/dev/null || { STATE_DIR="${TMPDIR:-/tmp}/link-watchdog-$(id -u)"; mkdir -p "$STATE_DIR"; }
FAILS_F="$STATE_DIR/fails"; RELOADS_F="$STATE_DIR/reloads"; EXH_F="$STATE_DIR/exhausted"

log() { logger -t "$TAG" -- "$*" 2>/dev/null || true; [[ "$MODE" != run ]] && echo "[$TAG] $*"; return 0; }
emit() { # kind, extra-json-fragment
  [[ "$MODE" == run ]] || return 0
  mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null || true
  printf '{"ts":"%s","kind":"%s","node":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" \
    "$(hostname -s 2>/dev/null || echo unknown)" "${2:-}" >> "$AMBIENT" 2>/dev/null || true
}
fails=$(cat "$FAILS_F" 2>/dev/null || echo 0); [[ "$fails" =~ ^[0-9]+$ ]] || fails=0

is_wireless() { [[ -d "$SYSFS/$1/wireless" || -d "$SYSFS/$1/phy80211" ]]; }
carrier() { [[ "$(cat "$SYSFS/$1/carrier" 2>/dev/null)" == 1 ]]; }
default_dev() { ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'; }
gateway_for() { ip -4 route show default dev "$1" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}'; }
wifi_iface() {
  [[ -n "${LINK_WATCHDOG_IFACE:-}" ]] && { echo "$LINK_WATCHDOG_IFACE"; return; }
  local d; for d in "$SYSFS"/*; do is_wireless "$(basename "$d")" && { basename "$d"; return; }; done
}

IFACE="$(wifi_iface)"
dd="$(default_dev)"
healthy=0; status_line=""
if [[ -n "$dd" ]] && ! is_wireless "$dd" && carrier "$dd"; then
  healthy=1; status_line="wired $dd up, default via wired"
elif [[ -n "$IFACE" && "$dd" == "$IFACE" ]] && carrier "$IFACE"; then
  gw="$(gateway_for "$IFACE")"
  if [[ -n "$gw" ]] && ping -c1 -W2 -I "$IFACE" "$gw" >/dev/null 2>&1; then
    healthy=1; status_line="wifi $IFACE up, gateway $gw answers"
  else status_line="wifi $IFACE carrier up but gateway ${gw:-none} does not answer"; fi
else
  status_line="no usable link: wifi=${IFACE:-none} default_dev=${dd:-none}"
fi

if [[ "$MODE" == check ]]; then
  echo "[$TAG] $status_line (consecutive fails: $fails)"; [[ $healthy == 1 ]]; exit $?
fi

if [[ $healthy == 1 ]]; then
  if (( fails > 0 )); then
    log "recovered after $fails failed checks: $status_line"
    emit link_watchdog_recovered ",\"fails\":$fails,\"down_secs\":$((fails * 30)),\"iface\":\"${IFACE:-}\""
  fi
  if [[ "$MODE" == run ]]; then echo 0 > "$FAILS_F"; rm -f "$EXH_F"; fi
  exit 0
fi

fails=$((fails + 1)); [[ "$MODE" == run ]] && echo "$fails" > "$FAILS_F"
log "unhealthy ($fails consecutive): $status_line"

do_or_say() { if [[ "$MODE" == dry ]]; then log "DRY-RUN would: $*"; else log "running: $*"; "$@" 2>&1 | logger -t "$TAG" 2>/dev/null; fi; return 0; }
reloads_last_hour() {
  local cutoff n=0 t; cutoff=$(( $(date +%s) - 3600 ))
  [[ -f "$RELOADS_F" ]] || { echo 0; return; }
  while read -r t; do [[ "$t" =~ ^[0-9]+$ ]] && (( t >= cutoff )) && n=$((n + 1)); done < "$RELOADS_F"
  echo "$n"
}
step_a() { # restart wpa / re-associate; netplan+networkd aware, NetworkManager aware
  if systemctl is-active --quiet NetworkManager 2>/dev/null; then
    do_or_say nmcli device reconnect "$IFACE"
  else
    do_or_say systemctl restart "netplan-wpa-${IFACE}.service"
    do_or_say networkctl reconfigure "$IFACE"
  fi
}

if (( fails >= 4 )) && (( (fails - 4) % 4 == 0 )); then
  n=$(reloads_last_hour)
  if (( n >= MAX_RELOADS )); then
    log "STEP B refused: $n driver reloads in the last hour (cap $MAX_RELOADS); still down, needs a human"
    if [[ "$MODE" == run && ! -f "$EXH_F" ]]; then
      : > "$EXH_F"
      emit link_watchdog_exhausted ",\"fails\":$fails,\"reloads_last_hour\":$n,\"cap\":$MAX_RELOADS,\"iface\":\"${IFACE:-}\""
      if [[ "${LINK_WATCHDOG_NOTIFY:-1}" == 1 && -f "$REPO/scripts/coord/lib/notify-operator.sh" ]]; then
        # shellcheck disable=SC1091
        ( source "$REPO/scripts/coord/lib/notify-operator.sh"
          CHUMP_NOTIFY_KIND=link_watchdog_exhausted notify_operator \
            "link-watchdog: $(hostname -s) Wi-Fi down ${fails} checks, $n/$MAX_RELOADS driver reloads used this hour — needs a human" ) || true
      fi
    fi
  else
    log "STEP B: reloading $DRIVER_MODS (reload $((n + 1)) of $MAX_RELOADS this hour)"
    [[ "$MODE" == dry ]] || date +%s >> "$RELOADS_F"
    # shellcheck disable=SC2086
    do_or_say modprobe -r $DRIVER_MODS
    sleep "$SLP"
    do_or_say modprobe iwlwifi
    sleep "$SLP"
    step_a
  fi
elif (( fails >= 2 )) && (( (fails - 2) % 4 == 0 )); then
  log "STEP A: restarting wpa + reconfiguring ${IFACE:-?}"
  step_a
fi
exit 1
