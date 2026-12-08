#!/usr/bin/env bash
# scripts/ops/adversarial-audit.sh — RESILIENT-2257: the adversarial audit organ.
#
# Jeff 2026-12-08: "audit/adversarial review on a regular cadence". Nothing else
# in the OS looks for loops, dead processes, or gates that no longer earn their
# cost (sla-scorecard / audit-*.sh measure what they were told to measure).
#
# READ-ONLY by construction. The audit NEVER deletes, disables or edits a unit,
# gate or env knob. Its only writes are: docs/audits/<date>.md, gap filings via
# `chump gap reserve`, and ONE jeffos ask per run carrying the RETIRE list.
#
# Phases:
#   1 collect  — evidence files in a run dir (verdicts, units, tick kills,
#                repair outcomes, bypass usage, stale gaps/PRs, dead organs).
#                `--fixture DIR` substitutes pre-made evidence files (tests).
#   2 detect   — deterministic detectors (python3) -> findings.json + retire.json
#   3 review   — optional adversarial pass: the read-only reviewer harness
#                (scripts/dispatch/review-ro-claude.sh: env -i, Read/Grep/Glob
#                scoped to the run dir + checkout, NO write tools) reads the
#                evidence and appends extra suspicions to the report. Skipped
#                with --no-llm. The model never files or writes anything.
#   4 report   — docs/audits/<date>.md: FOUND (receipt + gap id) and RETIRE
#                (what, why dead, receipt, blast radius)
#   5 file     — each finding -> `chump gap reserve` (title-similarity guard
#                INFRA-1434 left ON, never --force); RETIRE list -> one ask.
#
# Usage: adversarial-audit.sh [--cadence weekly|daily|hourly] [--fixture DIR]
#          [--out-dir DIR] [--repo-root DIR] [--chump-bin BIN] [--ask-cmd CMD]
#          [--no-llm] [--no-file] [--date YYYY-MM-DD]
#   --cadence only sets the lookback window (weekly=7d, daily=1d, hourly=1h);
#   the timer (chump-adversarial-audit.timer) owns the actual schedule.
# Evidence file formats (TSV, header-less) are documented at collect_* below.
set -uo pipefail

CADENCE="weekly"; FIXTURE=""; OUT_DIR=""; REPO_ROOT=""; CHUMP_BIN="chump"
ASK_CMD=""; NO_LLM=0; NO_FILE=0; DATE_STR="$(date -u +%F)"
while (( $# )); do
    case "$1" in
        --cadence)   CADENCE="${2:-}"; shift 2 ;;
        --fixture)   FIXTURE="${2:-}"; shift 2 ;;
        --out-dir)   OUT_DIR="${2:-}"; shift 2 ;;
        --repo-root) REPO_ROOT="${2:-}"; shift 2 ;;
        --chump-bin) CHUMP_BIN="${2:-}"; shift 2 ;;
        --ask-cmd)   ASK_CMD="${2:-}"; shift 2 ;;
        --date)      DATE_STR="${2:-}"; shift 2 ;;
        --no-llm)    NO_LLM=1; shift ;;
        --no-file)   NO_FILE=1; shift ;;
        -h|--help)   sed -n '2,36p' "$0"; exit 0 ;;
        *) echo "adversarial-audit: unknown argument '$1'" >&2; exit 2 ;;
    esac
done
case "$CADENCE" in weekly) WINDOW_H=168 ;; daily) WINDOW_H=24 ;; hourly) WINDOW_H=1 ;;
    *) echo "adversarial-audit: --cadence must be weekly|daily|hourly" >&2; exit 2 ;; esac
[[ "$DATE_STR" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "bad --date" >&2; exit 2; }

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -n "$REPO_ROOT" ]] || REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
[[ -n "$OUT_DIR" ]] || OUT_DIR="$REPO_ROOT/docs/audits"
RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/adversarial-audit.XXXXXX")"
trap 'rm -rf "$RUN_DIR"' EXIT
mkdir -p "$OUT_DIR"

