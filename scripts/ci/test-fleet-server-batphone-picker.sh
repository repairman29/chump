#!/usr/bin/env bash
# RESILIENT-2254: receipt that the hub binary (chump-fleet-server, :7070) serves
# the RESILIENT-1013 batphone routes worker.sh calls (GET /api/gaps/next,
# POST /api/gap/claim/{id}): 401 unauthed, 200 authed, lease row in state.db.
set -euo pipefail
cd "$(dirname "$0")/../.."
# Tests must not read the live store from the env.
unset CHUMP_STATE_DB
cargo test -p chump-fleet-server --test batphone_picker \
  --config 'env.CHUMP_STATE_DB.value=""' --config 'env.CHUMP_STATE_DB.force=true' -- --nocapture
cargo test -p chump-fleet-server --lib pick_and_claim_write_lease_row_resilient_2254 \
  --config 'env.CHUMP_STATE_DB.value=""' --config 'env.CHUMP_STATE_DB.force=true'
cargo test --bin chump cli_dispatch::gap_modes::remote_store_tests \
  --config 'env.CHUMP_STATE_DB.value=""' --config 'env.CHUMP_STATE_DB.force=true' -- --nocapture
bash -n scripts/dispatch/worker.sh
# RESILIENT-2285: verify _write_batphone_worktree_lease produces a valid worktree lease JSON
_tmp_wt="$(mktemp -d)"
trap 'rm -rf "$_tmp_wt"' EXIT
eval "$(awk '/^_write_batphone_worktree_lease\(\)/,/^}/' scripts/dispatch/worker.sh)"
_write_batphone_worktree_lease "$_tmp_wt" "RESILIENT-2285" "chump/test-branch" "cuphead-sess-1" 600
python3 - "$_tmp_wt/.chump-locks/cuphead-sess-1.json" "$_tmp_wt" <<'PYEOF'
import json, sys, time
d = json.load(open(sys.argv[1]))
assert d["gap_id"] == "RESILIENT-2285", d
assert d["session_id"] == "cuphead-sess-1", d
assert d["worktree"] == sys.argv[2], d
assert d["branch"] == "chump/test-branch", d
assert d["expires_at"] > time.time() + 500, d
PYEOF

# RESILIENT-2285 offline hub failover contract:
#   - unreachable hub (connection refused) -> rc=2 (eligible for local state.db failover)
#   - reachable hub returning HTTP 200 {"gap":null} -> rc=1 (empty queue, NO local failover)
#   - reachable hub returning HTTP 401 -> rc=1 (auth error, NO local failover)
log() { printf '%s\n' "$*"; }
AGENT_ID=1
CHUMP_SESSION_ID="cuphead-sess-1"
FLEET_PRIORITY_FILTER="P0,P1"
FLEET_EFFORT_FILTER="xs,s,m"
eval "$(awk '/^remote_pick_and_claim_gap\(\)/,/^}/' scripts/dispatch/worker.sh)"

_out_json="$_tmp_wt/out.json"
_rc=0
CHUMP_GAP_API_URL="http://127.0.0.1:1" remote_pick_and_claim_gap "$_out_json" || _rc=$?
[[ "$_rc" -eq 2 ]] || { echo "FAIL: expected rc=2 on unreachable hub, got $_rc" >&2; exit 1; }

python3 - "$_tmp_wt" <<'PYEOF' &
import http.server, json, socketserver, sys
wt = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.headers.get("Authorization") == "Bearer bad":
            self.send_response(401); self.end_headers(); self.wfile.write(b'{"error":"unauthorized"}'); return
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers()
        self.wfile.write(json.dumps({"gap": None}).encode())
with socketserver.TCPServer(("127.0.0.1", 0), H) as srv:
    open(f"{wt}/port", "w").write(str(srv.server_address[1]))
    srv.handle_request()
    srv.handle_request()
PYEOF
_srv_pid=$!
for _ in $(seq 1 30); do [[ -s "$_tmp_wt/port" ]] && break; sleep 0.1; done
_port="$(cat "$_tmp_wt/port")"

_rc=0
CHUMP_GAP_API_URL="http://127.0.0.1:${_port}" remote_pick_and_claim_gap "$_out_json" || _rc=$?
[[ "$_rc" -eq 1 ]] || { echo "FAIL: expected rc=1 on HTTP 200 empty gap, got $_rc" >&2; exit 1; }

_rc=0
CHUMP_GAP_API_URL="http://127.0.0.1:${_port}" CHUMP_GAP_API_TOKEN="bad" remote_pick_and_claim_gap "$_out_json" 2>/dev/null || _rc=$?
[[ "$_rc" -eq 1 ]] || { echo "FAIL: expected rc=1 on HTTP 401, got $_rc" >&2; exit 1; }
wait "$_srv_pid" 2>/dev/null || true

echo "OK: fleet-server batphone picker+claim+preflight+cli+sidecar+failover receipt" 
