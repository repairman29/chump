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
echo "OK: fleet-server batphone picker+claim+preflight+cli+sidecar receipt" 
