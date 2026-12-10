#!/usr/bin/env bash
# link-watchdog.sh — RESILIENT-2284: node organ version of the hand-written
# wifi-watchdog stopgap (ASK-089) that lived outside the repo on closetjunky
# (/home/jeff/wifi-watchdog/*). Installed ONLY on nodes whose default route is
# a wireless interface — see scripts/setup/install-link-watchdog.sh.
#
# WHY: closetjunky's Intel 3160 Wi-Fi card stalls under load ("Not associated
# and the time event is over already") and there is no Ethernet cable on
# site. This organ is the generic, in-repo, netplan/networkd AND
# NetworkManager-aware watchdog that replaces the stopgap: restart wpa at 60s
# down (2 ticks @ 30s), reload the driver at 120s down (4 ticks), capped at 3
# driver reloads/hour so a flapping card can't modprobe-loop forever.
#
# NEVER touches tailscale or netplan/*.yaml files — only restarts/reconfigures
# already-configured network services and reloads the wifi kernel module.
#
# Usage:
#   link-watchdog.sh              run one tick (the systemd timer's ExecStart)
#   link-watchdog.sh --check      report health only, no action; exit 0=healthy 1=unhealthy
#   link-watchdog.sh --dry-run    compute the action that WOULD run, print it, take no action
#
# Env (all optional):
#   CHUMP_LINK_WATCHDOG_STATE_DIR   default: $HOME/.chump/link-watchdog
#   CHUMP_LINK_WATCHDOG_WIFI_MODULES  default: "iwlmvm iwlwifi" (space-separated,
#                                     unload order == reverse of this list)
#   CHUMP_LINK_WATCHDOG_RELOAD_CAP    default: 3   (driver reloads per rolling hour)
#   CHUMP_LINK_WATCHDOG_RELOAD_WINDOW_S  default: 3600
#   CHUMP_AMBIENT_LOG                default: <repo>/.chump-locks/ambient.jsonl
#
# Exit codes: 0 always on a normal tick (actions are best-effort); --check
# returns 1 when unhealthy so it can be used as a liveness probe.

set -uo pipefail

REPO_ROOT="${CHUMP_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
STATE_DIR="${CHUMP_LINK_WATCHDOG_STATE_DIR:-$HOME/.chump/link-watchdog}"
STATE_FILE="$STATE_DIR/state"
RELOAD_LOG="$STATE_DIR/reloads.log"
WIFI_MODULES="${CHUMP_LINK_WATCHDOG_WIFI_MODULES:-iwlmvm iwlwifi}"
RELOAD_CAP="${CHUMP_LINK_WATCHDOG_RELOAD_CAP:-3}"
RELOAD_WINDOW_S="${CHUMP_LINK_WATCHDOG_RELOAD_WINDOW_S:-3600}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"

MODE="run"
case "${1:-}" in
    --check)   MODE="check" ;;
    --dry-run) MODE="dry-run" ;;
    "")        MODE="run" ;;
    *)         echo "usage: link-watchdog.sh [--check|--dry-run]" >&2; exit 2 ;;
esac

log() {
    printf '[link-watchdog] %s\n' "$*"
    command -v logger >/dev/null 2>&1 && logger -t wifi-link-watchdog -- "$*" || true
}

emit_ambient() {  # kind, extra_json_fragment (leading comma, no trailing)
    mkdir -p "$(dirname "$AMBIENT_LOG")" 2>/dev/null || true
    printf '{"ts":"%s","kind":"%s"%s}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:-}" >> "$AMBIENT_LOG" 2>/dev/null || true
}

default_iface() {
    ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="dev") print $(i+1)}' | head -1
}

default_gateway() {
    ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="via") print $(i+1)}' | head -1
}

is_wireless_iface() {
    local iface="$1"
    [[ -n "$iface" ]] || return 1
    # Test seam (scripts/ci/test-link-watchdog.sh): /sys/class/net can't be
    # fabricated without root in CI, so a forced iface name short-circuits
    # the real sysfs check for the receipt test only.
    [[ -n "${CHUMP_LINK_WATCHDOG_FORCE_WIRELESS_IFACE:-}" && "$iface" == "${CHUMP_LINK_WATCHDOG_FORCE_WIRELESS_IFACE}" ]] && return 0
    [[ -d "/sys/class/net/$iface/wireless" ]] && return 0
    [[ -d "/sys/class/net/$iface/phy80211" ]] && return 0
    return 1
}

link_up() {  # iface
    ip -o link show dev "$1" 2>/dev/null | grep -q 'LOWER_UP'
}

gateway_reachable() {  # gateway ip
    local gw="$1"
    [[ -n "$gw" ]] || return 1
    ping -c1 -W2 "$gw" >/dev/null 2>&1
}

# Prints "healthy" or "unhealthy" plus a one-line reason to stdout.
check_health() {
    local iface gw
    iface="$(default_iface)"
    if [[ -z "$iface" ]]; then
        echo "unhealthy no-default-route"
        return
    fi
    if is_wireless_iface "$iface"; then
        gw="$(default_gateway)"
        if link_up "$iface" && gateway_reachable "$gw"; then
            echo "healthy wifi iface=$iface"
        else
            echo "unhealthy wifi iface=$iface carrier=$(link_up "$iface" && echo up || echo down)"
        fi
    else
        if link_up "$iface"; then
            echo "healthy wired iface=$iface"
        else
            echo "unhealthy wired iface=$iface"
        fi
    fi
}

