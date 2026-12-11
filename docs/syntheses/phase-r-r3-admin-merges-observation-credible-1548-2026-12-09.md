# PHASE-R R3 observation (CREDIBLE-1548 / CREDIBLE-1492 AC5)

**Probe date:** 2026-12-09T03:46Z, cuphead.
**Prereq:** CREDIBLE-1525 (#5593) — landed `admin_merges_7d` (cache-first/gh-fallback counter)
and the `admin_merge_executed` ambient event. Merge commit `8a77b44a8`, merged
**2026-10-18T15:51:29Z**.

## AC1 — start time recorded

Window start = CREDIBLE-1525 landing time: **2026-10-18T15:51:29Z**.

## Day-1 probe (2026-12-09)

```
$ chump kpi report --json | jq .admin_merges
{
  "admin_merges_7d": 1,
  "source": "cache"
}

$ chump fleet pulse --json | jq '.floor_temp.temp, .admin_merge_count'
"WARM"
1
```

gh-computed count (merged PRs in the trailing window with `auto_merge` null/false
and verified not-success at merge time):

```
$ sqlite3 .chump/github_cache.db \
    "SELECT number, merged_at, auto_merge_enabled, title FROM pr_state WHERE number=6092;"
6092|2026-12-09T02:31:28Z|0|VOA-011: full friction report for false-positive-alert NODE_UNREACHABLE_UNHEALED wedge
```

`auto_merge_enabled=0` and the ambient trail confirms the admin-merge classification:

```
.chump-locks/ambient.jsonl:
{"ts":"2026-12-09T03:18:35Z","kind":"admin_merge_executed","pr":6092,"merged_at":"2026-12-09T02:31:28Z","source":"cache"}
```

All three surfaces agree: **1**, not 0.

## AC checklist

1. Start time recorded — 2026-10-18T15:51:29Z (CREDIBLE-1525, #5593). PASS.
2. 7 consecutive daily probes reading 0 — **not reached**: day 1 (2026-12-09) reads
   1 across kpi, floor_temp, and gh. FAIL for this window.
3. Non-zero day restarts the window and is filed with its PR — **this is that
   restart**. Responsible PR: **#6092** (admin-merged 2026-12-09T02:31:28Z,
   `auto_merge_enabled=0`). New observation window starts **2026-12-10** (next
   calendar day with no further admin merges); day count resets to 0.

## Conclusion

CREDIBLE-1492 AC5 is **not yet satisfied**. The counter, dashboard, and gh ground
truth all agree with each other (which is the instrumentation half of the AC —
CREDIBLE-1525 is doing its job), but the fleet is still admin-merging (PR #6092,
2026-12-09), so the 7-day zero-streak has not started. Per the gap's own AC3,
this probe restarts the window as of 2026-12-09/#6092; a follow-up slice should
re-probe daily from here and file again on the next non-zero day, or close
CREDIBLE-1492 AC5 once 7 consecutive zero-days land.
