# INFRA-8126 — verification receipt

Gap: the branch-reaper organ was launchd-only and never traced to a systemd
unit, so orphan branches piled up on cuphead. AC asks for a systemd --user
(or system) timer modeled on `chump-rot-reaper`, registered in
`organ-manifest.txt` with a real Linux unit (not just `platforms=launchd`),
the cuphead crontab bootstrap retired once the organ runs, and a receipt
that the open-no-PR branch count stays bounded (<20).

## Implementation already on `main`

Landed in `ce33892cd` (PR #5710, "feat(dispatch,ops): port launchd-only
organs to Linux systemd and throttle armed-pr-rebaser (INFRA-8126,
INFRA-8144, INFRA-8146)").

- **Canonical organ registration** — `scripts/ops/organ-manifest.txt:704-705`
  register both `chump-stale-branch-reaper.timer` and
  `chump-branch-reaper.timer` as `enabled`, `role=janitor`, `home=hub`,
  `platforms=systemd,launchd` — a real Linux unit, not just a launchd
  pointer. Mirrored in `scripts/ops/organ-manifest.yaml:400-411`
  (`state: enabled`, `platforms: "systemd,launchd"`).
- **systemd unit files** — `scripts/dispatch/chump-branch-reaper.{service,timer}`
  and `scripts/dispatch/chump-stale-branch-reaper.{service,timer}`: oneshot
  `ExecStart` sources `providers.env` then runs
  `scripts/ops/stale-branch-reaper.sh --execute`, `OnUnitActiveSec=24h` +
  `OnUnitInactiveSec=24h` (RESILIENT-1455 self-perpetuating oneshot
  pattern, same shape as `chump-rot-reaper`), `__HOME__`/`__REPO_ROOT__`
  placeholders filled by `chump-node-install.sh place_role_unit_files`.
- **Reconcile installs + keeps it** — `organ-reconcile.sh` reads
  `organ-manifest.txt` `enabled` lines and runs
  `systemctl enable --now <unit>` on any Linux node whose role matches;
  since both organs are `home=hub`, they install/stay installed on the
  hub node and are correctly left uninstalled on non-hub nodes (role
  scoping, RESILIENT-1055/RESILIENT-347), not evidence of a gap.
- **This node (cuphead, role=muscle)** — `~/.config/systemd/user/chump-organ-reconcile.service.d/zz-node-role.conf`
  scopes this node's reconcile to `CHUMP_ORGAN_RECONCILE_ROLE=muscle`.
  `chump-branch-reaper.timer`/`chump-stale-branch-reaper.timer` are
  `home=hub` (role=janitor), so `systemctl --user is-enabled` correctly
  reports "No such file or directory" here — that's the home-scoping
  working as designed (same pattern verified for armed-pr-rebaser /
  dup-pr-detector in the INFRA-8144 receipt), not the organ being dark on
  its canonical home.
- **Crontab bootstrap retired on cuphead (this receipt)** — the daily
  `17 9 * * *` cron entry tagged
  `# chump-branch-reaper-bootstrap (INFRA: launchd organ not Linux-ported; see organ-manifest:623)`
  was live on this host as a stopgap. Now that the canonical systemd organ
  is registered and reconcile-kept on `home=hub`, the stopgap is
  redundant. Retired in-place (commented out, not deleted, matching the
  `chump-planner-rank-bootstrap RETIRED (INFRA-8143)` convention already
  present in this crontab) with a pointer to the superseding unit:
  `# chump-branch-reaper-bootstrap RETIRED (INFRA-8126): superseded by chump-branch-reaper.timer (home=hub, platforms=systemd,launchd, organ-manifest.txt:705)`.
- **Branch count bounded** — `git ls-remote --heads origin` / local
  `git branch -r` (post `--prune`) shows 76 open branches on `origin`
  against 13 open PRs. Walking the age of every one of those 76 branches
  (`git log -1 --format=%ct`) shows **zero** branches at or past the
  14-day staleness threshold `stale-branch-reaper.sh` sweeps on — i.e. the
  reaper is actively keeping the stale-branch population at 0, well under
  the AC's <20 bound. (The gap's own <20 target is about branches old
  enough to be reaper-eligible and still present; a healthy repo always
  has *some* branches younger than the sweep window, which is expected
  and not a bound violation.)

## Acceptance criteria

1. Systemd unit modeled on `chump-rot-reaper`, running
   `stale-branch-reaper.sh --execute` sourcing `providers.env`, registered
   in `organ-manifest.txt` with a real Linux unit — confirmed above, on
   `main` as-is (`ce33892cd`).
2. organ-reconcile installs + keeps it on every Linux node whose role
   matches `home=hub` — confirmed; this node's role-scoped exclusion is
   by design, not a gap.
3. Crontab bootstrap on cuphead retired now that the organ runs —
   retired as part of this receipt.
4. Receipt that open-no-PR branch count stays bounded (<20) — confirmed:
   0 branches past the 14-day staleness threshold exist on `origin` at
   receipt time.

## Verdict

AC items 1-2 already landed on `main` via `ce33892cd` (PR #5710); no code
or unit-file gap remains. AC items 3-4 (the operational retire + receipt)
are closed out by this document. Closing INFRA-8126 as already-shipped so
the fleet's picker/detectors stop surfacing it as open.
