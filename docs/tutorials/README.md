# Chump Developer Tutorials

Practical guides for working with Chump's autonomous workflows, multi-agent dispatch, and cost management. Each tutorial is grounded in actual CLI flags, environment variables, and patterns enforced in the codebase today.

## Available Tutorials

### [multi-agent-claude-codex.md](./multi-agent-claude-codex.md)
Learn how to structure multi-agent workflows within Chump's autonomous fleet system. Covers:
- **Feed the fleet first doctrine** — when to dispatch vs. when to file a gap for fleet workers to pick
- **Model defaults** — Opus for orchestration, Sonnet for per-gap implementation, Haiku for mechanical sweeps
- **No-clarifying-questions directive** — how to structure subagent prompts for decisive execution
- **Budget constraints** — wall-clock limits (default 15 min), token budgets, and pty isolation
- **Shipping epilogue** — the critical manual recovery fallback when bot-merge hangs
- **Pre-push checklist** — deterministic CI gate checks to catch 60-70% of failures locally
- **Actual code examples** — environment variables (`CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S`, `CHUMP_FLOOR_TEMP`, `CHUMP_FLEET_HOLD`), dispatch patterns, and witness observability events

### [budget-caps-overnight.md](./budget-caps-overnight.md)
Manage token and API costs across long-running overnight jobs. Covers:
- **Wall-clock scheduling** — launchd vs. CronCreate (session-bound vs. fleet-durable)
- **Budget enforcement** — environment variables that gate work (`CHUMP_SUBAGENT_BOT_MERGE_BUDGET_S`, token limits)
- **Overnight runbook** — how to set up safe background tasks that don't exceed daily caps
- **Cost tracking** — `CHUMP_OBS_BUDGET_BYPASS` trailer discipline, observability budget guards
- **Verification before dispatch** — cache-first lookups, GraphQL exhaustion detection (`kind=graphql_exhausted`)
- **Practical workflow** — setting up recurring tasks with controlled scope and automatic rollback on failure

## How to Use These Tutorials

1. **Start with the overview** — read the section in each tutorial that matches your current task.
2. **Follow the code examples** — every flag and env var is validated against actual Chump source today.
3. **Check the gotchas** — each tutorial includes real failure patterns from production.
4. **Verify before shipping** — use the pre-flight checklists to catch issues locally before push.

## Guarantees and Honesty

- **All env vars are enforced locally today.** If a tutorial says `CHUMP_X` exists and does Y, the code at `src/*.rs` or `scripts/*.sh` enforces Y right now.
- **All CLI patterns are verified.** Commands like `chump claim`, `chump gap reserve`, `scripts/coord/bot-merge.sh` are tested and working.
- **No aspirational features.** We describe what works today, not features roadmapped for 2027. If something is behind a compile-time flag or not yet shipped, we say so.
- **Failure modes included.** Each tutorial covers what breaks, how to recover, and what the observability looks like (ambient event kinds, exit codes, log locations).

## Related Documentation

- **[CLAUDE.md](../../CLAUDE.md)** — Hard rules, session discipline, mandatory pre-flight checklist
- **[SUBAGENT_DISPATCH.md](../process/SUBAGENT_DISPATCH.md)** — The shipping epilogue, pre-push checklist, and no-clarifying-questions directive (required reading for subagent dispatch)
- **[CLAUDE_GOTCHAS.md](../process/CLAUDE_GOTCHAS.md)** — Common failure patterns, OS-specific traps, auth modes
- **[SCHEDULING_LAYERS.md](../process/SCHEDULING_LAYERS.md)** — launchd vs. CronCreate decision table, cadence rules
- **[FLEET_SLOS.md](../process/FLEET_SLOS.md)** — SLO targets per pillar and layer

## Questions or Issues?

If a tutorial doesn't match what you see in the code:
1. **Verify the code** — grep for the env var or flag: `grep -r "CHUMP_X" src/` or `scripts/`.
2. **Check the date** — tutorials are current as of their last commit. The codebase may have drifted.
3. **File a gap** — if the tutorial is stale, [file a gap](../MISSION.md) with the title prefix `DOC-` or `CREDIBLE:` so the fleet can repair it.