# ── 1. collect ───────────────────────────────────────────────────────────────
# verdicts.tsv   pr<TAB>head_sha<TAB>APPROVE|CHANGES_REQUIRED<TAB>iso_ts<TAB>merged(0|1)
# units.tsv      unit<TAB>state(failed|activating|active|...)<TAB>since_epoch
# ticks.tsv      organ<TAB>ticks<TAB>killed_at_wall
# repairs.tsv    pr<TAB>outcome(started|died|never_retried|ok)<TAB>count
# bypass.tsv     knob<TAB>count
# stale_gaps.tsv gap_id<TAB>age_days<TAB>has_pr(0|1)
# stale_prs.tsv  pr<TAB>age_days
# organs.tsv     unit<TAB>last_runs<TAB>runs_with_state_change
# gates.tsv      gate<TAB>files_tripping_it
collect_live() {
    local now; now="$(date +%s)"
    : >"$RUN_DIR/verdicts.tsv"; : >"$RUN_DIR/units.tsv"; : >"$RUN_DIR/ticks.tsv"
    : >"$RUN_DIR/repairs.tsv"; : >"$RUN_DIR/bypass.tsv"; : >"$RUN_DIR/stale_gaps.tsv"
    : >"$RUN_DIR/stale_prs.tsv"; : >"$RUN_DIR/organs.tsv"; : >"$RUN_DIR/gates.tsv"
    if command -v gh >/dev/null 2>&1; then
        local prs pr
        prs="$(gh pr list --state open --limit 100 --json number,createdAt 2>/dev/null)"
        PRS_JSON="$prs" NOW="$now" python3 - >"$RUN_DIR/stale_prs.tsv" <<'PY' 2>/dev/null || true
import json,os,datetime
now=int(os.environ["NOW"])
for p in json.loads(os.environ.get("PRS_JSON") or "[]"):
    t=datetime.datetime.fromisoformat(p["createdAt"].replace("Z","+00:00")).timestamp()
    d=(now-t)/86400
    if d>3: print(f'{p["number"]}\t{d:.1f}')
PY
        for pr in $(gh pr list --state all --limit 100 --json number -q '.[].number' 2>/dev/null); do
            gh pr view "$pr" --json number,comments,state \
              -q '. as $o | .comments[] | select(.body|test("VERDICT: (APPROVE|CHANGES REQUIRED)")) | [($o.number|tostring), ((.body|capture("head: (?<h>[0-9a-f]{7,40})")|.h) // "unknown"), (if (.body|test("VERDICT: APPROVE")) then "APPROVE" else "CHANGES_REQUIRED" end), .createdAt, (if $o.state=="MERGED" then "1" else "0" end)] | @tsv' \
              2>/dev/null
        done >"$RUN_DIR/verdicts.tsv"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        { systemctl list-units --type=service --all --no-legend --plain 2>/dev/null \
            | awk '$1 ~ /^chump-/ && ($3=="failed"||$3=="activating"){print $1"\t"$3}'; } \
        | while IFS=$'\t' read -r u st; do
            ts="$(systemctl show "$u" -p StateChangeTimestampMonotonic,ActiveEnterTimestamp --value 2>/dev/null | head -1)"
            se="$(date -d "${ts:-now}" +%s 2>/dev/null || echo "$now")"
            printf '%s\t%s\t%s\n' "$u" "$st" "$se"
        done >"$RUN_DIR/units.tsv"
    fi
    if command -v journalctl >/dev/null 2>&1; then
        local t k
        t="$(journalctl -u chump-review-organ.service --since "-${WINDOW_H}h" --no-pager -q 2>/dev/null | grep -c 'Started')"
        k="$(journalctl -u chump-review-organ.service --since "-${WINDOW_H}h" --no-pager -q 2>/dev/null | grep -ciE 'timed out|killed|watchdog|SIGKILL')"
        printf 'review-organ\t%s\t%s\n' "${t:-0}" "${k:-0}" >"$RUN_DIR/ticks.tsv"
    fi
    local amb="$REPO_ROOT/.chump-locks/ambient.jsonl"
    if [[ -r "$amb" ]]; then
        tail -n 20000 "$amb" | grep -oE '"(kind|knob)":"(preflight_bypassed|audit_no_verify|CHUMP_[A-Z0-9_]*(BYPASS|SKIP)[A-Z0-9_]*)"' \
          | sed -E 's/.*:"//;s/"$//' | sort | uniq -c | awk '{print $2"\t"$1}' >"$RUN_DIR/bypass.tsv"
    fi
    "$CHUMP_BIN" gap list --status open --json 2>/dev/null | NOW="$now" python3 -c '
import json,sys,os,datetime
try: g=json.load(sys.stdin)
except Exception: g=[]
now=int(os.environ["NOW"])
for x in g if isinstance(g,list) else []:
    ts=x.get("opened_date") or x.get("created") or ""
    try: d=(now-datetime.datetime.fromisoformat(ts).timestamp())/86400
    except Exception: continue
    if d>30 and not x.get("closed_pr"): print(f"{x.get(\"id\")}\t{d:.0f}\t0")
' >"$RUN_DIR/stale_gaps.tsv" 2>/dev/null || true
}

