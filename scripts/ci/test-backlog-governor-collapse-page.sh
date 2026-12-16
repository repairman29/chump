#!/usr/bin/env bash
# INFRA-8175: governor slice-collapse keeper + page-only-on-decay smoke test.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
LOCKS="$T/.chump-locks"; DB="$LOCKS/state.db"; mkdir -p "$LOCKS"
tick() {
  env -u CHUMP_STORE_API_URL REPO_ROOT="$ROOT" CHUMP_LOCKS_DIR="$LOCKS" CHUMP_STATE_DB="$DB" \
    CHUMP_AMBIENT_LOG="$LOCKS/ambient.jsonl" CHUMP_BACKLOG_GOVERNOR_WORKTREE_REAP=0 \
    bash "$ROOT/scripts/coord/backlog-governor.sh" "$@"
}

# TEST 1: basic happy path — dry-run finds 1 candidate, --apply collapses it, spine untouched
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('X-1','umbrella','decomposed','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('X-2','part a (X-1 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('INFRA-8178','spine (X-1 slice)','open','P0','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
out="$(tick --dry-run)"
echo "$out" | grep -q '"slice_collapse_candidates":1' || { echo "FAIL T1 dry candidates: $out"; exit 1; }
echo "$out" | grep -q '"operator_paged":true' || { echo "FAIL T1 expected stall page: $out"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='X-2'")" == open ]] || { echo "FAIL T1 dry mutated"; exit 1; }
tick --apply >/dev/null
[[ "$(sqlite3 "$DB" "select status from gaps where id='X-2'")" == superseded ]] || { echo "FAIL T1 not collapsed"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='X-1'")" == open ]] || { echo "FAIL T1 parent not reopened"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='INFRA-8178'")" == open ]] || { echo "FAIL T1 spine touched"; exit 1; }

# TEST 2: --apply --dry-run together should NOT mutate (drop-not-dry_run catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('Y-1','umbrella','decomposed','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('Y-2','slice (Y-1 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
out="$(tick --apply --dry-run)"
echo "$out" | grep -q '"slice_collapse_candidates":1' || { echo "FAIL T2 dry-apply candidates: $out"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='Y-2'")" == open ]] || { echo "FAIL T2 --apply --dry-run mutated DB"; exit 1; }

# TEST 3: in_progress slice with ACTIVE LEASE should NOT be healed or collapsed (drop st=="open" catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('Z-1','umbrella','decomposed','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('Z-2','in_prog_slice (Z-1 slice)','in_progress','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('Z-3','done_slice (Z-1 slice)','done','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
# Give Z-2 an active lease so it won't be healed
echo "{\"gap_id\":\"Z-2\",\"expires_at\":\"2099-01-01T00:00:00Z\"}" > "$LOCKS/claim-Z-2.json"
out="$(tick --dry-run)"
echo "$out" | grep -q '"slice_collapse_candidates":0' || { echo "FAIL T3 should find 0 candidates: $out"; exit 1; }
tick --apply >/dev/null
[[ "$(sqlite3 "$DB" "select status from gaps where id='Z-2'")" == in_progress ]] || { echo "FAIL T3 in_progress with lease collapsed"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='Z-3'")" == done ]] || { echo "FAIL T3 done collapsed"; exit 1; }

# TEST 4: gap that is both a slice AND a parent should not be collapsed (drop parents-filter catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('W-0','grandparent','decomposed','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('W-1','slice_parent (W-0 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('W-2','child (W-1 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
out="$(tick --dry-run)"
# W-1 is a candidate (open slice of W-0), but W-2 is also a candidate (open slice of W-1)
# After filtering, W-1 should be removed because it's a parent, leaving only W-2
echo "$out" | grep -q '"slice_collapse_candidates":1' || { echo "FAIL T4 should find 1 candidate (only W-2): $out"; exit 1; }
tick --apply >/dev/null
# W-1 should not be collapsed (it's a parent), but W-2 should be
[[ "$(sqlite3 "$DB" "select status from gaps where id='W-1'")" == open ]] || { echo "FAIL T4 parent slice was collapsed"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='W-2'")" == superseded ]] || { echo "FAIL T4 child slice not collapsed"; exit 1; }

# TEST 5: orphan slice (parent doesn't exist) should NOT collapse (drop parent-exists catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('V-1','orphan (NONEXISTENT-99 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
out="$(tick --dry-run)"
echo "$out" | grep -q '"slice_collapse_candidates":0' || { echo "FAIL T5 orphan should not collapse: $out"; exit 1; }

# TEST 6: parent with status 'done' should be reopened, not ignored (drop decomposed-check catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('U-1','done_parent','done','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');
INSERT INTO gaps VALUES ('U-2','slice (U-1 slice)','open','P2','', '2020-01-01T00:00:00Z','2020-01-01T00:00:00Z');"
out="$(tick --apply)"
[[ "$(sqlite3 "$DB" "select status from gaps where id='U-2'")" == superseded ]] || { echo "FAIL T6 slice not collapsed"; exit 1; }
[[ "$(sqlite3 "$DB" "select status from gaps where id='U-1'")" == done ]] || { echo "FAIL T6 done parent should NOT be reopened: $out"; exit 1; }

# TEST 7: net-burn-negative paging (delete net_burn<0 branch catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('T-1','gap1','done','P2','', '$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('T-2','gap2','done','P2','', '$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('T-3','gap3','open','P2','', '$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('T-4','gap4','open','P2','', '$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('T-5','gap5','open','P2','', '$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)');"
out="$(tick --dry-run)"
echo "$out" | grep -q '"net_burn_24h":-[123]' || { echo "FAIL T7 net burn should be negative: $out"; exit 1; }
echo "$out" | grep -q '"page_reason":"net_burn_negative' || { echo "FAIL T7 should page on net_burn_negative: $out"; exit 1; }
echo "$out" | grep -q '"operator_paged":true' || { echo "FAIL T7 operator_paged should be true: $out"; exit 1; }

# TEST 8: net-burn-positive with ships should NOT page (stall-without-shipped==0 catch)
rm "$DB"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT, updated_at TEXT);
INSERT INTO gaps VALUES ('S-1','gap1','done','P2','', '$(date -u -d '-48 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('S-2','gap2','done','P2','', '$(date -u -d '-48 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('S-3','gap3','done','P2','', '$(date -u -d '-48 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-23 hours' +%Y-%m-%dT%H:%M:%SZ)');
INSERT INTO gaps VALUES ('S-4','gap4','open','P2','', '$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)','$(date -u -d '-10 hours' +%Y-%m-%dT%H:%M:%SZ)');"
out="$(tick --dry-run)"
echo "$out" | grep -q '"net_burn_24h":[1-9]' || { echo "FAIL T8 net burn should be positive: $out"; exit 1; }
echo "$out" | grep -q '"page_reason":""' || { echo "FAIL T8 should NOT page on positive burn: $out"; exit 1; }
echo "$out" | grep -q '"operator_paged":false' || { echo "FAIL T8 operator_paged should be false: $out"; exit 1; }

echo "PASS"
