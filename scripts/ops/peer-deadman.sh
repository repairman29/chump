#!/usr/bin/env bash
# scripts/ops/peer-deadman.sh — RESILIENT-1901
#
# WHY THIS EXISTS. cuphead (the hub) went dark ~14:30Z 2026-10-29 and nobody
# was paged. The only health loop on slim at the time was
# fleet-health-sentinel.sh --local — it heals/reports THIS node, never checks
# whether a PEER (the hub) is actually reachable. A whole-hub wedge therefore
# had no off-node witness, exactly the SPOF apex-watchdog.sh (RESILIENT-1098)
# closes for the general peer mesh — but apex-watchdog needs
# docs/fleet/nodes/*.json entries + a live health port, and slim's specific
# gap is simpler: one node (slim), one peer (the hub), probed three
# independent ways so a single broken path doesn't cry wolf.
#
# THREE PROBES, OR'd together (peer is "reachable" if ANY succeeds):
#   1. tailscale ping   — tailnet-level liveness, works even if sshd/fleet
#                          server are down but the box is up.
#   2. ssh               — process-level liveness (can we execute `true`?).
#   3. :7070 healthz      — fleet-server liveness (the organ that actually
#                          matters to the fleet).
#
# SELF-REACHABILITY GUARD (constraint found 2026-10-30): slim and the hub
# cannot currently reach each other over the tailnet even when both are up —
# so an "all three probes failed" reading is ambiguous between "the hub is
# dark" and "I (slim) am the one that's cut off". Before grading the peer,
# this script checks its OWN tailnet reachability (`tailscale status`). If
# slim itself appears offline, it skips grading entirely rather than paging a
# false node_unreachable for a problem that is actually on this end.
#
# ESCALATION — quiet-gate discipline (RESILIENT-274): the ambient kind
# node_unreachable and the page both fire ONCE on the cycle that crosses
# CHUMP_PEER_DEADMAN_MISS_THRESHOLD consecutive misses (default 2 cycles ×
# 5m cadence = 10m), via a marker file. While the marker is set, later cycles
# that are still down emit nothing more. node_reachable_again fires once on
# recovery and clears the marker. A miss that doesn't reach the threshold
# (flapping) never sets the marker and never pages.
#
# Reuses the already-registered node_unreachable / node_reachable_again
# event kinds (RESILIENT-1098) rather than minting new ones — same semantics,
# different emitter + probe set.
#
# Usage:
#   scripts/ops/peer-deadman.sh              # one probe cycle
#   scripts/ops/peer-deadman.sh --dry-run    # probe + log only, never page
#
# CONFIG (env):
#   CHUMP_PEER_DEADMAN_PEER_HOST       hub hostname/tailnet name to probe (default: closetjunky)
#   CHUMP_PEER_DEADMAN_PORT            fleet-server health port (default: 7070)
#   CHUMP_PEER_DEADMAN_HEALTHZ_PATH    health path (default: /healthz)
#   CHUMP_PEER_DEADMAN_STATE_DIR       miss-count + marker dir (default: ~/.chump/peer-deadman)
#   CHUMP_PEER_DEADMAN_MISS_THRESHOLD  consecutive misses before paging (default: 2)
#   CHUMP_PEER_DEADMAN_TAILSCALE_BIN   tailscale binary (default: tailscale) — TEST hook
#   CHUMP_PEER_DEADMAN_SSH_BIN         ssh binary (default: ssh) — TEST hook
#   CHUMP_PEER_DEADMAN_CURL_BIN        curl binary (default: curl) — TEST hook
#   CHUMP_PEER_DEADMAN_PAGE_SINK       TEST hook: append page payloads here instead of DMing
#   CHUMP_AMBIENT_LOG                  override ambient.jsonl path
#
# Exit: always 0 (a probe failure is data, not a script failure).
# shellcheck shell=bash
set -uo pipefail

DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CHUMP_REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

PEER_HOST="${CHUMP_PEER_DEADMAN_PEER_HOST:-${CHUMP_HUB_TAILNET_HOST:-closetjunky}}"
PORT="${CHUMP_PEER_DEADMAN_PORT:-${CHUMP_FLEET_SERVER_PORT:-7070}}"
HEALTHZ_PATH="${CHUMP_PEER_DEADMAN_HEALTHZ_PATH:-/healthz}"
STATE_DIR="${CHUMP_PEER_DEADMAN_STATE_DIR:-$HOME/.chump/peer-deadman}"
MISS_THRESHOLD="${CHUMP_PEER_DEADMAN_MISS_THRESHOLD:-2}"
TAILSCALE_BIN="${CHUMP_PEER_DEADMAN_TAILSCALE_BIN:-tailscale}"
SSH_BIN="${CHUMP_PEER_DEADMAN_SSH_BIN:-ssh}"
CURL_BIN="${CHUMP_PEER_DEADMAN_CURL_BIN:-curl}"
SELF_NODE="${CHUMP_NODE_ID:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
PROVIDERS_ENV="${CHUMP_PROVIDERS_ENV:-$HOME/.chump/providers.env}"

mkdir -p "$STATE_DIR" 2>/dev/null || true
mkdir -p "$(dirname "$AMBIENT_LOG")" 2>/dev/null || true

