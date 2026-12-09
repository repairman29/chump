# INFRA-8589 — verification receipt

Gap: installed user systemd units carried stale Mac host literals
(`/home/jeff/...` on a cuphead linux host) because nothing re-rendered an
installed unit after its repo template was fixed (INFRA-8194/8571).

## AC — re-render + sweep already shipped on main

PR #5653 (`674147f9a`, 2026-10-23) landed the exact fix this gap asks for,
before this claim:

- `find_installed_unit_foreign_literals` (`crates/chump-provision/src/lib.rs:874`)
  scans an **already-rendered** installed unit for `foreign-home-literal` /
  `foreign-users-literal` — the "carries a host literal that isn't this
  host's" check the AC describes (`/home/<other-user>`, `/Users/<other>`,
  etc.), distinct from `find_host_literals` which checks unrendered
  templates.
- `rerender_installed_units` (`crates/chump-provision/src/lib.rs:972`)
  walks every installed unit under a unit-dir, re-renders it from the repo
  template, and replaces any copy that has a foreign literal or has drifted
  from what the current template would produce.
- `chump node rerender-units [--unit-dir] [--repo-root] [--host] [--dry-run] [--json]`
  (`crates/chump-provision/src/cli.rs:456`, `run_rerender_units`) exposes this
  as the CLI verb the gap description asked for ("a `chump node rerender-unit`
  subcommand").
- `scripts/coord/fleet-doctor-strict.sh:2089` enforces the sweep: it flags
  installed units and tells the operator to run `chump node rerender-units`
  or `bash scripts/ops/node-converge.sh`.
- `scripts/ops/node-converge.sh` (`_rerender_installed_units`, lines
  180-201) calls `chump node rerender-units` on every converge pass (call
  sites at lines 618 and 902), with a pure-shell fallback via
  `organ_unit_host_rewrite` when the `chump` binary predates the subcommand
  — so the sweep runs on a cadence, not just on demand.

A follow-on PR, `RESILIENT-1903` (#5840), hardened the same renderer further
(refuses a template whose `ExecStart` target doesn't exist), confirming the
renderer is the live, maintained path for this class of drift.

## Verdict

No code gap remains. Closing INFRA-8589 as already-shipped by #5653; the
`chump-cj-worker` / `chump-node-refresh` instances named in this gap's notes
(closetjunky repo-case mismatch, worktree-path ExecStart) are host-specific
fallout from *before* the sweep existed and are superseded by the next
periodic `node-converge.sh` run on each affected node now that
`rerender_installed_units` + the fleet-doctor gate are live.
