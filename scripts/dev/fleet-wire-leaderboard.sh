#!/usr/bin/env bash
# CREDIBLE-081: fleet-wire broadcast observability leaderboard.
# Rust-First-Bypass: read-only reporting glue over ambient.jsonl (no canonical-state mutation).
#
# Usage:
#   scripts/dev/fleet-wire-leaderboard.sh [--window 24h] [--json] [--threshold 5]
#
# One row per broadcast subject (chump.events.<kind>):
#   emits | unique_emitters | consumer_acks | zero_consumer_streak
# A broadcast is an ambient event carrying an `event` field (INTENT, HANDOFF,
# STUCK, DONE, WARN, ALERT, FEEDBACK) emitted by scripts/coord/broadcast.sh.
# A consumer ack is ANY other ambient event, from a DIFFERENT session, whose
# corr_id or parent_corr_id equals the broadcast's corr_id (EFFECTIVE-028).
# Streak = trailing run of consecutive broadcasts from one (subject, sender)
# with zero acks. Streak >= threshold (default 5) => ZERO_CONSUMER alert.
#
# Pure read tool. The ONLY write is opt-in: CHUMP_FLEET_WIRE_ALERT_EMIT=1
# appends kind=fleet_wire_zero_consumer to ambient.jsonl (deduped per sender+last ts).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CHUMP_REPO:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
AMBIENT_FILE="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"

WINDOW="24h"
JSON_OUT=0
THRESHOLD=5

while [[ $# -gt 0 ]]; do
    case "$1" in
        --window) WINDOW="${2:-24h}"; shift 2 ;;
        --json) JSON_OUT=1; shift ;;
        --threshold) THRESHOLD="${2:-5}"; shift 2 ;;
        -h|--help)
            sed -n 2,18p "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "[fleet-wire-leaderboard] ERROR: unknown argument: $1" >&2; exit 1 ;;
    esac
done

# scanner-anchor: "kind":"fleet_wire_zero_consumer"
python3 - "$AMBIENT_FILE" "$WINDOW" "$JSON_OUT" "$THRESHOLD" "${CHUMP_FLEET_WIRE_ALERT_EMIT:-0}" <<'PY'
import datetime, json, pathlib, re, sys

ambient = pathlib.Path(sys.argv[1])
window = sys.argv[2]
json_out = sys.argv[3] == "1"
threshold = int(sys.argv[4])
emit = sys.argv[5] == "1"

BROADCAST_EVENTS = {"INTENT", "HANDOFF", "STUCK", "DONE", "WARN", "ALERT", "FEEDBACK"}
m = re.match(r"^(\d+)([smhd])$", window.strip())
secs = int(m.group(1)) * {"s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)] if m else 86400
now = datetime.datetime.now(datetime.timezone.utc)
cutoff = now - datetime.timedelta(seconds=secs)

def pts(raw):
    try:
        s = str(raw).strip()
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        d = datetime.datetime.fromisoformat(s)
        return d if d.tzinfo else d.replace(tzinfo=datetime.timezone.utc)
    except Exception:
        return None

events, prior_alerts = [], set()
if ambient.is_file():
    for line in ambient.read_text(errors="replace").splitlines():
        try:
            ev = json.loads(line)
        except Exception:
            continue
        if not isinstance(ev, dict):
            continue
        if ev.get("kind") == "fleet_wire_zero_consumer":
            prior_alerts.add((ev.get("subject"), ev.get("sender"), ev.get("last_broadcast_ts")))
            continue
        d = pts(ev.get("ts"))
        if d is None or d < cutoff:
            continue
        events.append((d, ev))
events.sort(key=lambda x: x[0])

def sender(ev):
    return str(ev.get("session") or ev.get("source_session") or "unknown")

# corr_id -> set of sessions that referenced it
refs = {}
for _, ev in events:
    for f in ("corr_id", "parent_corr_id"):
        c = ev.get(f)
        if c:
            refs.setdefault(str(c), []).append(sender(ev))

subjects = {}  # subject -> {"emits":[], "senders":set, "acks":int}
by_pair = {}   # (subject, sender) -> [(ts, acked_bool)]
for d, ev in events:
    if ev.get("event") not in BROADCAST_EVENTS:
        continue
    kind = str(ev.get("kind") or ev["event"]).lower()
    subj = f"chump.events.{kind}"
    snd = sender(ev)
    corr = ev.get("corr_id")
    acks = sum(1 for s in refs.get(str(corr), []) if s != snd) if corr else 0
    # the broadcast itself references its own corr_id from `snd`; replies from
    # other sessions are the only ones counted above.
    row = subjects.setdefault(subj, {"emits": 0, "senders": set(), "acks": 0})
    row["emits"] += 1
    row["senders"].add(snd)
    row["acks"] += acks
    by_pair.setdefault((subj, snd), []).append((ev.get("ts"), acks > 0))

streaks = {}
alerts = []
for (subj, snd), lst in by_pair.items():
    n = 0
    for _, acked in reversed(lst):
        if acked:
            break
        n += 1
    streaks[subj] = max(streaks.get(subj, 0), n)
    if n >= threshold:
        alerts.append({"subject": subj, "sender": snd, "streak": n, "last_broadcast_ts": lst[-1][0]})

rows = []
for subj, r in sorted(subjects.items(), key=lambda kv: -kv[1]["emits"]):
    rows.append({
        "subject": subj,
        "emits_24h": r["emits"],
        "unique_emitters": len(r["senders"]),
        "consumer_acks_24h": r["acks"],
        "zero_consumer_streak_24h": streaks.get(subj, 0),
        "status": "ZERO_CONSUMER" if streaks.get(subj, 0) >= threshold else "OK",
    })

if emit and alerts:
    ts = now.strftime("%Y-%m-%dT%H:%M:%SZ")
    with ambient.open("a", encoding="utf-8") as f:
        for a in alerts:
            if (a["subject"], a["sender"], a["last_broadcast_ts"]) in prior_alerts:
                continue
            f.write(json.dumps({"ts": ts, "kind": "fleet_wire_zero_consumer", "window": window, **a}) + "\n")

if json_out:
    print(json.dumps({"window": window, "threshold": threshold, "rows": rows, "alerts": alerts}, indent=2))
else:
    print(f"# Fleet-Wire Broadcast Leaderboard (window={window}, alert streak>={threshold})")
    print(f"{'SUBJECT':<32} {'EMITS':>6} {'EMITTERS':>9} {'ACKS':>6} {'STREAK':>7} STATUS")
    print("-" * 78)
    for r in rows:
        print(f"{r['subject']:<32} {r['emits_24h']:>6} {r['unique_emitters']:>9} "
              f"{r['consumer_acks_24h']:>6} {r['zero_consumer_streak_24h']:>7} {r['status']}")
PY