if [[ -n "$FIXTURE" ]]; then
    [[ -d "$FIXTURE" ]] || { echo "adversarial-audit: fixture dir missing" >&2; exit 2; }
    for f in verdicts units ticks repairs bypass stale_gaps stale_prs organs gates; do
        if [[ -f "$FIXTURE/$f.tsv" ]]; then cp "$FIXTURE/$f.tsv" "$RUN_DIR/$f.tsv"; else : >"$RUN_DIR/$f.tsv"; fi
    done
    NOW_EPOCH="$(cat "$FIXTURE/now_epoch" 2>/dev/null || date +%s)"
else
    collect_live; NOW_EPOCH="$(date +%s)"
fi

# ── 2. detect ────────────────────────────────────────────────────────────────
NOW="$NOW_EPOCH" RUN_DIR="$RUN_DIR" python3 - <<'PY'
import os, json, collections
run = os.environ["RUN_DIR"]; now = int(os.environ["NOW"])
# Thresholds are constants on purpose (never env knobs — a widenable default is a bypass).
LOOP_MIN_APPROVES = 3        # same PR approved >= N times without merging = approve loop
LOOP_MIN_HEADS = 3           # ... across >= N distinct heads
UNIT_FAIL_MIN_AGE_S = 3600   # failed/activating units older than 1h
TICK_KILL_MIN = 2            # organ ticks killed at the wall
BYPASS_MIN = 5               # bypass knob used >= N times in window
STALE_GAP_DAYS = 30
STALE_PR_DAYS = 3
DEAD_ORGAN_MIN_RUNS = 10

def rows(name):
    p = os.path.join(run, name + ".tsv")
    if not os.path.exists(p): return []
    return [l.rstrip("\n").split("\t") for l in open(p) if l.strip()]

findings, retire = [], []
def find(key, title, cmd, out, theory, alt, pri="P2"):
    findings.append(dict(key=key, title=title, priority=pri,
        evidence=f"COMMAND: {cmd} OUTPUT: {out} THEORY: {theory} ALT: {alt}"))

# --- approve loop (organ verdict history per PR) ---
per = collections.defaultdict(list)
for r in rows("verdicts"):
    if len(r) >= 5: per[r[0]].append(r)
for pr, vs in sorted(per.items()):
    appr = [v for v in vs if v[2] == "APPROVE"]
    heads = {v[1] for v in appr}
    merged = any(v[4] == "1" for v in vs)
    if len(appr) >= LOOP_MIN_APPROVES and len(heads) >= LOOP_MIN_HEADS and not merged:
        find(f"approve-loop-{pr}", f"RESILIENT: review organ approve loop on PR #{pr} ({len(appr)}x approved on {len(heads)} heads, never merged)",
             f"tally VERDICT comments on PR #{pr}", f"{len(appr)} APPROVE verdicts across {len(heads)} distinct heads, PR not merged",
             "the organ re-reviews every new head and approval never converts into a merge; a gate downstream of approval (CI red / arm / rebase churn) is eating it",
             "legit iterating PR (ruled out only if heads show real diffs between approvals)", "P1")
# --- tick starvation ---
for r in rows("ticks"):
    if len(r) >= 3 and int(r[2]) >= TICK_KILL_MIN:
        find(f"tick-kill-{r[0]}", f"RESILIENT: {r[0]} organ ticks killed at the wall {r[2]}x of {r[1]} (tick starvation)",
             f"journalctl -u chump-{r[0]}.service", f"{r[1]} ticks, {r[2]} killed at wall",
             "tick wall-clock is shorter than the work backlog, so the organ never finishes a cycle and PRs starve",
             "one-off slow upstream (ruled out when kills repeat across ticks)", "P1")
