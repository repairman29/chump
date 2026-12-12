# Multi-Agent Workflows in Chump — The Claude Codex

> This tutorial teaches the **canonical dispatch patterns** for multi-agent work in Chump, grounded in actual enforced constraints. Every code example, env var, and limit is verified against the live codebase today.

## Why Dispatch Matters

Chump has two ways to execute work:
1. **Fleet workers** — autonomous agents that pick work from the gap store, claim it atomically, and emit observability events. Farmer-managed, auto-revived on death, with their own pty isolation.
2. **Agent-tool subagents** — spawned inline from a conductor session via the `Agent` tool. Faster startup, but invisible to the farmer and they leak ptys into your session.

The core discipline is **feed the fleet first** (INFRA-2008, ratified 2026-06-05). The conductor orchestrates; it does not become a worker. The fleet does the building.

## Feed the Fleet First — The Decision Matrix

| Task | Method | Why |
|---|---|---|
| **Shippable gap** (implementable in <120 min, clear AC) | File as gap + let fleet pick | Fleet is observable, auto-revived, isolated; default |
| **Fleet is down** | Agent-tool dispatch | Fleet infrastructure unavailable; conductor is last resort |
| **Read-only audit** (survey, decompose, check state) | Agent-tool dispatch | No side effects; feedback tool suffices; no shipping hazard |
| **One-shot orchestration** | Agent-tool dispatch | Tactical coordination; explicit endpoint, no loop |
| **The fleet is live and healthy** | File gap, do NOT dispatch | Dispatching work the fleet can pick burns pty budget (60-94 ptys per Agent spawn) and stalls on the ship-wall. The 2026-06-05 session: fleet shipped 85 PRs/24h, Agent dispatches cost ~38 min / 94 ptys each and tripped the 30-min `step=init` hang. |

**The honest question:** if the fleet is running and your work is shippable, why are you spawning an Agent? Answer honestly. If the answer is "it's faster locally," the cost is paid in pty exhaustion and invisible observability.

## Dispatch Defaults — Right Model for the Job

After the 2026-05-23 session analysis (META-069), the empirical defaults:

| Role | Model | Use for | Why |
|---|---|---|---|
| **Orchestrator** | Opus 5.5 | Planning, synthesis, real-talk, architectural calls, PR queue triage | Needs breadth + reasoning for fleet-wide decisions |
| **Per-gap implementer** | Sonnet 5.5 | Single-gap implementation, smoke tests, the actual diff (default for `xs`/`s`/`m` gaps) | Speed + quality sweet spot; Opus overkill, Haiku hesitates under cost pressure |
| **Mechanical sweep** | Haiku 5.5 | Yaml regeneration, gap-status updates, gardening passes, batch fixups | Cost-sensitive; no reasoning needed |

**Rule:** When an Opus conductor picks an `xs` or `s` gap, dispatch a Sonnet subagent rather than hand-implement. Hand-implement only when the work requires architectural judgment Sonnet won't have — usually gap decomposition, priority ranking, or state synthesis.

## The Execution Contract — No Clarifying Questions

This block goes at the **top** of every subagent prompt, before the task description:

```
## Execution contract (read before anything else)

- **No clarifying questions.** You have everything you need. If something is
  ambiguous, make the most reasonable call, note it in your final report, and
  keep moving. Do not stop to ask.
- **Auto-decide on ambiguous AC.** If an acceptance criterion is vague, apply
  the most conservative interpretation that still satisfies the letter of the
  criterion. Document your interpretation in one line; do not pause.
- **Scope is fixed.** Do not expand beyond the deliverables listed. Do not
  do adjacent cleanup, refactors, or "while I'm here" changes.
- **Ship or report BLOCKED.** Every session ends with either a PR number or
  a one-line BLOCKED reason. "I wasn't sure" is not a valid BLOCKED reason —
  make the call and ship.
```

**Why this matters:** hesitation is the #1 subagent failure pattern after ship-stage wedges. This single block accounts for the majority of ship-rate improvement (25% → 80% across the fleet's first cohort).

## Glance Phase — Read Your Inbox First

Immediately after the execution contract, add this:

