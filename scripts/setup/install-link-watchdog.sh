#!/usr/bin/env bash
# install-link-watchdog.sh — RESILIENT-2284: install the Wi-Fi link watchdog organ, ONLY when the
# node's default route is on a wireless interface. Retires the hand-written ASK-089 stopgap
# (wifi-watchdog.timer). Called by chump-node-install.sh. Idempotent; needs root (sudo) on Linux.
# --force installs regardless of route; --dry-run prints. Test seams: LINK_WATCHDOG_SYSFS, UNIT_DIR.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${CHUMP_REPO_ROOT:-$(cd "$HERE/../.." && pwd)}"
SYSFS="${LINK_WATCHDOG_SYSFS:-/sys/class/net}"
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"
FORCE=0; DRY=0
for a in "$@"; do case "$a" in --force) FORCE=1;; --dry-run) DRY=1;; esac; done
say(){ printf '  [link-watchdog] %s\n' "$*"; }
run(){ if [ "$DRY" = 1 ]; then say "DRY: $*"; else "$@"; fi; }

[ "$(uname -s)" = Linux ] || { say "not Linux — skip"; exit 0; }
dd="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
if [ "$FORCE" != 1 ]; then
  if [ -z "$dd" ] || { [ ! -d "$SYSFS/$dd/wireless" ] && [ ! -d "$SYSFS/$dd/phy80211" ]; }; then
    say "default route dev '${dd:-none}' is not wireless — organ not needed, skip"; exit 0
  fi
fi
command -v systemctl >/dev/null 2>&1 || { say "no systemd — skip"; exit 0; }
SUDO=""; [ "$(id -u)" = 0 ] || SUDO="sudo"
for u in wifi-link-watchdog.service wifi-link-watchdog.timer; do
  if [ "$DRY" = 1 ]; then say "DRY: render $u -> $UNIT_DIR/$u"
  else sed "s#@REPO@#$REPO#g" "$REPO/scripts/node/$u" | $SUDO tee "$UNIT_DIR/$u" >/dev/null; fi
done
# Retire the hand-written stopgap (ASK-089) in the same change.
if systemctl list-unit-files wifi-watchdog.timer 2>/dev/null | grep -q wifi-watchdog; then
  say "retiring stopgap wifi-watchdog.timer"
  run $SUDO systemctl disable --now wifi-watchdog.timer
fi
run $SUDO systemctl daemon-reload
run $SUDO systemctl enable --now wifi-link-watchdog.timer
say "installed (default route on ${dd:-forced})"
