# 2026-12-08 — canonical gap store wiped by a test fixture (RESILIENT-2282)

## Timeline (UTC)
- 14:41 worktree `resilient-2262-fleet-1-20261208-144108` created.
- 14:43 binary in use refuses to open a `gaps` table lacking `status` (it created nothing).
- 14:48:45 canonical `$HOME/chump/.chump/state.db` (40 MB, ~15k gaps) replaced by a 36 KB
  fixture (`CREATE TABLE gaps (id TEXT PRIMARY KEY)`). Only match for that DDL:
  `scripts/ci/test-arm-policy.sh` in the 2262 worktree — it built an "empty store" fixture at the
  resolver's default path before pinning `CHUMP_STATE_DB`. Every `chump` call then failed
  `no such column: status`.
- 15:16 first-mate restored (Jeff: "fix what you can").

## Sources used for the restore
1. `state.db.pre-restore.20261101T053241Z` (5 weeks old) as base.
2. `docs/gaps` YAML import (15 gaps; the mirror was stale — 735 done gaps read open).
3. Dec 7 `gap_prs` dump (199 links).
4. Replay of 294 GitHub PRs merged since Nov 1: 46 gaps marked done, 116 PR links.
5. 58 lost gaps stubbed from PR titles (`notes=reconstructed-from-pr`); counters bumped +20 past every observed ID.

## Unrecoverable
Gaps filed Nov 1 – Dec 8 that never reached a PR or YAML, and status changes not visible from PRs.

## Why it hurt
Nothing backed the store up: no timer, no `.backup`, no offsite copy; the YAML mirror is event-driven and
lagged, so it is not a backup. Organs kept running against the stub.

## Fixes (this gap)
- `chump-store-backup.timer` (daily 04:30): `scripts/ops/store-backup.sh` -> `.chump/backups/state-YYYYMMDD.db`, keep 14, `last-count`; Sunday rclone copy to `gdrive:chump-store-backups` (`CHUMP_STORE_RCLONE_CMD="ssh slim rclone"` from the Mac) with an `lsl` receipt.
- `scripts/ops/store-restore-drill.sh`: restores newest backup into scratch, prints gaps count; `store_backup_ok` / `store_backup_stale` (>36h pages).
- `scripts/coord/lib/store-guard.sh`, called at worker tick start: live count < 10% of `last-count` -> `store_collapsed`, page, refuse. The backup itself refuses to snapshot a collapsed store.
- Receipt: `scripts/ci/test-store-backup.sh` (includes mutant: guard removed -> KILLED).
- Companion: resolver fix (RESILIENT-2262 / sibling gap) so test fixtures cannot resolve to the real store.

## The 58 reconstructed IDs
Not enumerated here: the restore ran on the hub and its stub list is not in this repo. List them with
`chump gap list --json | jq -r '.[]|select(.notes|test("reconstructed-from-pr"))|.id'` on the hub
and append to this file. (Open follow-up; the AC asks for the list verbatim.)
