#!/usr/bin/env bash
# RESILIENT-2285: worker.sh batphone mode writes a worktree-local lease sidecar
# that bot-merge's INFRA-1901 check (lease_file_for_gap_in_dir) recognises.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
grep -q 'RESILIENT-2285' "$ROOT/scripts/dispatch/worker.sh" || { echo "FAIL: worker.sh missing sidecar block"; exit 1; }
grep -q 'batphone-remote-claim' "$ROOT/scripts/dispatch/worker.sh" || { echo "FAIL: sidecar marker"; exit 1; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/.chump-locks"
printf '{"session_id":"s1","gap_id":"X-1","worktree":"%s","source":"batphone-remote-claim"}\n' "$T" > "$T/.chump-locks/s1.json"
# shellcheck disable=SC1091
source "$ROOT/scripts/lib/lease.sh"
got="$(lease_file_for_gap_in_dir "$T/.chump-locks" X-1)"
[[ "$got" == "$T/.chump-locks/s1.json" ]] || { echo "FAIL: lease not found ($got)"; exit 1; }
lease_file_for_gap_in_dir "$T/.chump-locks" X-2 && { echo "FAIL: foreign gap matched"; exit 1; }
echo "PASS test-resilient-2285-batphone-sidecar"
