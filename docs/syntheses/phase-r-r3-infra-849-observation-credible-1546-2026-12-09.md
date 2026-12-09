# PHASE-R R3 observation (CREDIBLE-1546 / CREDIBLE-1492 AC1)

**Probe date:** 2026-12-09T04:53Z.
**Prereq:** CREDIBLE-1522 (#5589) — gated ci.yml continue-on-error PR-reporting
jobs and fixed the `System integration test (INFRA-849)` job's `CHUMP_BIN`
against R1. Merge commit `3e308b72a`, merged **2026-10-18T16:31:38Z**.

## AC1 — start time recorded

Window start = CREDIBLE-1522 landing time: **2026-10-18T16:31:38Z**. This is
the first probe run for CREDIBLE-1546; no prior notes existed.

## Day-1 probe (2026-12-09)

All `ci.yml` runs on `main` created today, with each run's
`System integration test (INFRA-849)` job conclusion:

```
$ gh run list --branch main --workflow ci.yml --created '>=2026-12-09' --json databaseId,conclusion,headSha,createdAt
11 runs today (2026-12-09T00:15:47Z .. 2026-12-09T04:12:23Z)

$ for id in <each databaseId>; do gh run view $id --json jobs \
    --jq '.jobs[] | select(.name | contains("INFRA-849")) | {name, conclusion}'; done
48194413973  success
48199410380  success
48199784727  success
48208931336  success
48209049077  success
48213785067  success
48214970911  success
48218054336  success
48220329284  success
48223952094  success
48226694363  success
```

All 11 runs: `System integration test (INFRA-849)` = `success`.

No `admin_merge_executed` events in `.chump-locks/ambient.jsonl` in the window
(AC3: no admin merge).

## AC checklist

1. Start time recorded — 2026-10-18T16:31:38Z (CREDIBLE-1522, #5589). PASS.
2. 7 consecutive days of INFRA-849 success on every main run — **day 1 of 7**:
   2026-12-09 reads success on all 11 runs. Need 6 more consecutive clean days.
3. No admin merge in the window — day 1 clean (no `admin_merge_executed`
   events). PASS for day 1.

## Conclusion

CREDIBLE-1492 AC1 is **not yet satisfied** — day 1 of the 7-consecutive-day
streak is clean (`INFRA-849` green on all 11 main runs, no admin merges), but
6 more clean days are required. A follow-up slice should re-probe daily from
here, re-run the same job-conclusion check, and either continue the streak,
restart it on the first red/removed day, or close CREDIBLE-1492 AC1 once day 7
lands clean.
