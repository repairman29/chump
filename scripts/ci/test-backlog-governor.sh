#!/usr/bin/env bash
# test-backlog-governor.sh — INFRA-8175: collapse-keeper, paging, silence on net-burn-positive.
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
G="$REPO_ROOT/scripts/coord/backlog-governor.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/locks"
DB="$T/locks/state.db"
sqlite3 "$DB" "CREATE TABLE gaps(id TEXT, title TEXT, status TEXT, priority TEXT, notes TEXT, created_at TEXT);
INSERT INTO gaps VALUES('A-1','umbrella','decomposed','P1','', '2020-01-01');
INSERT INTO gaps VALUES('A-2','part (A-1 slice)','open','P2','', '2020-01-01');
INSERT INTO gaps VALUES('R-1','RESILIENT: PR cluster stuck - 3 PRs blocked >2h','open','P1','', '2020-01-01');
INSERT INTO gaps VALUES('R-2','RESILIENT: PR cluster stuck - 5 PRs blocked >2h','open','P1','', '2020-01-01');"
export CHUMP_LOCKS_DIR="$T/locks" CHUMP_STATE_DB="$DB" CHUMP_AMBIENT_LOG="$T/locks/ambient.jsonl" REPO_ROOT="$T"
FAIL=0; chk(){ if [ "$2" = "$3" ]; then echo "[PASS] $1"; else echo "[FAIL] $1 ($2 != $3)"; FAIL=1; fi; }
bash "$G" --apply >/dev/null
chk slice-superseded "$(sqlite3 "$DB" "select status from gaps where id='A-2'")" superseded
chk parent-reopened "$(sqlite3 "$DB" "select status from gaps where id='A-1'")" open
chk dup-kept-lowest "$(sqlite3 "$DB" "select status from gaps where id='R-1'")" open
chk dup-superseded "$(sqlite3 "$DB" "select status from gaps where id='R-2'")" superseded
chk backup-rows "$(sqlite3 "$DB" "select count(*) from _backlog_governor_backup")" 3
chk pages-on-stall "$(grep -c backlog_governor_page "$T/locks/ambient.jsonl")" 1
# net-burn-positive => silent
sqlite3 "$DB" "INSERT INTO gaps VALUES('S-1','shipped','done','P2','','2020-01-01'); UPDATE gaps SET created_at='2020-01-01'"
sqlite3 "$DB" "ALTER TABLE gaps ADD COLUMN closed_at TEXT; UPDATE gaps SET closed_at=strftime('%Y-%m-%dT%H:%M:%SZ','now') WHERE id='S-1'"
: > "$T/locks/ambient.jsonl"
bash "$G" --apply >/dev/null
chk silent-when-positive "$(grep -c backlog_governor_page "$T/locks/ambient.jsonl")" 0
exit $FAIL
