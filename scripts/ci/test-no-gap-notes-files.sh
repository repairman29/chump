#!/usr/bin/env bash
# ZERO-WASTE-150: refuse to let docs/<DOMAIN>-<NUM>-NOTES.md files reappear.
#
# Before `chump gap close <ID> --not-a-bug --reason '...'` existed, the only
# way to record a "never a real bug" disposition was to hand-write a
# docs/<ID>-NOTES.md explainer and ship a doc-only PR per closure — 34 of
# them accumulated on main (folded + deleted in docs/process/FIXTURE_LEAK_2026-10.md).
# This test fails the build if any new one lands.
set -euo pipefail

cd "$(dirname "$0")/../.."

matches="$(find docs -maxdepth 1 -regextype posix-extended \
  -regex '.*/(RESILIENT|INFRA|CREDIBLE|EFFECTIVE|ZERO-WASTE|MISSION)-[0-9]+-NOTES\.md' \
  2>/dev/null || true)"

if [ -n "$matches" ]; then
  echo "FAIL: docs/<ID>-NOTES.md file(s) found — use \`chump gap close <ID> --not-a-bug --reason '...'\` instead (ZERO-WASTE-150):"
  echo "$matches"
  exit 1
fi

echo "OK: no docs/<ID>-NOTES.md files on disk"