```
## Glance phase (mandatory, run first)

1. Run `scripts/coord/chump-inbox.sh read --json` NOW, before anything else.
2. ACT on every drained item — read-without-act does not count:
   - HANDOFF / STUCK addressed to you → ack the sender:
     `scripts/coord/broadcast.sh --to <sender> DONE <gap> "glance-ack"`.
   - Every open `FEEDBACK kind=proposal` you have not yet voted on → cast
     `chump vote <corr_id> +1|-1|0 --reason '<why>'`. Abstain (`0`) with a
     one-line reason if it's out of lane — that still counts toward quorum.
3. `chump-inbox.sh read` itself advances your cursor and emits
   `kind=inbox_advance` — no extra step needed.
```

This ensures A2A consensus is never starved by dispatch workload (INFRA-2515).

## Inherited Fleet Signals — Adapt to Floor State

Before claiming or implementing, check two signals that `worker.sh` exports (INFRA-2008):

```bash
echo "Floor temp: $CHUMP_FLOOR_TEMP"      # COLD | WARM | HOT
echo "Fleet hold: $CHUMP_FLEET_HOLD"      # true | false
```

**Rules:**
- `CHUMP_FLEET_HOLD=true` → do not claim shipping gaps; pivot to triage, docs, or audits instead.
- `CHUMP_FLOOR_TEMP=HOT` → prefer `xs`/docs-only work; do not touch env-mutating or migration-shaped code.
- `CHUMP_FLOOR_TEMP=WARM` → proceed, but double-verify before commit (rerun the check that would catch your own mistake).
- `CHUMP_FLOOR_TEMP=COLD` and `CHUMP_FLEET_HOLD=false` → normal operation.

These signals are set by the floor (ambient health checks) and inherited by every spawned subagent. Use them to adapt your work scope dynamically.

## Pre-Push Checklist — Catch 60-70% of Failures Locally

Before `git push`, run this checklist (paste into the subagent prompt):

```
[ ] 0. Verify branch: `chump verify-claim-branch || exit 1`
      (Catches linked-worktree gitdir corruption that opens PRs on the wrong branch.)

[ ] New event kinds in EVENT_REGISTRY.yaml?
    → grep YOUR diff for new `kind:` entries. For each, verify the emit site
      contains a literal `"X"` or `"X".to_string()` pattern the audit grep
      can detect. If your emit uses `EmitArgs { kind: "X".to_string(), ...}`,
      add to scripts/ci/event-registry-reserved.txt with a reason note.

[ ] New CHUMP_* env vars?
    → grep your diff for `std::env::var("CHUMP_*")` or shell `${CHUMP_*}`.
      For each NEW var, append a documented entry under the gap header in
      scripts/ci/env-vars-internal.txt.

[ ] Any docs/gaps/*.yaml touched?
    → python3 -c "import yaml; yaml.safe_load(open('docs/gaps/<file>.yaml'))"
      If errors, the gap-set parser broke on a special char (especially '|').
      Repair by hand; see INFRA-1799 for the underlying parser fix.

[ ] Any Usage:/--help strings added?
    → must be literal command names, not templated `{sub}` substitutions. Lint rejects templating.

[ ] Claiming a file/symbol is missing or present?
    → verify against origin/main, never local: `scripts/dev/verify-existence.sh --explicit-source-check <path>`
      or `git ls-tree origin/main <path>`. (Local working tree can be 40+ commits behind.)

[ ] `chump preflight` GREEN
    → cargo fmt + clippy + check + event-registry-audit. This catches ~60-70% of deterministic CI failures.
```

Time: ~30 seconds total. Skip it and expect 5-10 min CI round-trips per failure caught here.

## The Shipping Epilogue — Wall-Clock Budget and Manual Recovery

This block goes at the **end** of every subagent prompt, before the final deliverables section:

```
## Shipping (CRITICAL — read in full before ending)

Canonical path:
  scripts/coord/bot-merge.sh --gap <YOUR-GAP-ID> --auto-merge

**If `chump gap …` or `bot-merge.sh` hangs > 30s** (no output, no progress):
  scripts/dev/chump-binary-unwedge.sh      # Heal the wedged binary (INFRA-275)

WALL-CLOCK BUDGET: `CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S` (default 900s = 15 min)

If `bot-merge.sh` has been running for 15 minutes with no progress markers
(`▶ <stage> starting …` / `✓ <stage> done`), DO NOT WAIT — execute manual
recovery NOW. Passive waiting stalls subagents; manual path is always faster.

Manual recovery (INFRA-028):
  git push -u origin <branch> --force-with-lease
  gh pr create --base main
  chump gap link-pr <GAP-ID> <PR-NUMBER> --sha "$(git rev-parse HEAD)"
  gh pr merge <PR-NUMBER> --auto --squash

If `bot-merge.sh` exits 4 with "WEDGE: bot-merge cannot proceed under graphql_exhausted" (GraphQL wedge code per INFRA-2426; wall-clock timeout exits 1):
  GitHub GraphQL bucket is depleted. Do not retry bot-merge — fall through to manual path above.
  The script detected `kind=graphql_exhausted` in the ambient stream and refused to poll.

Final check before push:
  git status               # no uncommitted changes
  git diff origin/main    # review your changes
  git log origin/main..   # review your commits (should be 1-2 commits only)
```