# --- failed / stuck units ---
for r in rows("units"):
    if len(r) >= 3 and r[1] in ("failed", "activating") and now - int(r[2]) >= UNIT_FAIL_MIN_AGE_S:
        age = (now - int(r[2])) / 3600
        find(f"unit-{r[0]}", f"RESILIENT: unit {r[0]} {r[1]} for {age:.1f}h with no recovery",
             "systemctl list-units --type=service --all", f"{r[0]} state={r[1]} for {age:.1f}h",
             "no organ watches this unit's failure, so it stays dark until a human reads logs", "unit intentionally parked (ruled out if no disable record)")
        retire.append(dict(what=f"unit {r[0]}", why=f"{r[1]} for {age:.1f}h; nothing consumed its output",
            receipt=f"systemctl state={r[1]} since {r[2]}", blast="none if output unused; check `systemctl list-dependencies --reverse`"))
# --- repair outcomes ---
rep = collections.defaultdict(dict)
for r in rows("repairs"):
    if len(r) >= 3: rep[r[0]][r[1]] = int(r[2])
for pr, o in sorted(rep.items()):
    bad = o.get("died", 0) + o.get("never_retried", 0)
    if bad >= 2 and not o.get("ok", 0):
        find(f"repair-{pr}", f"RESILIENT: repair dispatch for PR #{pr} died/never retried {bad}x with no success",
             f"repair outcome tally for PR #{pr}", f"outcomes={o}", "repair dispatch is fire-and-forget; death is not retried", "PR abandoned on purpose")
# --- bypass usage ---
for r in rows("bypass"):
    if len(r) >= 2 and int(r[1]) >= BYPASS_MIN:
        find(f"bypass-{r[0]}", f"RESILIENT: bypass {r[0]} used {r[1]}x in window",
             "audit-bypass-frequency.sh / ambient.jsonl", f"{r[0]} x{r[1]}", "the gate behind this knob is routinely routed around, so it is either wrong or too costly",
             "one session scripted a loop")
        retire.append(dict(what=f"gate behind {r[0]}", why=f"bypassed {r[1]}x — a gate everyone skips is not a gate",
            receipt=f"ambient.jsonl {r[0]} x{r[1]}", blast="removes a CI/pre-commit check; confirm with its owning gap"))
# --- stale gaps / PRs ---
sg = [r for r in rows("stale_gaps") if len(r) >= 3 and r[2] == "0" and float(r[1]) > STALE_GAP_DAYS]
if sg:
    find("stale-gaps", f"ZERO-WASTE: {len(sg)} open gaps older than {STALE_GAP_DAYS}d with no PR", "chump gap list --status open",
         ", ".join(f"{r[0]}({r[1]}d)" for r in sg[:10]), "debt that nobody picks is queue noise; close or re-scope", "gaps blocked on operator")
    retire.append(dict(what=f"{len(sg)} stale open gaps", why=f"older than {STALE_GAP_DAYS}d, no PR", receipt=", ".join(r[0] for r in sg[:10]), blast="none; gaps are reopenable"))
sp = [r for r in rows("stale_prs") if len(r) >= 2 and float(r[1]) > STALE_PR_DAYS]
if sp:
    find("stale-prs", f"RESILIENT: {len(sp)} open PRs older than {STALE_PR_DAYS}d", "gh pr list --state open",
         ", ".join(f"#{r[0]}({r[1]}d)" for r in sp[:10]), "PRs aging out means the merge path drops them silently", "long-lived design PRs")
# --- dead organs ---
for r in rows("organs"):
    if len(r) >= 3 and int(r[1]) >= DEAD_ORGAN_MIN_RUNS and int(r[2]) == 0:
        find(f"dead-organ-{r[0]}", f"ZERO-WASTE: {r[0]} ran {r[1]}x with zero state change (dead organ)",
             f"journalctl -u {r[0]}", f"last {r[1]} runs, {r[2]} state changes", "runs on a timer, changes nothing — pure cost", "healthy no-op watchdog (ruled out if it detects a rare event)")
        retire.append(dict(what=f"timer/unit {r[0]}", why=f"last {r[1]} runs produced no state change", receipt=f"{r[1]} runs / {r[2]} changes", blast="loses the watch if the rare event occurs"))
