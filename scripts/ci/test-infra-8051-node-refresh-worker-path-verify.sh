#!/usr/bin/env bash
# INFRA-8051: node-refresh must verify the worker-PATH chump, not just TARGET_BIN.
# Extracts the real verify functions from node-refresh-chump.sh and runs them
# against stub binaries: installed-current target + stale earlier-on-PATH chump.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
SRC="$REPO_ROOT/scripts/ops/node-refresh-chump.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
ok()   { printf 'PASS %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }
bash -n "$SRC" || fail "syntax"
mk() { printf '#!/usr/bin/env bash\necho "chump 0.1 (%s built 2026-01-01)"\n' "$2" > "$1"; chmod +x "$1"; }
mkdir -p "$TMP/new" "$TMP/old"
mk "$TMP/new/chump" aaaaaaaaaaaa
mk "$TMP/old/chump" bbbbbbbbbbbb
cp "$TMP/new/chump" "$TMP/same-copy"
FN="$TMP/fns.sh"
sed -n '/^_resolve_worker_bin() {/,/^_reconcile_role_organs() {/p' "$SRC" | sed '$d' > "$FN"
[ -s "$FN" ] || fail "could not extract verify functions"
run() { # $1=worker bin
  AMB="$TMP/amb.jsonl"; : > "$AMB"
  ( TARGET_BIN="$TMP/new/chump"; export CHUMP_WORKER_BIN="$1"
    log() { :; }
    emit() { printf '{"kind":"%s",%s}\n' "$1" "${2:-}" >> "$AMB"; }
    _node_refresh_halt_class() { emit halt_class_emit "\"name\":\"$1\""; }
    source "$FN"; _verify_worker_path_binary )
}
run "$TMP/old/chump"
grep -q '"kind":"binary_auto_deploy_failed".*worker_binary_sha_mismatch' "$TMP/amb.jsonl" \
  || fail "stale PATH chump did not emit worker_binary_sha_mismatch"
grep -q halt_class_emit "$TMP/amb.jsonl" || fail "no halt-class signal"
ok "stale earlier-on-PATH chump -> worker_binary_sha_mismatch"
run "$TMP/same-copy"
[ ! -s "$TMP/amb.jsonl" ] || fail "matching worker binary emitted event"
ok "matching worker binary -> no event"
run "$TMP/new/chump"
[ ! -s "$TMP/amb.jsonl" ] || fail "same binary emitted event"
ok "same binary -> no event"
