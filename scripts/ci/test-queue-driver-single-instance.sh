#!/usr/bin/env bash
# INFRA-1966: queue-driver must exit 0 without work when another live instance holds the lock.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/locks/lock-queue-driver.d"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/gh"; chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" CHUMP_LOCK_DIR="$T/locks"
sleep 30 & holder=$!
echo "$holder" > "$T/locks/lock-queue-driver.d/pid"
out="$(bash "$ROOT/scripts/coord/queue-driver.sh" 2>&1)" || { kill "$holder"; echo "FAIL: nonzero exit: $out"; exit 1; }
kill "$holder"
grep -q "another instance holds the lock" <<<"$out" || { echo "FAIL: no lock message: $out"; exit 1; }
echo "PASS"
