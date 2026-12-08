#!/usr/bin/env bash
# install-link-watchdog.sh — RESILIENT-2284. Installs the Wi-Fi link watchdog
# organ ONLY when this node's default route is on a wireless interface. Also
# retires the hand-written stopgap (/home/jeff/wifi-watchdog timer, same unit
# name "wifi-watchdog.timer"). Called by node-install; safe to re-run.
# Flags: --check (report applicability, change nothing), --dry-run.
# Seams: CHUMP_LW_IP, CHUMP_LW_SYSFS, CHUMP_LW_UNIT_DIR, CHUMP_LW_SYSTEMCTL.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
IP="${CHUMP_LW_IP:-ip}"; SYSFS="${CHUMP_LW_SYSFS:-/sys/class/net}"
SYSTEMCTL="${CHUMP_LW_SYSTEMCTL:-systemctl}"; UNIT_DIR="${CHUMP_LW_UNIT_DIR:-/etc/systemd/system}"
MODE="${1:-}"

dev=$("$IP" -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
if [ -z "$dev" ] || { [ ! -d "$SYSFS/$dev/wireless" ] && [ ! -d "$SYSFS/$dev/phy80211" ]; }; then
  echo "link-watchdog: default route dev='${dev:-none}' is not wireless — not installing"; exit 0
fi
echo "link-watchdog: default route on wireless $dev — applicable"
[ "$MODE" = --check ] && exit 0

runit(){ if [ "$MODE" = --dry-run ]; then echo "DRY-RUN: $*"; else "$@"; fi; }
# retire the stopgap (same unit names): disable first, then overwrite below
runit "$SYSTEMCTL" disable --now wifi-watchdog.timer 2>/dev/null || true
for u in wifi-link-watchdog.service wifi-link-watchdog.timer; do
  if [ "$MODE" = --dry-run ]; then echo "DRY-RUN: render $u -> $UNIT_DIR/$u"
  else sed "s#__REPO_ROOT__#$REPO_ROOT#g" "$HERE/$u" > "$UNIT_DIR/$u"; fi
done
for u in wifi-watchdog.service wifi-watchdog.timer; do
  [ -f "$UNIT_DIR/$u" ] && runit rm -f "$UNIT_DIR/$u"
done
runit "$SYSTEMCTL" daemon-reload
runit "$SYSTEMCTL" enable --now wifi-link-watchdog.timer
