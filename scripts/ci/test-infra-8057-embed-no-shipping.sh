#!/usr/bin/env bash
# INFRA-8057: shipping organs are never enabled/kept on an embed-only (gpu-embed) node.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/scripts/ops/lib/organ-manifest-lib.sh"
fail=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

for u in chump-cj-worker.service chump-farmer.timer chump-merge-serializer.timer chump-armed-rebaser.timer \
  chump-integrator.timer chump-pr-approval.timer chump-pr-book-settle.timer chump-ci-flake-rerun.timer \
  chump-gap-closure-reconcile.timer chump-gap-drain.timer chump-nba-dispatch.timer chump-next-best-action.timer \
  chump-duty-officer.timer chump-effect-verifier.timer chump-faculty-collector.timer \
  chump-cascade-unblock-detector.timer chump-conflict-resolution-consumer.timer \
  chump-outcome-verify-heal-consumer.timer chump-board-cycle.timer chump-digest.timer; do
  chk "shipping: $u" "organ_is_shipping_organ $u"
done
for u in chump-almanac-liveness.timer chump-cargo-sweep-gc.service chump-disk-monitor.service \
  chump-node-converge.timer chump-oauth-refresh.timer chump-main-health-watchdog.service; do
  chk "not shipping: $u" "! organ_is_shipping_organ $u"
done

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/fleet/nodes"
echo '{"role_assigned": "gpu-embed"}' > "$T/fleet/nodes/embednode.json"
echo '{"role_assigned": "build-worker"}' > "$T/fleet/nodes/shipnode.json"
export CHUMP_STATE_DIR="$T"
chk "gpu-embed node detected" "CHUMP_ORGAN_MANIFEST_NODE=embednode organ_node_is_embed_only"
chk "other node not embed-only" "! CHUMP_ORGAN_MANIFEST_NODE=shipnode organ_node_is_embed_only"
chk "role=embed detected" "CHUMP_ORGAN_MANIFEST_NODE=shipnode CHUMP_NODE_ROLE=embed organ_node_is_embed_only"

# reconcile (check mode, stub systemctl): shipping organs must not be in the desired set on embed node.
STUB="$T/systemctl"; printf '#!/bin/sh\nexit 1\n' > "$STUB"; chmod +x "$STUB"
out="$(CHUMP_ORGAN_MANIFEST_NODE=embednode CHUMP_ORGAN_RECONCILE_SYSTEMCTL_BIN="$STUB" CHUMP_AMBIENT_LOG=/dev/null \
  bash "$ROOT/scripts/ops/organ-reconcile.sh" --check 2>&1)"
chk "reconcile --check does not demand armed-rebaser/farmer on embed node" \
  "! grep -Eq 'DRIFT.*(chump-farmer|chump-integrator|chump-pr-approval)' <<<\"\$out\""
exit $fail
