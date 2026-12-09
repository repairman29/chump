#!/usr/bin/env bash
# store-guard.sh — RESILIENT-2282: tick-start guard against a collapsed gap store.
#
# INCIDENT 2026-12-08: the canonical state.db (~15k gaps) was overwritten by a
# 36 KB test fixture and every organ kept running against the stub. This guard
# compares the live gaps count to <state-dir>/backups/last-count (written by
# scripts/ops/store-backup.sh after each good snapshot) and REFUSES when the
# live count has collapsed below 10% of that snapshot.
#
#   store_guard_check <state.db> [<backups-dir>]
#     rc 0  store healthy, or no baseline yet (first run)
#     rc 3  COLLAPSED: emits kind=store_collapsed, pages via notify_operator
#
# Organs call:  store_guard_check "$STATE_DB" || exit $?
# Env: CHUMP_STORE_GUARD_RATIO_PCT (default 10). There is deliberately no
# off-switch knob — remove the call site if you must.
# shellcheck shell=bash

_store_guard_count() {  # <db> -> prints integer
  local db="$1" n
  [[ -f "$db" ]] || return 1
  n="$(sqlite3 "$db" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null)" || return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$n"
}

store_guard_check() {
  local db="$1" bdir="${2:-$(dirname "$1")/backups}"
  local base_file="$bdir/last-count" base live pct="${CHUMP_STORE_GUARD_RATIO_PCT:-10}"
  [[ -f "$base_file" ]] || return 0
  base="$(tr -dc '0-9' <"$base_file")"
  [[ -n "$base" && "$base" -gt 0 ]] || return 0
  live="$(_store_guard_count "$db")" || live=0
  # collapsed iff live*100 < base*pct
  if (( live * 100 < base * pct )); then
    local root ambient msg
    root="${CHUMP_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
    ambient="${CHUMP_AMBIENT_LOG:-$root/.chump-locks/ambient.jsonl}"
    mkdir -p "$(dirname "$ambient")" 2>/dev/null || true
    printf '{"ts":"%s","kind":"store_collapsed","db":"%s","live":%s,"baseline":%s,"ratio_pct":%s}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$db" "$live" "$base" "$pct" >>"$ambient" 2>/dev/null || true
    msg="store_collapsed: $db has $live gaps vs last snapshot $base (<${pct}%) — organs refusing writes (RESILIENT-2282)"
    echo "$msg" >&2
    if [[ -f "$root/scripts/coord/lib/notify-operator.sh" ]]; then
      # shellcheck disable=SC1091
      ( . "$root/scripts/coord/lib/notify-operator.sh"; CHUMP_NOTIFY_KIND=store_collapsed CHUMP_NOTIFY_SEVERITY=halt notify_operator "$msg" ) >/dev/null 2>&1 || true
    fi
    return 3
  fi
  return 0
}