**Why the budget exists:** subagent dispatch is expensive (~106k tokens per dispatch even on success). The wall-clock budget prevents indefinite hangs. If `bot-merge.sh` hits the budget, **stop waiting**. The manual recovery path is built for exactly this case and usually completes in <2 min.

## Observability — What to Watch

When a subagent ships, ambient events signal health:

```bash
tail -20 .chump-locks/ambient.jsonl | grep -E '"kind":"(sub_agent_dispatched|bot_merge_timeout|graphql_exhausted|pr_stuck)"'
```

**Expected events on successful ship:**
- `kind=sub_agent_dispatched` — subagent started (emitted by fleet workers; Agent-tool dispatches emit 0 of these)
- `kind=bot_merge_webhook_hit` — PR merged via webhook cache (fast path)
- `kind=fleet_scale_change` — if fleet size changed (audit signal)

**Failure signals to watch:**
- `kind=graphql_exhausted` — GitHub GraphQL bucket is depleted; fall back to manual recovery
- `kind=bot_merge_timeout` — bot-merge hit wall-clock budget and exited 1 (`_bm_sigterm_handler`); switch to manual path
- `kind=pr_stuck` — PR has been open > threshold without merge; trigger shepherd rescue
- `kind=silent_agent` — subagent started but never emitted observability (fleet-only; Agent-tool subagents are always "silent" to the fleet)

## Code Example — Minimal Dispatcher

Here's a minimal Opus conductor dispatching a Sonnet subagent:

```python
# dispatcher.py (Opus conductor)
import subprocess
import json

gap_id = "INFRA-9999"
subagent_prompt = f"""
## Execution contract (read before anything else)

- **No clarifying questions.** Make the most reasonable call and keep moving.
- **Auto-decide on ambiguous AC.** Apply the most conservative interpretation.
- **Scope is fixed.** Do not expand beyond the deliverables.
- **Ship or report BLOCKED.** Every session ends with either a PR number or one-line BLOCKED reason.

## Glance phase (mandatory, run first)

1. Run `scripts/coord/chump-inbox.sh read --json` NOW, before anything else.
2. ACT on every drained item (acks, votes).

## Task: Implement INFRA-9999

Your task: add `--dry-run` flag to `chump gap reserve` command.

AC:
1. Flag parses and routes through the CLI dispatcher
2. When `--dry-run` is set, the reserve command prints what would be reserved but does not mutate state.db
3. Exit code is 0 on success (dry or wet), 1 on validation error
4. Test: `scripts/ci/test-gap-reserve-dry-run.sh`

## Shipping (CRITICAL — read in full before ending)

Canonical path:
  scripts/coord/bot-merge.sh --gap {gap_id} --auto-merge

If `bot-merge.sh` hangs > 30s:
  scripts/dev/chump-binary-unwedge.sh

WALL-CLOCK BUDGET: CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S (default 900s = 15 min)

If running >15 min with no progress, DO NOT WAIT — execute manual recovery:
  git push -u origin <branch> --force-with-lease
  gh pr create --base main
  chump gap link-pr {gap_id} <PR-NUMBER> --sha "$(git rev-parse HEAD)"
  gh pr merge <PR-NUMBER> --auto --squash

Pre-push checklist:
  [ ] `chump preflight` GREEN
  [ ] No new CHUMP_* vars without scripts/ci/env-vars-internal.txt entry
  [ ] No new event kinds without scripts/ci/event-registry-reserved.txt entry
  [ ] Branch verified: `chump verify-claim-branch || exit 1`

## Deliverables

1. `src/cli_dispatch/gap_reserve_dry_run.rs` — flag handling
2. Updated `src/cli_dispatch/gap_admin_modes.rs` to call it
3. Test: `scripts/ci/test-gap-reserve-dry-run.sh`
4. PR number and merge link
"""

# Dispatch Sonnet subagent
result = subprocess.run(
    ["claude", "-p", "--model", "sonnet"],
    input=subagent_prompt,
    text=True,
    capture_output=True,
)

print("Subagent output:")
print(result.stdout)
if result.returncode != 0:
    print(f"Exit code: {result.returncode}")
    print(f"Stderr: {result.stderr}")
```

