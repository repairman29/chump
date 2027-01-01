#!/usr/bin/env bash
# test-fleet-doctor-nats-bus-url.sh — m-ad4a697b [holler-fp:8a37a5e8d1f4b856]
#
# fleet-doctor-strict.sh's check_nats_bus_url() must go RED when an env file the
# fleet loads aims CHUMP_NATS_URL at a bus that does not answer, and must never
# print the URL's credentials. Also covers setup-pixel-node.sh's bus wiring.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

T="$(mktemp -d)"
LISTENER_PID=""
cleanup() { [[ -n "$LISTENER_PID" ]] && kill "$LISTENER_PID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT

export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/fleet-doctor-strict.sh"
set +e

# Ephemeral ports: BUS greets like NATS, MUTE accepts but says nothing,
# DEAD is bound without listen() so connects are refused and nobody can take it.
python3 - "$T/ports" <<'PY' &
import os, socket, sys, threading, time
def sock(listen):
    s = socket.socket(); s.bind(("127.0.0.1", 0))
    if listen: s.listen(8)
    return s
bus, mute, dead = sock(True), sock(True), sock(False)
def greet():
    while True:
        c, _ = bus.accept()
        c.sendall(b'INFO {"server_id":"T"}\r\n'); c.close()
threading.Thread(target=greet, daemon=True).start()
with open(sys.argv[1] + ".tmp", "w") as f:
    f.write(" ".join(str(s.getsockname()[1]) for s in (bus, mute, dead)))
os.rename(sys.argv[1] + ".tmp", sys.argv[1])
time.sleep(120)
PY
LISTENER_PID=$!
for _ in $(seq 100); do [[ -f "$T/ports" ]] && break; sleep 0.1; done
[[ -f "$T/ports" ]] || fail "listener did not start"
read -r BUS MUTE DEAD < "$T/ports"

export CHUMP_STATE_DIR="$T/state" PEER_REACHABILITY_TIMEOUT_S=2
mkdir -p "$CHUMP_STATE_DIR"
expect() { # <status> <label>
    CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=()
    check_nats_bus_url
    DETAIL="${DETAILS[0]:-}"
    [[ "${STATUSES[0]:-}" == "$1" ]] || fail "$2: want $1, got ${STATUSES[0]:-none}: $DETAIL"
    [[ "$DETAIL${REMEDIES[0]:-}" != *s3cret* ]] || fail "$2: credentials leaked"
    pass "$2"
}
S="$CHUMP_STATE_DIR"

expect skip "no env files: skip"

echo "CHUMP_NATS_URL=nats://chump:s3cret@127.0.0.1:$DEAD" > "$S/providers.env"
echo "CHUMP_NATS_URL=nats://chump:s3cret@127.0.0.1:$BUS" > "$S/chumpd.env"
expect fail "reported case: dead providers.env, live chumpd.env"
[[ "$DETAIL" == *"answer: providers.env=127.0.0.1:$DEAD (answering: chumpd.env=127.0.0.1:$BUS)"* ]] \
    || fail "detail must name the dead file and the live one: $DETAIL"

echo "CHUMP_NATS_URL=nats://127.0.0.1:$MUTE" > "$S/providers.env"
expect fail "open port with no NATS banner is not a bus"

printf 'export CHUMP_NATS_URL="nats://127.0.0.1:%s"\nexport CHUMP_NATS_URL="nats://chump:s3cret@127.0.0.1:%s"\n' \
    "$DEAD" "$BUS" > "$S/providers.env"
expect pass "export + quotes parsed, last assignment wins"

echo "#CHUMP_NATS_URL=nats://127.0.0.1:$DEAD" > "$S/providers.env"
rm "$S/chumpd.env"
expect skip "commented-out URL ignored"

grep -qx 'check_nats_bus_url' "$ROOT/scripts/coord/fleet-doctor-strict.sh" || fail "check is never invoked"
pass "check is invoked by the doctor"

# ── setup-pixel-node.sh: run just its env-writing section ───────────────────
PIXEL="$ROOT/scripts/setup/setup-pixel-node.sh"
BLOCK="$(sed -n '/^set_env() {/,/^}/p; /^if \[\[ -n "${CHUMP_NATS_URL:-}" \]\]/,/^fi/p' "$PIXEL")"
[[ "$BLOCK" == *'set_env CHUMP_NATS_URL'* ]] || fail "could not extract pixel bus block"
DEPLOY="$T/pixel"; mkdir -p "$DEPLOY"
pixel() { ( log() { echo "$*"; }; export DEPLOY; eval "$BLOCK" ); }

printf 'KEEP=1\nCHUMP_NATS_URL=nats://100.101.188.30:4222\n' > "$DEPLOY/.env"
OUT="$(unset CHUMP_NATS_URL; pixel)"
[[ "$(cat "$DEPLOY/.env")" == "KEEP=1" && "$OUT" == *WARNING* ]] || fail "retired address not dropped with a warning"
pass "pixel: retired address dropped, operator warned"

CHUMP_NATS_URL="nats://127.0.0.1:$BUS" pixel >/dev/null
OUT="$(unset CHUMP_NATS_URL; pixel)"
[[ -z "$OUT" ]] && grep -qx "CHUMP_NATS_URL=nats://127.0.0.1:$BUS" "$DEPLOY/.env" \
    || fail "supplied address not written, or lost on re-run"
pass "pixel: supplied address written and kept on re-run"

echo "ALL TESTS PASSED (test-fleet-doctor-nats-bus-url.sh)"
