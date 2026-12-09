# 2026-12-08 — canonical gap store overwritten by a test fixture (RESILIENT-2282)

## Summary
`/home/jeff/chump/.chump/state.db` (40 MB, ~15k gaps) was replaced at 14:48:45Z by a
36 KB fixture (`CREATE TABLE gaps (id TEXT PRIMARY KEY)` + leases + gap_counters). Nothing
backed the store up; the newest copy was 5 weeks old.

## Timeline (UTC, 2026-12-08)
- 14:41 — worktree for RESILIENT-2262 created; its `scripts/ci/test-arm-policy.sh` builds an
  "empty store" fixture at the *resolved default* path before pinning `CHUMP_STATE_DB`.
- 14:43 — binary refuses to open a gaps table without `status` (not a migration bug).
- 14:48:45 — canonical store overwritten; every `chump` call fails "no such column: status".
- 15:16 — restore by first-mate (below).

## Sources used for the restore
1. `state.db.pre-restore.20261101T053241Z` (Nov 1, 5 weeks old) as base.
2. `docs/gaps` YAML import (15 gaps; mirror was stale — 735 done gaps read open).
3. Dec 7 `gap_prs` dump (199 rows).
4. Replay of 294 GitHub PRs since Nov 1: 46 gaps marked done, 116 PR links.
5. 58 lost gaps stubbed from PR titles (`notes=reconstructed-from-pr`).
6. Counters bumped +20 past every observed ID.

## Unrecoverable
Gaps filed Nov 1..Dec 8 that never reached a PR or YAML; status changes not visible from PRs.

## Reconstructed IDs (57, notes=reconstructed-from-pr)
CREDIBLE-1704 CREDIBLE-1705 CREDIBLE-1706 CREDIBLE-1707 CREDIBLE-1708 CREDIBLE-1709 CREDIBLE-1710 CREDIBLE-1711 CREDIBLE-1712 CREDIBLE-1713 CREDIBLE-1714 CREDIBLE-1715 CREDIBLE-1717 CREDIBLE-1718 CREDIBLE-1720 EFFECTIVE-1936 EFFECTIVE-1937 INFRA-3676 INFRA-472 INFRA-8653 INFRA-8654 INFRA-8655 INFRA-8656 INFRA-8657 INFRA-8660 INFRA-8661 INFRA-9545 INFRA-9552 PRODUCT-437 RESILIENT-2224 RESILIENT-2225 RESILIENT-2226 RESILIENT-2227 RESILIENT-2228 RESILIENT-2231 RESILIENT-2232 RESILIENT-2233 RESILIENT-2237 RESILIENT-2238 RESILIENT-2240 RESILIENT-2244 RESILIENT-2249 RESILIENT-2250 RESILIENT-2252 RESILIENT-2253 RESILIENT-2254 RESILIENT-2255 RESILIENT-2256 RESILIENT-2260 RESILIENT-2261 ZERO-WASTE-152 ZERO-WASTE-153 ZERO-WASTE-154 ZERO-WASTE-159 ZERO-WASTE-161 ZERO-WASTE-163 ZERO-WASTE-166 

## Fixes (RESILIENT-2282)
- `chump-store-backup.{service,timer}` (organ manifest, role=data): daily `sqlite3 .backup` to
  `.chump/backups/state-YYYYMMDD.db` (keep 14), weekly rclone offsite (`gdrive:chump-store-backups`,
  or `CHUMP_BACKUP_SSH=slim`) with `offsite-receipt.txt`.
- `scripts/ops/store-restore-drill.sh`: restores newest backup into scratch, opens it, prints gaps;
  emits `store_backup_ok` / `store_backup_stale` (>36h, pages via curated Discord).
- `scripts/ops/lib/store-guard.sh`: gaps < 10% of `backups/last-count` => `store_collapsed`, page,
  non-zero exit; wired at worker tick start and in the backup itself (never rotates good backups out).
- Receipt: `scripts/ci/test-store-backup.sh` (includes guard-removed mutant => KILLED).
