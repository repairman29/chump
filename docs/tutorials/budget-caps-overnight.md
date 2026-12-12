# Managing Budget Caps for Overnight Jobs — Practical Ops Guide

> This tutorial teaches how to structure long-running background tasks in Chump with controlled spending, automatic rollback on failure, and observability. Every mechanism is verified against the live codebase today.

## Why Overnight Budget Matters

Chump's fleet can run 24/7, but costs scale linearly with wall-clock time. An overnight job that runs unchecked for 12 hours can burn 10-50x the daily token budget of a human user. This tutorial teaches three layers of control:

1. **Scheduling layer** — where the work runs (launchd daemon, CronCreate, manual dispatch)
2. **Budget enforcement** — what stops work when costs exceed limits
3. **Cost tracking** — how to verify spending against caps before shipping

## Layer 1: Scheduling — launchd vs. CronCreate

Chump has two scheduling systems. Choose based on scope:

| Scheduling | Runs on | Lives in | When to use |
|---|---|---|---|
| **launchd** (macOS only) | The user's machine (not cloud) | `~/Library/LaunchAgents/com.chump.*.plist` | Long-lived daemons, background jobs (farmer, reaper, ambient-rotate, oauth-refresh) |
| **CronCreate** | Cloud container (Claude session) | Chump's state.db as a trigger record | Session-bound recurring tasks (while your session is running) |
| **ScheduleWakeup** | Current Claude Code session | Chump's send_later mechanism | One-shot delayed message into this session (task-specific, not fleet-wide) |

**Decision rule for overnight jobs:**

- If the job must outlive your Claude session → use **launchd** (requires you to be on macOS and running the daemon)
- If the job is session-bound (runs while you stay logged in) → use **CronCreate** 
- If you want a one-shot alert → use **ScheduleWakeup** (fires once, into this session)

**The honest constraint:** launchd jobs on macOS can run forever. CronCreate jobs die when your Claude session ends. ScheduleWakeup is for reminders, not jobs.

## Layer 2: Budget Enforcement — Env Vars That Gate Work

Chump enforces spending limits via environment variables. These are **enforced locally** in the code today:

| Env var | Default | Enforced in | What it does |
|---|---|---|---|
| `CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S` | 900 (15 min) | `scripts/coord/bot-merge.sh` (referenced in `src/dispatch.rs`) | Wall-clock timeout for each ship attempt. If `bot-merge.sh` exceeds budget, `_bm_sigterm_handler` exits 1 and emits `kind=bot_merge_timeout`. |
| `CHUMP_FLOOR_TEMP` | COLD | `src/cli_dispatch/health_dispatcher.rs`, `scripts/dispatch/lib/floor-readers.sh` | Signal to subagents about fleet health. COLD = normal, WARM = double-check, HOT = docs-only. Inherited by spawned workers. |
| `CHUMP_FLEET_HOLD` | false | `scripts/coord/fleet-hold-check.sh`, `src/admit.rs` | When true, do not claim shipping gaps; pivot to triage/docs. Prevents work during incidents. |
| `CHUMP_OBS_BUDGET` | — | `scripts/git-hooks/pre-commit-obs-budget.sh` | Observability budget guard. Set via trailer `obs-budget: <reason>` on commits that exceed the events-per-commit threshold. |
| `CHUMP_ADMISSION_WAIT_TIMEOUT_S` | 60 | `src/admit.rs` | Admission control timeout. If queue to execution > 60s, fail fast instead of waiting. |
| `CHUMP_BOT_MERGE_WAIT_MERGED=1` | — | `scripts/coord/bot-merge.sh` | Opt-in webhook-cache MERGED wait. When set, bot-merge blocks until `cache_lookup_pr` reports `merged_at` non-null (up to 15 min). Default OFF for backward compat. |

**How to use them in an overnight job:**

```bash
#!/bin/bash
# overnight-sweep.sh — runs every night, controlled by budget caps

export CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S=1200  # 20 min instead of default 15 min
export CHUMP_FLOOR_TEMP=WARM                   # hint to subagents: double-verify
export CHUMP_OBS_BUDGET_BYPASS=0               # do NOT bypass obs budget

# Check fleet health before claiming work
if [ "$(scripts/coord/fleet-hold-check.sh)" == "true" ]; then
  echo "Fleet is on hold; exiting"
  exit 0
fi

# Run your work
chump gap reserve --priority P2 --title "overnight sweep" --domain INFRA

# If this reaches here, work was claimed successfully within budget
```

