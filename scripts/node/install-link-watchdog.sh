#!/usr/bin/env bash
# install-link-watchdog.sh — install the link-watchdog organ ONLY when the default
# route is on a wireless interface (RESILIENT-2284). Run as root. Idempotent.
# Removes/disables the hand-written stopgap wifi-watchdog.timer (ASK-089).
# Env: LW_FORCE=1 install regardless; LW_DRY=1 print decisions only.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dd=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1)
if [[ "${LW_FORCE:-0}" != 1 ]] && { [[ -z "$dd" ]] || [[ ! -d "/sys/class/net/$dd/wireless" ]]; }; then
  echo "[link-watchdog] default route dev='${dd:-none}' is not wireless; skipping"; exit 0
fi
[[ "${LW_DRY:-0}" == 1 ]] && { echo "[link-watchdog] would install (dev=$dd)"; exit 0; }
[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }
bash -n "$HERE/link-watchdog.sh"
install -m 0755 "$HERE/link-watchdog.sh" /usr/local/sbin/link-watchdog.sh
install -m 0644 "$HERE/wifi-link-watchdog.service" "$HERE/wifi-link-watchdog.timer" /etc/systemd/system/
if systemctl list-unit-files wifi-watchdog.timer >/dev/null 2>&1 && [[ -f /etc/systemd/system/wifi-watchdog.timer ]]; then
  systemctl disable --now wifi-watchdog.timer || true
  rm -f /etc/systemd/system/wifi-watchdog.{service,timer} /usr/local/sbin/wifi-watchdog.sh
fi
systemctl daemon-reload
systemctl enable --now wifi-link-watchdog.timer
echo "[link-watchdog] installed; journalctl -t link-watchdog -f"
