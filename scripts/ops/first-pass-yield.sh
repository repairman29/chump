#!/usr/bin/env bash
# first-pass-yield.sh — CREDIBLE-273: measure the factory's rework, not its speed.
#
# WHY THIS METRIC. On 2026-08-09 a single session produced 51 CI runs across 7
# PRs — first-pass yield 1/7 (14%), rework multiplier ~7x, and two PRs consumed
# 20 runs while shipping nothing. Duration was never the constraint: the one
# doc-only PR merged in 7m32s on a single clean run. REWORK was the constraint.
#
# WHAT IT MEASURES, over PRs created in the window that are now closed or merged:
#   first-pass yield   = PRs with a green CI run, no failed run and no re-run
#   first-pass landing = PRs that did that AND merged
#   rework multiplier  = CI attempts / PRs   (1.0 is perfect)
#   destroyed          = PRs that consumed CI and closed unmerged (pure waste)
#
# HOW RUNS ARE COUNTED
#   - Open PRs are not settled: reported as a count, never scored.
#   - A run belongs to a PR only if it started while that PR was open, because
#     branch names get reused (census/nightly had 17 PRs in two weeks).
#   - A green run on attempt 2 is rework: GitHub shows only the last attempt.
#   - A cancelled run is an attempt but no verdict (a newer push replaced it).
#   - audit.yml cancels its shards on a newer push, which turns `audit` and then
#     `verified` red on the old commit (#6433). That run is "superseded", not
#     failed, but only when the commit's checks show no other red lane.
#   - Scheduled bot PRs (census, capabilities registry, weekly audit, dependabot)
#     are their own class. They nearly always pass, so counting them as code put
#     a quiet week near the gate: 73.2% with them, 65.5% without (7d to 2027-01-02).
#   - Merge-queue runs live on other branches and are not seen here.
#   - A failed GitHub query exits 2. It is never reported as "no PRs".
#
# READ THE MIX, NOT JUST THE NUMBER. A low FPY is only actionable once the
# failures are classified. In the 2026-08-09 baseline, of ~45 failures roughly:
#     2  real defects in the change        <- what CI is FOR
#    10  obligations discovered late       -> shift left (DOC-096)
#    11  false signals                     -> CREDIBLE-251, CREDIBLE-175
#     5  scope-blind detectors             -> CREDIBLE-237, CREDIBLE-239
# Under 5% of failures were the thing CI exists to catch. Chasing "fewer
# failures" without that split optimises the wrong term.
#
# THE BLIND SPOT, stated so nobody mistakes a green number for health: this
# metric can only see things that FAIL. The largest wins of that same session
# were invisible to it — mold installed but unwired for weeks (EFFECTIVE-396),
# operator-recall dead since 2026-05-08 with enabled=true, and a clean merge
# that nearly deleted `chump gap write-ac`. All are zero-defect states, because
# nothing was failing. Yield cannot see an instrument that stopped reporting.
#
# Usage:
#   bash scripts/ops/first-pass-yield.sh [--days 7] [--limit 200] [--json]
#                                        [--gate 75 [--min-prs 10]]
#
# --gate PCT turns the report into a verdict on CODE PRs' first-pass landing
# yield. Callers that mark work done should treat only exit 0 as permission.
# A truncated window or fewer than --min-prs code PRs is "unmeasured", never a
# pass: raise --limit or --days to get a verdict.
#
# Exit: 0 report printed (or empty window) / gate passed, 1 bad usage,
#       2 GitHub query failed, 3 gate blocked, 4 gate unmeasured.
set -uo pipefail

DAYS=7
LIMIT=200
AS_JSON=0
GATE=""
MIN_PRS=10
while [[ $# -gt 0 ]]; do
    case "$1" in
        --days)  DAYS="$2"; shift 2 ;;
        --limit) LIMIT="$2"; shift 2 ;;
        --json)  AS_JSON=1; shift ;;
        --gate)  GATE="${2:-none}"; shift; shift || true ;;
        --min-prs) MIN_PRS="${2:-none}"; shift; shift || true ;;
        *) echo "unknown arg: $1" >&2; exit 1 ;;
    esac
done

