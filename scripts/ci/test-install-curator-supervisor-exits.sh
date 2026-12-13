#!/usr/bin/env bash
# INFRA-2312: pin install-curator-supervisor.sh exit codes.
#   missing plist template -> exit 1 (bootstrap counts exit 0 as INSTALLED)
#   cargo build fails      -> exit 1
#   no binary after build  -> exit 1
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/setup/install-curator-supervisor.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home/.cargo/bin" "$T/repo/scripts/setup/launchd" "$T/stub"
printf '#!/bin/sh\nexit 0\n' > "$T/stub/launchctl"; chmod +x "$T/stub/launchctl"
fail=0
run() { HOME="$T/home" CHUMP_REPO_ROOT="$T/repo" PATH="$T/stub:$PATH" bash "$SCRIPT" >"$T/out" 2>&1; echo $?; }
expect() { [[ "$2" == "$3" ]] && echo "ok   $1" || { echo "FAIL $1: want rc=$3 got $2"; cat "$T/out"; fail=1; }; }

rc=$(run); expect "template-missing exits 1" "$rc" 1
grep -q 'ERROR' "$T/out" || { echo "FAIL: no ERROR"; fail=1; }

touch "$T/repo/scripts/setup/launchd/com.chump.curator-supervisor.plist"
printf '#!/bin/sh\nexit 42\n' > "$T/home/.cargo/bin/cargo"; chmod +x "$T/home/.cargo/bin/cargo"
rc=$(run); expect "cargo build failure normalised to exit 1 (not cargo rc 42)" "$rc" 1
grep -q "cargo build failed" "$T/out" || { echo "FAIL: no cargo-failed ERROR"; fail=1; }

printf '#!/bin/sh\nexit 0\n' > "$T/home/.cargo/bin/cargo"
rc=$(run); expect "no binary exits 1" "$rc" 1
exit $fail