# --- gates ---
for r in rows("gates"):
    if len(r) >= 2 and int(r[1]) == 0:
        retire.append(dict(what=f"gate {r[0]}", why="no file has tripped it in the window", receipt=f"gates.tsv {r[0]} trips=0", blast="loses regression protection on its files"))

json.dump(findings, open(os.path.join(run, "findings.json"), "w"))
json.dump(retire, open(os.path.join(run, "retire.json"), "w"))
PY

# ── 3. adversarial LLM pass (optional, read-only harness) ────────────────────
LLM_NOTES=""
if (( ! NO_LLM )) && [[ -z "$FIXTURE" ]] && [[ -x "$SELF_DIR/../dispatch/review-ro-claude.sh" ]]; then
    cat >"$RUN_DIR/prompt.txt" <<EOP
You are the adversarial auditor of an autonomous engineering fleet. Read the
evidence TSV/JSON files in ${RUN_DIR} (read-only). Name up to 5 loops, dead
processes, or gates that no longer earn their cost that the deterministic
findings.json MISSED. Cite file+row receipts. Plain text, no preamble.
EOP
    LLM_NOTES="$(timeout 900 "$SELF_DIR/../dispatch/review-ro-claude.sh" --run-dir "$RUN_DIR" --checkout "$REPO_ROOT" --prompt-file "$RUN_DIR/prompt.txt" 2>/dev/null || true)"
fi

# ── 4/5. file gaps, write report, park RETIRE ask ────────────────────────────
REPORT="$OUT_DIR/$DATE_STR.md"
RUN_DIR="$RUN_DIR" REPORT="$REPORT" NO_FILE="$NO_FILE" CHUMP_BIN="$CHUMP_BIN" CADENCE="$CADENCE" \
DATE_STR="$DATE_STR" LLM_NOTES="$LLM_NOTES" ASK_CMD="$ASK_CMD" python3 - <<'PY'
import os, json, subprocess, re, shlex
run = os.environ["RUN_DIR"]
findings = json.load(open(run + "/findings.json")); retire = json.load(open(run + "/retire.json"))
nofile = os.environ["NO_FILE"] == "1"; chump = os.environ["CHUMP_BIN"]
out = [f"# Adversarial audit — {os.environ['DATE_STR']} ({os.environ['CADENCE']})", "",
       "Generated by `scripts/ops/adversarial-audit.sh` (RESILIENT-2257). Read-only: files gaps and recommends; never changes state.", "", "## FOUND", ""]
if not findings: out.append("_No findings._")
for f in findings:
    gid = "(not filed: --no-file)"
    if not nofile:
        p = subprocess.run([chump, "gap", "reserve", "--domain", "RESILIENT", "--title", f["title"], "--priority", f["priority"],
                            "--effort", "s", "--evidence", f["evidence"], "--quiet"], capture_output=True, text=True)
        txt = (p.stdout + p.stderr).strip()
        m = re.search(r"[A-Z][A-Z-]*-\d+", txt)
        gid = m.group(0) if p.returncode == 0 and m else f"(deduped/refused: {txt[:80]})"
    out += [f"### {f['title']}", f"- **Gap:** {gid}", f"- **Receipt:** {f['evidence']}", ""]
out += ["## RETIRE", "", "Recommendations only — Jeff decides. Nothing here has been changed.", ""]
if not retire: out.append("_Nothing recommended for retirement._")
for r in retire:
    out += [f"- **{r['what']}** — why dead: {r['why']}; receipt: {r['receipt']}; blast radius: {r['blast']}"]
if os.environ.get("LLM_NOTES", "").strip():
    out += ["", "## Adversarial reviewer notes (read-only model pass)", "", os.environ["LLM_NOTES"]]
open(os.environ["REPORT"], "w").write("\n".join(out) + "\n")
# One jeffos ask per run for the whole RETIRE batch.
if retire and not nofile:
    ask = os.environ.get("ASK_CMD") or ("node %s/jeffos/ask.mjs add" % os.path.expanduser("~/Projects/jeffos"))
    body = f"Retire batch {os.environ['DATE_STR']}: {len(retire)} items — see docs/audits/{os.environ['DATE_STR']}.md"
    subprocess.run(shlex.split(ask) + [body], capture_output=True, text=True)
print(os.environ["REPORT"])
PY
