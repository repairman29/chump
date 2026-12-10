#!/usr/bin/env bash
# install-link-watchdog.sh — RESILIENT-2284: installs scripts/node/link-watchdog.sh
# as a systemd oneshot+timer, but ONLY on a node whose default route is a
# wireless interface. On a wired node this is a silent no-op (exit 0).
#
# Idempotent. Also retires the hand-written stopgap (ASK-089):
# /home/jeff/wifi-watchdog/{wifi-watchdog.service,wifi-watchdog.timer} on
# closetjunky, so the in-repo organ and the old hand install never double-run.
#
# Usage: bash scripts/setup/install-link-watchdog.sh [--force] [--dry-run]
#   --force    install even if the default route looks wired (for testing)
#   --dry-run  print what would be installed/retired; run no sudo/systemctl/mv
#
# Test seam (scripts/ci/test-install-link-watchdog.sh): all external commands
# (ip, systemctl, sudo) are invoked by name via PATH, so a test can prepend a
# stub bin dir to exercise the wireless-gate and --dry-run paths without a
# real systemd or root.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
log(){ printf '[install-link-watchdog] %s\n' "$*"; }

FORCE=0
DRY=0
for arg in "$@"; do
    case "$arg" in
        --force)   FORCE=1 ;;
        --dry-run) DRY=1 ;;
    esac
done

default_iface() {
    ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="dev") print $(i+1)}' | head -1
}
is_wireless_iface() {
    local iface="$1"
    [[ -n "$iface" ]] || return 1
    [[ -n "${CHUMP_LINK_WATCHDOG_FORCE_WIRELESS_IFACE:-}" && "$iface" == "${CHUMP_LINK_WATCHDOG_FORCE_WIRELESS_IFACE}" ]] && return 0
    [[ -d "/sys/class/net/$iface/wireless" ]] && return 0
    [[ -d "/sys/class/net/$iface/phy80211" ]] && return 0
    return 1
}

IFACE="$(default_iface)"
if [[ "$FORCE" != "1" ]] && ! is_wireless_iface "$IFACE"; then
    log "default route iface='$IFACE' is not wireless — nothing to install (this organ is wifi-only)"
    exit 0
fi

if [[ "$(uname)" != "Linux" ]] || ! command -v systemctl >/dev/null 2>&1; then
    log "WARN: no systemd on this host — skipping unit install; run scripts/node/link-watchdog.sh via your own scheduler"
    exit 0
fi

if (( DRY )); then
    log "DRY-RUN: would render + install wifi-link-watchdog.service/.timer for iface=$IFACE"
    log "DRY-RUN: would enable --now wifi-link-watchdog.timer"
    log "DRY-RUN: would disable+retire any wifi-watchdog.timer/.service stopgap units"
    exit 0
fi

mkdir -p "$HOME/.chump/link-watchdog"

for unit in wifi-link-watchdog.service wifi-link-watchdog.timer; do
    sed -e "s#__REPO_ROOT__#${REPO_ROOT}#g" -e "s#__HOME__#${HOME}#g" \
        "$REPO_ROOT/scripts/node/$unit" > "/tmp/$unit.$$"
    sudo mv "/tmp/$unit.$$" "/etc/systemd/system/$unit"
done
sudo systemctl daemon-reload
sudo systemctl enable --now wifi-link-watchdog.timer
log "installed + enabled: wifi-link-watchdog.timer"

# Retire the hand-written stopgap (ASK-089) in the same change, same host.
# Note: the ASK-089 stopgap units are named wifi-watchdog.{service,timer} —
# distinct from this organ's wifi-link-watchdog.{service,timer}.
RETIRED=0
for old in wifi-watchdog.timer wifi-watchdog.service; do
    if systemctl list-unit-files 2>/dev/null | grep -q "^${old}\b"; then
        sudo systemctl disable --now "$old" >/dev/null 2>&1 || true
        RETIRED=1
        log "retired stopgap unit: $old"
    fi
done
[[ "$RETIRED" == "1" ]] && log "ASK-089 stopgap retired — in-repo organ is now authoritative"

log "self-test:"
if systemctl is-active --quiet wifi-link-watchdog.timer 2>/dev/null; then
    log "  ok wifi-link-watchdog.timer active"
else
    log "  WARN wifi-link-watchdog.timer not reporting active"
fi