**The safety net:** if `CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S` is exceeded, `bot-merge.sh` traps SIGTERM via `_bm_sigterm_handler`, emits `kind=bot_merge_timeout`, and exits 1 (whereas GraphQL exhaustion exits 4 per INFRA-2426). Your wrapper script can check for exit 1 or 4 and fall back to manual recovery.

## Layer 3: Cost Tracking — Verify Spending Before Dispatch

Before an overnight job, verify that the cost of the work is estimated and acceptable:

### Pre-dispatch checklist

```bash
#!/bin/bash
# verify-overnight-job.sh — cost check before dispatch

echo "=== Cost estimation check ==="

# 1. Count open PRs that might merge during overnight window
OPEN_PR_COUNT=$(gh pr list --state open --json number | jq 'length')
echo "Open PRs (might merge overnight): $OPEN_PR_COUNT"

# 2. Check GitHub GraphQL budget (REST API fallback costs are 1/10th of GraphQL)
GH_API_RESPONSE=$(gh api user --jq '.rate_limit.remaining' 2>&1 || echo "unknown")
echo "GitHub REST API remaining calls: $GH_API_RESPONSE"

# 3. Count open INFRA gaps (how much work might the overnight job pick?)
INFRA_GAPS=$(chump gap list --priority P0,P1 --domain INFRA --status open | wc -l)
echo "Open INFRA P0/P1 gaps: $INFRA_GAPS (each might consume 100-500k tokens)"

# 4. Check ambient observability budget (did we burn through today's events?)
OBS_EVENTS_TODAY=$(grep '"ts":"2026-12-12' .chump-locks/ambient.jsonl | wc -l)
echo "Observability events today: $OBS_EVENTS_TODAY (budget is ~1000/day)"

echo ""
echo "=== Decision ==="
if [ "$OPEN_PR_COUNT" -gt 10 ] && [ "$INFRA_GAPS" -gt 5 ]; then
  echo "WARNING: High activity overnight. Cost could exceed budget."
  echo "Recommendation: set CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S=600 (tighter) or skip tonight."
  exit 1
else
  echo "Cost looks reasonable. Safe to dispatch."
  exit 0
fi
```

### Observability budget guard

The pre-commit hook checks observability cost per commit:

```bash
# Your overnight job commits 5 ambient events per hour × 8 hours = 40 events
# This is well below the threshold (~100-200 events per commit).
# If you exceed it, the hook blocks with:
#   "Observability budget exceeded. Add trailer: obs-budget: <reason>"

# To bypass (rarely):
git commit -m "overnight sweep results" --trailer "obs-budget: 8-hour autonomous run, expected high event count"
```

**Rule:** Every bypass emits `kind=preflight_bypassed` to `ambient.jsonl` for audit. If you use this nightly, the audit log will flag it and force a conversation about whether the budget is too tight.

## Practical Overnight Runbook — The Template

Here's a production-ready overnight job template:

