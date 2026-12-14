#!/usr/bin/env bash
# scripts/ops/ap0-nat-watchdog.sh — INFRA-9750
#
# closetjunky serves the ap0 Wi-Fi AP (create_ap, 192.168.12.0/24) used by the
# werner anchor (192.168.12.199). If the NAT MASQUERADE rule or the DNS
# :53 -> :5354 redirect is lost (create_ap restart, netfilter flush), werner
# drops off Tailscale. This watchdog checks both rules and self-heals them.
#
# Usage: bash scripts/ops/ap0-nat-watchdog.sh [--dry-run]
#   exit 0 = rules intact or repaired; 1 = repair failed; 2 = ap0 absent (skipped)
# Env (all overridable for tests):
#   AP0_IFACE (ap0)  AP0_SUBNET (192.168.12.0/24)  AP0_UPLINK (auto: default route dev)
#   AP0_DNS_PORT (5354)  AP0_IPTABLES (iptables)  AP0_SKIP_IFACE_CHECK (unset)
#   AP0_AMBIENT (.chump-locks/ambient.jsonl)
set -euo pipefail

IFACE="${AP0_IFACE:-ap0}"
SUBNET="${AP0_SUBNET:-192.168.12.0/24}"
DNS_PORT="${AP0_DNS_PORT:-5354}"
IPT="${AP0_IPTABLES:-iptables}"
AMBIENT="${AP0_AMBIENT:-.chump-locks/ambient.jsonl}"
DRY=0
[[ "${1:-}" == "--dry-run" ]] && DRY=1

emit() { # kind detail
    mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null || true
    printf '{"ts":"%s","kind":"%s","detail":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >>"$AMBIENT" 2>/dev/null || true
}

if [[ -z "${AP0_SKIP_IFACE_CHECK:-}" ]] && ! ip link show "$IFACE" >/dev/null 2>&1; then
    echo "ap0-nat-watchdog: $IFACE absent; skipping"
    exit 2
fi

UPLINK="${AP0_UPLINK:-$(ip route show default 2>/dev/null | awk '/default/{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')}"

rc=0
ensure() { # table chain description rule...
    local table="$1" chain="$2" desc="$3"; shift 3
    if "$IPT" -t "$table" -C "$chain" "$@" 2>/dev/null; then
        echo "ok: $desc"
        return
    fi
    echo "MISSING: $desc"
    emit ap0_nat_rule_missing "$desc"
    if [[ $DRY -eq 1 ]]; then return; fi
    if "$IPT" -t "$table" -A "$chain" "$@"; then
        echo "repaired: $desc"
        emit ap0_nat_rule_repaired "$desc"
    else
        echo "FAILED to repair: $desc"
        rc=1
    fi
}

if [[ -n "$UPLINK" ]]; then
    ensure nat POSTROUTING "masquerade $SUBNET via $UPLINK" -s "$SUBNET" -o "$UPLINK" -j MASQUERADE
else
    echo "no default-route uplink; cannot check MASQUERADE"; rc=1
fi
ensure nat PREROUTING "dns udp 53->$DNS_PORT on $IFACE" -i "$IFACE" -p udp --dport 53 -j REDIRECT --to-ports "$DNS_PORT"
ensure nat PREROUTING "dns tcp 53->$DNS_PORT on $IFACE" -i "$IFACE" -p tcp --dport 53 -j REDIRECT --to-ports "$DNS_PORT"
exit $rc
