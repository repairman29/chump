#!/usr/bin/env bash
# scripts/ops/lib/store-guard.sh — RESILIENT-2282: shared store-collapse guard.
# Source it, then call `store_guard_check` at the top of any organ tick that writes
# the gap store; non-zero means REFUSE WRITES (exit non-zero). Also runnable:
#   bash scripts/ops/lib/store-guard.sh check
# Collapse = live gaps count < 10% of <backups>/last-count (override CHUMP_STORE_COLLAPSE_PCT).
# shellcheck shell=bash
STORE_DB="${CHUMP_STORE_DB:-${CHUMP_STATE_DB:-$HOME/chump/.chump/state.db}}"
BACKUP_DIR="${CHUMP_BACKUP_DIR:-$(dirname "$STORE_DB")/backups}"
_SG_AMBIENT="${CHUMP_AMBIENT_LOG:-${CHUMP_LOCKS_DIR:-$HOME/chump/.chump-locks}/ambient.jsonl}"

store_emit() { # kind, json-fragment
  mkdir -p "$(dirname "$_SG_AMBIENT")" 2>/dev/null || true
  printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:+,$2}" >> "$_SG_AMBIENT" 2>/dev/null || true
}

store_guard_count() { # db -> gaps count on stdout ("" if unreadable)
  local n; n="$(sqlite3 "${1:-$STORE_DB}" 'SELECT COUNT(*) FROM gaps' 2>/dev/null)" || return 1
  [[ "$n" =~ ^[0-9]+$ ]] && printf '%s' "$n"
}

store_guard_check() {
  [[ "${CHUMP_STORE_GUARD:-1}" == "0" ]] && return 0
  local last="" cur pct="${CHUMP_STORE_COLLAPSE_PCT:-10}"
  [[ -f "$BACKUP_DIR/last-count" ]] && last="$(tr -dc '0-9' < "$BACKUP_DIR/last-count")"
  [[ -n "$last" && "$last" -gt 0 ]] || return 0   # no baseline yet: nothing to compare
  cur="$(store_guard_count "$STORE_DB")" || cur=""
  [[ -n "$cur" ]] || cur=0                        # unreadable/ no gaps table == collapsed
  if [[ $((cur * 100)) -lt $((last * pct)) ]]; then
    echo "store-guard: STORE COLLAPSED gaps=$cur last-snapshot=$last (<${pct}%) — refusing writes" >&2
    # scanner-anchor: "kind":"store_collapsed"
    store_emit store_collapsed "\"store\":\"$STORE_DB\",\"gaps\":$cur,\"last_count\":$last"
    store_page "store_collapsed: $STORE_DB has $cur gaps vs $last at last snapshot — organs refusing writes; restore from $BACKUP_DIR (scripts/ops/store-restore-drill.sh)"
    return 1
  fi
  return 0
}

store_page() { # curated Discord page via notify_operator (enqueued, one voice)
  [[ "${CHUMP_BACKUP_NO_PAGE:-0}" == "1" ]] && return 0
  local lib; lib="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../coord/lib" 2>/dev/null && pwd)/notify-operator.sh"
  [[ -f "$lib" ]] || return 0
  # shellcheck source=/dev/null
  ( source "$lib" && notify_operator "$1" ) >/dev/null 2>&1 || true
}

if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == "check" ]]; then store_guard_check; exit $?; fi
