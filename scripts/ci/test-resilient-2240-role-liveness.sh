#!/usr/bin/env bash
# RESILIENT-2240 AC1: fleet-role-liveness fails loud when a manifest role has zero live nodes.
set -uo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
F=0; ok(){ echo "  ok: $1"; }; bad(){ echo "  FAIL: $1"; F=$((F+1)); }
cat > "$T/manifest.txt" <<M
enabled chump-pr-lander.timer role=brain home=cuphead
enabled chump-pr-approval.timer role=brain home=cuphead
enabled chump-worker.timer role=muscle home=closetjunky
M
stub(){ printf '#!/usr/bin/env bash\ncat <<S\n%s\nS\n' "$1" > "$T/tailscale"; chmod +x "$T/tailscale"; }
run(){ CHUMP_TAILSCALE_BIN="$T/tailscale" CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_ROLE_LIVENESS_NOTIFY=0 \
  bash "$R/scripts/ops/fleet-role-liveness.sh" --manifest "$T/manifest.txt" --self closetjunky; }

stub "100.1.1.1 closetjunky u linux -
100.1.1.2 cuphead u linux offline, last seen 38d ago"
run >/dev/null 2>&1; [[ $? -eq 1 ]] && ok "brain dead -> exit 1" || bad "expected exit 1"
grep -q '"kind":"fleet_role_no_live_node".*"role":"brain"' "$T/amb.jsonl" && ok "event emitted" || bad "no event"
grep -q '"role":"muscle"' "$T/amb.jsonl" && bad "muscle falsely dead" || ok "muscle live (self)"

: > "$T/amb.jsonl"
stub "100.1.1.1 closetjunky u linux -
100.1.1.2 cuphead u linux active; direct 1.2.3.4:41641"
run >/dev/null 2>&1; [[ $? -eq 0 ]] && ok "all live -> exit 0" || bad "expected exit 0"
[[ ! -s "$T/amb.jsonl" ]] && ok "no event when live" || bad "spurious event"

stub "100.1.1.1 closetjunky u linux -"
run >/dev/null 2>&1; [[ $? -eq 1 ]] && ok "absent node counts dead" || bad "absent should be dead"
[[ $F -eq 0 ]] && echo "PASS" || { echo "FAILED $F"; exit 1; }
