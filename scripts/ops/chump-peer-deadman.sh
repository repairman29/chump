#!/usr/bin/env bash
# chump-peer-deadman.sh — RESILIENT-1901: off-node deadman FROM slim, OF the hub.
#
# WHY THIS EXISTS. On 2026-10-29 ~14:30Z the hub (closetjunky) went dark and
# nobody was paged, because the only liveness watch on slim
# (fleet-health-sentinel.sh) runs --local — it heals/reports THIS node's own
# units and has no cross-node probe. A hub-wide wedge (or the box itself going
# dark) has no witness on slim.
#
# WHAT IT PROBES. Three independent signals for the hub (any ONE succeeding
# counts as reachable — a single blocked port must not read as "hub dark"):
#   1. `tailscale ping -c 1 <target>`
#   2. `ssh -o BatchMode=yes -o ConnectTimeout=5 <target> true`
#   3. `curl -fsS http://<target>:<port>/healthz` (hub's fleet-server)
#
# SELF-REACHABILITY (the constraint found 2026-10-30, RESILIENT-1901 notes):
# slim and the hub have been observed NOT able to reach each other over the
# tailnet even when both are healthy. A probe that can't tell "the hub is
# dark" apart from "MY OWN tailnet link is down" would page on every slim-side
# network blip. So this script also checks its own tailnet health
# (`tailscale status`) and REFUSES to page node_unreachable when slim's own
# link is down — it emits peer_deadman_self_unreachable instead (observational,
# not paged) so the operator can see which side broke.
#
# HYSTERESIS. State lives in a per-target miss-count file. Each cycle (5m,
# via chump-peer-deadman.timer) that ALL three probes fail increments the
# count; a recovery resets it. Only CHUMP_PEER_DEADMAN_MISS_THRESHOLD (default
# 2) consecutive misses — i.e. ~10 minutes at the 5m cadence — crosses into
# node_unreachable + one page. page_once semantics: exactly one page per
# outage, re-armed on recovery (a 5-day-stale hub must not re-page every
# cycle).
#
# PAGE PATH. Reuses scripts/coord/lib/notify-operator.sh with
# CHUMP_NOTIFY_SEVERITY=halt, which forces a page through the quiet gate
# (scripts/coord/operator-escalation-registry.txt) regardless of registry
# content — the same mechanism scripts/ops/offnode-deadman-watch.sh (RESILIENT-1247)
# uses. That script watches CJ over a GitHub-gist push/pull rendezvous from an
# always-on off-node box (cuphead); this one is a direct network probe FROM
# slim, for the case where slim itself is the only always-on witness.
#
# CONFIG (env, or ~/.chump/providers.env):
#   CHUMP_PEER_DEADMAN_TARGET        hub hostname/tailnet name to probe (default: closetjunky)
#   CHUMP_PEER_DEADMAN_HEALTHZ_PORT  hub fleet-server health port (default: 7070)
#   CHUMP_PEER_DEADMAN_MISS_THRESHOLD  consecutive misses before paging (default: 2 == ~10m @ 5m cadence)
#   CHUMP_PEER_DEADMAN_STATE_DIR     state dir (default: ~/.chump)
#   CHUMP_PEER_DEADMAN_TIMEOUT_S     per-probe timeout seconds (default: 5)
#
# TEST HOOKS (used by scripts/ci/test-peer-deadman.sh):
#   CHUMP_PEER_DEADMAN_TAILSCALE_BIN  path to a stubbed `tailscale`
#   CHUMP_PEER_DEADMAN_SSH_BIN        path to a stubbed `ssh`
#   CHUMP_PEER_DEADMAN_CURL_BIN       path to a stubbed `curl`
#   CHUMP_PEER_DEADMAN_PAGE_SINK      append page payloads here INSTEAD of DMing
#   CHUMP_AMBIENT_LOG                 override ambient.jsonl path
#
# Reversible: `systemctl --user disable --now chump-peer-deadman.timer`.
# shellcheck shell=bash
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
STATE_DIR="${CHUMP_PEER_DEADMAN_STATE_DIR:-$HOME/.chump}"
TARGET="${CHUMP_PEER_DEADMAN_TARGET:-closetjunky}"
PORT="${CHUMP_PEER_DEADMAN_HEALTHZ_PORT:-7070}"
THRESHOLD="${CHUMP_PEER_DEADMAN_MISS_THRESHOLD:-2}"
TIMEOUT_S="${CHUMP_PEER_DEADMAN_TIMEOUT_S:-5}"
WATCHER_NODE="${CHUMP_NODE_ID:-$(hostname -s 2>/dev/null || hostname)}"

TAILSCALE_BIN="${CHUMP_PEER_DEADMAN_TAILSCALE_BIN:-tailscale}"
SSH_BIN="${CHUMP_PEER_DEADMAN_SSH_BIN:-ssh}"
CURL_BIN="${CHUMP_PEER_DEADMAN_CURL_BIN:-curl}"

mkdir -p "$STATE_DIR" 2>/dev/null || true
MISS_FILE="$STATE_DIR/peer-deadman.${TARGET}.misses"
mark() { echo "$STATE_DIR/peer-deadman.alerted.$1"; }

log() { printf '%s [chump-peer-deadman] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

ambient_emit() {  # kind, extra_json_fragment
    local out="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
    mkdir -p "$(dirname "$out")" 2>/dev/null || true
    printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:-}" >> "$out" 2>/dev/null || true
}

