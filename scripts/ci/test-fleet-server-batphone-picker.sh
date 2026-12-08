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
echo "OK: fleet-server batphone picker+claim receipt"