log() { printf '%s [peer-deadman] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

LIB_AMBIENT="$REPO_ROOT/scripts/coord/lib/ambient-write.sh"
# shellcheck source=/dev/null
[[ -f "$LIB_AMBIENT" ]] && source "$LIB_AMBIENT"

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

emit() {  # kind, key=value ...
    local kind="$1"; shift
    local ts; ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    local extra="" kv k v
    for kv in "$@"; do
        k="${kv%%=*}"
        v="${kv#*=}"
        extra+=",\"${k}\":\"$(json_escape "$v")\""
    done
    local line="{\"ts\":\"$ts\",\"kind\":\"$kind\",\"emitter\":\"peer-deadman\"${extra}}"
    if command -v _ambient_write >/dev/null 2>&1; then
        _ambient_write "$AMBIENT_LOG" "$line"
    else
        printf '%s\n' "$line" >> "$AMBIENT_LOG" 2>/dev/null || true
    fi
}

# --- page path (mirrors offnode-deadman-watch.sh) ----------------------------
page() {  # kind, message
    local kind="$1" msg="$2"
    log "PAGE ($kind): $msg"
    if [[ -n "${CHUMP_PEER_DEADMAN_PAGE_SINK:-}" ]]; then
        printf '%s\tPAGE\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$kind" "$msg" \
            >> "$CHUMP_PEER_DEADMAN_PAGE_SINK" 2>/dev/null || true
        return 0
    fi
    (( DRY_RUN )) && { log "dry-run — not paging for real"; return 0; }
    [[ -f "$PROVIDERS_ENV" ]] && { set -a; . "$PROVIDERS_ENV"; set +a; }
    local notifier="$SCRIPT_DIR/../coord/lib/notify-operator.sh"
    if [[ -f "$notifier" ]]; then
        CHUMP_NOTIFY_KIND="$kind" CHUMP_NOTIFY_SEVERITY=halt \
            bash "$notifier" "🛑 [peer-deadman/$SELF_NODE] $msg" >/dev/null 2>&1 \
            && { log "paged via notify-operator"; return 0; }
    fi
    log "ERROR: no working page path — $kind went unpaged"
    return 1
}

# --- probes -------------------------------------------------------------------
probe_self_reachable() {
    "$TAILSCALE_BIN" status --self >/dev/null 2>&1
}
probe_tailscale() {
    "$TAILSCALE_BIN" ping -c 1 --timeout=5s "$PEER_HOST" >/dev/null 2>&1
}
probe_ssh() {
    "$SSH_BIN" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no "$PEER_HOST" true >/dev/null 2>&1
}
probe_http() {
    "$CURL_BIN" -sf -m 5 "http://${PEER_HOST}:${PORT}${HEALTHZ_PATH}" >/dev/null 2>&1
}

self_ok=0; probe_self_reachable && self_ok=1
if [[ "$self_ok" -eq 0 ]]; then
    log "WARN: self (slim) does not look tailnet-reachable right now — skipping peer grading this cycle (can't tell hub-dark from self-isolated)"
    # scanner-anchor: "kind":"peer_deadman_self_unreachable"  (RESILIENT-1901;
    # fires when this node's own tailscale check fails before it probes the
    # hub, so a self-network-blip is never misread as the hub being dark)
    emit peer_deadman_self_unreachable "self=$SELF_NODE" "peer=$PEER_HOST"
    exit 0
fi

tailscale_ok=0; probe_tailscale && tailscale_ok=1
ssh_ok=0; probe_ssh && ssh_ok=1
http_ok=0; probe_http && http_ok=1
peer_reachable=0
[[ "$tailscale_ok" -eq 1 || "$ssh_ok" -eq 1 || "$http_ok" -eq 1 ]] && peer_reachable=1

COUNT_FILE="$STATE_DIR/${PEER_HOST}.count"
MARK_FILE="$STATE_DIR/${PEER_HOST}.unreachable.marker"
prev_misses=0
[[ -f "$COUNT_FILE" ]] && prev_misses="$(cat "$COUNT_FILE" 2>/dev/null || echo 0)"
[[ "$prev_misses" =~ ^[0-9]+$ ]] || prev_misses=0

if [[ "$peer_reachable" -eq 1 ]]; then
    if [[ -f "$MARK_FILE" ]]; then
        # scanner-anchor: "kind":"node_reachable_again"  (RESILIENT-1098
        # kind, RESILIENT-1901 emitter — closes the escalation window opened
        # by this script's own node_unreachable below)
        emit node_reachable_again "peer=$PEER_HOST" "prior_misses=$prev_misses"
        rm -f "$MARK_FILE" 2>/dev/null || true
    fi
    echo 0 > "$COUNT_FILE" 2>/dev/null || true
    log "OK: hub ($PEER_HOST) reachable (tailscale=$tailscale_ok ssh=$ssh_ok http=$http_ok)"
    exit 0
fi

new_misses=$((prev_misses + 1))
echo "$new_misses" > "$COUNT_FILE" 2>/dev/null || true

if [[ "$new_misses" -lt "$MISS_THRESHOLD" ]]; then
    log "WARN: hub ($PEER_HOST) unreachable this cycle (miss $new_misses/$MISS_THRESHOLD, tailscale=$tailscale_ok ssh=$ssh_ok http=$http_ok) — below threshold, not paging"
    exit 0
fi

if [[ -f "$MARK_FILE" ]]; then
    log "hub ($PEER_HOST) still unreachable (miss $new_misses) — already paged, suppressing repeat"
    exit 0
fi

# scanner-anchor: "kind":"node_unreachable"  (RESILIENT-1098 kind,
# RESILIENT-1901 emitter — slim's direct probe of the hub crossed
# MISS_THRESHOLD consecutive cycles)
emit node_unreachable "peer=$PEER_HOST" "consecutive_misses=$new_misses" "dry_run=$DRY_RUN" \
    "tailscale_ok=$tailscale_ok" "ssh_ok=$ssh_ok" "http_ok=$http_ok"
: > "$MARK_FILE" 2>/dev/null || true
page node_unreachable "hub ($PEER_HOST) unreachable for ${new_misses} consecutive 5m cycles (tailscale=$tailscale_ok ssh=$ssh_ok http=$http_ok) — off-node probe from $SELF_NODE"
exit 0
