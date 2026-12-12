#!/usr/bin/env bash
# scripts/node/link-watchdog.sh — RESILIENT-2284: Wi-Fi-only hub link
# watchdog as a node organ.
#
# WHY THIS EXISTS. closetjunky (the sole hub, no Ethernet on site) rides an
# Intel 3160 Wi-Fi card that intermittently stalls ("Not associated and the
# time event is over already") and drops the default route. 2026-12-07/08
# that cost the fleet a 46-minute hub outage plus two shorter drops, with
# nothing watching for it. Jeff asked for a watchdog now and a root-cause
# research track in parallel (ASK-089). A hand-written stopgap
# (/home/jeff/wifi-watchdog/* on closetjunky) covered the gap outside the
# repo; this organ replaces it so the behavior is tracked, tested, and
# installed the same way every other organ is.
#
# ESCALATION LADDER (deliberately ordered, cheapest action first):
#   healthy                -> reset counters, emit link_watchdog_recovered
#                              if a prior outage was in progress
#   fail_count == 2        -> restart the wpa/NetworkManager link (cheap,
#                              non-destructive)
#   fail_count == 4, 8, 12 -> reload the iwlwifi driver stack (disruptive;
#     ...                     capped at CHUMP_LINK_WATCHDOG_RELOAD_CAP_PER_HOUR
#                              (default 3) reloads per trailing hour). A
#                              refused reload (cap already spent) emits
#                              link_watchdog_exhausted and pages the operator
#                              via the curated Discord stream — the only
#                              page path in this script, deliberately rare.
#
# HEALTHY DEFINITION: wired default route with carrier, OR wireless default
# route with carrier + a default-route interface + a successful gateway
# ping. Dropping either half of the OR (wired-healthy or the wireless ping
# check) is a mutant this organ's receipt test kills.
#
# netplan/systemd-networkd AND NetworkManager aware: the wpa-restart step
# picks whichever manager actually owns the interface rather than assuming
# one, so this organ works on both the closetjunky netplan box and any
# NetworkManager-managed node without a second script.
#
# --check   read-only: print health + exit 0 (healthy) / 1 (unhealthy), no
#           state mutation, no action taken.
# --dry-run run the full decision ladder but print (DRY: ...) instead of
#           executing any mutating command, and do not persist state.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"

STATE_DIR="${CHUMP_LINK_WATCHDOG_STATE_DIR:-$HOME/.chump}"
STATE_FILE="${CHUMP_LINK_WATCHDOG_STATE_FILE:-$STATE_DIR/link-watchdog.state}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"

WPA_FAIL_THRESHOLD="${CHUMP_LINK_WATCHDOG_WPA_THRESHOLD:-2}"
DRIVER_FAIL_THRESHOLD="${CHUMP_LINK_WATCHDOG_DRIVER_THRESHOLD:-4}"
RELOAD_CAP_PER_HOUR="${CHUMP_LINK_WATCHDOG_RELOAD_CAP_PER_HOUR:-3}"
GATEWAY_PING_TIMEOUT_S="${CHUMP_LINK_WATCHDOG_PING_TIMEOUT_S:-2}"
NOTIFY_LIB="${CHUMP_LINK_WATCHDOG_NOTIFY_LIB:-$REPO_ROOT/scripts/coord/lib/notify-operator.sh}"

MODE="run"
case "${1:-}" in
  --check) MODE="check" ;;
  --dry-run) MODE="dry-run" ;;
  "") : ;;
  *) echo "usage: link-watchdog.sh [--check|--dry-run]" >&2; exit 2 ;;
esac

now_s() { date -u +%s; }
now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

emit_ambient() {
  local kind="$1" fields="$2"
  mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null || return 0
  printf '{"ts":"%s","kind":"%s",%s}\n' "$(now_iso)" "$kind" "$fields" >> "$AMBIENT" 2>/dev/null || true
}

