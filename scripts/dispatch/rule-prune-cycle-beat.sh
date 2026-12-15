#!/usr/bin/env bash
# rule-prune-cycle-beat.sh — ZERO-WASTE-125 AC3, scheduled by
# chump-rule-prune-cycle.timer (weekly). Closes the proposal -> consensus ->
# deletion loop end to end:
#   1. scripts/coord/rule-prune-cycle.sh --propose --broadcast files a real
#      FEEDBACK kind=proposal (subject "rule-prune:<rule_id>") per delete
#      candidate.
#   2. The existing deliberator (scripts/coord/deliberator-loop.sh, already
#      scheduled) tallies votes and emits kind=consensus_result{corr_id,verdict}.
#   3. This beat scans ambient.jsonl for PASSED consensus_result events whose
#      originating proposal subject is "rule-prune:<id>", and — once per
#      rule_id (idempotent via a seen-set keyed on corr_id) — calls
#      rule-prune-cycle.sh --on-passed <id> --file-gap to actually file the
#      deletion gap via `chump gap reserve`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-${CHUMP_REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}}"
LOCKS_DIR="${CHUMP_LOCKS_DIR:-$REPO_ROOT/.chump-locks}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-$LOCKS_DIR/ambient.jsonl}"
PRUNE_CYCLE="${PRUNE_CYCLE_BIN:-$SCRIPT_DIR/../coord/rule-prune-cycle.sh}"
WINDOW="${RULE_PRUNE_WINDOW:-30d}"

echo "[rule-prune-cycle-beat] step 1: propose delete candidates (window=$WINDOW)"
"$PRUNE_CYCLE" --propose --broadcast --window "$WINDOW" >/dev/null || \
  echo "[rule-prune-cycle-beat] WARN: propose step failed (non-fatal, next tick retries)" >&2

echo "[rule-prune-cycle-beat] step 2: scan for PASSED rule-prune proposals"
[[ -f "$AMBIENT_LOG" ]] || { echo "[rule-prune-cycle-beat] no ambient log yet — nothing to act on"; exit 0; }

python3 - "$AMBIENT_LOG" "$PRUNE_CYCLE" <<'PY'
import json, subprocess, sys

ambient_path, prune_cycle = sys.argv[1:3]

subjects = {}   # corr_id -> subject
passed = set()  # corr_id with verdict PASSED
already_actioned = set()  # rule_id already has action=deletion_gap_filed

with open(ambient_path, "r", encoding="utf-8") as fh:
    for line in fh:
        line = line.strip()
        if not line:
            continue
        try:
            ev = json.loads(line)
        except Exception:
            continue
        if not isinstance(ev, dict):
            continue
        kind = ev.get("kind")
        if ev.get("event") == "FEEDBACK" and kind == "proposal":
            cid = ev.get("corr_id")
            subj = ev.get("subject")
            if cid and subj:
                subjects[cid] = subj
        elif kind == "consensus_result" and ev.get("verdict") == "PASSED":
            cid = ev.get("corr_id")
            if cid:
                passed.add(cid)
        elif kind == "rule_prune_proposal" and ev.get("action") == "deletion_gap_filed":
            rid = ev.get("rule_id")
            if rid:
                already_actioned.add(rid)

acted = 0
for cid in passed:
    subj = subjects.get(cid, "")
    if not subj.startswith("rule-prune:"):
        continue
    rule_id = subj[len("rule-prune:"):]
    if rule_id in already_actioned:
        continue
    print(f"[rule-prune-cycle-beat] PASSED corr_id={cid} rule_id={rule_id} -> filing deletion gap")
    rc = subprocess.run([prune_cycle, "--on-passed", rule_id, "--file-gap"]).returncode
    if rc == 0:
        acted += 1
    else:
        print(f"[rule-prune-cycle-beat] WARN: --on-passed {rule_id} exited {rc}", file=sys.stderr)

print(f"[rule-prune-cycle-beat] step 2 done: {acted} deletion gap(s) filed this tick")
PY
