#!/usr/bin/env bash
# scripts/node/link-watchdog.sh — RESILIENT-2284
#
# Wi-Fi-only hub link watchdog, promoted from the hand-written stopgap that
# lived outside the repo at /home/jeff/wifi-watchdog/ on closetjunky
# (ASK-089). closetjunky has no Ethernet on site and rides an Intel 3160
# card that occasionally stalls ("Not associated and the time event is
# over already") — this organ notices the stall and works an escalation
# ladder to bring the link back without a human SSH-ing in.
#
# Healthy =
#   wired  : carrier up + a default route on that interface, OR
#   wifi   : carrier up + a default route on that interface + the gateway
#            answers a ping (carrier can be up while association is dead,
#            so wifi needs the extra proof wired doesn't).
#
# Escalation ladder (consecutive-failure count, each tick is one failed
# health check):
#   fails >= 2  -> restart the wpa/network-manager connection for the
#                  wireless interface (netplan-wpa-<iface> + `networkctl
#                  reconfigure`, or `nmcli device reapply` under
#                  NetworkManager)
#   fails >= 4  -> reload the iwlwifi driver stack (modprobe -r
#                  iwlmvm iwlwifi; modprobe iwlwifi) then redo the wpa
#                  restart above. Capped at 3 reloads per rolling hour —
#                  a 4th attempt within the window is refused and logged,
#                  and emits link_watchdog_exhausted (pages the operator).
#   recovery    -> resets the consecutive-failure counter and, if a
#                  reload had been attempted since the last healthy tick,
#                  emits link_watchdog_recovered.
#
# This organ NEVER edits netplan/NetworkManager/wpa config files and NEVER
# touches tailscale — it only restarts/reconfigures existing services and
# reloads the kernel driver module.
#
# AC4: every tick also checks for (and disables) a surviving hand-written
# /home/jeff/wifi-watchdog/{wifi-watchdog.service,.timer} stopgap unit so the
# two watchdogs never race the same link — see retire_legacy_stopgap below.
#
# Usage:
#   link-watchdog.sh              # one tick: check, escalate if needed, act
#   link-watchdog.sh --check      # report health only, never act
#   link-watchdog.sh --dry-run    # run the full ladder, log actions, act on nothing
#
# Env (all overridable for the receipt test, scripts/ci/test-link-watchdog.sh):
#   IP_BIN, PING_BIN, SYSTEMCTL_BIN, NMCLI_BIN, MODPROBE_BIN, NETWORKCTL_BIN
#   NET_SYSFS_DIR          default /sys/class/net
#   STATE_FILE             default $HOME/.chump/link-watchdog.state
#   RELOAD_LOG_FILE        default $HOME/.chump/link-watchdog.reloads
#   REBOOT_LOG_FILE        default $HOME/.chump/link-watchdog.reboots
#   AMBIENT_FILE           default $REPO_ROOT/.chump-locks/ambient.jsonl
#   WPA_RESTART_THRESHOLD  default 2
#   DRIVER_RELOAD_THRESHOLD default 4
#   MAX_RELOADS_PER_HOUR   default 3
#   DEADMAN_REBOOT_ENABLED default 1 (wireless-only last-resort reboot once reloads are spent)
#   DEADMAN_REBOOT_THRESHOLD default 30
#   DEADMAN_REBOOT_WINDOW_S default 21600 (6h rolling window)
#   MAX_REBOOTS_PER_WINDOW default 1
#   PING_TIMEOUT_S         default 2
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

IP_BIN="${IP_BIN:-ip}"
PING_BIN="${PING_BIN:-ping}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-systemctl}"
NMCLI_BIN="${NMCLI_BIN:-nmcli}"
MODPROBE_BIN="${MODPROBE_BIN:-modprobe}"
NETWORKCTL_BIN="${NETWORKCTL_BIN:-networkctl}"
NET_SYSFS_DIR="${NET_SYSFS_DIR:-/sys/class/net}"
STATE_FILE="${STATE_FILE:-$HOME/.chump/link-watchdog.state}"
RELOAD_LOG_FILE="${RELOAD_LOG_FILE:-$HOME/.chump/link-watchdog.reloads}"
REBOOT_LOG_FILE="${REBOOT_LOG_FILE:-$HOME/.chump/link-watchdog.reboots}"
AMBIENT_FILE="${AMBIENT_FILE:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
WPA_RESTART_THRESHOLD="${WPA_RESTART_THRESHOLD:-2}"
DRIVER_RELOAD_THRESHOLD="${DRIVER_RELOAD_THRESHOLD:-4}"
MAX_RELOADS_PER_HOUR="${MAX_RELOADS_PER_HOUR:-3}"
DEADMAN_REBOOT_ENABLED="${DEADMAN_REBOOT_ENABLED:-1}"
DEADMAN_REBOOT_THRESHOLD="${DEADMAN_REBOOT_THRESHOLD:-30}"
DEADMAN_REBOOT_WINDOW_S="${DEADMAN_REBOOT_WINDOW_S:-21600}"
MAX_REBOOTS_PER_WINDOW="${MAX_REBOOTS_PER_WINDOW:-1}"
PING_TIMEOUT_S="${PING_TIMEOUT_S:-2}"

