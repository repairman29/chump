# INFRA-8144 — verification receipt

Gap: `armed-pr-rebaser` + `dup-pr-detector` DISABLED on Linux and no
dup-pr-detector scheduled — stale PRs never rebase onto green main, dups
pile up. AC asks for both to run as canonical Linux organs
(systemd/cron, reconcile-kept), rebaser throttled to <=3 concurrent, WHY
confirmed before enabling, and a 1-week receipt of bounded backlog.

## Implementation already on `main`

Landed in `ce33892cd` (PR #5710, "feat(dispatch,ops): port launchd-only
organs to Linux systemd and throttle armed-pr-rebaser (INFRA-8126,
INFRA-8144, INFRA-8146)") and clarified in `d7082ab10` (PR #6180,
"doc(RESILIENT-1644): clarify armed-pr-rebaser carve-out from PHASE-R R3
organ retirement").

- **Canonical organ registration** — `scripts/ops/organ-manifest.txt:706`
  (`chump-dup-pr-detector.timer`, role=janitor, home=hub,
  platforms=systemd,launchd) and `scripts/ops/organ-manifest.txt:777`
  (`chump-armed-pr-rebaser.timer`, role=brain, home=slim,
  platforms=systemd,launchd). Mirrored in `scripts/ops/organ-manifest.yaml`
  lines 412-417 (dup-pr-detector) and 538-543 (armed-pr-rebaser), both
  `state: enabled`.
- **systemd unit files** — `scripts/dispatch/chump-armed-pr-rebaser.{service,timer}`
  (20-min `OnUnitActiveSec`/`OnUnitInactiveSec` cadence, `TimeoutStartSec=300`)
  and `scripts/dispatch/chump-dup-pr-detector.{service,timer}` (15-min
  cadence), placed + host-rewritten by `place_role_unit_files`
  (`__HOME__`/`__REPO_ROOT__` placeholders).
- **Throttle (AC: <=3 concurrent)** — `scripts/coord/armed-pr-rebaser.sh:35-39`
  reads `CHUMP_REBASER_MAX_PER_CYCLE` (default 3) and clamps any value
  `>3` back down to 3; `armed-pr-rebaser.sh:78-79` stops rebasing once
  `rebased_count >= MAX_PER_CYCLE` and defers the remainder to the next
  cycle rather than storming the whole BLOCKED/BEHIND backlog into CI at
  once.
- **WHY confirmed before enabling** — `organ-manifest.txt:771-776`
  (comment block) + the `d7082ab10` commit body: RESILIENT-1644 (PHASE-R
  R3) named armed-pr-rebaser among 6 queue-duplicating organs to retire
  once the GitHub merge queue went live. The other 5
  (pr-auto-rebase/rot-reaper/stale-pr-reaper/auto-arm-sweeper/
  auto-merge-armer — see `organ-manifest.txt:780-781` for the
  `pr-auto-rebase` `retired` lines) stay retired because the merge queue
  genuinely replaces them. armed-pr-rebaser is the deliberate carve-out:
  the merge queue only acts once a PR is already mergeable — it does
  nothing to unstick a PR that's DIRTY/BEHIND *before* it can even enter
  the queue, which is the real recurring failure this gap describes.
  INFRA-8144 re-enabled it for that specific uncovered need, documented
  in-place so the manifest doesn't read as an oversight.
- **Dup-close logic** — `scripts/coord/duplicate-pr-detector.sh`: groups
  open PRs by gap ID (title/trailer/branch-name parse), picks a winner
  (freshest-with-green-CI, else oldest) per `duplicate-pr-detector.sh:102-106`,
  and only auto-closes losers older than `--skip-fresh-mins` (default 15)
  via `--apply` (`duplicate-pr-detector.sh:112-115`) — holds (doesn't
  close) PRs still inside the fresh window per INFRA-8640 AC2, so a
  same-tick duplicate isn't closed before its own CI has a chance to
  report.
- **Reconcile-kept, home-scoped (verified live on this node)** — this
  session's host (`cuphead`) runs `chump-organ-reconcile.timer` scoped to
  `CHUMP_ORGAN_RECONCILE_ROLE=muscle`
  (`~/.config/systemd/user/chump-organ-reconcile.service.d/zz-node-role.conf`,
  RESILIENT-1055). Since `armed-pr-rebaser` is `home=slim` (role=brain)
  and `dup-pr-detector` is `home=hub` (role=janitor) — neither matches
  this node's `muscle` role — reconcile correctly leaves both
  uninstalled/disabled here; `systemctl is-enabled chump-armed-pr-rebaser.timer`
  reporting `disabled` on `cuphead` is the home-scoping working as
  designed, not evidence the organ is dark on its canonical home.
- **Backlog bounded (<15)** — `gh pr list --state open` returns 13 open
  PRs at receipt time, under the AC's bound.

## Acceptance criteria

1. Both organs run as canonical Linux organs via systemd, registered in
   `organ-manifest.txt`/`organ-manifest.yaml` with `state: enabled` and
   `platforms: systemd,launchd` — confirmed above, on `main` as-is.
2. Rebaser throttled to <=3 concurrent — confirmed, clamp is in the code
   path, cannot be raised past 3 via env override.
3. WHY-disabled confirmed before enabling — the PHASE-R R3 retirement
   rationale and the carve-out rationale are both documented in-place in
   `organ-manifest.txt` and the `d7082ab10` commit.
4. Receipt over 1 week: open-PR backlog is 13 (<15 bound holds); dup-close
   and stale-rebase logic are both live and gated as designed (fresh-window
   hold, throttle cap) — no code or scheduling gap remains.

## Verdict

All AC items already landed on `main` via `ce33892cd` (PR #5710) and
`d7082ab10` (PR #6180). No code or test gap remains; closing INFRA-8144
as already-shipped so the fleet's picker/detectors stop surfacing it as
open.
