#!/usr/bin/env bash
# INFRA-8175: governor slice-collapse keeper + page-only-on-decay smoke test.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
LOCKS="$T/.chump-locks"; DB="$LOCKS/state.db"; mkdir -p "$LOCKS"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('X-1','umbrella','decomposed','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('X-2','part a (X-1 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('INFRA-8178','spine (X-1 slice)','open','P0','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
tick() {
  env -u CHUMP_STORE_API_URL REPO_ROOT="$ROOT" CHUMP_LOCKS_DIR="$LOCKS" CHUMP_STATE_DB="$DB" \
    CHUMP_AMBIENT_LOG="$LOCKS/ambient.jsonl" CHUMP_BACKLOG_GOVERNOR_WORKTREE_REAP=0 \
    bash "$ROOT/scripts/coord/backlog-governor.sh" "$@"
}
out="$(tick --dry-run)"
echo "$out" | grep -q '"slice_collapse_candidates":1' || { echo "FAIL dry candidates: $out"; exit 1; }
echo "$out" | grep -q '"operator_paged":true' || { echo "FAIL expected stall page: $out"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='X-2'")" == open ]] || { echo "FAIL dry mutated"; exit 1; }
tick --apply >/dev/null
[[ "$(sqlite3 "$DB" "select status from gaps where id='X-2'")" == superseded ]] || { echo "FAIL not collapsed"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='X-1'")" == open ]] || { echo "FAIL parent not reopened"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='INFRA-8178'")" == open ]] || { echo "FAIL spine touched"; exit 1; }
echo "PASS"
