# Review organ — repair dispatch bound (RESILIENT-2261)

`scripts/dispatch/review-organ-tick.sh` detaches every repair dispatch into a
`chump-repair-<pr>-<ts>.scope` (or `setsid` fallback). Repairs are bounded by
**live concurrency**, not a per-tick count: a repair dispatches while the number
of alive detached repairs (pid files under `.chump-locks/repair-logs/`) is below
`CHUMP_REPAIR_MAX_LIVE` (default `max(2, cores/2)`). Dead pids never count.
One repair per (PR, head) still holds via the `.pending` stamp.

`CHUMP_REPAIR_CAP_CHANGES` / `CHUMP_REPAIR_CAP_CI_RED` default to unbounded.
When the bound is hit on >4 consecutive ticks the organ emits
`repair_live_bound_starved`: raise `CHUMP_REPAIR_MAX_LIVE` or add a node.
