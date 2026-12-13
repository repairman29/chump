#!/usr/bin/env bash
# test-audit-path-pinned-gates.sh — CREDIBLE-237 AC6 guard: no negative-assertion
# gate may pin a missing src path without an existence precondition (vacuous pass).
set -euo pipefail
cd "$(cd "$(dirname "$0")/../.." && pwd)"
out=$(bash scripts/ci/audit-path-pinned-gates.sh --strict) || { echo "$out" >&2; echo "[FAIL] vacuous-pass risk" >&2; exit 1; }
echo "$out"
# self-test: the audit must detect a synthetic vacuous gate
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts/ci" "$tmp/src"
cp scripts/ci/audit-path-pinned-gates.sh "$tmp/scripts/ci/"
printf '#!/bin/bash\nif grep -q foo src/moved_away.rs; then fail x; fi\n' > "$tmp/scripts/ci/test-synthetic.sh"
if bash "$tmp/scripts/ci/audit-path-pinned-gates.sh" --strict >/dev/null 2>&1; then
  echo "[FAIL] audit missed synthetic vacuous gate" >&2; exit 1
fi
echo "[PASS] audit-path-pinned-gates detects vacuous-pass class"
