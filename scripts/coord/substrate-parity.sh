#!/usr/bin/env bash
# INFRA-3618 (S1): parity report between state.db `gaps` and shared_gaps
# (self-hosted PostgREST). Read-only. Feeds the S2 gate.
# Usage: substrate-parity.sh [--db .chump/state.db] [--limit N]
# Env: CHUMP_TEAM_URL, CHUMP_TEAM_API_KEY (e.g. http://127.0.0.1:3000)
set -euo pipefail
DB=".chump/state.db"; LIMIT=100000
while [ $# -gt 0 ]; do case "$1" in --db) DB="$2"; shift 2;; --limit) LIMIT="$2"; shift 2;; *) echo "unknown arg $1" >&2; exit 2;; esac; done
: "${CHUMP_TEAM_URL:?CHUMP_TEAM_URL unset}"; : "${CHUMP_TEAM_API_KEY:?CHUMP_TEAM_API_KEY unset}"
python3 - "$DB" "$LIMIT" <<'PY'
import json, os, sqlite3, sys, urllib.request
db, limit = sys.argv[1], int(sys.argv[2])
url = os.environ["CHUMP_TEAM_URL"].rstrip("/") + f"/rest/v1/shared_gaps?select=id,title,priority,effort,status,closed_pr&limit={limit}"
key = os.environ["CHUMP_TEAM_API_KEY"]
req = urllib.request.Request(url, headers={"apikey": key, "Authorization": f"Bearer {key}"})
remote = {r["id"]: r for r in json.load(urllib.request.urlopen(req, timeout=20))}
c = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
smap = lambda s: {"open":"open","claimed":"claimed","in_progress":"claimed","blocked":"blocked","done":"shipped","shipped":"shipped"}.get(s, "superseded")
local = {r[0]: r for r in c.execute("select id,title,priority,effort,status,closed_pr from gaps")}
drift = {"title":0,"priority":0,"effort":0,"status":0,"closed_pr":0}
missing_remote = [i for i in local if i not in remote]
for i, r in remote.items():
    l = local.get(i)
    if not l: continue
    if l[1] != r["title"]: drift["title"] += 1
    if l[2] != r["priority"]: drift["priority"] += 1
    if l[3] != r["effort"]: drift["effort"] += 1
    if smap(l[4]) != r["status"]: drift["status"] += 1
    if (l[5] or None) != r["closed_pr"]: drift["closed_pr"] += 1
both = len(remote) - len([i for i in remote if i not in local])
print(f"state.db rows={len(local)} shared_gaps rows={len(remote)} shadowed_present={both}")
print(f"local-only (not yet shadowed)={len(missing_remote)} remote-only={len([i for i in remote if i not in local])}")
print("per-field drift (rows present in both):", json.dumps(drift))
PY
