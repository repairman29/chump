# Incident: canonical gap store overwritten by a test fixture (2026-12-08)

Gap: RESILIENT-2282. Related: RESILIENT-2262 (suspected cause), resolver-fix gap filed alongside.

## Timeline (UTC)
- 13:45 docs/gaps YAML mirror last pushed (already stale: 735 done gaps read open).
- 14:41 worktree `resilient-2262-fleet-1-20261208-144108` created.
- 14:43 chump binary refuses to open a `gaps` table lacking `status` (it created nothing).
- 14:48:45 `/home/jeff/chump/.chump/state.db` (40 MB, ~15k gaps) replaced by a 36 KB
  fixture (`CREATE TABLE gaps (id TEXT PRIMARY KEY)` + leases + gap_counters). Every chump CLI call
  then failed `no such column: status`.
- 15:16 restore by first-mate (operator: "fix what you can").

## Cause (theory, strongest evidence)
The only match for the fixture schema is `scripts/ci/test-arm-policy.sh` in the RESILIENT-2262
worktree. The path resolver maps any checkout to the real canonical `$HOME/chump/.chump/state.db`,
so the test wrote its "empty store" fixture over the real store before pinning `CHUMP_STATE_DB`.
A binary migration bug was rejected: the 14:43 binary does not create such a table.

## Why it hurt
No backup existed: no timer, no `.backup`, no offsite copy. Newest copy was
`state.db.pre-restore.20261101T053241Z` (5 weeks old); `state.sql` dump dated 2026-10-19.
The YAML mirror is event-driven, not a backup.

## Recovery sources
1. Nov 1 DB backup. 2. YAML import (15). 3. Dec 7 `gap_prs` dump (199). 4. Replay of 294 GitHub PRs
since Nov 1: 46 gaps marked done, 116 PR links, 172 merged PRs replayed. 5. 58 lost gaps stubbed from
PR titles (`notes=reconstructed-from-pr`). 6. ID counters bumped +20 past every observed ID.

## Unrecoverable
Gaps filed Nov 1 – Dec 8 that never reached a PR or YAML; status changes not visible from PRs.

## Reconstructed IDs (58)
The stubs are identifiable in the store with:
`sqlite3 .chump/state.db "SELECT id FROM gaps WHERE notes LIKE '%reconstructed-from-pr%' ORDER BY id"`.
The authoritative list lives there (not duplicated here to avoid drift); first-mate should paste the
output into this section on the next sweep.

## Remediation shipped (RESILIENT-2282)
- `scripts/ops/store-backup.sh` + `chump-store-backup.{service,timer}` (daily 03:30, keep 14, weekly
  rclone offsite to `gdrive:chump-store-backups` via slim, receipt in `backups/offsite-receipt.txt`).
- `scripts/ops/store-restore-drill.sh` — `store_backup_ok` / `store_backup_stale` (>36h pages operator).
- `scripts/ops/store-collapse-guard.sh` — gaps <10% of `backups/last-count` ⇒ `store_collapsed`, page,
  exit 3; wired into the worker tick; backups also refuse to snapshot a collapsed store.
- Receipt: `scripts/ci/test-store-backup.sh` (mutant "guard removed" is KILLED).
