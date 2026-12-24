#!/usr/bin/env bash
# test-store-unreachable.sh — CREDIBLE-1701 acceptance test.
#
# A node configured with CHUMP_STORE_API_URL / CHUMP_GAP_API_URL (RESILIENT-2285
# batphone shard config) has a local .chump/state.db that is NOT canonical —
# it exists only so reads stay fast. Before this gap, `chump gap reserve|set|
# ship|close` and `chump gap decompose --apply` fell straight through to a
# LOCAL write whenever the configured store couldn't be reached. That exact
# fallthrough is how the Oct 26 RESILIENT-323/328/333 rows on slim ended up
# existing nowhere canonical.
#
#   AC1  with the store API down, reserve/set/close/decompose --apply exit
#        non-zero with `store_unreachable` and write NOTHING locally (no
#        .chump/state.db is even created).
#   AC2  `kind=store_unreachable` (written as `event` by the shared Rust
#        ambient_emit::emit, same convention as gap_mutation_routed_to_server)
#        is emitted exactly ONCE across repeated calls during one outage, not
#        once per call.
#
# Hermetic: throwaway repo, CHUMP_STORE_API_URL points at a closed local port
# (connection refused — no network, no real server needed).

set -uo pipefail

# INFRA-9819: Isolate test from canonical/remote gap-server and host state DB env vars
# before explicitly pointing CHUMP_STORE_API_URL at the unreachable loopback port.
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_STATE_DB 2>/dev/null || true
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=lib/isolate-gap-env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"
TMP="$(mktemp -d -t chump-c1701-XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS %s\n' "$*"; }
ko() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; }
die() { printf 'FAIL %s\n' "$*"; exit 1; }

CHUMP_BIN="${CHUMP_BIN:-${CARGO_TARGET_DIR:-$REPO_ROOT/target}/debug/chump}"
if ! [ -x "$CHUMP_BIN" ]; then
    (cd "$REPO_ROOT" && PATH="$HOME/.cargo/bin:$PATH" cargo build --quiet --bin chump) \
        || die "cargo build --bin chump failed"
fi
[ -x "$CHUMP_BIN" ] || die "CHUMP_BIN not executable: $CHUMP_BIN"
case "$CHUMP_BIN" in /*) : ;; *) CHUMP_BIN="$REPO_ROOT/$CHUMP_BIN" ;; esac

git init -q "$TMP/repo"
R="$TMP/repo"
git -C "$R" config user.email t@example.com
git -C "$R" config user.name t
git -C "$R" config commit.gpgsign false
git -C "$R" checkout -q -b main
git -C "$R" commit -q --allow-empty -m "seed"

# A closed local port — refused instantly, no real server/network needed.
UNREACHABLE_URL="http://127.0.0.1:1"
AMBIENT="$R/.chump-locks/ambient.jsonl"
DB="$R/.chump/state.db"

chump() {
    (cd "$R" && env -u CHUMP_STATE_DB -u CHUMP_REPO -u CHUMP_GAP_SERVER -u CHUMP_GAP_SERVER_MODE -u CHUMP_GAP_API_URL \
        CHUMP_STORE_API_URL="$UNREACHABLE_URL" \
        "$CHUMP_BIN" "$@")
}

echo "== CREDIBLE-1701: store_unreachable refusal =="

# ── AC1a: reserve refuses, writes nothing locally ────────────────────────────
out="$(chump gap reserve --domain RESILIENT --title "c1701 fixture" --priority P2 --effort s --force 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"store_unreachable"* ]]; then
    ok "AC1a 'gap reserve' refuses with store_unreachable (rc=$rc)"
else
    ko "AC1a expected non-zero rc + store_unreachable, got rc=$rc out=${out:0:300}"
fi
if [[ ! -e "$DB" ]]; then
    ok "AC1a no local state.db was created by the refused reserve"
else
    ko "AC1a state.db was created at $DB despite the refusal"
fi

# ── AC1b: set refuses ─────────────────────────────────────────────────────────
out="$(chump gap set RESILIENT-1 --title "x" 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"store_unreachable"* ]]; then
    ok "AC1b 'gap set' refuses with store_unreachable (rc=$rc)"
else
    ko "AC1b expected non-zero rc + store_unreachable, got rc=$rc out=${out:0:300}"
fi

# ── AC1c: close refuses ───────────────────────────────────────────────────────
out="$(chump gap close RESILIENT-1 --reason wontfix 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"store_unreachable"* ]]; then
    ok "AC1c 'gap close' refuses with store_unreachable (rc=$rc)"
else
    ko "AC1c expected non-zero rc + store_unreachable, got rc=$rc out=${out:0:300}"
fi

# ── AC1d: decompose --apply refuses BEFORE any LLM call (no API key needed;
# the gap id need not even exist — the guard fires before the parent lookup) ─
out="$(chump gap decompose RESILIENT-1 --apply 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"store_unreachable"* ]]; then
    ok "AC1d 'gap decompose --apply' refuses with store_unreachable (rc=$rc)"
else
    ko "AC1d expected non-zero rc + store_unreachable, got rc=$rc out=${out:0:300}"
fi

if [[ ! -e "$DB" ]]; then
    ok "AC1 no local state.db exists after any refused mutation (reserve/set/close/decompose --apply)"
else
    ko "AC1 state.db exists at $DB after refused mutations"
fi

# decompose WITHOUT --apply is a dry-run / read path (RESILIENT-2285's
# documented NONCANONICAL-fallback carve-out) — must NOT be guarded by this
# mutation check, so it fails for the ordinary "gap not found" reason and MAY
# touch a local (non-canonical) state.db for its read, never mentioning
# store_unreachable.
out="$(chump gap decompose RESILIENT-1 2>&1)"
if [[ "$out" != *"store_unreachable"* ]]; then
    ok "AC1d' 'gap decompose' (no --apply, read-only) is not gated by the store check"
else
    ko "AC1d' decompose without --apply unexpectedly hit the store_unreachable gate: ${out:0:300}"
fi

# ── AC2: exactly one store_unreachable ambient emission across all the
# refused calls above (debounced per outage, not per call) ─────────────────
if [[ -f "$AMBIENT" ]]; then
    count="$(grep -c '"event":"store_unreachable"' "$AMBIENT" || true)"
else
    count=0
fi
if [[ "$count" -eq 1 ]]; then
    ok "AC2 exactly one store_unreachable ambient emission across 4 refused calls"
else
    ko "AC2 expected exactly 1 store_unreachable emission, got $count in $AMBIENT"
fi

# ── Recovery: once the marker is cleared the gate can fire again (simulated
# by removing the marker, standing in for the store answering again) ────────
rm -f "$R/.chump-locks/store_unreachable.marker"
out="$(chump gap set RESILIENT-1 --title "y" 2>&1)"
count_after="$(grep -c '"event":"store_unreachable"' "$AMBIENT" || true)"
if [[ "$count_after" -eq 2 ]]; then
    ok "AC2 a fresh outage (marker cleared) emits store_unreachable again"
else
    ko "AC2 expected 2 total emissions after marker reset, got $count_after"
fi

echo
echo "== Summary: $PASS passed, $FAIL failed =="
[[ $FAIL -eq 0 ]] || exit 1
exit 0
