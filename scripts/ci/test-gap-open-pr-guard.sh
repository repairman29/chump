#!/usr/bin/env bash
# RESILIENT-2260: fixture for gap-open-pr-guard.sh (guard/audit) + worker wiring.
set -uo pipefail
cd "$(dirname "$0")/../.."
G=scripts/coord/gap-open-pr-guard.sh
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_STATE_DB="$T/s.db" CHUMP_AMBIENT_LOG="$T/amb.jsonl"
sqlite3 "$CHUMP_STATE_DB" "CREATE TABLE gap_prs(gap_id TEXT,pr_number INTEGER,head_sha TEXT,opened_at INTEGER,state TEXT DEFAULT 'open',multi_ok INTEGER DEFAULT 0,PRIMARY KEY(gap_id,pr_number));
INSERT INTO gap_prs VALUES('A-1',10,'x',0,'open',0),('B-2',20,'x',0,'closed',0),('C-3',30,'x',0,'open',0),('C-3',31,'x',0,'open',0);"
f=0
bash "$G" guard A-1 2>/dev/null && { echo "FAIL: A-1 not refused"; f=1; }
bash "$G" guard B-2 2>/dev/null || { echo "FAIL: B-2 refused"; f=1; }
CHUMP_CLAIM_ALLOW_DUPLICATE_PR=1 bash "$G" guard A-1 2>/dev/null && { echo "FAIL: env override honoured"; f=1; }
out="$(bash "$G" audit)" && { echo "FAIL: audit passed with dup"; f=1; }
[[ "$out" == C-3* ]] || { echo "FAIL: audit output: $out"; f=1; }
grep -q ship_refused_open_pr "$T/amb.jsonl" || { echo "FAIL: no refusal event"; f=1; }
grep -q 'gap-open-pr-guard.sh" guard' scripts/dispatch/worker.sh || { echo "FAIL: worker not wired"; f=1; }
(( f == 0 )) && echo "PASS"; exit $f