# default_iface — the interface the default route is on, or "" if none.
default_iface() {
  ip route show default 2>/dev/null | awk '/^default/{for(i=1;i<=NF;i++) if ($i=="dev") print $(i+1)}' | head -1
}

iface_is_wireless() {
  local iface="$1"
  [ -n "$iface" ] && [ -d "/sys/class/net/$iface/wireless" ]
}

iface_has_carrier() {
  local iface="$1" carrier
  [ -n "$iface" ] || return 1
  carrier="$(cat "/sys/class/net/$iface/carrier" 2>/dev/null || echo 0)"
  [ "$carrier" = "1" ]
}

default_gateway() {
  ip route show default 2>/dev/null | awk '/^default/{for(i=1;i<=NF;i++) if ($i=="via") print $(i+1)}' | head -1
}

# is_healthy — wired default route with carrier, OR wireless default route
# with carrier AND a successful gateway ping. Dropping either disjunct is a
# mutant the receipt test kills.
is_healthy() {
  local iface gw
  iface="$(default_iface)"
  [ -n "$iface" ] || return 1
  if ! iface_is_wireless "$iface"; then
    iface_has_carrier "$iface"
    return $?
  fi
  iface_has_carrier "$iface" || return 1
  gw="$(default_gateway)"
  [ -n "$gw" ] || return 1
  ping -c1 -W "$GATEWAY_PING_TIMEOUT_S" "$gw" >/dev/null 2>&1
}

# manager_for_iface — "networkmanager" | "networkd" | "unknown"
manager_for_iface() {
  local iface="$1"
  if command -v nmcli >/dev/null 2>&1 && nmcli -t -f DEVICE,STATE device status 2>/dev/null | grep -q "^$iface:"; then
    echo networkmanager; return 0
  fi
  if command -v networkctl >/dev/null 2>&1 && networkctl status "$iface" >/dev/null 2>&1; then
    echo networkd; return 0
  fi
  echo unknown
}

run_or_dry() {
  if [ "$MODE" = "dry-run" ]; then
    echo "DRY: $*"
  else
    "$@"
  fi
}

# restart_link <iface> — the cheap rung: reassociate without touching the
# driver. netplan-wpa-<iface>.service is the systemd-networkd/netplan unit
# name convention; NetworkManager gets a device reconnect instead.
restart_link() {
  local iface="$1" mgr
  mgr="$(manager_for_iface "$iface")"
  case "$mgr" in
    networkmanager)
      run_or_dry nmcli device reconnect "$iface"
      ;;
    *)
      run_or_dry systemctl restart "netplan-wpa-$iface.service"
      run_or_dry networkctl reconfigure "$iface" 2>/dev/null || true
      ;;
  esac
}

# reload_driver <iface> — the disruptive rung: unload+reload the iwlwifi
# stack, then re-run restart_link so the interface comes back associated.
reload_driver() {
  local iface="$1"
  run_or_dry modprobe -r iwlmvm iwlwifi
  run_or_dry modprobe iwlwifi
  restart_link "$iface"
}

# ── state: fail_count, down_since (epoch, "" if currently healthy), and a
# newline-separated list of epoch seconds for recent driver reloads (for the
# per-hour cap). Format kept flat/grep-able on purpose — no jq dependency on
# a node this small.
read_state() {
  FAIL_COUNT=0; DOWN_SINCE=""; RELOAD_TIMESTAMPS=""
  [ -f "$STATE_FILE" ] || return 0
  # shellcheck disable=SC1090
  . "$STATE_FILE" 2>/dev/null || true
}

write_state() {
  [ "$MODE" = "dry-run" ] && return 0
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  {
    printf 'FAIL_COUNT=%s\n' "$FAIL_COUNT"
    printf 'DOWN_SINCE=%s\n' "$DOWN_SINCE"
    printf 'RELOAD_TIMESTAMPS=%q\n' "$RELOAD_TIMESTAMPS"
  } > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
}

