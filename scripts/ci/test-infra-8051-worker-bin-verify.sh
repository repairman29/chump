#!/usr/bin/env bash
# INFRA-8051: node-refresh worker-PATH verify emits worker_binary_sha_mismatch
# when the installed binary is current but an earlier-on-PATH chump is stale.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk() { printf '#!/usr/bin/env bash\necho "chump 1.0 (%s built 2026-01-01)"\n' "$2" > "$1"; chmod +x "$1"; }
mk "$T/installed" aaaaaaaaaaaa; mk "$T/stale" bbbbbbbbbbbb; mk "$T/same" aaaaaaaaaaaa
AMB="$T/amb.jsonl"
emit() { printf '{"kind":"%s",%s}\n' "$1" "${2:-}" >> "$AMB"; }
log() { :; }
TARGET_BIN="$T/installed"
source "$ROOT/scripts/lib/worker-bin-verify.sh"
fail=0
CHUMP_WORKER_BIN="$T/stale" verify_worker_path_binary && { echo "FAIL: stale not caught"; fail=1; }
grep -q worker_binary_sha_mismatch "$AMB" || { echo "FAIL: no event"; fail=1; }
: > "$AMB"
CHUMP_WORKER_BIN="$T/same" verify_worker_path_binary || { echo "FAIL: matching rejected"; fail=1; }
[[ -s "$AMB" ]] && { echo "FAIL: spurious event"; fail=1; }
grep -q 'worker-bin-verify.sh' "$ROOT/scripts/ops/node-refresh-chump.sh" || { echo "FAIL: not wired"; fail=1; }
[[ $fail == 0 ]] && echo "PASS"; exit $fail
