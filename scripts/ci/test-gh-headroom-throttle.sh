#!/usr/bin/env bash
# ZERO-WASTE-162: query throttle sleeps only on low headroom / secondary pushback.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_LOCK_DIR="$T"
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/lib/github.sh"
_chump_gh_ambient_path() { echo "$T/ambient.jsonl"; }
fail=0
REM="4500 4500 0"
_chump_gh_rate_remaining() { printf '%s' "$REM"; }
export CHUMP_GH_HEADROOM_TTL_S=0 CHUMP_GH_QUERY_MAX=5
now="$(date +%s)"
# 100 calls already in window
python3 -c "import json,sys;print(json.dumps([$now]*100))" > "$T/.gh-throttle-window.query"
s=$(date +%s); _chump_gh_throttle_wait t query; e=$(date +%s)
if (( e - s > 1 )); then echo "FAIL: slept at 90% remaining"; fail=1; else echo "ok: no sleep at 90%"; fi
REM="500 4500 0"
rm -f "$T/.gh-headroom.cache"
if _chump_gh_should_throttle_queries; then echo "ok: engages at 10%"; else echo "FAIL: no engage at 10%"; fail=1; fi
REM="4500 4500 0"; rm -f "$T/.gh-headroom.cache"
date +%s > "$T/.gh-secondary-seen"
if _chump_gh_should_throttle_queries; then echo "ok: engages after secondary"; else echo "FAIL: secondary"; fail=1; fi
exit $fail
