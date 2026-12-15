#!/usr/bin/env bash
# RESILIENT-2345: regression test for the scripts/ci/preflight-extra.d/*.txt loader
# (extra_test_entries). Deleting that loop fails the Rust unit test run here.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
if cargo test -q -p chump-preflight extra_d_loader_discovers_comments_multi_file_and_missing_loud 2>&1 | tail -5; [[ ${PIPESTATUS[0]} == 0 ]]; then
  echo "preflight-extra.d loader: pass"
else echo "preflight-extra.d loader: FAIL"; exit 1; fi
