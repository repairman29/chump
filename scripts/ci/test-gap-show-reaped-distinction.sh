#!/usr/bin/env bash
# INFRA-1582: chump gap show distinguishes "shipped + reaped" from "never existed".
set -euo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
CHUMP="${CHUMP_BIN:-${REPO_ROOT}/target/debug/chump}"
[[ -x "$CHUMP" ]] || { echo "SKIP: chump binary not found at $CHUMP"; exit 0; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cd "$TMP"
git init -q . && git config user.email t@t && git config user.name t
mkdir -p .chump
git commit -q --allow-empty -m "feat(TEST-A): X (#42)"
out=$("$CHUMP" gap show TEST-A 2>&1 || true)
echo "$out" | grep -q "closed via PR #42" || { echo "FAIL: reaped not reported: $out"; exit 1; }
out=$("$CHUMP" gap show TEST-ZZZ 2>&1 || true)
echo "$out" | grep -q "no record in active registry" || { echo "FAIL: missing hint: $out"; exit 1; }
echo "PASS"
