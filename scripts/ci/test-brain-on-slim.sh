#!/usr/bin/env bash
# scripts/ci/test-brain-on-slim.sh — RESILIENT-2243
# Pins: (1) no enabled role=brain organ is homed on a node FLEET_ROLES.md marks
# offline; (2) the installer can take a peer binary without cargo; (3) the
# brain slice + prefix drop-in are placed and voice stays outside. bash-3.2 safe.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
M="$ROOT/scripts/ops/organ-manifest.txt"
INST="$ROOT/scripts/setup/chump-node-install.sh"
DOC="$ROOT/docs/architecture/FLEET_ROLES.md"
fail() { echo "  FAIL $*" >&2; exit 1; }
pass() { echo "  ok $*"; }

# 1. offline nodes are declared in FLEET_ROLES.md as `OFFLINE-NODES: a b`
offline="$(grep -m1 '^OFFLINE-NODES:' "$DOC" | sed 's/^OFFLINE-NODES://')"
[ -n "$offline" ] || fail "FLEET_ROLES.md has no OFFLINE-NODES: line"
for n in $offline; do
  bad="$(grep -E '^enabled .*role=brain( |$)' "$M" | grep -E "home=$n( |$)" | awk '{print $2}')"
  [ -z "$bad" ] || fail "enabled brain organ(s) homed on offline node $n: $bad"
done
pass "no enabled brain organ homed on offline node(s):$offline"
grep -qE '^enabled +chump-pr-lander\.timer .*home=slim' "$M" || fail "pr-lander not homed on slim"
pass "pr-lander homed on slim"

# 2. peer-copy path wired
bash -n "$INST" || fail "bash -n installer"
grep -q '^fetch_peer_binary()' "$INST" || fail "fetch_peer_binary missing"
grep -q '  if fetch_peer_binary; then' "$INST" || fail "fetch_peer_binary not called from ensure_binary"
pass "peer binary path wired into ensure_binary"

# 3. slice placement: extract the function and run it against a temp dir
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fn="$(sed -n '/^place_brain_slice() {/,/^}/p' "$INST")"
[ -n "$fn" ] || fail "place_brain_slice missing"
out="$(ROLE=brain HOST_KIND=linux-systemd DRY=0 CHUMP_NODE_INSTALL_SYSTEMD_DIR="$T" bash -c '
  ok(){ :; }; systemctl(){ :; }
  '"$fn"'
  place_brain_slice' 2>&1)" || fail "place_brain_slice failed: $out"
grep -q '^MemoryMax=2G' "$T/chump.slice" || fail "MemoryMax missing"
grep -q '^CPUQuota=250%' "$T/chump.slice" || fail "CPUQuota missing"
grep -q '^Slice=chump.slice' "$T/chump-.service.d/zz-slice.conf" || fail "prefix drop-in missing"
grep -q '^Slice=$' "$T/chump-voice.service.d/zz-slice.conf" || fail "voice not reset out of slice"
[ ! -e "$T/nats-server.service.d" ] || fail "nats-server must not get a drop-in"
pass "chump.slice + chump-.service.d placed; voice/nats outside"

# non-brain roles place nothing
T2="$(mktemp -d)"
ROLE=muscle HOST_KIND=linux-systemd DRY=0 CHUMP_NODE_INSTALL_SYSTEMD_DIR="$T2" bash -c "$fn"'
  place_brain_slice'
[ -z "$(ls -A "$T2")" ] || fail "muscle role placed slice files"
rm -rf "$T2"
pass "muscle role unaffected"
echo "PASS"
