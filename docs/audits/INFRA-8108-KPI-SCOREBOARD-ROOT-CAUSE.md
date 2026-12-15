# INFRA-8108 root cause — KPI scoreboard blind despite real merges

**AC1.** `chump kpi report` read `Ships analysed`, Green-First-Try%,
Time-to-Land, and Tokens-per-Ship entirely from `kind=gap_shipped` events in
`.chump-locks/ambient.jsonl`. Nothing on the ship path emitted that event:
`chump gap ship` (`src/gap_cmd.rs` pre-#5711) wrote `gaps.status='done'` +
`gap_prs` into `.chump/state.db` and stopped — no ambient write. So every real
merge-to-main landed in the canonical store but left zero trace in the one
stream the scoreboard reads, which is why `kpi report` showed 1 ship/7d while
`origin/main` took 71 merges in 72h: the git history and the gap store agreed,
and both disagreed with ambient.jsonl because ambient.jsonl was never fed.

Fixed in three slices, all tagged `INFRA-8108`:
- **#5711** (`692ff17ff`) — `gap_cmd::ship_gap` now calls
  `emit_gap_shipped` (`src/gap_cmd.rs:48-75`) on every `status='done'`
  transition, and `kpi_report.rs` was changed to count `Ships analysed` from
  **both** `gap_shipped` ambient events **and** `state.db` (`gaps.status='done'`
  joined to `gap_prs`) so historical ships already in the store count
  immediately instead of waiting for forward-only ambient data. A staleness
  warning (`scoreboard_stale`) fires when `origin/main` has recent merges but
  zero `gap_shipped` events in the window.
- **`scripts/coord/scoreboard-dark-watcher.sh`** (also #5711) — self-alarm
  (`kind=scoreboard_dark`) when `origin/main` advances ≥3 commits in
  `CHUMP_SCOREBOARD_DARK_HOURS` with no `gap_shipped` event, so the next dark
  scoreboard pages instead of waiting to be found by hand (AC4).
- **#6365** (`ecbef385a`/`432c81808`) — the watcher script + its CI test
  shipped in #5711 had no installer and no `REQUIRED_DAEMONS` entry in
  `scripts/setup/chump-fleet-bootstrap.sh`, so it never actually ran on any
  host — the exact "nobody noticed" failure mode INFRA-8108 was filed to
  catch. Added `scripts/setup/install-scoreboard-dark-watcher-launchd.sh`
  (launchd on macOS, cron on Linux) and registered it in `REQUIRED_DAEMONS`.

**AC2/AC3** are satisfied by the `kpi_report.rs` changes above: `Ships
analysed` reconciles ambient + state.db, and Green-First-Try% / Time-to-Land /
Tokens-per-Ship all key off the same `gap_shipped`-or-`state.db` union
(`crates/chump-kpi-report/src/kpi_report.rs:859-1140`, `2874-2990`), so they
populate from existing shipped gaps rather than only future ones.

**AC4** is satisfied by the watcher + installer + `REQUIRED_DAEMONS` wiring
above — `chump-fleet-bootstrap.sh` now installs and verifies
`com.chump.scoreboard-dark-watcher` like every other required daemon.
