#!/usr/bin/env bash
# test-peer-deadman.sh — RESILIENT-1901 coverage for slim's off-node deadman
# probe OF the hub. DEPTH: happy-path + unreachable + flapping + recovery +
# the self-reachability guard (slim's own tailnet down must not page the hub
# as dark). Drives the real detect/hysteresis/page logic in
# scripts/ops/chump-peer-deadman.sh against stubbed tailscale/ssh/curl
# binaries and a page sink — no real network, no real Discord.
# shellcheck shell=bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../ops/chump-peer-deadman.sh"
[[ -f "$SCRIPT" ]] || SCRIPT="$HERE/chump-peer-deadman.sh"   # flat-dir fallback

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SINK="$WORK/pages.tsv"
STATE="$WORK/state"; mkdir -p "$STATE"
BIN="$WORK/bin"; mkdir -p "$BIN"

pass=0; fail=0
ok()  { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad() { printf '  FAIL %s\n' "$1"; fail=$((fail+1)); }
count_pages() { local c; c="$(grep -c PAGE "$SINK" 2>/dev/null)"; printf '%s' "${c:-0}"; }

# --- stub binaries -------------------------------------------------------------
# All three default to "fail"; each test flips exactly the ones it needs via
# the control file so success/failure is driven deterministically.
CTRL="$WORK/ctrl"   # lines like: tailscale=ok  ssh=fail  curl=fail  tailscale_status=ok
write_ctrl() { printf '%s\n' "$@" > "$CTRL"; }
ctrl_get() { grep -m1 "^$1=" "$CTRL" 2>/dev/null | cut -d= -f2; }

cat > "$BIN/tailscale" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "status" ]]; then
    [[ "$(grep -m1 '^tailscale_status=' "$CTRL" | cut -d= -f2)" == "ok" ]] && exit 0 || exit 1
fi
if [[ "$1" == "ping" ]]; then
    [[ "$(grep -m1 '^tailscale=' "$CTRL" | cut -d= -f2)" == "ok" ]] && exit 0 || exit 1
fi
exit 1
EOF
cat > "$BIN/ssh" <<'EOF'
#!/usr/bin/env bash
[[ "$(grep -m1 '^ssh=' "$CTRL" | cut -d= -f2)" == "ok" ]] && exit 0 || exit 1
EOF
cat > "$BIN/curl" <<'EOF'
#!/usr/bin/env bash
[[ "$(grep -m1 '^curl=' "$CTRL" | cut -d= -f2)" == "ok" ]] && exit 0 || exit 1
EOF
chmod +x "$BIN"/tailscale "$BIN"/ssh "$BIN"/curl

run_probe() {
    CTRL="$CTRL" \
    CHUMP_PEER_DEADMAN_TAILSCALE_BIN="$BIN/tailscale" \
    CHUMP_PEER_DEADMAN_SSH_BIN="$BIN/ssh" \
    CHUMP_PEER_DEADMAN_CURL_BIN="$BIN/curl" \
    CHUMP_PEER_DEADMAN_PAGE_SINK="$SINK" \
    CHUMP_PEER_DEADMAN_STATE_DIR="$STATE" \
    CHUMP_PEER_DEADMAN_TARGET="fake-hub" \
    CHUMP_PEER_DEADMAN_MISS_THRESHOLD=2 \
    CHUMP_PEER_DEADMAN_TIMEOUT_S=1 \
    CHUMP_AMBIENT_LOG="$WORK/ambient.jsonl" \
        bash "$SCRIPT" >/dev/null 2>&1
}

reset_state() { rm -rf "$STATE"; mkdir -p "$STATE"; : > "$SINK"; : > "$WORK/ambient.jsonl"; }

