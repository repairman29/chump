#!/usr/bin/env bash
# test-fleet-doctor-peer-reachability.sh — RESILIENT-1904
#
# Verifies fleet-doctor-strict.sh's check_peer_reachability():
#   1. No registry dir → skip.
#   2. Registry dir with no other node (self-only / no tailnet_ip) → skip.
#   3. A declared peer with an open listener on 7070 AND 4222 → pass.
#   4. A declared peer with NOTHING listening (fake unreachable peer, per the
#      gap's AC3 "turns RED on a fake unreachable peer") → fail, detail names
#      the node and port.
#   5. *.disabled* registry records are ignored (no false-fail from a
#      decommissioned node nobody probes anymore).
set -uo pipefail

REPO_ROOT_REAL="$(git rev-parse --show-toplevel)"
DOCTOR="$REPO_ROOT_REAL/scripts/coord/fleet-doctor-strict.sh"
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

[[ -f "$DOCTOR" ]] || fail "fleet-doctor-strict.sh missing"

TMPDIR_BASE="$(mktemp -d -t test-fleet-doctor-peer-reachability-XXXXXX)"
cleanup() {
    rm -rf "$TMPDIR_BASE"
    [[ -n "${LISTENER_PID:-}" ]] && kill "$LISTENER_PID" 2>/dev/null || true
}
trap cleanup EXIT

export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1090
source "$DOCTOR"

reset_checks() { CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0; }
last_status() { printf '%s' "${STATUSES[-1]:-}"; }
last_detail() { printf '%s' "${DETAILS[-1]:-}"; }

REG="$TMPDIR_BASE/nodes"
PEER_REACHABILITY_TIMEOUT_S=2

# ── Test 1: no registry dir → skip ──────────────────────────────────────────
reset_checks
CHUMP_NODE_REGISTRY_DIR="$TMPDIR_BASE/absent" check_peer_reachability
if [[ "$(last_status)" == "skip" ]]; then
    pass "no registry dir → skip"
else
    fail "expected skip with no registry dir, got status=$(last_status) detail=$(last_detail)"
fi

# ── Test 2: registry dir with no probeable peer → skip ─────────────────────
mkdir -p "$REG"
cat > "$REG/onlyself.json" <<'EOF'
{"node_id": "onlyself", "tailnet_ip": "unknown"}
EOF
reset_checks
CHUMP_NODE_REGISTRY_DIR="$REG" check_peer_reachability
if [[ "$(last_status)" == "skip" ]]; then
    pass "registry with no probeable tailnet_ip → skip"
else
    fail "expected skip with no probeable peer, got status=$(last_status) detail=$(last_detail)"
fi
rm -f "$REG/onlyself.json"

# ── Test 3: reachable peer (real listener on 7070 + 4222) → pass ───────────
python3 -c "
import socket, time
socks = []
for port in (7070, 4222):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(('127.0.0.1', port))
    s.listen(1)
    socks.append(s)
time.sleep(20)
" &
LISTENER_PID=$!
sleep 0.5

cat > "$REG/reachable-peer.json" <<'EOF'
{"node_id": "reachable-peer", "tailnet_ip": "127.0.0.1"}
EOF
reset_checks
CHUMP_NODE_REGISTRY_DIR="$REG" check_peer_reachability
if [[ "$(last_status)" == "pass" ]]; then
    pass "peer with listeners on 7070+4222 → pass"
else
    fail "expected pass for reachable peer, got status=$(last_status) detail=$(last_detail)"
fi

kill "$LISTENER_PID" 2>/dev/null || true
wait "$LISTENER_PID" 2>/dev/null || true
unset LISTENER_PID
rm -f "$REG/reachable-peer.json"

# ── Test 4 (AC3): fake unreachable peer → fail, names node + port ──────────
# 198.51.100.1 is TEST-NET-2 (RFC 5737) — reserved for documentation/testing,
# never routed, so the TCP connect reliably times out instead of depending on
# live network ACLs.
cat > "$REG/fake-unreachable.json" <<'EOF'
{"node_id": "fake-unreachable", "tailnet_ip": "198.51.100.1"}
EOF
reset_checks
CHUMP_NODE_REGISTRY_DIR="$REG" check_peer_reachability
if [[ "$(last_status)" == "fail" ]] \
    && [[ "$(last_detail)" == *"fake-unreachable"* ]] \
    && [[ "$(last_detail)" == *"7070"* ]] \
    && [[ "$(last_detail)" == *"4222"* ]]; then
    pass "fake unreachable peer → fail, detail names node + both ports"
else
    fail "expected fail naming fake-unreachable:7070/4222, got status=$(last_status) detail=$(last_detail)"
fi
rm -f "$REG/fake-unreachable.json"

# ── Test 5: *.disabled* records are ignored ─────────────────────────────────
cat > "$REG/decommissioned.json.disabled-1234" <<'EOF'
{"node_id": "decommissioned", "tailnet_ip": "198.51.100.2"}
EOF
reset_checks
CHUMP_NODE_REGISTRY_DIR="$REG" check_peer_reachability
if [[ "$(last_status)" == "skip" ]]; then
    pass "disabled-only registry → skip (decommissioned nodes ignored)"
else
    fail "expected skip ignoring *.disabled* records, got status=$(last_status) detail=$(last_detail)"
fi
rm -f "$REG/decommissioned.json.disabled-1234"

echo "ALL TESTS PASSED (test-fleet-doctor-peer-reachability.sh)"