MODE="run"
case "${1:-}" in
  --check) MODE="check";;
  --dry-run) MODE="dry-run";;
  "") MODE="run";;
  *) echo "usage: $0 [--check|--dry-run]" >&2; exit 2;;
esac

ts() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
log() { printf '[link-watchdog %s] %s\n' "$(ts)" "$*"; }

emit_ambient() {
  local kind="$1" body="$2"
  mkdir -p "$(dirname "$AMBIENT_FILE")" 2>/dev/null || return 0
  printf '{"ts":"%s","session":"link-watchdog","event":"ALERT","kind":"%s","body":"%s"}\n' \
    "$(ts)" "$kind" "$body" >> "$AMBIENT_FILE"
}

# ── discovery ────────────────────────────────────────────────────────────
default_iface() {
  "$IP_BIN" route show default 2>/dev/null \
    | awk '{for(i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}'
}

default_gateway() {
  "$IP_BIN" route show default 2>/dev/null \
    | awk '{for(i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}'
}

is_wireless_iface() {
  local iface="$1"
  [[ -e "$NET_SYSFS_DIR/$iface/phy80211" || -e "$NET_SYSFS_DIR/$iface/wireless" ]]
}

carrier_up() {
  local iface="$1"
  [[ "$(cat "$NET_SYSFS_DIR/$iface/carrier" 2>/dev/null)" == "1" ]]
}