for n in "$DAYS" "$LIMIT"; do
    [[ "$n" =~ ^[1-9][0-9]*$ ]] || { echo "--days and --limit take a positive integer" >&2; exit 1; }
done
[[ "$MIN_PRS" =~ ^[1-9][0-9]*$ ]] || { echo "--min-prs takes a positive integer" >&2; exit 1; }
[[ -z "$GATE" || "$GATE" =~ ^([1-9][0-9]?|100)$ ]] || { echo "--gate takes a percentage from 1 to 100" >&2; exit 1; }
command -v gh >/dev/null || { echo "gh CLI required" >&2; exit 2; }

SINCE="$(date -u -v-"${DAYS}"d +%Y-%m-%d 2>/dev/null || date -u -d "${DAYS} days ago" +%Y-%m-%d)"

SINCE="$SINCE" LIMIT="$LIMIT" AS_JSON="$AS_JSON" GATE="$GATE" MIN_PRS="$MIN_PRS" python3 - <<'PY'
import json
import os
import subprocess
import sys

SINCE, LIMIT = os.environ["SINCE"], int(os.environ["LIMIT"])
AS_JSON = os.environ["AS_JSON"] == "1"
GATE, MIN_PRS = int(os.environ["GATE"] or 0), int(os.environ["MIN_PRS"])
# Head branches owned by automation; the names come from .github/workflows/*.yml.
BOT_BRANCHES = ("census/nightly", "chore/capabilities-registry", "chore/audit-weekly-", "dependabot/")
GATE_EXIT = {"pass": 0, "block": 3, "unmeasured": 4}
RUN_LIMIT = 100
NO_VERDICT = {"cancelled", "skipped", "neutral", "stale"}


def gh(*args):
    out = subprocess.run(["gh", *args], capture_output=True, text=True)
    try:
        if out.returncode == 0:
            return json.loads(out.stdout)
        why = out.stderr.strip()
    except ValueError:
        why = "output is not JSON"
    print(f"ERROR: gh {' '.join(args[:2])} failed: {why}", file=sys.stderr)
    sys.exit(2)


def superseded(run, runs):
    """True when a run is red only because a newer push cancelled its audit."""
    if not any(r["headSha"] != run["headSha"] and run["createdAt"] < r["createdAt"] < run["updatedAt"]
               for r in runs):
        return False
    page = gh("api", f"repos/{{owner}}/{{repo}}/commits/{run['headSha']}/check-runs?per_page=100")
    checks = page["check_runs"]
    if page["total_count"] > len(checks):
        return False  # an unseen lane may be red
    red = {c["name"] for c in checks if c["conclusion"] != "success" and c["conclusion"] not in NO_VERDICT}
    cancelled = any(c["name"].startswith("audit-shard") and c["conclusion"] == "cancelled" for c in checks)
    return cancelled and red <= {"audit", "audit-required", "verified"}


def score(pr):
    """One settled PR -> row, or None when CI never ran on it."""
    runs = gh("run", "list", "--branch", pr["headRefName"], "--workflow", "ci.yml",
              "--event", "pull_request", "--limit", str(RUN_LIMIT),
              "--created", f"{pr['createdAt']}..{pr['closedAt']}",
              "--json", "conclusion,status,attempt,headSha,createdAt,updatedAt")
    if not runs:
        return None  # a trigger problem, not a yield one
    if len(runs) == RUN_LIMIT:
        print(f"WARN: #{pr['number']} hit the {RUN_LIMIT}-run cap; its runs are undercounted",
              file=sys.stderr)
    done = [r for r in runs if r["status"] == "completed"]
    green = sum(r["conclusion"] == "success" for r in done)
    # timed_out, startup_failure and action_required block a PR as failure does.
    red = [r for r in done if r["conclusion"] != "success" and r["conclusion"] not in NO_VERDICT]
    stale = sum(superseded(r, runs) for r in red)
    failed = len(red) - stale
    attempts = sum(r["attempt"] for r in runs)
    # Doc-only has its own express lane; mixing it in hides the code number.
    paths = [f["path"] for f in pr.get("files") or []]
    if pr["headRefName"].startswith(BOT_BRANCHES):
        kind = "bot"
    else:
        kind = "doc" if paths and all(p.endswith(".md") for p in paths) else "code"
    return {
        "pr": pr["number"],
        "class": kind,
        "runs": attempts, "failed": failed, "superseded": stale, "reruns": attempts - len(runs),
        "first_pass": green > 0 and failed == 0 and attempts == len(runs),
        "merged": bool(pr["mergedAt"]),
    }


