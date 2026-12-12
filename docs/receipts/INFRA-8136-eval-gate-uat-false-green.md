# INFRA-8136 — verification receipt

Gap: `eval-gate.sh` and `comprehend-uat-run.sh` (almanac repo,
`repairman29/almanac`) must FAIL (nonzero) when prerequisites are missing
or the driver exits nonzero, instead of reporting a false-green
OK/AUTO-MILESTONE. AC requires attempted/completed/passed counts to equal
the required sample before declaring success, and asks for the repro
(all retrieval indexes absent; UAT repos absent) to now exit NONZERO.

## Implementation already on `main` (repairman29/almanac)

Both scripts, as checked out at `~/.chump/external/repairman29/almanac/clone`
(HEAD `dd7e1c5`), already implement exactly this discipline:

- **`scripts/eval-gate.sh`** — tracks `expected`/`completed`/`passed`
  counters per required retrieval suite (`eval-gate.sh:33-35`). Each
  suite with a missing index db, repo, or goldset prints
  `FAIL $name — NOT MEASURED: ...` and sets `fail=1` without incrementing
  `completed`/`passed` (`eval-gate.sh:60-73`). The milestone line requires
  all three counts to match before declaring OK:
  `[ "$expected" -gt 0 ] && [ "$completed" -eq "$expected" ] && [ "$passed" -eq "$expected" ] || fail=1`
  (`eval-gate.sh:96`). A failed eval binary invocation also sets `fail=1`
  without crediting `completed` (`eval-gate.sh:78-84`). The script exits
  `"$fail"` (`eval-gate.sh:107`), and exits `2` immediately if the eval
  binary or baselines file is absent (`eval-gate.sh:28-29`).
- **`scripts/comprehend-uat-run.sh`** — tracks `completed`/`passed`/`missing`/
  `driver_failed` against the full repo list (`comprehend-uat-run.sh:35`).
  A repo not found on disk is counted as `missing` and skipped, never
  credited as passed (`comprehend-uat-run.sh:38-42`). A driver exit code
  != 0, or output missing the explicit `T0 SMOKE: ✅` / `→ T1 ✅|❌` markers,
  counts as `driver_failed` (`comprehend-uat-run.sh:44-55`). AUTO-MILESTONE
  requires `completed == total_repos && passed == total_repos &&
  new_classes == 0 && missing == 0 && driver_failed == 0 && t1fail == 0 &&
  undercover == 0 && crashed == 0` (`comprehend-uat-run.sh:97-100`); any
  shortfall instead prints the "⏳ NOT converged" verdict. Exit code is
  `0` only on the ✅ verdict, else `1` (`comprehend-uat-run.sh:135`). Both
  scripts also fail fast (`exit 2`) if the driver script, repo list, or
  baseline file prerequisites are unreadable (`comprehend-uat-run.sh:22-24`,
  `eval-gate.sh:28-29`).

## Repro run (receipt, this session)

With no eval binary and no retrieval indexes present:

```
$ bash scripts/eval-gate.sh
eval binary not found at .../target/release/almanac-eval (cargo build --release)
EXIT: 2
```

With a stub eval binary present (so the suite loop runs) but indexes
absent:

```
FAIL almanac — NOT MEASURED: index not found at ~/.almanac/indexes/almanac.db
FAIL almanac-docs — NOT MEASURED: index not found at ~/.almanac/indexes/almanac.db
retrieval suites: 4 required | 2 measured | 0 passed
EVAL-GATE EXIT: 1
```

With all UAT repos absent and the `comprehend` binary missing:

```
❌ Chump — UAT driver failed (exit 2)
⚠ olive — NOT INSPECTED: repo not found
⚠ Maclawd — NOT INSPECTED: repo not found
⚠ BEAST-MODE — NOT INSPECTED: repo not found
⚠ ai-gm-service — NOT INSPECTED: repo not found
⚠ /Users/jeffadkins/.almanac/repos-cache/project2029 — NOT INSPECTED: repo not found
repos: 6 required | completed: 0 | clean: 0 | not-inspected: 5 | driver-failed: 1 | ...
VERDICT: ⏳ NOT converged — top lever: restore missing sources or repair the UAT driver.
UAT EXIT: 1
```

Both exit nonzero — the exact repro the AC asks for, already satisfied
by code on `main`. No code change needed in the almanac repo.

## Acceptance criteria

1. Both gates fail nonzero on missing prerequisites or a nonzero driver
   exit, and require attempted/completed/passed to equal the required
   sample before OK/AUTO-MILESTONE — confirmed above, on `main` as-is.
