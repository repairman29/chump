#!/usr/bin/env bash
# ZERO-WASTE-162: gh self-throttle keys on real headroom. bash 3.2 safe.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_AMBIENT_OVERRIDE="$T/ambient.jsonl"
export CHUMP_GH_QUERY_MAX=5
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/lib/github.sh"
fail=0
now() { date +%s; }

# 90% remaining, 100 calls in window -> never sleeps (fresh cache, no gh call)
echo "$(now) 4500 4500" > "$T/.gh-headroom"
s=$(now)
for _ in $(seq 1 100); do _chump_gh_throttle_wait t query; done
e=$(now)
if (( e - s > 2 )) || grep -q gh_self_throttled "$T/ambient.jsonl" 2>/dev/null; then
  echo "FAIL: slept at 90% headroom"; fail=1; else echo "ok: no sleep at 90%"; fi

# 10% remaining -> bucket engages (limit 5; 6th call throttles)
echo "$(now) 500 500" > "$T/.gh-headroom"
rm -f "$T/.gh-throttle-window.query"
for _ in 1 2 3 4 5; do _chump_gh_throttle_wait t query; done
( CHUMP_GH_HEADROOM_TTL_S=3600 timeout 3 bash -c '
  source "'"$ROOT"'/scripts/coord/lib/github.sh"; _chump_gh_throttle_wait t query' ) >/dev/null 2>&1
if grep -q gh_self_throttled "$T/ambient.jsonl" 2>/dev/null; then echo "ok: sleeps at 10%"; else echo "FAIL: no throttle at 10%"; fail=1; fi

# pushback marker engages even at high headroom
echo "$(now) 4500 4500" > "$T/.gh-headroom"; now > "$T/.gh-pushback"
if _chump_gh_under_pressure "$T"; then echo "ok: pushback engages"; else echo "FAIL: pushback ignored"; fail=1; fi
exit $fail