def summarize(rows):
    n = len(rows)
    first = sum(r["first_pass"] for r in rows)
    landed = sum(r["first_pass"] and r["merged"] for r in rows)
    runs = sum(r["runs"] for r in rows)
    return {
        "prs": n, "first_pass": first, "first_pass_landed": landed, "runs": runs,
        "destroyed": sum(not r["merged"] for r in rows),
        "first_pass_pct": round(100 * first / n, 1) if n else None,
        "first_pass_landed_pct": round(100 * landed / n, 1) if n else None,
        "rework": round(runs / n, 2) if n else None,
    }


def judge(code, truncated):
    """Gate verdict on code PRs; missing data is unmeasured, never a pass."""
    n, landed = code["prs"], code["first_pass_landed"]
    if truncated:
        status, why = "unmeasured", f"window truncated at --limit {LIMIT}"
    elif n < MIN_PRS:
        status, why = "unmeasured", f"{n} settled code PRs, need {MIN_PRS}"
    else:
        # Compare counts, not the rounded percentage: 74.96% must not pass 75.
        status = "pass" if 100 * landed >= GATE * n else "block"
        why = f"{landed}/{n} code PRs landed first pass ({code['first_pass_landed_pct']}%), floor {GATE}%"
    return {"status": status, "threshold_pct": GATE, "min_prs": MIN_PRS, "reason": why}


prs = gh("pr", "list", "--state", "all", "--limit", str(LIMIT),
         "--search", f"created:>={SINCE}",
         "--json", "number,headRefName,state,mergedAt,createdAt,closedAt,files")
truncated = len(prs) >= LIMIT
settled = [p for p in prs if p["state"] != "OPEN"]
scored = [score(p) for p in settled]
rows = [r for r in scored if r]
report = {
    "since": SINCE, "truncated": truncated, "open_prs": len(prs) - len(settled),
    "no_ci_prs": len(settled) - len(rows),
    "all": summarize(rows),
    "code": summarize([r for r in rows if r["class"] == "code"]),
    "doc": summarize([r for r in rows if r["class"] == "doc"]),
    "bot": summarize([r for r in rows if r["class"] == "bot"]),
    "rows": rows,
}
gate_exit = 0
if GATE:
    report["gate"] = judge(report["code"], truncated)
    gate_exit = GATE_EXIT[report["gate"]["status"]]
if truncated:
    print(f"WARN: hit --limit {LIMIT}; older PRs in the window are missing", file=sys.stderr)
if AS_JSON:
    print(json.dumps(report, indent=2))
    sys.exit(gate_exit)

print(f"=== first-pass yield since {SINCE}: {len(rows)} settled PRs with CI "
      f"({report['open_prs']} open and {report['no_ci_prs']} without CI not scored) ===")
if GATE:
    print(f"  GATE {report['gate']['status'].upper()}: {report['gate']['reason']}")
if not rows:
    sys.exit(gate_exit)
for label in ("all", "code", "doc", "bot"):
    b = report[label]
    if b["prs"]:
        print(f"  {label:<5} PRs={b['prs']:<4} first-pass={b['first_pass_pct']}%  "
              f"landed-first-pass={b['first_pass_landed_pct']}%  runs={b['runs']:<4} "
              f"rework={b['rework']}x  destroyed={b['destroyed']}")
print("\n  worst offenders (most CI runs):")
for r in sorted(rows, key=lambda r: -r["runs"])[:5]:
    flag = "" if r["merged"] else "   <- DESTROYED, all of it waste"
    print(f"    #{r['pr']:<6} {r['class']:<5} runs={r['runs']:<3} failed={r['failed']:<3} "
          f"reruns={r['reruns']:<3}{flag}")
print("""
  Read the MIX before acting: classify the failures into real defects /
  late obligations / false signals / scope-blind detectors. In the
  2026-08-09 baseline under 5% were real defects.""")
sys.exit(gate_exit)
PY