```bash
#!/bin/bash
# /usr/local/bin/chump-overnight-sweep
# Scheduled via: `crontab -e` on the main machine (or launchd plist for daemon)

set -euo pipefail

LOGDIR="/tmp/chump-overnight"
mkdir -p "$LOGDIR"
LOGFILE="$LOGDIR/sweep-$(date +%Y%m%d-%H%M%S).log"

{
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Starting overnight sweep"
  
  # === Pre-flight checks ===
  
  # 1. Verify branch is correct
  if ! chump verify-claim-branch; then
    echo "[ERROR] Not on a valid claim branch. Aborting."
    exit 1
  fi
  
  # 2. Check fleet health
  export CHUMP_FLOOR_TEMP=$(chump health --temp)
  export CHUMP_FLEET_HOLD=$(scripts/coord/fleet-hold-check.sh)
  
  if [ "$CHUMP_FLEET_HOLD" == "true" ]; then
    echo "[SKIP] Fleet is on hold. Exiting gracefully."
    exit 0
  fi
  
  if [ "$CHUMP_FLOOR_TEMP" == "HOT" ]; then
    echo "[CAUTION] Floor is HOT. Switching to docs-only work."
    # Pivot to documentation sweep instead of code changes
  fi
  
  # 3. Verify GitHub is reachable and not rate-limited
  if ! gh auth status >/dev/null 2>&1; then
    echo "[ERROR] GitHub auth failed. Aborting."
    exit 1
  fi
  
  # === Set budget limits ===
  
  export CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S=1200  # 20 min per ship
  export CHUMP_BOT_MERGE_WAIT_MERGED=1            # Wait for webhook confirmation
  export CHUMP_BOT_MERGE_WAIT_TIMEOUT_S=900       # Hard cap: 15 min
  
  # === Main work ===
  
  echo "[WORK] Claiming overnight gap..."
  
  # File a gap for the work (or use an existing one)
  GAP_ID="INFRA-9999"  # Example; your overnight job should file this
  
  # Claim it atomically
  if ! chump claim "$GAP_ID" --role conductor; then
    echo "[ERROR] Could not claim gap $GAP_ID. It may already be claimed."
    exit 1
  fi
  
  # Do the work (your implementation)
  echo "[WORK] Running sweep tasks..."
  bash scripts/coord/overnight-tasks.sh
  
  # === Shipping ===
  
  echo "[SHIP] Running bot-merge with timeout..."
  
  if scripts/coord/bot-merge.sh --gap "$GAP_ID" --auto-merge; then
    echo "[SUCCESS] PR shipped successfully."
  else
    EXIT_CODE=$?
    if [ "$EXIT_CODE" -eq 1 ] || [ "$EXIT_CODE" -eq 4 ]; then
      echo "[RECOVERY] bot-merge exited $EXIT_CODE (1=timeout/failure, 4=graphql_exhausted wedge)."
      echo "[RECOVERY] Attempting manual push..."
      
      git push -u origin HEAD --force-with-lease || {
        echo "[ERROR] Manual push failed. PR is in a wedged state."
        exit 1
      }
      
      echo "[SUCCESS] Manual push completed. PR is open."
    else
      echo "[ERROR] bot-merge failed with exit code $EXIT_CODE. Aborting."
      exit "$EXIT_CODE"
    fi
  fi
  
  # === Cleanup ===
  
  echo "[CLEANUP] Releasing claim..."
  chump claim --release  # Release the lease for other workers
  
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] Overnight sweep completed successfully."
  
} 2>&1 | tee "$LOGFILE"

# Post-run diagnostics
echo "Logs: $LOGFILE"
tail -50 .chump-locks/ambient.jsonl | grep '"kind":"(bot_merge_timeout|graphql_exhausted|pr_stuck)"' || echo "(no failure signals)"
```

### macOS launchd plist (runs at 03:00 nightly)

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.chump.overnight-sweep</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/chump-overnight-sweep</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>3</integer>
    <key>Minute</key>
    <integer>0</integer>
  </dict>
  <key>StandardOutPath</key>
  <string>/tmp/chump-overnight.out.log</string>
  <key>StandardErrorPath</key>
  <string>/tmp/chump-overnight.err.log</string>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
```

**Install it:**
```bash
cp chump-overnight-sweep.plist ~/Library/LaunchAgents/com.chump.overnight-sweep.plist
launchctl load ~/Library/LaunchAgents/com.chump.overnight-sweep.plist
launchctl list | grep com.chump.overnight-sweep  # Verify it's loaded
```

**Verify it's running:**
```bash
launchctl list | grep com.chump.overnight-sweep
tail -f /tmp/chump-overnight.out.log
```

## Failure Modes and Recovery

### **Wall-Clock Budget Exceeded**
Job runs for 20+ minutes with no progress. `bot-merge.sh` traps SIGTERM in `_bm_sigterm_handler`, emits `kind=bot_merge_timeout`, and exits 1.

**Diagnosis:**
```bash
grep '"kind":"bot_merge_timeout"' .chump-locks/ambient.jsonl | tail -5
```

**Recovery:**
The runbook above handles this automatically with the manual push fallback. If that also fails:

```bash
git status  # Check what's uncommitted
git diff origin/main --stat  # See what changed
git push -u origin HEAD --force-with-lease  # Manual push (use with caution)
gh pr create --base main  # Open PR manually
```

### **GitHub GraphQL Exhaustion**
`bot-merge.sh` exits 4 (GraphQL-wedge code per INFRA-2426; distinct from wall-clock timeout, which exits 1). GitHub rate limit is depleted.

**Diagnosis:**
```bash
grep '"kind":"graphql_exhausted"' .chump-locks/ambient.jsonl | tail -1
```

**Recovery:**
The script detected this and exited 4. Fall through to manual push (the runbook does this):

```bash
git push -u origin HEAD --force-with-lease
gh pr create --base main
```

REST API has a separate budget and will work.

### **Fleet on Hold**
`CHUMP_FLEET_HOLD=true`. The fleet is in an incident state.

**Diagnosis:**
```bash
scripts/coord/fleet-hold-check.sh  # Returns true if on hold
```

**Recovery:**
The runbook exits gracefully. The overnight job is harmless when on hold (no work is claimed). Run it again the next night.

### **Admission Control Timeout**
`CHUMP_ADMISSION_WAIT_TIMEOUT_S` is exceeded. Too much concurrent work.

**Diagnosis:**
```bash
grep '"kind":"admission_timeout"' .chump-locks/ambient.jsonl
```

**Recovery:**
Wait 30 min for other jobs to drain, then re-run. Or lower the timeout:

```bash
export CHUMP_ADMISSION_WAIT_TIMEOUT_S=30  # Fail faster instead of waiting
```

## Cost Accounting — Track What You Spend

After each overnight run, check observability and cost signals:

```bash
#!/bin/bash
# cost-report.sh — daily cost summary for overnight jobs

