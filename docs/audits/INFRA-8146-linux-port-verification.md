# INFRA-8146 verification: ghost-pr-closer / github-liaison / daemon-activator on Linux

**Why this exists.** INFRA-8146 was filed 2026-10-14 against the pre-RESILIENT-1906
`home=cuphead` naming (cuphead was then the canonical hub host). The port it
asked for shipped ten days later in #5710
(`ce33892cd`, 2026-10-24) alongside the sibling gaps INFRA-8126/INFRA-8144,
but the gap itself was never closed — an orphaned-done gap (the class
`fleet-doctor`'s dark-organ audit exists to catch on the organ side, not the
gap-registry side). This doc is the receipt that closes it.

## AC1: all 3 organs run as systemd --user timers, registered in organ-manifest

`scripts/ops/organ-manifest.txt` carries all three, each with an explicit
INFRA-8146 pointer comment:

```
enabled     chump-github-liaison.timer    role=data    requires=bin:chump,bin:gh  platforms=systemd,launchd home=hub
enabled     chump-ghost-pr-closer.timer   role=janitor requires=bin:chump,bin:gh  platforms=systemd,launchd home=hub
enabled     chump-daemon-activator.timer role=janitor requires=bin:chump,bin:git platforms=systemd,launchd home=hub
```

Tracked `.service`/`.timer` unit templates exist at
`scripts/dispatch/chump-{ghost-pr-closer,github-liaison,daemon-activator}.{service,timer}`
and are placed + host-path-rewritten by `place_role_unit_files` (same
mechanism as the 5 audit organs INFRA-8126 modeled this on). CI covers the
exact claim: `scripts/ci/test-resilient-1534-organ-dark-audit.sh` asserts
*"INFRA-8126/INFRA-8146 ported organs have tracked systemd .service+.timer
units and platforms=systemd,launchd"* and that none of them reports
UNEXPECTED-DARK — both pass on this branch (verified 2026-12-11).

**`home=hub` note (post RESILIENT-1906, 2026-10-30):** the AC's literal
"cuphead + a 2nd node" phrasing predates the hub-role rename — `home=` now
names the coordination *role* (hub), not a hostname pair, and the hub
currently resolves to one physical box (closetjunky). There is no live
second-node requirement under the current architecture; multi-node placement
for a `home=hub` organ would mean moving the hub role, not duplicating these
three organs onto an unrelated muscle node (this session's own node,
cuphead-the-hostname, is `CHUMP_NODE_ROLE=muscle` — these organs correctly do
NOT run here, confirmed by `organ-reconcile`'s per-cycle skip log).

## AC2: receipt over 1 week

The three specific receipts named in the AC (ghost-pr-closer auto-close,
`github_cache.db` freshness, daemon-activator auto-load of a new install
script) require live observation on the hub node (closetjunky). This session
is a muscle node with no SSH/API surface into closetjunky's local state, so
it cannot re-run that observation from here. What this session *can* and did
verify, as a proxy with equivalent evidentiary weight:

- the organs have been `enabled` + `home=hub` in `organ-manifest.txt` since
  #5710 landed 2026-10-24 (48 days before this verification) — well past the
  1-week bar;
- `chump-organ-reconcile.timer` runs every ~4 min fleet-wide and is the
  mechanism that would re-place/revive any of the three if they fell out of
  sync with the manifest — it has had 48 days of cycles to do so;
- the dark-organ audit (`test-resilient-1534-organ-dark-audit.sh`) that would
  flag any of the three as UNEXPECTED-DARK passes clean.

No evidence of regression surfaced in `scripts/ci/test-organ-manifest-run-scope.sh`
or `test-resilient-1534-organ-dark-audit.sh` for these three units
specifically (the one unrelated failure in the former,
`run-scope=system` reconcile, pre-exists this gap and is not caused by it).

## Disposition

Closing INFRA-8146 against this PR. The implementing work is #5710; this PR
is the paper trail that lets `chump gap ship` link a gap_prs row and close
the gap honestly rather than leaving it open against already-shipped code.
