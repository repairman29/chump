#!/usr/bin/env bash
# RESILIENT-2322: REPAIR_CHILD_CMD must not use $$ — systemd-run --scope
# unescapes $$ to a literal $, breaking pid tracking. Use $BASHPID.
set -euo pipefail
f="$(dirname "$0")/../dispatch/review-organ-tick.sh"
line="$(grep -E "^REPAIR_CHILD_CMD=" "$f")"
if grep -q '\$\$' <<<"$line"; then
  echo "FAIL: REPAIR_CHILD_CMD contains \$\$ (systemd-run unescapes it)"; exit 1
fi
grep -q 'BASHPID' <<<"$line" || { echo "FAIL: no BASHPID"; exit 1; }
# Simulate systemd's unescape and confirm the pid file is numeric.
cmd="${line#REPAIR_CHILD_CMD=\'}"; cmd="${cmd%\'}"
cmd="${cmd//\$\$/\$}"
d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
mkdir -p "$d/bin"; printf '#!/bin/sh\nexit 0\n' >"$d/bin/chump"; chmod +x "$d/bin/chump"
PATH="$d/bin:$PATH" bash -c "$cmd" _ G "$d/out" "$d/rc" "$d/pid"
[[ "$(cat "$d/pid")" =~ ^[0-9]+$ ]] || { echo "FAIL: pid not numeric"; exit 1; }
[[ "$(cat "$d/rc")" == 0 ]] || { echo "FAIL: rc not written"; exit 1; }
echo PASS
