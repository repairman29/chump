#!/usr/bin/env bash
# INFRA-8051: node-refresh-chump.sh must emit binary_auto_deploy_failed
# reason=worker_binary_sha_mismatch when the install target is current but the
# worker-PATH chump (CHUMP_WORKER_BIN) is stale; and pass when they match.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
S="$REPO_ROOT/scripts/ops/node-refresh-chump.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL $*"; exit 1; }
mk() { printf '#!/usr/bin/env bash\necho "chump 0.1 (%s built 2026-01-01)"\n' "$2" > "$1"; chmod +x "$1"; }
mk "$TMP/target" aaaaaaaaaaaa
mk "$TMP/stale" bbbbbbbbbbbb
mk "$TMP/fresh" aaaaaaaaaaaa
mkdir -p "$TMP/locks"
run() { # $1 = worker bin
  CHUMP_NODE_REFRESH_VERIFY_ONLY=1 CHUMP_NODE_BIN="$TMP/target" CHUMP_WORKER_BIN="$1" \
  CHUMP_NODE_REPO="$REPO_ROOT" NODE_AMBIENT="$TMP/locks/ambient.jsonl" \
  CHUMP_NODE_REFRESH_LOGDIR="$TMP/logs" bash "$S" >/dev/null 2>&1
}
: > "$TMP/locks/ambient.jsonl"
run "$TMP/stale" && fail "stale worker bin should exit non-zero"
grep -q '"reason":"worker_binary_sha_mismatch"' "$TMP/locks/ambient.jsonl" || fail "no worker_binary_sha_mismatch event"
: > "$TMP/locks/ambient.jsonl"
run "$TMP/fresh" || fail "matching worker bin should pass"
grep -q worker_binary_sha_mismatch "$TMP/locks/ambient.jsonl" && fail "unexpected mismatch event"
echo "PASS INFRA-8051 worker-PATH verify"