# reload_cap_allows — true if fewer than RELOAD_CAP_PER_HOUR reload
# timestamps fall within the trailing 3600s. Also prunes stale timestamps
# into RELOAD_TIMESTAMPS_PRUNED for the caller to persist.
reload_cap_allows() {
  local cutoff now=$1 ts count=0
  RELOAD_TIMESTAMPS_PRUNED=""
  for ts in $RELOAD_TIMESTAMPS; do
    if [ $((now - ts)) -lt 3600 ]; then
      count=$((count + 1))
      RELOAD_TIMESTAMPS_PRUNED="$RELOAD_TIMESTAMPS_PRUNED $ts"
    fi
  done
  RELOAD_TIMESTAMPS_PRUNED="${RELOAD_TIMESTAMPS_PRUNED# }"
  [ "$count" -lt "$RELOAD_CAP_PER_HOUR" ]
}

page_operator_exhausted() {
  local iface="$1" down_s="$2"
  if [ -f "$NOTIFY_LIB" ]; then
    # shellcheck disable=SC1090
    . "$NOTIFY_LIB" 2>/dev/null || true
    if declare -F notify_operator >/dev/null 2>&1; then
      notify_operator "link-watchdog: $iface has been down ${down_s}s and the driver-reload cap (${RELOAD_CAP_PER_HOUR}/hr) is exhausted — manual intervention needed (RESILIENT-2284/ASK-089)" || true
    fi
  fi
}

# main — return code (NOT exit) so scripts/ci/test-link-watchdog.sh can call
# this repeatedly from one sourced shell; the top-level guard below is the
# only place that turns a nonzero return into a process exit.
main() {
  if is_healthy; then
    if [ "$MODE" = "check" ]; then echo "healthy"; return 0; fi
    read_state
    if [ -n "${DOWN_SINCE:-}" ]; then
      local down_s=$(( $(now_s) - DOWN_SINCE ))
      emit_ambient "link_watchdog_recovered" "\"down_s\":$down_s,\"fail_count\":$FAIL_COUNT"
    fi
    FAIL_COUNT=0; DOWN_SINCE=""
    write_state
    return 0
  fi

  if [ "$MODE" = "check" ]; then echo "unhealthy"; return 1; fi

  local iface; iface="$(default_iface)"
  read_state
  FAIL_COUNT=$((FAIL_COUNT + 1))
  [ -n "${DOWN_SINCE:-}" ] || DOWN_SINCE="$(now_s)"

  if [ "$FAIL_COUNT" -ge "$DRIVER_FAIL_THRESHOLD" ] && [ $(( (FAIL_COUNT - DRIVER_FAIL_THRESHOLD) % WPA_FAIL_THRESHOLD )) -eq 0 ]; then
    local now; now="$(now_s)"
    if reload_cap_allows "$now"; then
      reload_driver "$iface"
      RELOAD_TIMESTAMPS="$RELOAD_TIMESTAMPS_PRUNED $now"
      RELOAD_TIMESTAMPS="${RELOAD_TIMESTAMPS# }"
      emit_ambient "link_watchdog_driver_reload" "\"iface\":\"$iface\",\"fail_count\":$FAIL_COUNT"
    else
      RELOAD_TIMESTAMPS="$RELOAD_TIMESTAMPS_PRUNED"
      local down_s=$(( now - DOWN_SINCE ))
      emit_ambient "link_watchdog_exhausted" "\"iface\":\"$iface\",\"fail_count\":$FAIL_COUNT,\"down_s\":$down_s,\"reload_cap_per_hour\":$RELOAD_CAP_PER_HOUR"
      page_operator_exhausted "$iface" "$down_s"
    fi
  elif [ "$FAIL_COUNT" -eq "$WPA_FAIL_THRESHOLD" ]; then
    restart_link "$iface"
  fi

  write_state
  return 0
}

# Guard the auto-run so scripts/ci/test-link-watchdog.sh can `source` this
# file to exercise its internal functions (is_healthy, reload_cap_allows,
# the escalation ladder in main()) without immediately executing main().
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main
  exit $?
fi
