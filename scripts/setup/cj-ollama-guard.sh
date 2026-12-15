#!/usr/bin/env bash
# cj-ollama-guard.sh — RESILIENT-1599: install the ollama memory-cap drop-in on CJ.
# Usage: sudo bash scripts/setup/cj-ollama-guard.sh install|check
# (install needs sudo — operator runs it; agents must not.)
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)/ops/systemd/ollama-memory-cap.conf"
DST_DIR="${OLLAMA_DROPIN_DIR:-/etc/systemd/system/ollama.service.d}"
DST="$DST_DIR/memory-cap.conf"
case "${1:-check}" in
  install)
    mkdir -p "$DST_DIR" && install -m 0644 "$SRC" "$DST" || exit 1
    [ -n "${OLLAMA_SKIP_SYSTEMCTL:-}" ] || { systemctl daemon-reload && systemctl restart ollama; }
    echo "installed $DST" ;;
  check)
    cmp -s "$SRC" "$DST" && echo "ok: $DST matches repo" || { echo "DRIFT: $DST missing or differs"; exit 1; } ;;
  *) echo "usage: $0 install|check" >&2; exit 2 ;;
esac