# --- state helpers (plain shell-sourceable key=value file) ---
read_state() {
    FAIL_COUNT=0
    if [[ -f "$STATE_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$STATE_FILE"
    fi
}

write_state() {
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    printf 'FAIL_COUNT=%d\n' "$FAIL_COUNT" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
}

reloads_in_window() {
    local now cutoff count=0 t
    now="$(date -u +%s)"
    cutoff=$((now - RELOAD_WINDOW_S))
    [[ -f "$RELOAD_LOG" ]] || { echo 0; return; }
    while read -r t; do
        [[ -n "$t" ]] || continue
        (( t >= cutoff )) && count=$((count + 1))
    done < "$RELOAD_LOG"
    echo "$count"
}

record_reload() {
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    date -u +%s >> "$RELOAD_LOG"
    # trim to the rolling window so the file doesn't grow unbounded
    local now cutoff tmp
    now="$(date -u +%s)"
    cutoff=$((now - RELOAD_WINDOW_S))
    tmp="$RELOAD_LOG.tmp"
    awk -v cutoff="$cutoff" '$1 >= cutoff' "$RELOAD_LOG" > "$tmp" 2>/dev/null && mv "$tmp" "$RELOAD_LOG"
}

# --- escalation actions ---
restart_wpa() {  # iface
    local iface="$1" dry="$2"
    if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        log "action=wpa_restart manager=NetworkManager iface=$iface"
        [[ "$dry" == "1" ]] && return 0
        nmcli device reapply "$iface" >/dev/null 2>&1 || nmcli connection up "$iface" >/dev/null 2>&1 || true
    else
        log "action=wpa_restart manager=netplan-networkd iface=$iface"
        [[ "$dry" == "1" ]] && return 0
        systemctl restart "netplan-wpa-${iface}.service" >/dev/null 2>&1 || true
        if command -v networkctl >/dev/null 2>&1; then
            networkctl reconfigure "$iface" >/dev/null 2>&1 || true
        fi
    fi
}

reload_driver() {  # dry
    local dry="$1" mod
    log "action=driver_reload modules=[$WIFI_MODULES]"
    [[ "$dry" == "1" ]] && return 0
    for mod in $WIFI_MODULES; do
        modprobe -r "$mod" >/dev/null 2>&1 || true
    done
    # reverse order to load
    local loaded=""
    for mod in $WIFI_MODULES; do loaded="$mod $loaded"; done
    for mod in $loaded; do
        modprobe "$mod" >/dev/null 2>&1 || true
    done
}

page_exhausted() {  # iface, downtime_s
    local iface="$1" downtime="$2"
    emit_ambient "link_watchdog_exhausted" ",\"iface\":\"${iface}\",\"downtime_s\":${downtime},\"reload_cap\":${RELOAD_CAP}"
    local lib="$REPO_ROOT/scripts/coord/lib/notify-operator.sh"
    if [[ -f "$lib" ]]; then
        # shellcheck source=../coord/lib/notify-operator.sh
        source "$lib"
        CHUMP_NOTIFY_KIND="link_watchdog_exhausted" notify_operator \
            "link-watchdog: ${iface} down ${downtime}s, reload cap (${RELOAD_CAP}/hr) exhausted — needs eyes" || true
    fi
}

main() {
    local iface health reason dry=0
    [[ "$MODE" == "dry-run" ]] && dry=1

    read_state
    health_line="$(check_health)"
    read -r health reason <<< "$health_line"

    if [[ "$MODE" == "check" ]]; then
        echo "$health_line"
        [[ "$health" == "healthy" ]] && exit 0 || exit 1
    fi

    iface="$(default_iface)"

    if [[ "$health" == "healthy" ]]; then
        if (( FAIL_COUNT > 0 )); then
            local downtime=$(( FAIL_COUNT * 30 ))
            log "recovered iface=$iface after ${downtime}s down"
            emit_ambient "link_watchdog_recovered" ",\"iface\":\"${iface}\",\"downtime_s\":${downtime}"
        fi
        FAIL_COUNT=0
        (( dry == 0 )) && write_state
        exit 0
    fi

    FAIL_COUNT=$((FAIL_COUNT + 1))
    log "unhealthy iface=$iface fail_count=$FAIL_COUNT ($reason)"

    if (( FAIL_COUNT == 2 )); then
        restart_wpa "$iface" "$dry"
    elif (( FAIL_COUNT >= 4 && FAIL_COUNT % 4 == 0 )); then
        local in_window; in_window="$(reloads_in_window)"
        if (( in_window >= RELOAD_CAP )); then
            log "action=driver_reload REFUSED reload_cap=${RELOAD_CAP}/${RELOAD_WINDOW_S}s already used=${in_window}"
            page_exhausted "$iface" $(( FAIL_COUNT * 30 ))
        else
            reload_driver "$dry"
            if (( dry == 0 )); then
                record_reload
            fi
            restart_wpa "$iface" "$dry"
        fi
    fi

    (( dry == 0 )) && write_state
    exit 0
}

main