page() {  # kind, message
    local kind="$1" msg="$2"
    log "PAGE ($kind): $msg"
    if [[ -n "${CHUMP_PEER_DEADMAN_PAGE_SINK:-}" ]]; then
        printf '%s\tPAGE\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$kind" "$msg" \
            >> "$CHUMP_PEER_DEADMAN_PAGE_SINK" 2>/dev/null || true
        return 0
    fi
    local notifier="$SELF_DIR/../coord/lib/notify-operator.sh"
    local providers_env="${CHUMP_PROVIDERS_ENV:-$HOME/.chump/providers.env}"
    [[ -f "$providers_env" ]] && { set -a; . "$providers_env"; set +a; }
    if [[ -f "$notifier" ]]; then
        # shellcheck disable=SC1090
        . "$notifier"
        CHUMP_NOTIFY_KIND="$kind" CHUMP_NOTIFY_SEVERITY=halt \
            notify_operator "🛑 [peer-deadman/$WATCHER_NODE] $msg" && return 0
    fi
    log "ERROR: no working page path — $kind went unpaged"
    return 1
}

page_once() {  # kind, message
    [[ -f "$(mark "$1")" ]] && { log "already alerted ($1) — suppressed"; return 0; }
    page "$1" "$2" && : > "$(mark "$1")"
}
clear_alert() { rm -f "$(mark "$1")" 2>/dev/null || true; }

# --- self-reachability: is SLIM's own tailnet link up? ------------------------
self_tailnet_ok=1
if command -v "$TAILSCALE_BIN" >/dev/null 2>&1 || [[ -x "$TAILSCALE_BIN" ]]; then
    if ! timeout "$TIMEOUT_S" "$TAILSCALE_BIN" status >/dev/null 2>&1; then
        self_tailnet_ok=0
    fi
fi

# --- probe the hub three ways; ANY success == reachable -----------------------
probe_ok=0
reasons=""

if command -v "$TAILSCALE_BIN" >/dev/null 2>&1 || [[ -x "$TAILSCALE_BIN" ]]; then
    if timeout "$TIMEOUT_S" "$TAILSCALE_BIN" ping -c 1 "$TARGET" >/dev/null 2>&1; then
        probe_ok=1; reasons+="tailscale_ping=ok "
    else
        reasons+="tailscale_ping=fail "
    fi
fi

if command -v "$SSH_BIN" >/dev/null 2>&1 || [[ -x "$SSH_BIN" ]]; then
    if timeout "$TIMEOUT_S" "$SSH_BIN" -o BatchMode=yes -o ConnectTimeout="$TIMEOUT_S" \
        -o StrictHostKeyChecking=no "$TARGET" true >/dev/null 2>&1; then
        probe_ok=1; reasons+="ssh=ok "
    else
        reasons+="ssh=fail "
    fi
fi

if command -v "$CURL_BIN" >/dev/null 2>&1 || [[ -x "$CURL_BIN" ]]; then
    if timeout "$TIMEOUT_S" "$CURL_BIN" -fsS -m "$TIMEOUT_S" "http://${TARGET}:${PORT}/healthz" >/dev/null 2>&1; then
        probe_ok=1; reasons+="healthz=ok "
    else
        reasons+="healthz=fail "
    fi
fi

reasons="${reasons% }"

# --- grade + act ----------------------------------------------------------------
if [[ "$self_tailnet_ok" -eq 0 ]]; then
    # Own link is down — any "hub unreachable" reading is untrustworthy. Record
    # it as an observational signal only (never paged) so the operator can see
    # which side actually broke, and do NOT touch the hub miss-counter: a blip
    # on slim's own link must not count toward paging the hub dark.
    ambient_emit "peer_deadman_self_unreachable" ",\"watcher\":\"${WATCHER_NODE}\",\"target\":\"${TARGET}\""
    log "WARN: own tailnet link appears down — skipping hub-liveness verdict this cycle ($reasons)"
    exit 0
fi

if [[ "$probe_ok" -eq 1 ]]; then
    misses=0
    echo 0 > "$MISS_FILE" 2>/dev/null || true
    if [[ -f "$(mark node_unreachable)" ]]; then
        ambient_emit "node_reachable" ",\"watcher\":\"${WATCHER_NODE}\",\"target\":\"${TARGET}\",\"probes\":\"${reasons}\""
        page "node_reachable" "hub ($TARGET) reachable again ($reasons)"
        clear_alert node_unreachable
    fi
    log "OK: hub ($TARGET) reachable ($reasons)"
    exit 0
fi

# all three probes failed — bump the miss counter
misses=0
[[ -f "$MISS_FILE" ]] && misses="$(cat "$MISS_FILE" 2>/dev/null || echo 0)"
[[ "$misses" =~ ^[0-9]+$ ]] || misses=0
misses=$((misses + 1))
echo "$misses" > "$MISS_FILE" 2>/dev/null || true

if [[ "$misses" -ge "$THRESHOLD" ]]; then
    ambient_emit "node_unreachable" ",\"watcher\":\"${WATCHER_NODE}\",\"target\":\"${TARGET}\",\"consecutive_misses\":${misses},\"probes\":\"${reasons}\""
    page_once "node_unreachable" "hub ($TARGET) unreachable for ${misses} consecutive cycles ($reasons) — fleet coordinator may be dark"
else
    log "WARN: hub ($TARGET) probe miss ${misses}/${THRESHOLD} ($reasons) — below page threshold"
fi
exit 0