echo "=== Overnight Cost Report ($(date +%Y-%m-%d)) ==="

# Tokens burnt (ambient events are a proxy; 1 event ≈ 50-200 tokens)
EVENTS_TODAY=$(grep "\"ts\":\"$(date +%Y-%m-%d)" .chump-locks/ambient.jsonl | wc -l)
echo "Events emitted: $EVENTS_TODAY (each ≈ 50-200 tokens)"
echo "Estimated token spend: $((EVENTS_TODAY * 100)) tokens"

# GitHub API calls (REST budget is 5000/hour per user)
GH_CALLS=$(grep '"kind":"gh_api_call"' .chump-locks/ambient.jsonl | grep "\"ts\":\"$(date +%Y-%m-%d)" | wc -l)
echo "GitHub REST calls: $GH_CALLS / 5000 (hourly budget)"

# PR ships (cost-free once merged, but watch for repeat attempts)
PR_SHIPS=$(grep '"kind":"bot_merge_webhook_hit\|bot_merge_manual_push"' .chump-locks/ambient.jsonl | grep "\"ts\":\"$(date +%Y-%m-%d)" | wc -l)
echo "PRs shipped: $PR_SHIPS"

# Failures (cost-free, but indicate inefficiency)
TIMEOUTS=$(grep '"kind":"bot_merge_timeout"' .chump-locks/ambient.jsonl | grep "\"ts\":\"$(date +%Y-%m-%d)" | wc -l)
echo "bot-merge timeouts: $TIMEOUTS (investigate if > 2)"

echo ""
echo "=== Decision ==="
if [ "$((EVENTS_TODAY * 100))" -gt 100000 ]; then
  echo "WARNING: High spend today ($((EVENTS_TODAY * 100)) tokens). Reduce overnight workload or run less frequently."
else
  echo "Spend is reasonable. Safe to continue."
fi
```

## Checklist — Before Deploying an Overnight Job

```
[ ] Cost estimate is <50k tokens per run (or document why higher is acceptable)
[ ] Budget env vars are set: CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S, CHUMP_FLOOR_TEMP
[ ] Pre-flight checks run before claiming work (branch, fleet health, auth)
[ ] Work is scoped to a single gap or small batch (no open-ended loops)
[ ] Failure mode is defined and tested (what happens if bot-merge times out?)
[ ] Manual recovery path is documented (git push fallback, PR creation)
[ ] Log directory exists and is writable (/tmp/chump-overnight or similar)
[ ] Scheduled on the right layer: launchd (macOS) or CronCreate (cloud)
[ ] Cost report runs after each job (verify actual spend vs. estimate)
[ ] Fallback: if job fails twice in a row, disable it and page the operator
```

## References

- **CLAUDE.md § Scheduling discipline** — launchd vs. CronCreate decision table
- **SUBAGENT_DISPATCH.md § Shipping epilogue** — bot-merge budget and manual recovery
- **CLAUDE_GOTCHAS.md § bot_merge_hung** — webhook cache MERGED wait and timeout signals
- **SCHEDULING_LAYERS.md** — full scheduling layer architecture (session-bound vs. fleet-durable)
