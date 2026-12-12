#!/usr/bin/env bash
# INFRA-8108 AC4: scoreboard-dark-watcher alarms iff main advances without gap_shipped.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git -C "$T" init -q; git -C "$T" config user.email a@b; git -C "$T" config user.name t
for i in 1 2 3; do git -C "$T" commit -q --allow-empty -m "c$i"; done
export CHUMP_SCOREBOARD_DARK_REF=HEAD CHUMP_AMBIENT_PATH="$T/amb.jsonl"
W="$ROOT/scripts/coord/scoreboard-dark-watcher.sh"
run() { # run watcher against temp repo
  mkdir -p "$T/scripts/coord"; cp "$W" "$T/scripts/coord/"; mkdir -p "$T/scripts"
  bash "$T/scripts/coord/scoreboard-dark-watcher.sh" >/dev/null 2>&1
}
: > "$T/amb.jsonl"; run
grep -q scoreboard_dark "$T/amb.jsonl" || { echo "FAIL: expected alarm"; exit 1; }
n=$(grep -c scoreboard_dark "$T/amb.jsonl"); run
[[ "$(grep -c scoreboard_dark "$T/amb.jsonl")" == "$n" ]] || { echo "FAIL: not debounced"; exit 1; }
: > "$T/amb.jsonl"
printf '{"ts":"%s","kind":"gap_shipped","gap_id":"X-1"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$T/amb.jsonl"; run
grep -q scoreboard_dark "$T/amb.jsonl" && { echo "FAIL: false alarm"; exit 1; }
echo "PASS"
