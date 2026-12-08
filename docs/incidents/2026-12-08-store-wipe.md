# Incident 2026-12-08 — canonical gap store wiped by a test fixture (RESILIENT-2282)

## Timeline (UTC)
- 2026-11-01T05:32Z — last backup of the store (`state.db.pre-restore.20261101T053241Z`). Nothing ran after.
- 2026-12-08T14:41Z — worktree for RESILIENT-2262 created; its `scripts/ci/test-arm-policy.sh` creates an "empty store" fixture (`CREATE TABLE gaps (id TEXT PRIMARY KEY)`) at the resolver-default path, i.e. the real canonical `$HOME/chump/.chump/state.db`, before pinning `CHUMP_STATE_DB`.
- 14:48:45Z — `/home/jeff/chump/.chump/state.db` (40 MB, ~15k gaps) replaced by a 36 KB fixture. Every `chump` call fails `no such column: status`.
- 15:16Z — restore by first-mate (operator: "fix what you can").

## Sources used for restore
1. Nov 1 DB backup (5 weeks old) as the base.
2. `docs/gaps/*.yaml` import (15 gaps) — the YAML mirror was stale (735 done gaps read open; CLI-filed gaps never exported); it is not a backup.
3. Dec 7 `gap_prs` dump (199 rows).
4. Replay of 294 GitHub PRs since Nov 1: 46 gaps marked done, 116 PR links, 58 lost gaps stubbed from PR titles (`notes=reconstructed-from-pr`).
5. ID counters bumped +20 past every observed ID.

## Unrecoverable
- Gaps filed Nov 1 – Dec 8 that never reached a PR or the YAML.
- Status/priority changes not visible from PR history.

## Reconstructed IDs (58)
Stubs carry `notes=reconstructed-from-pr`. List them with:
`sqlite3 .chump/state.db "SELECT id FROM gaps WHERE notes LIKE '%reconstructed-from-pr%' ORDER BY id"`
(the operator should paste the frozen list here from the restore log; it was not available to the shipping agent).

## Root cause
No backup organ, and a test fixture was allowed to write to the resolver-default canonical path (RESILIENT-2262 / resolver fix filed alongside).

## Fixes (this gap)
- `chump-store-backup.timer` → `scripts/ops/store-backup.sh`: daily `sqlite3 .backup`, keep 14, weekly rclone offsite with receipt.
- `scripts/ops/store-restore-drill.sh`: restore into scratch, open with the current binary, emit `store_backup_ok` / `store_backup_stale` (>36h pages).
- `scripts/ops/store-guard.sh`: gaps count <10% of last snapshot → `store_collapsed`, page, exit 3 (organs must `|| exit`).
- `scripts/ci/test-store-backup.sh`: fixture receipts, incl. mutant (guard removed → test fails = KILLED).
