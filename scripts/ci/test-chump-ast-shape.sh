#!/usr/bin/env bash
# INFRA-1819: smoke test for `chump ast-shape`.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="${CHUMP_BIN:-}"
if [ -z "$BIN" ]; then
  cargo build --quiet --bin chump
  BIN="${CARGO_TARGET_DIR:-$ROOT/target}/debug/chump"
fi
FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/node_modules/x"
printf 'pub fn hello() {}\npub struct Foo;\n' > "$FIX/a.rs"
printf 'greet() {\n  echo hi\n}\n' > "$FIX/b.sh"
printf 'pub fn skipped() {}\n' > "$FIX/node_modules/x/v.rs"
out="$("$BIN" ast-shape "$FIX")"
echo "$out"
echo "$out" | grep -Eq '^rust +[0-9]+ +[1-9][0-9]*' || { echo "FAIL: rust row"; exit 1; }
echo "$out" | grep -Eq '^bash +[0-9]+ +[1-9][0-9]*' || { echo "FAIL: bash row"; exit 1; }
"$BIN" ast-shape "$FIX" --json | grep -q '"total_files"' || { echo "FAIL: json"; exit 1; }
rc=0; "$BIN" ast-shape /nonexistent/path 2>/dev/null || rc=$?
[ "$rc" = 2 ] || { echo "FAIL: exit code $rc != 2"; exit 1; }
echo "PASS"