echo "== 1. healthy hub (all three probes ok) → NO page, no miss accumulation =="
reset_state
write_ctrl "tailscale_status=ok" "tailscale=ok" "ssh=ok" "curl=ok"
run_probe; run_probe
n="$(count_pages)"
[[ "$n" == "0" ]] && ok "healthy hub never paged (pages=$n)" || bad "healthy hub paged (pages=$n)"

echo "== 2. unreachable: all three probes fail, below threshold (1 cycle) → NO page yet =="
reset_state
write_ctrl "tailscale_status=ok" "tailscale=fail" "ssh=fail" "curl=fail"
run_probe
n="$(count_pages)"
[[ "$n" == "0" ]] && ok "single miss did not page (pages=$n)" || bad "single miss paged early (pages=$n)"

echo "== 3. unreachable: threshold crossed (2 consecutive misses, ~10m @ 5m cadence) → PAGE once =="
run_probe   # second consecutive miss
n="$(count_pages)"
if [[ "$n" -ge 1 ]] && grep -q node_unreachable "$SINK"; then ok "threshold crossed + paged (pages=$n)"; else bad "threshold crossed but NOT paged (pages=$n)"; fi

echo "== 4. still down: additional cycles must NOT re-page (page_once semantics) =="
run_probe; run_probe; run_probe
n="$(count_pages)"
[[ "$n" == "1" ]] && ok "stayed-down did not re-page (pages=$n)" || bad "stayed-down re-paged (pages=$n)"

echo "== 5. flapping: a single recovery blip resets the miss counter =="
reset_state
write_ctrl "tailscale_status=ok" "tailscale=fail" "ssh=fail" "curl=fail"
run_probe                                   # miss 1
write_ctrl "tailscale_status=ok" "tailscale=ok" "ssh=fail" "curl=fail"
run_probe                                   # recovers (tailscale ping succeeds) — resets counter
write_ctrl "tailscale_status=ok" "tailscale=fail" "ssh=fail" "curl=fail"
run_probe                                   # miss 1 again (not miss 3)
n="$(count_pages)"
[[ "$n" == "0" ]] && ok "flap never crossed threshold (pages=$n)" || bad "flap incorrectly paged (pages=$n)"

echo "== 6. recovery: after a paged outage, a real recovery emits node_reachable + re-arms =="
reset_state
write_ctrl "tailscale_status=ok" "tailscale=fail" "ssh=fail" "curl=fail"
run_probe; run_probe
n="$(count_pages)"
[[ "$n" -ge 1 ]] || bad "setup: outage did not page before recovery test (pages=$n)"
write_ctrl "tailscale_status=ok" "tailscale=ok" "ssh=ok" "curl=ok"
run_probe
n="$(count_pages)"
if [[ "$n" -ge 2 ]] && grep -q node_reachable "$SINK"; then ok "recovery paged node_reachable (pages=$n)"; else bad "recovery NOT announced (pages=$n)"; fi
# re-arm: a second later outage must page again (not suppressed by the old marker)
write_ctrl "tailscale_status=ok" "tailscale=fail" "ssh=fail" "curl=fail"
run_probe; run_probe
n2="$(count_pages)"
[[ "$n2" -gt "$n" ]] && ok "re-armed: second outage paged again (pages=$n2)" || bad "re-arm failed: second outage did not page (pages=$n2)"

echo "== 7. self-unreachable guard: slim's OWN tailnet down must NOT page hub-dark =="
reset_state
write_ctrl "tailscale_status=fail" "tailscale=fail" "ssh=fail" "curl=fail"
run_probe; run_probe; run_probe
n="$(count_pages)"
[[ "$n" == "0" ]] && ok "own-link-down suppressed hub-dark verdict (pages=$n)" || bad "own-link-down incorrectly paged hub-dark (pages=$n)"
grep -q peer_deadman_self_unreachable "$WORK/ambient.jsonl" \
    && ok "self-unreachable recorded in ambient (observational, not paged)" \
    || bad "self-unreachable NOT recorded in ambient"

echo
echo "peer-deadman: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