# Return 0 (true) if any OTHER physical (non-virtual, device-backed) non-wireless
# NIC currently has carrier=1, so a dual-homed host with a live wired NIC is
# never rebooted because its wireless default route stalled.
has_healthy_physical_wired_iface() {
  local skip_iface="$1" entry cand
  for entry in "$NET_SYSFS_DIR"/*; do
    [[ -e "$entry" ]] || continue
    cand="$(basename "$entry")"
    [[ "$cand" == "lo" || "$cand" == "$skip_iface" ]] && continue
    [[ -e "$entry/device" ]] || continue
    is_wireless_iface "$cand" && continue
    carrier_up "$cand" && return 0
  done
  return 1
}

# is_healthy <reason-var-name> <iface-var-name> <wireless-var-name>
#
# Local vars are prefixed _ih_ so printf -v writing into the CALLER's
# same-named locals (reason/iface/wireless) never collides with these —
# bash's dynamic scoping means an unprefixed `local iface` here would shadow
# the caller's nameref target and silently discard every value written to it.
is_healthy() {
  local reason_var="$1" iface_var="$2" wireless_var="$3"
  local _ih_iface _ih_gw
  _ih_iface="$(default_iface)"
  if [[ -z "$_ih_iface" ]]; then
    printf -v "$reason_var" 'no_default_route'; return 1
  fi
  printf -v "$iface_var" '%s' "$_ih_iface"
  if ! carrier_up "$_ih_iface"; then
    printf -v "$reason_var" 'no_carrier'; return 1
  fi
  if is_wireless_iface "$_ih_iface"; then
    printf -v "$wireless_var" '1'
    _ih_gw="$(default_gateway)"
    if [[ -z "$_ih_gw" ]]; then
      printf -v "$reason_var" 'no_gateway'; return 1
    fi
    if ! "$PING_BIN" -c1 -W"$PING_TIMEOUT_S" "$_ih_gw" >/dev/null 2>&1; then
      printf -v "$reason_var" 'no_gateway_ping'; return 1
    fi
  else
    printf -v "$wireless_var" '0'
  fi
  return 0
}

# ── state ────────────────────────────────────────────────────────────────
read_fail_count() {
  [[ -f "$STATE_FILE" ]] || { echo 0; return; }
  grep -o 'fail_count=[0-9]*' "$STATE_FILE" 2>/dev/null | head -1 | cut -d= -f2 || echo 0
}

write_fail_count() {
  mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || true
  printf 'fail_count=%s\n' "$1" > "$STATE_FILE"
}

read_escalated() {
  [[ -f "$STATE_FILE" ]] || { echo 0; return; }
  grep -q 'escalated=1' "$STATE_FILE" 2>/dev/null && echo 1 || echo 0
}

mark_escalated() {
  local fc; fc="$(read_fail_count)"
  mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || true
  printf 'fail_count=%s\nescalated=1\n' "$fc" > "$STATE_FILE"
}

# reloads_in_last_hour: prunes RELOAD_LOG_FILE to the last 3600s and echoes count
reloads_in_last_hour() {
  local now cutoff count=0 line
  now="$(date -u +%s)"
  cutoff=$((now - 3600))
  [[ -f "$RELOAD_LOG_FILE" ]] || { echo 0; return; }
  local keep=()
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if [[ "$line" -ge "$cutoff" ]]; then
      keep+=("$line")
    fi
  done < "$RELOAD_LOG_FILE"
  count="${#keep[@]}"
  if [[ "$MODE" != "dry-run" ]]; then
    mkdir -p "$(dirname "$RELOAD_LOG_FILE")" 2>/dev/null || true
    printf '%s\n' "${keep[@]}" > "$RELOAD_LOG_FILE" 2>/dev/null || true
  fi
  echo "$count"
}

record_reload() {
  mkdir -p "$(dirname "$RELOAD_LOG_FILE")" 2>/dev/null || true
  date -u +%s >> "$RELOAD_LOG_FILE"
}

# reboots_in_window: prunes REBOOT_LOG_FILE to DEADMAN_REBOOT_WINDOW_S and echoes numeric count,
# or returns non-zero ("ERROR") on unreadable/corrupt state so the cap ALWAYS fails closed.
reboots_in_window() {
  local now cutoff line
  now="$(date -u +%s)"
  [[ "$now" =~ ^[0-9]+$ && "$DEADMAN_REBOOT_WINDOW_S" =~ ^[0-9]+$ ]] || { echo "ERR"; return 1; }
  cutoff=$((now - DEADMAN_REBOOT_WINDOW_S))
  [[ -f "$REBOOT_LOG_FILE" ]] || { echo 0; return 0; }
  [[ -r "$REBOOT_LOG_FILE" ]] || { echo "ERR"; return 1; }
  local keep=()
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if [[ ! "$line" =~ ^[0-9]+$ ]]; then
      echo "ERR"
      return 1
    fi
    if [[ "$line" -ge "$cutoff" ]]; then
      keep+=("$line")
    fi
  done < "$REBOOT_LOG_FILE"
  if [[ "$MODE" != "dry-run" ]]; then
    mkdir -p "$(dirname "$REBOOT_LOG_FILE")" 2>/dev/null || { echo "ERR"; return 1; }
    if [[ "${#keep[@]}" -gt 0 ]]; then
      printf '%s\n' "${keep[@]}" > "$REBOOT_LOG_FILE" 2>/dev/null || { echo "ERR"; return 1; }
    else
      : > "$REBOOT_LOG_FILE" 2>/dev/null || { echo "ERR"; return 1; }
    fi
  fi
  echo "${#keep[@]}"
  return 0
}

# Persist + sync reboot timestamp and verify read-back before permitting systemctl reboot.
record_reboot_verified() {
  local stamp
  stamp="$(date -u +%s)"
  [[ "$stamp" =~ ^[0-9]+$ ]] || return 1
  mkdir -p "$(dirname "$REBOOT_LOG_FILE")" 2>/dev/null || return 1
  printf '%s\n' "$stamp" >> "$REBOOT_LOG_FILE" 2>/dev/null || return 1
  sync "$REBOOT_LOG_FILE" 2>/dev/null || sync 2>/dev/null || true
  grep -qx "$stamp" "$REBOOT_LOG_FILE" 2>/dev/null
}

# ── actions ──────────────────────────────────────────────────────────────
restart_wpa() {
  local iface="$1"
  if [[ "$MODE" == "dry-run" ]]; then
    log "DRY-RUN: would restart wpa/connection for $iface"
    return 0
  fi
  log "restarting wpa/connection for $iface"
  if "$SYSTEMCTL_BIN" is-active --quiet NetworkManager 2>/dev/null; then
    "$NMCLI_BIN" device reapply "$iface" >/dev/null 2>&1 \
      || "$NMCLI_BIN" device disconnect "$iface" >/dev/null 2>&1
    "$NMCLI_BIN" device connect "$iface" >/dev/null 2>&1 || true
  else
    "$SYSTEMCTL_BIN" restart "netplan-wpa-${iface}.service" >/dev/null 2>&1 || true
    "$NETWORKCTL_BIN" reconfigure "$iface" >/dev/null 2>&1 || true
  fi
}

reload_driver() {
  if [[ "$MODE" == "dry-run" ]]; then
    log "DRY-RUN: would reload iwlwifi driver stack"
    return 0
  fi
  log "reloading iwlwifi driver stack"
  "$MODPROBE_BIN" -r iwlmvm iwlwifi >/dev/null 2>&1 || true
  "$MODPROBE_BIN" iwlwifi >/dev/null 2>&1 || true
}

# ── legacy stopgap retirement (AC4) ─────────────────────────────────────────
# The hand-written /home/jeff/wifi-watchdog/{wifi-watchdog.service,.timer}
# stopgap (ASK-089) predates this organ. Once this organ is live on a node,
# a surviving legacy unit would double-act on the same link (two watchdogs
# racing restart_wpa) — so every tick checks for it and disables+stops it.
# Cheap and idempotent: `systemctl list-unit-files` on an already-retired (or
# never-present) unit just returns no match, so this is a no-op every tick
# after the first.
LEGACY_STOPGAP_UNITS=(wifi-watchdog.service wifi-watchdog.timer)

retire_legacy_stopgap() {
  [[ "$MODE" == "check" ]] && return 0
  local u
  for u in "${LEGACY_STOPGAP_UNITS[@]}"; do
    "$SYSTEMCTL_BIN" list-unit-files "$u" 2>/dev/null | grep -q "^$u" || continue
    if [[ "$MODE" == "dry-run" ]]; then
      log "DRY-RUN: would retire legacy stopgap unit $u (ASK-089, promoted into this organ)"
    else
      log "retiring legacy stopgap unit $u (ASK-089, promoted into this organ)"
      "$SYSTEMCTL_BIN" disable --now "$u" >/dev/null 2>&1 || true
    fi
  done
}

# ── main ─────────────────────────────────────────────────────────────────
main() {
  retire_legacy_stopgap

  local reason="" iface="" wireless="0"
  if is_healthy reason iface wireless; then
    local fc escalated
    fc="$(read_fail_count)"
    escalated="$(read_escalated)"
    if [[ "$fc" -gt 0 || "$escalated" == "1" ]]; then
      log "recovered (iface=${iface:-?}, previous fail_count=$fc)"
      if [[ "$MODE" != "dry-run" ]]; then
        write_fail_count 0
        if [[ "$escalated" == "1" ]]; then
          emit_ambient "link_watchdog_recovered" "iface=${iface:-?} previous_fail_count=$fc"
        fi
      fi
    fi
    [[ "$MODE" == "check" ]] && { echo "HEALTHY iface=${iface:-?}"; }
    return 0
  fi

  [[ "$MODE" == "check" ]] && { echo "UNHEALTHY reason=$reason iface=${iface:-?}"; return 1; }

  local fc; fc=$(( $(read_fail_count) + 1 ))
  [[ "$MODE" != "dry-run" ]] && write_fail_count "$fc"
  log "unhealthy (reason=$reason, iface=${iface:-?}, fail_count=$fc)"

  if [[ -z "$iface" ]]; then
    log "no default-route interface known — nothing to restart"
    return 1
  fi

  # Edge-triggered: check the heaviest action first so a single tick never
  # fires BOTH the wpa restart and the driver reload.
  if [[ "$fc" -ge "$DRIVER_RELOAD_THRESHOLD" ]]; then
    local count; count="$(reloads_in_last_hour)"
    if [[ "$count" -ge "$MAX_RELOADS_PER_HOUR" ]]; then
      if [[ "$DEADMAN_REBOOT_ENABLED" == "1" && "$wireless" == "1" && "$fc" -ge "$DEADMAN_REBOOT_THRESHOLD" ]]; then
        if has_healthy_physical_wired_iface "$iface"; then
          log "REFUSED deadman reboot: another physical wired interface has active carrier"
        else
          local rcount; rcount="$(reboots_in_window)" || rcount="ERR"
          if [[ ! "$rcount" =~ ^[0-9]+$ || ! "$MAX_REBOOTS_PER_WINDOW" =~ ^[0-9]+$ ]]; then
            log "REFUSED deadman reboot (fail-closed): invalid/corrupt reboot log state ($REBOOT_LOG_FILE)"
          elif [[ "$rcount" -lt "$MAX_REBOOTS_PER_WINDOW" ]]; then
            if [[ "$MODE" == "dry-run" ]]; then
              log "DRY-RUN: would trigger deadman reboot (iface=$iface, fail_count=$fc, reloads=$count)"
              return 1
            elif record_reboot_verified; then
              # Reset fail_count before reboot so post-boot starts a clean ladder instead of immediately re-triggering.
              write_fail_count 0
              sync "$STATE_FILE" 2>/dev/null || true
              log "DEADMAN REBOOT: wireless link down for $fc ticks after $count/$MAX_RELOADS_PER_HOUR driver reloads; rebooting"
              emit_ambient "link_watchdog_deadman_reboot" "iface=$iface fail_count=$fc reloads_this_hour=$count reboots_in_window=$((rcount + 1)) window_s=$DEADMAN_REBOOT_WINDOW_S"
              if declare -f notify_operator >/dev/null 2>&1; then
                if command -v timeout >/dev/null 2>&1; then
                  timeout 5 bash -c 'notify_operator "$1"' _ "link-watchdog deadman reboot triggered on $(hostname 2>/dev/null || echo this node): iface=$iface fail_count=$fc" 2>/dev/null || true
                else
                  notify_operator "link-watchdog deadman reboot triggered on $(hostname 2>/dev/null || echo this node): iface=$iface fail_count=$fc" || true
                fi
              fi
              if ! "$SYSTEMCTL_BIN" reboot >/dev/null 2>&1; then
                log "ERROR: systemctl reboot command failed"
              fi
              return 1
            else
              log "REFUSED deadman reboot (fail-closed): could not persist/verify $REBOOT_LOG_FILE"
            fi
          else
            log "REFUSED deadman reboot: $rcount reboot(s) already in last ${DEADMAN_REBOOT_WINDOW_S}s (cap=$MAX_REBOOTS_PER_WINDOW)"
          fi
        fi
      fi
      log "REFUSED: $count reload(s) already this hour (cap=$MAX_RELOADS_PER_HOUR) — exhausted"
      if [[ "$MODE" != "dry-run" ]]; then
        mark_escalated
        emit_ambient "link_watchdog_exhausted" "iface=$iface fail_count=$fc reloads_this_hour=$count cap=$MAX_RELOADS_PER_HOUR"
        if declare -f notify_operator >/dev/null 2>&1; then
          notify_operator "link-watchdog exhausted on $(hostname 2>/dev/null || echo this node): iface=$iface fail_count=$fc, $count/$MAX_RELOADS_PER_HOUR reloads already used this hour" || true
        fi
      fi
      return 1
    fi
    [[ "$MODE" != "dry-run" ]] && mark_escalated
    reload_driver
    [[ "$MODE" != "dry-run" ]] && record_reload
    restart_wpa "$iface"
  elif [[ "$fc" -ge "$WPA_RESTART_THRESHOLD" ]]; then
    restart_wpa "$iface"
  fi
  return 1
}

# NOTIFY_OPERATOR_LIB lets the receipt test stub notify_operator without
# pulling in real Discord credentials.
NOTIFY_OPERATOR_LIB="${NOTIFY_OPERATOR_LIB:-$REPO_ROOT/scripts/coord/lib/notify-operator.sh}"
if [[ -f "$NOTIFY_OPERATOR_LIB" ]]; then
  # shellcheck source=/dev/null
  source "$NOTIFY_OPERATOR_LIB" 2>/dev/null || true
fi

main
rc=$?
# A --check caller wants the health status in the exit code. A timer-driven
# tick (run/dry-run) should never mark the systemd unit "failed" just
# because the link was down THIS tick — that's the organ doing its job,
# not the organ breaking.
[[ "$MODE" == "check" ]] && exit "$rc"
exit 0