**Key patterns:**
1. Execution contract and glance phase are FIRST
2. Task is clear with explicit AC (not vague)
3. Shipping epilogue is LAST with wall-clock budget and manual fallback
4. Pre-push checklist is explicit (not "just run preflight")

## Gotchas and Failure Modes

### **Pty Exhaustion** (INFRA-337, RESILIENT-1601)
Dispatching too many concurrent Agent-tool subagents leaks 60-94 ptys per spawn. After 20-30 dispatches, `kern.tty.ptmx_max` exhausts and the machine becomes unresponsive.

**Prevention:** File shippable work as gaps; let the fleet pick. Dispatch only read-only or one-shot work.

**Recovery:** `kill` the hung Claude session. Run `launchctl list | grep chump` to restart daemons if needed.

### **Ship-Wall Hang** (INFRA-275, 30-min `step=init` stall)
`bot-merge.sh` starts but never progresses. Output frozen at `▶ step=init starting …`.

**Diagnosis:**
```bash
ps aux | grep bot-merge    # Is the process alive?
lsof -p <PID> | grep DELETE  # Are there orphaned file handles?
```

**Recovery:**
```bash
scripts/dev/chump-binary-unwedge.sh      # Heal wedged binary
# Then manually:
git push -u origin HEAD --force-with-lease
gh pr create --base main
```

### **GraphQL Exhaustion** (INFRA-1079, 2026-05-27)
GitHub GraphQL bucket hits 0 tokens. `bot-merge.sh` exits 4 (GraphQL wedge code per INFRA-2426; distinct from wall-clock timeout exit 1) and refuses to retry.

**Why:** The script detected `kind=graphql_exhausted` in the ambient stream (INFRA-1040).

**Recovery:** DO NOT retry `bot-merge.sh`. Fall through to manual path:
```bash
git push -u origin HEAD --force-with-lease
gh pr create --base main --fill
```

The manual path uses REST API only, which has a separate budget.

### **Scope Creep** (META-025, INFRA-189)
Subagent claims `--paths src/main.rs` but edits `src/main.rs` + `docs/guide.md`. On commit, pre-commit hook blocks with `CHUMP_SCOPE_CHECK=enforce` (default for subagent sessions).

**Prevention:** Include scope in dispatch: `--scope <module>` or `--paths <csv>`.

**Recovery:** Ask the subagent to undo the out-of-scope edits. If they refuse, manually `git restore` and re-dispatch with clearer scope.

## Checklist — Dispatch-Ready Prompt

Before spawning an Agent-tool subagent, verify:

```
[ ] Fleet is working (not in HOLD state): check `CHUMP_FLEET_HOLD`
[ ] This work is NOT shippable as a gap (would it block other work if filed?)
[ ] Execution contract block is at the top (before task description)
[ ] Glance phase block is present (inbox check before work)
[ ] Task has explicit AC (not vague)
[ ] Shipping epilogue is at the end (with wall-clock budget and manual fallback)
[ ] Pre-push checklist is included (60-70% of CI failures caught locally)
[ ] Model matches role: Opus for orchestration, Sonnet for impl, Haiku for sweeps
[ ] `CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S` is set (default 900s = 15 min)
[ ] Deliverables are crystal clear (PR number expected; no "optional cleanup")
```

If any box is unchecked, do not dispatch. Rework the prompt until every box is ticked.

## Real-World Success Pattern

This pattern (from the INFRA-9999 example above) has a ~90% self-ship rate when followed:

1. **Execution contract** answers "how should I decide when unsure?"
2. **Glance phase** ensures A2A consensus is never starved
3. **Explicit AC** means no guessing about done-ness
4. **Pre-push checklist** catches deterministic CI failures locally (saves 5-10 min per ship)
5. **Shipping epilogue** with wall-clock budget prevents indefinite hangs
6. **Manual recovery path** is documented and fast (< 2 min)

The 25% → 80% improvement came from these 6 blocks. Skip any one and ship rate drops 10-20%.

## References

- **SUBAGENT_DISPATCH.md** — the canonical source for this discipline
- **CLAUDE_GOTCHAS.md** — failure patterns and OS traps
- **CLAUDE.md** — mandatory pre-flight and hard rules
- **AGENTS.md** — the 4 pillars, shipping discipline, and fleet scope
