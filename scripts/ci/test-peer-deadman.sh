#!/usr/bin/env bash
# test-peer-deadman.sh — RESILIENT-1901 coverage for the off-node hub probe.
# Drives scripts/ops/peer-deadman.sh against fake tailscale/ssh/curl binaries
# so it never touches the network. Covers: unreachable (threshold + repeat
# suppression), flapping (never reaches threshold), recovery (one
# node_reachable_again + re-arm), and the self-unreachable guard.
# shellcheck shell=bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../ops/peer-deadman.sh"
[[ -f "$SCRIPT" ]] || SCRIPT="$HERE/peer-deadman.sh"   # flat-dir fallback (scratchpad)

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SINK="$WORK/pages.tsv"
STATE="$WORK/state"
AMBIENT="$WORK/ambient.jsonl"
BIN="$WORK/bin"; mkdir -p "$BIN" "$STATE"

pass=0; fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s\n' "$1"; fail=$((fail+1)); }
count_pages() { local c; c="$(grep -c PAGE "$SINK" 2>/dev/null)"; printf '%s' "${c:-0}"; }
count_kind() { local c; c="$(grep -c "\"kind\":\"$1\"" "$AMBIENT" 2>/dev/null)"; printf '%s' "${c:-0}"; }

# Fake tailscale: `status --self` reads $BIN/self_rc; `ping ...` reads $BIN/ping_rc.
cat > "$BIN/tailscale" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    status) exit "$(cat "$(dirname "$0")/self_rc" 2>/dev/null || echo 0)" ;;
    ping)   exit "$(cat "$(dirname "$0")/ping_rc" 2>/dev/null || echo 1)" ;;
    *) exit 1 ;;
esac
EOF
cat > "$BIN/ssh" <<'EOF'
#!/usr/bin/env bash
exit "$(cat "$(dirname "$0")/ssh_rc" 2>/dev/null || echo 1)"
EOF
cat > "$BIN/curl" <<'EOF'
#!/usr/bin/env bash
exit "$(cat "$(dirname "$0")/curl_rc" 2>/dev/null || echo 1)"
EOF
chmod +x "$BIN"/tailscale "$BIN"/ssh "$BIN"/curl

set_rcs() { echo "${1:-0}" > "$BIN/self_rc"; echo "${2:-1}" > "$BIN/ping_rc"; echo "${3:-1}" > "$BIN/ssh_rc"; echo "${4:-1}" > "$BIN/curl_rc"; }

run_probe() {
    : > "$SINK"
    CHUMP_PEER_DEADMAN_PEER_HOST="fake-hub" \
    CHUMP_PEER_DEADMAN_STATE_DIR="$STATE" \
    CHUMP_PEER_DEADMAN_MISS_THRESHOLD=2 \
    CHUMP_PEER_DEADMAN_TAILSCALE_BIN="$BIN/tailscale" \
    CHUMP_PEER_DEADMAN_SSH_BIN="$BIN/ssh" \
    CHUMP_PEER_DEADMAN_CURL_BIN="$BIN/curl" \
    CHUMP_PEER_DEADMAN_PAGE_SINK="$SINK" \
    CHUMP_AMBIENT_LOG="$AMBIENT" \
    CHUMP_NODE_ID="slim-test" \
        bash "$SCRIPT" >/dev/null 2>&1 || true
    count_pages
}

echo "== 1. healthy hub (all probes ok) → no page, no node_unreachable =="
rm -rf "$STATE" "$AMBIENT"; mkdir -p "$STATE"
set_rcs 0 0 0 0
n="$(run_probe)"
[[ "$n" == "0" ]] && [[ "$(count_kind node_unreachable)" == "0" ]] \
    && ok "healthy hub stayed quiet" || bad "healthy hub paged or emitted (pages=$n)"

echo "== 2. sustained unreachable (2 cycles = 10m) → exactly 1 page + 1 node_unreachable =="
rm -rf "$STATE" "$AMBIENT"; mkdir -p "$STATE"
set_rcs 0 1 1 1
run_probe >/dev/null                 # cycle 1: below threshold, no page
n="$(run_probe)"                     # cycle 2: crosses threshold
if [[ "$n" == "1" ]] && [[ "$(count_kind node_unreachable)" == "1" ]]; then
    ok "threshold crossing paged once + emitted once"
else
    bad "threshold crossing pages=$n node_unreachable=$(count_kind node_unreachable)"
fi

echo "== 3. staying down a 3rd+4th cycle → NO additional pages, NO additional events =="
n3="$(run_probe)"
n4="$(run_probe)"
if [[ "$n3" == "0" && "$n4" == "0" ]] && [[ "$(count_kind node_unreachable)" == "1" ]]; then
    ok "sustained outage paged exactly once total"
else
    bad "repeat cycles leaked extra pages/events (n3=$n3 n4=$n4 total_events=$(count_kind node_unreachable))"
fi

echo "== 4. recovery → exactly 1 node_reachable_again, marker cleared =="
set_rcs 0 0 0 0
n="$(run_probe)"
if [[ "$n" == "0" ]] && [[ "$(count_kind node_reachable_again)" == "1" ]] && [[ ! -f "$STATE/fake-hub.unreachable.marker" ]]; then
    ok "recovery emitted once and cleared the marker"
else
    bad "recovery emit=$(count_kind node_reachable_again) marker_present=$([[ -f "$STATE/fake-hub.unreachable.marker" ]] && echo yes || echo no)"
fi

echo "== 5. re-outage after recovery → pages again (new incident, not suppressed) =="
set_rcs 0 1 1 1
run_probe >/dev/null
n="$(run_probe)"
if [[ "$n" == "1" ]] && [[ "$(count_kind node_unreachable)" == "2" ]]; then
    ok "second incident paged again after recovery"
else
    bad "second incident pages=$n total_node_unreachable=$(count_kind node_unreachable)"
fi

echo "== 6. flapping (miss, hit, miss, hit...) never reaches threshold → NO page =="
rm -rf "$STATE" "$AMBIENT"; mkdir -p "$STATE"
total=0
for i in 1 2 3 4; do
    if (( i % 2 == 0 )); then set_rcs 0 0 0 0; else set_rcs 0 1 1 1; fi
    total=$((total + $(run_probe)))
done
[[ "$total" == "0" ]] && [[ "$(count_kind node_unreachable)" == "0" ]] \
    && ok "flapping never crossed threshold (total pages=$total)" || bad "flapping paged (total=$total)"

echo "== 7. self-unreachable (slim itself looks tailnet-dark) → skip grading, no page, no node_unreachable, self event emitted =="
rm -rf "$STATE" "$AMBIENT"; mkdir -p "$STATE"
set_rcs 1 1 1 1
n="$(run_probe)"
if [[ "$n" == "0" ]] && [[ "$(count_kind node_unreachable)" == "0" ]] && [[ "$(count_kind peer_deadman_self_unreachable)" == "1" ]]; then
    ok "self-unreachable guard suppressed grading and reported itself"
else
    bad "self-unreachable guard failed (pages=$n node_unreachable=$(count_kind node_unreachable) self_event=$(count_kind peer_deadman_self_unreachable))"
fi

echo
echo "== RESULT: pass=$pass fail=$fail =="
[[ "$fail" -eq 0 ]] || exit 1
