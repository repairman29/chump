#!/usr/bin/env bash
# rca-ack-status.sh (INFRA-2018) — list which sessions have acked mandatory
# session-start docs (chump ack-rca DATE). Source: .chump-locks/acks/*.json.
# Falls back to session_id when no role aliases are recorded.
# Usage: rca-ack-status.sh [DATE]   (default: all dates)
set -euo pipefail
ROOT="$(git rev-parse --git-common-dir 2>/dev/null | xargs -I{} dirname {} 2>/dev/null || pwd)"
LOCKS="${CHUMP_LOCKS_DIR:-$ROOT/.chump-locks}"
DIR="$LOCKS/acks"
FILTER="${1:-}"
[[ -d "$DIR" ]] || { echo "(no acks recorded: $DIR missing)"; exit 0; }
python3 - "$DIR" "$FILTER" <<'PY'
import glob, json, sys, os
d, flt = sys.argv[1], sys.argv[2]
rows = []
for f in sorted(glob.glob(os.path.join(d, "*.json"))):
    try:
        r = json.load(open(f))
    except Exception:
        continue
    if flt and r.get("date") != flt:
        continue
    who = ",".join(r.get("role_aliases") or []) or r.get("session_id", "?")
    rows.append((r.get("date", "?"), who, r.get("session_id", "?"), r.get("ts", "?"), r.get("note", "")))
if not rows:
    print("(no acks match)")
for date, who, sid, ts, note in rows:
    print(f"ACKED  {date}  {who}  session={sid}  {ts}  {note}".rstrip())
PY
