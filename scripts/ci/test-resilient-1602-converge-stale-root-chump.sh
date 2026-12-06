#!/usr/bin/env bash
# RESILIENT-1602: converge must not silently leave a stale root-owned chump on PATH;
# scoreboard must resolve the managed (~/.cargo/bin) binary first.
set -uo pipefail
R="$(cd "$(dirname "$0")/../.." && pwd -P)"
f=0
chk(){ if ! grep -q "$2" "$1"; then echo "FAIL: $1 missing: $2"; f=1; fi; }
chk "$R/scripts/ops/node-refresh-chump.sh" 'sudo -n ln -sfn'
chk "$R/scripts/ops/node-refresh-chump.sh" 'node_binary_converge_blocked'
chk "$R/scripts/dev/mission-scoreboard.sh" 'HOME/.cargo/bin/chump'
if grep -rnE 'install .*(/usr/local/bin/chump)|cp .* /usr/local/bin/chump' "$R/scripts/setup" "$R/scripts/ops" 2>/dev/null | grep -v '^.*#' | grep -q .; then
  echo "FAIL: installer places chump under /usr/local/bin"; f=1
fi
bash -n "$R/scripts/ops/node-refresh-chump.sh" || f=1
bash -n "$R/scripts/dev/mission-scoreboard.sh" || f=1
[ $f = 0 ] && echo "PASS"; exit $f
