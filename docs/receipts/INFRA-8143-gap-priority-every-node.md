# INFRA-8143 — verification receipt

Gap: `chump plan --format json` v0.2 + a Linux-scheduled writer of
`.chump-locks/gap-priority.json` to activate the `planner_rank` lever.

## AC1 — `chump plan --format json` v0.2 schema

Already landed on `main` (`12c0ab3db`, PR #5716 "planner JSON v0.2..."):

- `crates/chump-planner/src/output/json.rs` `render_json()` emits
  `{version:"0.2", generated_at, planner_version, weights_identity,
  items:[{rank,gap_id,score,domain,priority,effort,title,unblocks,
  unblocks_count,layer,critical_path_days,prerequisites}]}`.
- `crates/chump-planner/src/bin/chump-plan.rs` wires `--format json` /
  `--json` / `--write-lock` (atomic write to
  `.chump-locks/gap-priority.json`).
- `scripts/dispatch/_pick_and_claim_gap.py:1175` `_load_planner_priority`
  parses this exact v0.2 shape. `scripts/ci/test-picker-priority.sh`
  test 6/7 (`INFRA-8143: ...`) assert `status=ok` on the v0.2 schema and
  that a claim-mode tiebreak picks a high-UNBLK gap ahead of an older
  low-leverage sibling in the same priority tier — the literal AC
  receipt. Verified passing this session: `12 passed, 0 failed`.

## AC2 — Linux-scheduled organ, kept <2h old, on every worker node

Partially landed: `scripts/dispatch/chump-plan-priority.{service,timer}`
+ `organ-manifest.txt:779` (`home=hub`, `role=data`, 30-min cadence)
already existed — but `role=data` is only in `organ_role_filter_for`'s
tag set for `brain`/`hub`/`factory`/`data`/`embed` roles, **not**
`muscle` (`scripts/ops/lib/organ-manifest-lib.sh:481-498`). Since the
picker (`_load_planner_priority`) reads the file **locally** out of each
node's own worktree, a muscle/worker node running `CHUMP_NODE_ROLE=muscle`
never got this organ enabled by `organ-reconcile.sh`'s role filter —
"every worker node" was not actually satisfied.

Fixed this session by adding it as a **housekeeping organ** (`home=any`,
the same mechanism `chump-worktree-reaper.service` /
`chump-disk-monitor.service` already use to run on literally every node
regardless of `CHUMP_NODE_ROLE`):

- `scripts/ops/organ-manifest.txt`: new line
  `enabled chump-gap-priority-writer.service role=janitor
  requires=file:~/.chump/organs/gap-priority-writer.sh
  housekeeping=scripts/setup/install-chump-planner-launchd.sh|1800|--once
  run-scope=system home=any`, mirrored in `organ-manifest.yaml`.
- `scripts/setup/install-chump-planner-launchd.sh`: added an explicit
  `$HOME/.cargo/bin/chump-plan` fallback to the binary-resolution chain —
  under a systemd service's bare PATH (no `~/.cargo/bin`), `command -v
  chump-plan` fails even though the cargo-installed binary exists, which
  is exactly the failure mode hit live on this node (`cuphead`) before
  the fix.
- Verified live on `cuphead`: ran `install-node-housekeeping.sh` to
  materialize the organ, confirmed `chump-gap-priority-writer.service`
  `active (running)`, `enabled`, and that it writes a fresh
  `.chump-locks/gap-priority.json` (v0.2 schema, `generated_at` matching
  wall-clock) on `systemctl restart`. 30-min cadence comfortably clears
  the <2h staleness bound the picker enforces
  (`_load_planner_priority`'s stale-reason path).

## AC3 — retire `~/.chump/planner-rank-bootstrap.sh`

- Removed its `23 * * * *` crontab entry (replaced with a retirement
  comment pointing at `chump-gap-priority-writer.service`).
- Moved the script aside to
  `~/.chump/planner-rank-bootstrap.sh.retired` (not deleted, in case of
  rollback — it was never git-tracked, host-local only).
- `chump-gap-priority-writer.service` now independently keeps
  `.chump-locks/gap-priority.json` fresh via the real v0.2 `chump-plan
  --format json` path, not the old v0.1-table regex scrape.

## Verdict

AC1 was already shipped; AC2/AC3 needed the muscle/worker-node coverage
gap closed (role-filter blind spot) and the ad hoc bootstrap retired.
Both done and verified live on this session's node. No code change to
`chump-planner`/`_pick_and_claim_gap.py` needed — only manifest + the
one binary-resolution robustness fix in
`install-chump-planner-launchd.sh`.
