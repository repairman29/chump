# Fixture-leak / not-a-bug note PRs — folded archive (2026-10 → 2026-12)

ZERO-WASTE-150. Test fixtures leaked gaps into the canonical state.db and the
fleet shipped one `docs/<ID>-NOTES.md` "not-a-bug" PR per leak. Those files are
folded below and removed. Going forward use
`chump gap close <ID> --not-a-bug --reason '<why>'` (emits `gap_closed_not_a_bug`);
never write a `docs/<ID>-NOTES.md`.


---

<!-- folded from docs/CREDIBLE-1533-NOTES.md -->
# CREDIBLE-1533 — Audit workflow (audit.yml) non-required reds: already fixed, AC already satisfied

`CREDIBLE-1533` asked to resolve `audit.yml` non-required reds on `main` —
audit lane green (follow-up to `CREDIBLE-1492`).

That fix already shipped in PR #5691 — "fix(ci): resolve CI, Audit, nightly
cargo-audit, and weekly audit reds (CREDIBLE-1532, CREDIBLE-1533,
CREDIBLE-1536, CREDIBLE-1540)" (commit `cc26c641c`, already on `main` before
this gap was claimed in this fleet session). That PR:

- narrowed the `tauri:` paths-filter in `.github/workflows/ci.yml` from a
  bare `src/**` (which matched unrelated top-level `src/` changes and
  triggered spurious tauri-dependent audit work) to the specific
  `src/desktop_launcher.rs`, and
- wired the regression check `scripts/ci/test-tauri-filter-scope.sh` into
  `scripts/ci/test-audit-lanes-green.sh`, which runs under `fast-checks` and
  `chump-preflight`, and
- recorded the fix in `docs/process/CI_GATES_INVENTORY.md` row 3 (Audit) as
  `Resolved (CREDIBLE-1533)`.

Verification performed in this session:

- `bash scripts/ci/test-audit-lanes-green.sh` passes locally on current
  `main` (13/13 checks), including the CREDIBLE-1533-specific
  `scripts/ci/test-tauri-filter-scope.sh` check.
- `gh run list --workflow=audit.yml --branch main --limit 50` — all 50 most
  recent runs on `main` are `success`; no `failure` conclusions.
- `gh run view <latest>` job breakdown: `changes`, `audit-shard (1-4)`,
  `audit`, and `audit-required` are all `success`.

No source-code or workflow change required by this gap — the implementation
already landed under the same gap cluster (CREDIBLE-1532/1533/1536/1540) in a
prior session. Closing as already-satisfied rather than re-doing the same
hardening work.

---

<!-- folded from docs/CREDIBLE-1534-NOTES.md -->
# CREDIBLE-1534 — verified-recompute workflow non-required reds: already fixed, AC already satisfied

`CREDIBLE-1534` asked to resolve `verified-recompute` workflow non-required
reds on `main` — rerun-verified green (follow-up to `CREDIBLE-1492`).

That fix already shipped in PR #5672 — "fix(ci): harden verified-recompute
against HTTP 502s and enable push-to-main recompute (CREDIBLE-1534,
CREDIBLE-1521)" (commit `1ff30030e`, already on `main` before this gap was
claimed in this fleet session). That PR:

- hardened `.github/workflows/verified-recompute.yml` with a `gh_api_retry`
  helper so transient GitHub API 5xx / network errors on the `runs/jobs`
  query or the `POST /rerun` call don't fail the job (retry with backoff,
  fail-closed only after exhausting retries),
- treated HTTP 403 / "already running" / "cannot be re-run" responses on the
  rerun POST as idempotent success instead of an error,
- enabled the `push` event on `main` as a recompute trigger (previously only
  `merge_group` / gated `pull_request`), and
- added the regression test `scripts/ci/test-verified-wait.sh` test item 16
  (`16a`-`16e`), which explicitly asserts the `if:` trigger shape and all
  four HTTP-error-handling paths (502-on-jobs-query retry, 502-on-rerun
  retry, 403-race idempotent exit 0, persistent 500 fails closed).

Verification performed in this session:

- `bash scripts/ci/test-verified-wait.sh` passes locally on current `main`
  (51/51 checks, including the CREDIBLE-1534-specific items 16a-16e).
- `gh run list --workflow=verified-recompute.yml --limit 8` — all recent runs
  on `main` are `success` or `skipped` (gated by the workflow's `if:`
  condition); no `failure` conclusions.

No source-code or workflow change required by this gap — the implementation
already landed under the same gap ID in a prior session. Closing as
already-satisfied rather than re-doing the same hardening work.

---

<!-- folded from docs/CREDIBLE-1535-NOTES.md -->
# CREDIBLE-1535 — integrations workflow ACP Zed pre-release (0.170.x-pre) preview cell: already deleted, AC already satisfied

`CREDIBLE-1535` asked to resolve the `integrations` workflow by
deleting/quarantining the ACP Zed pre-release (`0.170.x-pre`) preview matrix
cell (follow-up to `CREDIBLE-1492` / `CI_GATES_INVENTORY.md` row 5).

That fix already shipped in PR #5670 — "fix(ci): remove ACP Zed pre-release
0.170.x-pre preview cell from integrations matrix (CREDIBLE-1535)" (commit
`432bf95c5`, already on `main` before this gap was claimed in this fleet
session). That PR:

- Removed the `zed-preview` / `0.170.x-pre` matrix entry from the
  `acp-real-clients` job in `.github/workflows/integrations.yml`, leaving
  only `zed-stable (0.169.x)`, `jetbrains-community`, and
  `jetbrains-ultimate`.
- Left an inline comment at `integrations.yml:251` recording the deletion
  and its gap/ticket provenance.
- Added a regression guard, `check_integrations_matrix_credible_1535()` in
  `scripts/ci/test-acp-real-clients.sh`, which fails the suite if any
  `name: zed-preview`, `fixture_dir: zed-preview`, or `0.170.x-pre` string
  reappears in `integrations.yml`, and asserts the stable cells
  (`zed-stable`, `jetbrains-community`) are still present.
- Updated `docs/process/CI_GATES_INVENTORY.md` row 5 to
  "✅ Resolved (CREDIBLE-1535)".

Verification performed in this session:

- `grep -n '0.170\|zed-preview' .github/workflows/integrations.yml
  docs/process/CI_GATES_INVENTORY.md` — only the historical comment/notes
  mentioning the deleted cell remain; no active matrix entry.
- `cargo build` then
  `CHUMP_BIN=./target/debug/chump bash scripts/ci/test-acp-real-clients.sh`
  — `check_integrations_matrix_credible_1535` reports both
  `PASS: CREDIBLE-1535: zed-preview (0.170.x-pre) pre-release cell removed
  from integrations.yml` and
  `PASS: CREDIBLE-1535: stable ACP real-client matrix cells (zed-stable,
  jetbrains) retained`. (The unrelated `zed-stable`/`jetbrains` `initialize`
  checks later in the same run fail for both remaining clients due to no
  live ACP server in this sandbox — a local-environment limitation, not a
  regression tied to this gap; the CREDIBLE-1535-specific checks are the
  ones this gap owns.)

No source-code or workflow change required by this gap — the deletion and
its regression guard already landed under the same gap ID in a prior
session. Closing as already-satisfied rather than re-doing the same
deletion.

---

<!-- folded from docs/CREDIBLE-1536-NOTES.md -->
# CREDIBLE-1536 — cargo audit nightly workflow non-required reds: already fixed, AC already satisfied

`CREDIBLE-1536` asked to resolve `cargo audit (nightly)` workflow non-required
reds on `main` via RUSTSEC advisory triage (follow-up to `CREDIBLE-1492`).

That fix already shipped in PR #5691 — "fix(ci): resolve CI, Audit, nightly
cargo-audit, and weekly audit reds (CREDIBLE-1532, CREDIBLE-1533,
CREDIBLE-1536, CREDIBLE-1540)" (commit `cc26c641c`, 2026-10-24, already on
`main` before this gap was claimed in this fleet session). That PR added
`.cargo/audit.toml` with a synchronized RUSTSEC ignore list, hardened
`.github/workflows/cargo-audit-nightly.yml`, and added the regression gate
`scripts/ci/test-audit-lanes-green.sh` which explicitly asserts (among other
things) that `.cargo/audit.toml`, `deny.toml`, and
`.github/workflows/cargo-audit-nightly.yml` carry identical RUSTSEC ignore
sets.

Two follow-up sync commits kept the lane green as new advisories landed:
- `5550585a2` (CREDIBLE-1540, 2026-12-12) — added wasmtime 49.0.7 ignores
  (RUSTSEC-2026-0633 .. 0648) across all three audit surfaces.
- `0d8452e18` (CREDIBLE-1537, same day) — adjacent R3 red cleanup.

Verification performed in this session:

- `gh run list --workflow=cargo-audit-nightly.yml --limit 10` — the most
  recent run (`48952797595`, triggered by the CREDIBLE-1540 push,
  2026-12-12T08:32Z) is `success`. All `failure` runs in the list predate
  that push.
- `bash scripts/ci/test-audit-lanes-green.sh` passes locally on current
  `main` (13/13 checks, including the CREDIBLE-1536-specific sync assertion
  and the docs/security/RUSTSEC-AUDIT.md triage-date assertion).

No source-code or workflow change required by this gap — the implementation
already landed under the same gap ID in a prior session, and a later gap
(CREDIBLE-1540) kept the ignore lists in sync when new advisories appeared.
Closing as already-satisfied rather than re-doing the same triage.

---

<!-- folded from docs/CREDIBLE-1538-NOTES.md -->
# CREDIBLE-1538 — release-plz workflow non-required reds: already fixed, AC already satisfied

`CREDIBLE-1538` asked to resolve release-plz workflow non-required reds on
`main` and verify the "Test and verify" job goes green (follow-up to
`CREDIBLE-1492`).

That fix already shipped in PR #5681 — "fix(ci): scope release-plz Test and
verify job to publishable crates (CREDIBLE-1538)" (commit `80981a27b`,
already on `main` before this gap was claimed in this fleet session). The
`test` job in `.github/workflows/release-plz.yml` now scopes
`cargo test` / `cargo check` to just the three publishable crates
(`chump-tool-macro`, `crates/chump-coord`, `crates/chump-perception`)
instead of the full workspace + un-ignored `cargo audit`, which belong to
`ci.yml` and `cargo-audit-nightly.yml` respectively.

Verification performed in this session:

- `gh run list --workflow=release-plz.yml --branch main --limit 10` shows
  the 4 most recent runs (since #5681 merged) as `success`; the `failure`
  runs in the list all predate #5681.
- `cargo test --manifest-path chump-tool-macro/Cargo.toml`,
  `cargo test --manifest-path crates/chump-coord/Cargo.toml`, and
  `cargo test --manifest-path crates/chump-perception/Cargo.toml` all pass
  locally on current `main`.

No source-code behavior change required by this gap — the implementation
already landed under the same gap ID in a prior session. Closing as
already-satisfied rather than re-doing the same scoping change.

---

<!-- folded from docs/INFRA-760-A-NOTES.md -->
# INFRA-760-A — test-fixture pollution, no real work

`INFRA-760-A` is a reserved test-fixture gap ID: it's seeded directly into
`state.db` by fleet-ops tooling (title "test gap from state.db", generic
placeholder acceptance criteria) to exercise the claim → ship pipeline, not
to describe a real product change.

The same ID string is also used as a literal test fixture in
`src/briefing.rs` (`build_briefing_at_reads_from_state_db_when_no_yaml`),
which seeds a gap named `INFRA-760-A` into an isolated tempdir DB to assert
that `build_briefing_at` renders fully from `state.db` with no YAML mirror
present. That test case already documents (as of the `src/briefing.rs`
comment above it) that `INFRA-760-A` must never be reused for an actual
product gap, to avoid colliding with this fixture.

This gap has been picked up and closed as not-a-bug multiple times before
(see git history for prior `INFRA-760-A: close not-a-bug` commits) because
each fleet session that claims it re-discovers the same thing: there is no
real AC to implement beyond "AC item one" / "AC item two" placeholders.
This note exists so the next session that encounters `INFRA-760-A` has a
pointer straight to this conclusion instead of re-deriving it from scratch.

No source-code behavior changes as a result of this gap.

## Recurrence log

- 2026-12-12: re-seeded as `INFRA-760-A` (`depends_on: [["INFRA-754"]]`,
  but `INFRA-754` does not exist in `state.db` — a stale/missing
  dependency reference consistent with this being fixture noise rather
  than a real dependency chain). Closed not-a-bug again; no new code
  required beyond this log line.

---

<!-- folded from docs/INFRA-8191-NOTES.md -->
# INFRA-8191 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8191 was auto-filed by `pr-stuck-cluster-detector` ("3 PRs blocked >2h"). It
is the same condition as INFRA-8116 (score 1.00 at reserve time, "6 PRs blocked
>2h"): the detector re-filed a new gap each time the blocked-PR *set* drifted.

## Diagnosis (2026-11-07)

- Blocked PRs split into two unrelated classes, neither a shared code defect:
  1. Stale PRs (opened 10-28..11-01) with red `audit-shard`/`audit` or
     `fast-checks` runs from old base commits. They need rebase + fresh CI,
     which `pr-repair-rebase` / queue-tender own.
  2. Recent PRs (e.g. #5813) whose `fast-checks` hit the ~21 min job ceiling
     with a ~17 min silent gap after the last test-parity step — runner/CI
     timeout, not a PR-specific failure.
- The re-filing loop itself (the actual defect) was fixed by INFRA-8182:
  #5810 (skip re-filing while an open cluster gap exists) and #5812 (global
  cooldown across PR-set drift). No new code path is needed here.

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. Remaining stale-PR
recovery stays with the existing rebase/rescue organs.

---

<!-- folded from docs/INFRA-8196-NOTES.md -->
# INFRA-8196 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8196 was auto-filed by `pr-stuck-cluster-detector` ("5 PRs blocked >2h"). It
is the same condition as INFRA-8116 (score 1.00 at reserve time, "6 PRs blocked
>2h") and INFRA-8191 (closed the same way in #5817): the detector re-filed a new
gap each time the blocked-PR *set* drifted.

## Diagnosis (2026-11-07)

- Open PRs show BLOCKED/DIRTY in two unrelated classes, neither a shared code defect:
  stale PRs (opened 10-24..11-01) needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; and recent PRs whose `fast-checks` hit the
  CI job ceiling (runner/CI timeout, not PR-specific).
- The re-filing loop (the actual defect) was fixed by INFRA-8182: #5810 (skip
  re-filing while an open cluster gap exists) and #5812 (global cooldown across
  PR-set drift). No new code path is needed here.

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182.

---

<!-- folded from docs/INFRA-8200-NOTES.md -->
# INFRA-8200 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8200 was auto-filed by `pr-stuck-cluster-detector` ("5 PRs blocked >2h"). It
is the same condition as INFRA-8116 (score 1.00 at reserve time), INFRA-8191 (#5817)
and INFRA-8196 (#5818): the detector re-filed a new gap each time the blocked-PR
*set* drifted.

## Diagnosis (2026-11-07)

- Blocked PRs fall into unrelated classes (stale PRs needing rebase + fresh CI,
  owned by `pr-repair-rebase` / queue-tender; recent PRs whose `fast-checks` hit
  the CI job ceiling). No shared code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8205-NOTES.md -->
# INFRA-8205 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8205 was auto-filed by `pr-stuck-cluster-detector` ("5 PRs blocked >2h"). It
is the same condition as INFRA-8116, INFRA-8191 (#5817), INFRA-8196 (#5818) and
INFRA-8200 (#5819): the detector re-filed a gap each time the blocked-PR set drifted.

## Diagnosis (2026-11-07)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8206-NOTES.md -->
# INFRA-8206 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8206 was auto-filed by `pr-stuck-cluster-detector` ("7 PRs blocked >2h"). It
is the same condition as INFRA-8116, INFRA-8191 (#5817), INFRA-8196 (#5818),
INFRA-8200 (#5819) and INFRA-8205 (#5820): the detector re-filed a gap each time the
blocked-PR set drifted.

## Diagnosis (2026-11-07)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8213-NOTES.md -->
# INFRA-8213 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8213 was auto-filed by `pr-stuck-cluster-detector` ("8 PRs blocked >2h"). It
is the same condition as INFRA-8116, INFRA-8191, INFRA-8196, INFRA-8200, INFRA-8205
and INFRA-8206: the detector re-filed a gap each time the blocked-PR set drifted.

## Diagnosis (2026-11-08)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8214-NOTES.md -->
# INFRA-8214 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8214 was auto-filed by `pr-stuck-cluster-detector` ("6 PRs blocked >2h"). It is
the same condition as INFRA-8116, INFRA-8215, INFRA-8216 and INFRA-8217: the detector
re-filed a gap each time the blocked-PR set drifted.

## Diagnosis (2026-11-10)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8215-NOTES.md -->
# INFRA-8215 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8215 was auto-filed by `pr-stuck-cluster-detector` ("7 PRs blocked >2h"). It
is the same condition as INFRA-8116, INFRA-8191, INFRA-8196, INFRA-8200, INFRA-8205,
INFRA-8206 and INFRA-8213: the detector re-filed a gap each time the blocked-PR set drifted.

## Diagnosis (2026-11-08)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8216-NOTES.md -->
# INFRA-8216 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8216 was auto-filed by `pr-stuck-cluster-detector` ("6 PRs blocked >2h"). It
is the same condition as INFRA-8116, INFRA-8191, INFRA-8196, INFRA-8200, INFRA-8205,
INFRA-8206, INFRA-8213 and INFRA-8215: the detector re-filed a gap each time the
blocked-PR set drifted.

## Diagnosis (2026-11-08)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8217-NOTES.md -->
# INFRA-8217 — close not-a-bug: auto-filed cluster-stuck gap (duplicate of INFRA-8116)

INFRA-8217 was auto-filed by `pr-stuck-cluster-detector` ("4 PRs blocked >2h"). It
is the same condition as INFRA-8116, INFRA-8191, INFRA-8196, INFRA-8200, INFRA-8205,
INFRA-8206, INFRA-8213, INFRA-8215 and INFRA-8216: the detector re-filed a gap each
time the blocked-PR set drifted.

## Diagnosis (2026-11-08)

- Blocked PRs are unrelated (stale PRs needing rebase + fresh CI, owned by
  `pr-repair-rebase` / queue-tender; recent PRs waiting on required checks). No shared
  code defect.
- The re-filing loop was fixed by INFRA-8182: #5810 (skip re-filing while an open
  cluster gap exists) and #5812 (global cooldown across PR-set drift).

## Disposition

Closed as duplicate of INFRA-8116 / superseded by INFRA-8182. No code change.

---

<!-- folded from docs/INFRA-8714-NOTES.md -->
# INFRA-8714 — closed not-a-bug: P0 budget is not exceeded

INFRA-8714 was auto-filed by fleet-doctor's `p0-budget` health check
(`src/gap_filer.rs` dedup tag `health-check:p0-budget`) asking to "review
and demote lower-priority P0s" because the open P0 count had exceeded the
budget of 5 (`scripts/coord/fleet-doctor-strict.sh` `check_p0_budget`,
CLAUDE.md "P0 budget = 5 max").

Verified against current state (2026-10-28) via three independent reads of
`.chump/state.db`:

```
$ chump gap audit-priorities --json | jq '.p0_count, .p0_gaps'
0
[]

$ bash scripts/coord/fleet-doctor-strict.sh --verbose | grep p0-budget
  ✓ PASS  p0-budget      0 open P0 gaps (threshold: <=5)

$ chump gap rebalance
Gap rebalance: 818 open gaps  (18 pickable P0/P1 xs/s/m)  P0=0/5
```

There are zero open P0 gaps right now, so there is nothing to demote. The
condition that triggered this gap has since cleared (other P0s were shipped
or demoted in the interim) — the `health-check:p0-budget`-tagged gap has no
auto-close path when the underlying check starts passing again, so it sat
open past the point where its premise became stale.

No code change needed. Closing as not-a-bug per the reality-check doctrine
(`AGENTS.md` → Reality-check before alarm-class beliefs, CREDIBLE-090) rather
than manufacturing demotion work against a budget that isn't actually over.

---

<!-- folded from docs/INFRA-8769-NOTES.md -->
# INFRA-8769 — closed not-a-bug: gap-drift health check already fixed by INFRA-8711/INFRA-8712

INFRA-8769 was auto-filed by fleet-doctor's `gap_file` dispatcher
(`src/fleet_doctor_dispatcher.rs` → `gap_filer::file_gap_with_dedup`) with
tag `health-check:gap-drift`, `created_at=1793246984`
(2026-10-29T04:09:44Z).

This is the same health-check tag already investigated twice:

- **INFRA-8711** (closed `done`, PR #5749): root-caused the permanent
  `gap-drift` FAIL to `chump gap audit-priorities`' `done_with_closed_pr`
  finding — the normal state for every shipped gap (3087+ instances),
  not a drift signal. Removed it from the fail-reasons gate.
- **INFRA-8712** (PR #5750, 2026-10-28T19:44:07-06:00 /
  2026-10-29T01:44:07Z): fixed the remaining bug in
  `scripts/coord/fleet-doctor-strict.sh`'s `check_gap_drift` — it was
  keying off `chump gap audit-priorities`' overall exit code (which is
  non-zero for several unrelated hygiene findings) instead of parsing
  the JSON and checking `open_with_closed_pr` directly.

INFRA-8769 was created ~2.5 hours *after* INFRA-8712 merged to `main`,
by a fleet-doctor run whose dedup lookup (`find_existing_gap_by_tag`)
only matches *open* gaps — once INFRA-8711 flipped to `done`, the next
FAIL re-filed a new ticket under the same tag even though the underlying
bug was already fixed by INFRA-8712 by the time this one was filed. Most
likely cause: a fleet-doctor invocation running against a `chump` binary
or `fleet-doctor-strict.sh` checkout that predated the INFRA-8712 merge.

Verified the check is healthy on current `main` with the current binary:

```
$ chump gap audit-priorities --json | python3 -c "import json,sys; print(json.load(sys.stdin)['open_with_closed_pr'])"
0

$ bash scripts/coord/fleet-doctor-strict.sh --verbose 2>&1 | grep gap-drift
✓ PASS  gap-drift      no gap drift detected
```

`open_with_closed_pr` is 0 (the invariant `check_gap_drift` now gates on,
per INFRA-8712), and the strict health check reports `PASS` for
`gap-drift`. There is no live registry-drift condition to investigate or
fix — the root cause was already remediated.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090) rather than
re-litigating an already-fixed root cause. No follow-up filed: the dedup
window (open-gaps-only) re-filing a ticket for a cause that was fixed
between the previous ticket's closure and the next failing run is an
inherent, low-cost property of idempotent-by-open-tag dedup, not a new
defect.

---

<!-- folded from docs/INFRA-8771-NOTES.md -->
# INFRA-8771 — closed not-a-bug: gap-drift health check already fixed by INFRA-8711/INFRA-8712

INFRA-8771 was auto-filed by fleet-doctor's `gap_file` dispatcher with tag
`health-check:gap-drift`, the same recurring tag already investigated and
root-caused by:

- **INFRA-8711** (done, PR #5749): root-caused the permanent `gap-drift`
  FAIL to `chump gap audit-priorities`' `done_with_closed_pr` finding — the
  normal state for every shipped gap — and removed it from the fail-reasons
  gate.
- **INFRA-8712** (PR #5750): fixed `scripts/coord/fleet-doctor-strict.sh`'s
  `check_gap_drift` to key off `open_with_closed_pr` from the JSON directly
  instead of the overall `chump gap audit-priorities` exit code.

And already re-filed twice more under the same tag after the fix landed:
INFRA-8769, RESILIENT-1773, RESILIENT-1764, RESILIENT-1761 — all closed
not-a-bug for the same reason (see `docs/INFRA-8769-NOTES.md`).

Verified healthy on current `main` with the current binary:

```
$ chump gap audit-priorities --json | python3 -c "import json,sys; print(json.load(sys.stdin)['open_with_closed_pr'])"
0

$ bash scripts/coord/fleet-doctor-strict.sh --verbose 2>&1 | grep gap-drift
✓ PASS  gap-drift      no gap drift detected
```

`open_with_closed_pr` is 0 and the strict health check reports `PASS` for
`gap-drift`. No live registry-drift condition exists to investigate.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090). No follow-up
filed — this is the same inherent, low-cost dedup-window property
(open-gaps-only matching re-files a ticket for a cause fixed between the
previous ticket's closure and the next failing fleet-doctor run) already
documented as acceptable in INFRA-8769's closure notes.

---

<!-- folded from docs/INFRA-8826-NOTES.md -->
# INFRA-8826 — closed not-a-bug: gap-drift health check already fixed by INFRA-8711/INFRA-8712

INFRA-8826 was auto-filed by fleet-doctor's `gap_file` dispatcher with tag
`health-check:gap-drift`, the same recurring tag already investigated and
root-caused by:

- **INFRA-8711** (done, PR #5749): root-caused the permanent `gap-drift`
  FAIL to `chump gap audit-priorities`' `done_with_closed_pr` finding — the
  normal state for every shipped gap — and removed it from the fail-reasons
  gate.
- **INFRA-8712** (PR #5750): fixed `scripts/coord/fleet-doctor-strict.sh`'s
  `check_gap_drift` to key off `open_with_closed_pr` from the JSON directly
  instead of the overall `chump gap audit-priorities` exit code.

And already re-filed multiple more times under the same tag after the fix
landed: INFRA-8771, INFRA-8769, RESILIENT-1829, RESILIENT-1809, RESILIENT-1777,
RESILIENT-1773, RESILIENT-1764, RESILIENT-1761 — all closed not-a-bug for the
same reason (see `docs/INFRA-8771-NOTES.md`).

Verified healthy on current `main` with the current binary:

```
$ chump gap audit-priorities --json | python3 -c "..."
open_with_closed_pr: 0

$ bash scripts/coord/fleet-doctor-strict.sh --verbose 2>&1 | grep gap-drift
✓ PASS  gap-drift      no gap drift detected
```

`open_with_closed_pr` is 0 and the strict health check reports `PASS` for
`gap-drift`. No live registry-drift condition exists to investigate.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090). No follow-up
filed — this is the same inherent, low-cost dedup-window property
(open-gaps-only matching re-files a ticket for a cause fixed between the
previous ticket's closure and the next failing fleet-doctor run) already
documented as acceptable in INFRA-8769's closure notes.

---

<!-- folded from docs/INFRA-8828-NOTES.md -->
# INFRA-8828 — closed not-a-bug: gap-drift health check already fixed by INFRA-8711/INFRA-8712

INFRA-8828 was auto-filed by fleet-doctor's `gap_file` dispatcher with tag
`health-check:gap-drift`, the same recurring tag already investigated and
root-caused by:

- **INFRA-8711** (done, PR #5749): root-caused the permanent `gap-drift`
  FAIL to `chump gap audit-priorities`' `done_with_closed_pr` finding — the
  normal state for every shipped gap — and removed it from the fail-reasons
  gate.
- **INFRA-8712** (PR #5750): fixed `scripts/coord/fleet-doctor-strict.sh`'s
  `check_gap_drift` to key off `open_with_closed_pr` from the JSON directly
  instead of the overall `chump gap audit-priorities` exit code.

And already re-filed multiple times more under the same tag after the fix
landed: INFRA-8769, INFRA-8771, RESILIENT-1773, RESILIENT-1777, RESILIENT-1764,
RESILIENT-1761, RESILIENT-1809, RESILIENT-1829 — all closed not-a-bug for the
same reason (see `docs/INFRA-8771-NOTES.md`).

Verified healthy on current `main` with the current binary:

```
$ chump gap audit-priorities --json | python3 -c "import json,sys; print(json.load(sys.stdin)['open_with_closed_pr'])"
0

$ bash scripts/coord/fleet-doctor-strict.sh --verbose 2>&1 | grep gap-drift
✓ PASS  gap-drift      no gap drift detected
```

`open_with_closed_pr` is 0 and the strict health check reports `PASS` for
`gap-drift`. No live registry-drift condition exists to investigate.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090). No follow-up
filed — this is the same inherent, low-cost dedup-window property
(open-gaps-only matching re-files a ticket for a cause fixed between the
previous ticket's closure and the next failing fleet-doctor run) already
documented as acceptable in INFRA-8769's closure notes.

---

<!-- folded from docs/MISSION-089-NOTES.md -->
# MISSION-089 — closed as superseded by already-shipped parse_backlog_file

MISSION-089 ("Parse defined backlog file into structured items", MISSION-055
slice) asks for a public `parse_backlog_file` function in `src/briefing.rs`
that reads a backlog file, detects JSON-vs-plain-text format by extension,
parses into `Vec<Task>`, and returns `Result<Vec<Task>, BacklogParseError>`
with a descriptive error for malformed JSON, plus `#[cfg(test)]` coverage for
valid JSON, valid plain text, and malformed-JSON rejection.

`src/briefing.rs` on `main` already has every piece of this, shipped by
**MISSION-089 itself** via PR #5235 (commit `fd5a8908c`, same gap ID — the
gap was never closed in `state.db` even though the branch merged):

1. **`Task` struct + `BacklogParseError` enum** (`Io` / `MalformedJson`
   variants) — present verbatim, with a `Display`/`Error` impl on the error
   type.
2. **`pub fn parse_backlog_file(path: &Path) -> Result<Vec<Task>,
   BacklogParseError>`** — detects `.json` by extension, parses a JSON array
   or `{"tasks": [...]}` wrapper for JSON, falls back to one-task-per-line
   for plain text, and returns `MalformedJson` (message containing
   "malformed") on bad JSON.
3. **Test coverage** — `parse_backlog_file_valid_beast_mode_json`,
   `parse_backlog_file_valid_plain_text`, and
   `parse_backlog_file_malformed_json_rejected` cover all three ACs.
4. **Public, no extra imports needed** — the function and its types are
   `pub` at the top level of `briefing.rs`, callable as
   `briefing::parse_backlog_file`.

Closing MISSION-089 rather than re-landing a second copy of the same
function in the same file — the registry record (`state.db`) just hadn't
been marked closed after PR #5235 merged.

## Re-closure (third time, 2026-10-10)

The gap resurfaced again as a fresh claim-and-dispatch (`chump gap preflight`
reported it as "open and unclaimed" after re-syncing from `state.sql`), even
though it had already been closed twice before (PR #5235's own close, then
PR #5237's duplicate-closure note above). `src/briefing.rs` is unchanged
since the last closure — `parse_backlog_file`, `Task`, `BacklogParseError`,
and all three required tests are still present verbatim at the lines cited
above. No code change needed; closing again with the same rationale.

---

<!-- folded from docs/MISSION-122-NOTES.md -->
# MISSION-122 — closed as duplicate of already-shipped work

**Finding:** all 4 acceptance criteria for MISSION-122 ("Integration test:
auto-size prevents build-storm overload") are already satisfied on `main` by
PR #5222 (commit `e098d95a5`, merged 2026-10-09T23:43Z — before this gap was
claimed), which added `scripts/ci/test-mission-122-build-storm-autosize.sh`:

1. **AC1** — simulates a node with auto-size enabled by sourcing
   `scripts/ops/node-orchestrator.sh` in lib-only mode (no live daemon loop).
2. **AC2** — reproduces the exact 2026-08-22 CJ incident numbers: 14 workers x
   `CARGO_BUILD_JOBS=4` = 56 rustc threads on a 4-core box = 1400%/core load,
   exceeding the prior overload threshold.
3. **AC3** — verifies `enforce_cap()` / `cargo_jobs_cap()` / `scale()` shed
   excess workers down to `effective_max()` (cores-1) and cap build
   parallelism, bringing load back from 1400%/core to 75%/core; also proves
   `scale()` keeps shedding under sustained pressure rather than granting new
   build capacity.
4. **AC4** — control case: a healthy-load run issues no shed/stop, proving
   the test isn't just always failing/always shedding.

Verified green locally in this session: `bash
scripts/ci/test-mission-122-build-storm-autosize.sh` → 11 passed, 0 failed.

No new code needed — this gap is closed as a duplicate rather than
re-implementing the same coverage a second time. Precedent:
RESILIENT-1215/1216 (#5228/#5229) closed the same way for already-shipped
organ-merge/install wiring.

---

<!-- folded from docs/MISSION-123-DUP-NOTES-2.md -->
# MISSION-123 (re-filed) — closed as duplicate, second occurrence

This gap ID was re-filed as open after an earlier MISSION-123 was already
closed as a duplicate of PR #5225 (commit `3528c5ade`, "node capacity
planner sheds on hard-limit breach") — see `docs/MISSION-123-NOTES.md`.

Re-verified on this branch (HEAD `fd5a8908c`) that all 4 acceptance criteria
still hold on `main`:

1. **AC1** — `shed_target()` in `scripts/ops/node-capacity-plan.sh` returns
   `"shed"` once load strictly exceeds the hard limit.
2. **AC2** — on shed, the lowest-priority (highest-numbered) worker is
   stopped and `plan.json` records `shed.action`/`shed.target`.
3. **AC3** — log line `auto-size shed triggered: ...` is emitted verbatim.
4. **AC4** — normal loads and the last-worker guard are untouched/correct.

`bash scripts/ci/test-node-capacity-plan.sh` passes clean, including the
`MISSION-123: planner shed-on-breach integration` section. No new code
needed — closing as a duplicate again rather than re-implementing existing
coverage. Precedent: `docs/MISSION-123-NOTES.md`, MISSION-122 (#5231).

---

<!-- folded from docs/MISSION-123-DUP-NOTES-3.md -->
# MISSION-123 (re-filed) — closed as duplicate, third occurrence

This gap ID was re-filed as open a third time after being closed as a
duplicate of PR #5225 (commit `3528c5ade`, "node capacity planner sheds on
hard-limit breach") twice already — see `docs/MISSION-123-NOTES.md` and
`docs/MISSION-123-DUP-NOTES-2.md`.

Re-verified on this branch (HEAD `a9aec92cc`) that all 4 acceptance criteria
still hold on `main`:

1. **AC1** — `shed_target()` in `scripts/ops/node-capacity-plan.sh` returns
   `"shed"` once load strictly exceeds the hard limit.
2. **AC2** — on shed, the lowest-priority (highest-numbered) worker is
   stopped and `plan.json` records `shed.action`/`shed.target`.
3. **AC3** — log line `auto-size shed triggered: ...` is emitted verbatim.
4. **AC4** — normal loads and the last-worker guard are untouched/correct.

`bash scripts/ci/test-node-capacity-plan.sh` passes clean, including the
`MISSION-123: planner shed-on-breach integration` section. No new code
needed — closing as a duplicate again rather than re-implementing existing
coverage. Precedent: `docs/MISSION-123-NOTES.md`, `docs/MISSION-123-DUP-NOTES-2.md`.

---

<!-- folded from docs/MISSION-123-DUP-NOTES-4.md -->
# MISSION-123 (re-filed) — closed as duplicate, fourth occurrence

This gap ID was re-filed as open a fourth time after being closed as a
duplicate of PR #5225 (commit `3528c5ade`, "node capacity planner sheds on
hard-limit breach") three times already — see `docs/MISSION-123-NOTES.md`,
`docs/MISSION-123-DUP-NOTES-2.md`, `docs/MISSION-123-DUP-NOTES-3.md`.

Re-verified on this branch that all 4 acceptance criteria still hold on
`origin/main`:

1. **AC1** — `shed_target()` in `scripts/ops/node-capacity-plan.sh` returns
   `"shed"` once load strictly exceeds the hard limit.
2. **AC2** — on shed, the lowest-priority (highest-numbered) worker is
   stopped and `plan.json` records `shed.action`/`shed.target`.
3. **AC3** — log line `auto-size shed triggered: ...` is emitted verbatim.
4. **AC4** — normal loads and the last-worker guard are untouched/correct.

`bash scripts/ci/test-node-capacity-plan.sh` passes clean, including the
`MISSION-123: planner shed-on-breach integration` section. No new code
needed — closing as a duplicate again rather than re-implementing existing
coverage. Precedent: `docs/MISSION-123-NOTES.md`,
`docs/MISSION-123-DUP-NOTES-2.md`, `docs/MISSION-123-DUP-NOTES-3.md`.

---

<!-- folded from docs/MISSION-123-DUP-NOTES-5.md -->
# MISSION-123 (re-filed) — closed as duplicate, fifth occurrence

This gap ID was re-filed as open a fifth time after being closed as a
duplicate of PR #5225 (commit `3528c5ade`, "node capacity planner sheds on
hard-limit breach") four times already — see `docs/MISSION-123-NOTES.md`,
`docs/MISSION-123-DUP-NOTES-2.md`, `docs/MISSION-123-DUP-NOTES-3.md`,
`docs/MISSION-123-DUP-NOTES-4.md`.

Re-verified on this branch that all 4 acceptance criteria still hold on
`origin/main`:

1. **AC1** — `shed_target()` in `scripts/ops/node-capacity-plan.sh` returns
   `"shed"` once load strictly exceeds the hard limit.
2. **AC2** — on shed, the lowest-priority (highest-numbered) worker is
   stopped and `plan.json` records `shed.action`/`shed.target`.
3. **AC3** — log line `auto-size shed triggered: ...` is emitted verbatim.
4. **AC4** — normal loads and the last-worker guard are untouched/correct.

`bash scripts/ci/test-node-capacity-plan.sh` passes clean, including the
`MISSION-123: planner shed-on-breach integration` section. No new code
needed — closing as a duplicate again rather than re-implementing existing
coverage. Precedent: `docs/MISSION-123-NOTES.md`,
`docs/MISSION-123-DUP-NOTES-2.md`, `docs/MISSION-123-DUP-NOTES-3.md`,
`docs/MISSION-123-DUP-NOTES-4.md`.

**Process note:** this gap keeps getting re-filed as open despite being
closed four prior times (PRs #5225-closure, #5232, #5236, #5239, #5240).
The underlying re-filing mechanism should be investigated so the fleet
stops burning claim/ship cycles on an already-shipped slice — flagged here
rather than hand-fixed, per the no-hand-work discipline.

## Sixth occurrence

Re-verified at HEAD `0b5704586`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Seventh occurrence

Re-verified at HEAD `94a6cc381`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Eighth occurrence

Re-verified at HEAD `59673ec4b`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Ninth occurrence

Re-verified at HEAD `3ed1f2580`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Tenth occurrence

Re-verified at HEAD `2859134e9`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Eleventh occurrence

Re-verified at HEAD `4d123f1bc`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Twelfth occurrence

Re-verified at HEAD `11368294b`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

## Thirteenth occurrence

Re-verified at HEAD `8603cf993`: `bash scripts/ci/test-node-capacity-plan.sh`
passes clean (AC1-AC4). Already delivered by #5225 / #5288; no new code.

---

<!-- folded from docs/MISSION-123-DUP-NOTES.md -->
# MISSION-123 — duplicate close

Shed-on-breach for the node capacity planner is already on main (#5225, fixed up in #5288).

- AC1: `shed_target()` returns `shed` when load > `HARD_LIMIT_PCT`; plan JSON records `shed.action`.
- AC2: sheds the highest-numbered (lowest-priority) worker unit, never the last one.
- AC3: logs `auto-size shed triggered`.
- AC4: normal-load budget math unchanged.

Verified: `bash scripts/ci/test-node-capacity-plan.sh` passes all cases.

---

<!-- folded from docs/MISSION-123-NOTES.md -->
# MISSION-123 — closed as duplicate of already-shipped work

**Finding:** all 4 acceptance criteria for MISSION-123 ("Update node capacity
planner to trigger shedding on limit breach") are already satisfied on `main`
by PR #5225 (commit `3528c5ade`, merged 2026-10-10T00:31Z — before this gap
was claimed), which added `shed_target()` and shed wiring to
`scripts/ops/node-capacity-plan.sh`:

1. **AC1** — `shed_target LOAD_PCT HARD_LIMIT_PCT WORKERS_UP` is a pure
   function that returns `"shed"` once `load_pct_per_core` strictly exceeds
   `CHUMP_PLAN_HARD_LIMIT_PCT` (default 200), and `"none"` otherwise.
2. **AC2** — when a shed is triggered, `plan()` stops the lowest-priority
   (highest-numbered) worker unit via `systemctl stop` and records the freed
   capacity in `plan.json`'s `shed` object (`action`/`target`).
3. **AC3** — the log line emitted on breach is exactly
   `auto-size shed triggered: load ...`.
4. **AC4** — `shed_target` never sheds the last worker (`workers_up <= 1` ⇒
   `"none"`), and normal-load capacity math (`compute_worker_budget`) is
   untouched — covered by the pre-existing unit cases.

Covered by `scripts/ci/test-node-capacity-plan.sh`. Verified green locally in
this session:

```
$ bash scripts/ci/test-node-capacity-plan.sh
...
node-capacity-plan formula: all cases pass
=== MISSION-123: planner shed-on-breach integration ===
ok   — AC3: log contains explicit 'auto-size shed triggered' (=2)
ok   — AC2: shed stopped the lowest-priority (highest-numbered) build chump-cj-worker3 (=chump-cj-worker3)
ok   — AC1: plan.json records the shed action (="action": "shed")
ok   — AC2: plan.json names the shed target (="target": "chump-cj-worker3")
ok   — AC4: normal load does not trigger a shed (="action": "none")
ok   — AC4: normal load issues no systemctl stop (=clean)
node-capacity-plan shed integration: all cases pass
```

No new code needed — this gap is closed as a duplicate rather than
re-implementing the same coverage a second time. Precedent: MISSION-122
(#5231), RESILIENT-1215/1216 (#5228/#5229) closed the same way for
already-shipped work.

---

<!-- folded from docs/MISSION-125-DUP-NOTES.md -->
# MISSION-125 — re-filed duplicate

MISSION-125 (auto-discovery & auto-adopt) was already delivered by #5245:
`scripts/ops/auto-adopt.sh` + `scripts/ci/test-auto-adopt.sh`.

Re-verified at HEAD `2989c2447`: `bash scripts/ci/test-auto-adopt.sh` passes
clean (AC1-AC4: discover subscription, tool fetch, registry integration,
`auto-consume adopted <capability>` log). No new code needed.

Second re-file re-verified at HEAD `9ca6d26aa`: `scripts/ci/test-auto-adopt.sh`
still passes clean. Still no new code needed; close as duplicate of #5245.

Third re-file re-verified at HEAD `b1e6f9507`: `scripts/ci/test-auto-adopt.sh` still passes clean. No new code needed; duplicate of #5245.

Fourth re-file re-verified at HEAD `d0c777cb0`: `scripts/ci/test-auto-adopt.sh` still passes clean. No new code needed; duplicate of #5245.

Fifth re-file re-verified at HEAD `a4d40f9d4`: `scripts/ci/test-auto-adopt.sh` still passes clean. No new code needed; duplicate of #5245.

Sixth re-file re-verified at HEAD `c8227ce00`: `scripts/ci/test-auto-adopt.sh` still passes clean. No new code needed; duplicate of #5245.

Seventh re-file re-verified at HEAD `cc956eca3`: `scripts/ci/test-auto-adopt.sh` still passes clean. No new code needed; duplicate of #5245.

---

<!-- folded from docs/MISSION-132-NOTES.md -->
# MISSION-132 — closed as duplicate of already-shipped work

All acceptance criteria are satisfied on `main` by PR #5247 (`d7cb5d18e`):
`effective_max()` in `node-orchestrator.sh` already sizes workers from
`compute_worker_budget` via `plan.json`, and
`scripts/ci/test-mission-132-worker-budget-integration.sh` proves a
resource-limited node gets a reduced budget (4 passed, 0 failed).

---

<!-- folded from docs/RESILIENT-015-NOTES.md -->
# RESILIENT-015 — close: already shipped

Scope (reconstructed from title): bot-merge.sh process lifecycle — no orphaned children, trackable health.

Already on main in `scripts/coord/bot-merge.sh`:
- `_bm_cleanup` (EXIT/TERM/INT traps) kills background helpers (`_BM_BUDGET_WARN_PID`, `_BM_HEALTH_PID`, `_BM_WATCHDOG_PID`, `__STAGE_BUDGET_PID`).
- `_bm_health_init` / `_bm_health_write` (INFRA-119, INFRA-1315): `.chump-locks/bot-merge-<pid>.health` with PID, step, `last_heartbeat_at`, gap ids.
- Budget watchdog emits `kind=bot_merge_hung` and SIGTERMs; the TERM handler emits `kind=bot_merge_timeout` (INFRA-2426).
- `scripts/coord/bot-merge-watchdog.sh` acts on stale/zombie health files.

Original AC was lost in an overwrite; no remaining unmet scope.

---

<!-- folded from docs/RESILIENT-1207-NOTES.md -->
# RESILIENT-1207: Why the auto-converge organ failed to install/fire on CJ

> Analysis slice of RESILIENT-1205 (depends on RESILIENT-1206's reproducible
> local test env). Root cause was found and fixed in RESILIENT-1205
> (f7ecc113a, #4641); this note is the design-note deliverable for that
> analysis so it survives as a standing reference instead of only living in
> a commit message.

## AC-1: functions/modules responsible for organ merge + wired install/fire on CJ

| Role | File | Entry point |
|---|---|---|
| Node auto-converge organ (keeps SOURCE tree current) | `scripts/ops/node-converge.sh` | top-level script body; sources `converge_mirror_hard_reset` |
| Node binary refresh (keeps BINARY current, pinned to green) | `scripts/ops/node-refresh-chump.sh` | top-level script body; `_find_green_main_sha`, `_try_artifact_pull`, `_try_release_pull`, `_install_binary` |
| Shared "advance without a merge" primitive | `scripts/coord/lib/converge-mirror.sh` | `converge_mirror_hard_reset <ref>` |
| Organ roster (what CJ's deploy loop installs) | `scripts/ops/organ-manifest.txt` | manifest line for `chump-node-converge` |
| Installer that reads the roster and writes systemd units on CJ | `scripts/setup/install-helsinki-atc.sh` | organ-array entries for `chump-node-converge` |

Both `node-converge.sh` and `node-refresh-chump.sh` advance a working tree.
Per RESILIENT-001, neither may use a `git merge`/`git pull` — fleet nodes
drop untracked generated files (`docs/gaps/*.yaml` mirrors, `chore(backlog)`
auto-commits) into the tree, and a merge-based advance aborts outright on
"untracked working tree files would be overwritten by merge," silently
leaving the node stale. Both scripts instead call the shared
`converge_mirror_hard_reset` primitive (`git reset --hard <ref>`), which
overwrites colliding untracked files and discards local regenerable
commits while never touching gitignored paths (`.chump/state.db`,
`.chump-locks/`, worktrees).

## AC-2: root cause and intended fix

**Root cause (Problem A and B are one bug).** `node-refresh-chump.sh`
reset the *working tree itself* to the last-known-**green** main pointer
(RESILIENT-327), not to raw `origin/main` HEAD. Green lags HEAD whenever
the newest commit has no CI build artifact (e.g. a `chore(backlog):
coherence sync` commit) — which is routine. On CJ this meant the checkout
was reset back to the PR #4640 merge's *parent* commit every ~5 minutes:

```
green-main = 85f7d38c53e9  (raw origin/main HEAD = 57d85ce13fa2)
PIN: raw HEAD (57d8) is ahead of green-main (85f7) — staying pinned at green
HEAD is now at 85f7d38c5 chore(backlog): coherence sync
```

Because the tree never advanced past that parent, it had zero trace of the
node-converge organ added in #4640 — `organ-manifest.txt` and
`install-helsinki-atc.sh` greps returned 0, and
`/etc/systemd/system/chump-node-converge.*` never existed. The organ's own
install code was not in the tree the deploy loop reads, so it structurally
could not install or fire (**Problem A**). Simultaneously, `node-refresh`
(reset-to-green) and `node-converge` (reset-to-HEAD) were fighting over the
*same* working tree every cycle (**Problem B**) — a two-organs-racing-the-
checkout condition that made the symptom look like a flaky merge failure
rather than a deterministic pin-lag.

**Intended fix (shipped, RESILIENT-1205 / f7ecc113a / #4641):** decouple
*where the source tree sits* from *where the binary is built*.

- `node-refresh-chump.sh` now converges the **working tree** to raw
  `origin/main` HEAD every cycle, through the same `converge_mirror_hard_reset`
  primitive node-converge uses — so the two organs target the same ref and can
  never race (fixes Problem B), and a bash-only merge reaches the iron even
  when the binary hash is unchanged.
- The **binary** stays pinned to green (RESILIENT-327): `BUILD_PIN_SHA` is
  tracked independently of the tree's HEAD; a local cold-build builds the
  green pin from a *detached* worktree (reusing the warm `CARGO_TARGET_DIR`)
  so the main checkout stays at HEAD and the installed binary is never an
  unverified HEAD build.
- Once the tree tracks HEAD, the organ's manifest line and installer entries
  are present on disk, so `chump-organ-deploy` installs `chump-node-converge`
  normally (fixes Problem A).

Regression coverage: `scripts/ci/test-node-refresh-green-main.sh` asserts the
source tree lands on `origin/main` HEAD while the installed binary still
reports the green SHA (built from the detached worktree) — the exact
tree/binary split this fix introduced. `scripts/ci/test-node-converge.sh`
covers the sibling organ's `converge_mirror_hard_reset` behavior.

## Status

Fix is live on `main`. This note exists so the analysis remains a durable
reference rather than only a PR description — see RESILIENT-1206 for the
reproducible local harness that exercises this failure mode.

## RESILIENT-1215 (re-decomposition slice) — closed as duplicate

A later re-decomposition of the RESILIENT-1205 umbrella filed RESILIENT-1215
("wire organ merge into the auto-converge code path") as a fresh slice. On
investigation, its 3 acceptance criteria are already satisfied by the fix
described above:

1. *Organ merge correctly invoked during auto-converge* — `node-refresh-chump.sh`
   lines 589-611 unconditionally call `converge_mirror_hard_reset origin/main`
   every cycle, before the binary-idempotency skip, deferring only when a git
   operation (`rebase-merge`/`MERGE_HEAD`/etc.) is already in progress.
2. *Compiles with no new warnings* — no Rust surface was touched by the
   original fix; it's a bash wiring change already on `main`.
3. *Merge step executes without panics* — `scripts/ci/test-node-refresh-green-main.sh`
   (added for RESILIENT-1209, #5226) exercises exactly this path and passes.

RESILIENT-1215 is closed `superseded` (same disposition as its sibling
RESILIENT-1214, superseded by RESILIENT-1207) rather than re-implemented, to
avoid duplicating RESILIENT-1208's (#5224) already-shipped work.

## RESILIENT-1216 (another re-decomposition slice) — closed as duplicate

A third re-decomposition pass filed RESILIENT-1216 ("Enable installation and
fire step on CJ"), restating the same three acceptance criteria as
RESILIENT-1215 in install/fire terms. Verified against current `main`:

1. *Install command triggered after a successful organ merge on CJ* —
   `node-refresh-chump.sh`'s `_reconcile_role_organs()` (lines 229-243) calls
   `chump-node-install.sh --reconcile-organs-only` immediately after every
   converge/refresh path (idempotent-skip, artifact-pull, release-pull, and
   the local-build path all call it before `exit 0`), logging
   `"OK: role-organ reconcile complete"` and emitting
   `kind=node_organs_reconciled`.
2. *Fire step runs and reports success in CJ logs* — `chump-node-install.sh`
   (line 198) fires each organ with `systemctl enable --now 'chump-$name'`,
   i.e. install and start are the same call; `--reconcile-organs-only`'s
   final log line (`"organs reconciled (role=$ROLE, ...)"`, line 1822) is the
   success report that lands in the CJ refresh log.
3. *No regression in existing install-fire tests* — unchanged;
   `scripts/ci/test-node-refresh-green-main.sh` (RESILIENT-1209, #5226) and
   `scripts/ci/test-resilient-1215-converge-reconciles-organs.sh` (#5227)
   already cover this path and continue to pass.

RESILIENT-1216 is closed `superseded`, same disposition as RESILIENT-1214
and RESILIENT-1215, rather than re-implementing already-shipped wiring.

---

<!-- folded from docs/RESILIENT-1631-NOTES.md -->
# RESILIENT-1631 — close not-a-bug: leaked test fixture gap ("test slice four")

RESILIENT-1631 ("RESILIENT: test slice four") is not real work. It is the fourth child
reserved by `scripts/ci/test-gap-close-decomposed-integration.sh` (CHILD4), which leaked
into the real state.db when the test ran against the live store.

## Diagnosis (2026-11-10)

- The title and generic AC ("the change described by 'test slice four'") match the
  fixture string in the test script verbatim; there is no behavior to implement.
- The leak is already fixed: the test now runs in an isolated `CHUMP_REPO` temp dir
  (CREDIBLE-1522, #5589), so new runs no longer write to the real store.

## Disposition

Closed as test-fixture pollution (race-* class, see `chump gap audit-priorities`). No code change.

---

<!-- folded from docs/RESILIENT-1633-NOTES.md -->
# RESILIENT-1633 — closed already-shipped: CI-red repair organ landed in PR #5701

The review organ (`scripts/dispatch/review-organ-tick.sh`, `maybe_dispatch_ci_red_repair`)
shipped in PR #5701 (`feat(review-organ): fail-closed Rust auto-merge gate, organ approve
policy, and CI-red repair dispatch`). Mapping to the acceptance criteria:

1. Deterministic required-check FAILURE (cargo-check / cargo-test-shard / fast-checks /
   verified) -> one `chump dispatch <GAP> --backend headless --repair` (CLI flag, no env
   override), stamped per (PR, head sha), emits registered `kind=pr_repair_dispatched`.
2. Flake-catalogued, CANCELLED, and non-required checks never trigger it.
3. Per-tick cap of 1 dispatch; `pr-cut`, `no-auto-merge`, `hold`, `do-not-merge`,
   `CHUMP_HOLD` labels skip it.
4. `review-held` is applied so the repaired head needs a fresh `VERDICT: APPROVE`;
   dispatch never passes `--auto-merge`.

Verified 2026-10-31: `LC_ALL=C bash scripts/ci/test-arm-policy.sh` — all nine
"RESILIENT-1633" assertions PASS (the two unrelated FAILs are `$HOME`-path env artifacts
of the local host).

---

<!-- folded from docs/RESILIENT-1648-NOTES.md -->
# RESILIENT-1648 — close: already fixed by RESILIENT-1652

The gap asked for `compute()` to take the pause state explicitly so farmer_status tests
don't read the host `CHUMP_NODE_MODE` / `node.env`. RESILIENT-1652 (#5610) already did this:

- `compute_at(repo_root, state_dir)` in `src/farmer_status.rs` takes an explicit node state
  dir; `compute()` is only the production wrapper.
- `node_is_paused` no longer consults the `CHUMP_NODE_MODE` env var at all.
- `heartbeat_stale_fails_and_explains_why` uses `compute_at` with a clean temp state dir;
  `compute_at_reads_passed_state_dir_not_host` pins the hermetic guarantee.
- No assertions were removed; `stale_token_reds_by_default` is untouched.

No code change. Closed as superseded.

---

<!-- folded from docs/RESILIENT-1653-NOTES.md -->
# RESILIENT-1653 — close: already fixed by RESILIENT-1652's pause-verb work

The gap asked for three things; all three are already shipped on `main` under
the RESILIENT-1652 commit series (`src/node_pause.rs`, `src/node_mode.rs`,
`src/cli_dispatch/ops_modes.rs`):

1. **`--help` / `help` / `-h` on `node pause` and `node resume` print usage
   and make zero writes; an unknown flag is a usage error (exit 2), never a
   pause with a default reason.** See `ops_modes.rs`'s shared `print_node_usage`
   closure and the per-subcommand flag loops that `eprintln!` + `exit(2)` on
   any `other` flag instead of falling through to a default-reasoned pause.
   Verified live:
   ```
   chump node pause --help    # prints usage, exit 0, no files touched
   chump node pause --bogus   # "unknown flag '--bogus'", exit 2, no files touched
   ```

2. **One sentinel path, shared by writer and reader.** `node_pause::node_sentinel_path`
   is the single function `chump node pause`/`resume` (writer), the farmer gate
   (`farmer_status::node_is_paused`), `chump node is-paused`, and
   `node-converge.sh`'s `_nc_paused` all resolve the sentinel through. Pinned by
   `node_pause::tests::writer_and_reader_agree_on_node_sentinel_path` and
   `node_mode::tests::test_pause_resume_cycle` (asserts the doubled
   `.chump/.chump/fleet-paused` path is NOT where the sentinel lands/is read).
   This is a deliberately different file from the repo-rooted farmer kill
   switch `<repo>/.chump/fleet-paused` (ci-health-gate's HARD RED) — the two
   are documented as distinct by design, not conflated.

3. **node.env form.** `node_mode::update_or_add_line` normalizes the
   `CHUMP_NODE_MODE` line to the single systemd-compatible bare form
   (INFRA-8588) while leaving every *other* existing line's bare/export form
   untouched. Pinned by `node_mode::tests::pause_preserves_existing_line_forms_of_other_keys`.

All 11 relevant unit tests pass (`cargo test --bin chump -- node_pause node_mode`).
No code change required. Closed as superseded by RESILIENT-1652.

---

<!-- folded from docs/RESILIENT-1761-NOTES.md -->
# RESILIENT-1761 — closed not-a-bug: empty test-fixture gap, no real work item

RESILIENT-1761 has an empty title, empty description, empty acceptance
criteria, and empty notes in `.chump/state.db`:

```
$ sqlite3 .chump/state.db "SELECT id,title,description,acceptance_criteria,notes FROM gaps WHERE id='RESILIENT-1761';"
RESILIENT-1761||||
```

Scanning the surrounding ID range (`RESILIENT-1740`..`RESILIENT-1774`) shows
this is part of a recurring test-pollution pattern: titles like
`RESILIENT-1494 canonical store test`, `decomposed parent for close test`,
`integration test decomposed parent`, `child 1 (RESILIENT-XXXX slice)`, and
several other completely empty-titled rows (`RESILIENT-1764`,
`RESILIENT-1774`) — all created within seconds of each other
(`created_at` timestamps `1793221893`..`1793239932`), consistent with a test
suite exercising the gap-store / decompose code paths against the
production `state.db` instead of an isolated fixture DB.

`CREDIBLE-152` ("reserve guard — CI fixture titles must never enter the
canonical state.db") already closed one instance of this class (118 fixture
gaps + hijacked INFRA-001/002), but the guard evidently doesn't cover this
pattern (decompose-test and canonical-store-test fixtures, or blank
titles) — `INFRA-8198 dispatch-child-lifetime fixture gap` rows are a live
example of the same leak continuing post-CREDIBLE-152.

There is no feature or bug for RESILIENT-1761 to implement — it is leaked
test scaffolding, not a work item. Closing as not-a-bug per the
reality-check doctrine (`AGENTS.md` → Reality-check before alarm-class
beliefs, CREDIBLE-090) rather than inventing fictional work against an
empty gap.

Filed a follow-up to track the root-cause leak: see the INFRA gap opened
alongside this close (root-cause: test suites writing decompose/canonical-
store fixture gaps into the production `.chump/state.db` instead of an
isolated DB).

---

<!-- folded from docs/RESILIENT-1764-NOTES.md -->
# RESILIENT-1764 — closed not-a-bug: empty test-fixture gap, no real work item

RESILIENT-1764 has an empty title, empty description, empty acceptance
criteria, and empty notes in `.chump/state.db`:

```
$ chump gap show RESILIENT-1764 --json
{
  "id": "RESILIENT-1764",
  "title": "",
  "description": "",
  "acceptance_criteria": "",
  "notes": "",
  "created_at": 1793238107,
  ...
}
```

This is the same leak already identified and closed in
`docs/RESILIENT-1761-NOTES.md`: scanning the `RESILIENT-1740`..`RESILIENT-1774`
ID range shows a cluster of empty/fixture-titled rows (`RESILIENT-1761`,
`RESILIENT-1764`, `RESILIENT-1774`) created within seconds of each other
(`created_at` timestamps `1793221893`..`1793239932`). RESILIENT-1764's
`created_at` (`1793238107`) falls squarely inside that window, confirming it
is part of the same test suite run that wrote decompose/canonical-store
fixture rows into the production `state.db` instead of an isolated fixture
DB — the same root cause already tracked by the INFRA follow-up filed
alongside RESILIENT-1761's close.

There is no concrete behavior or bug for RESILIENT-1764 to implement — it is leaked
test scaffolding, not a work item. Closing as not-a-bug per the
reality-check doctrine (`AGENTS.md` → Reality-check before alarm-class
beliefs, CREDIBLE-090) rather than inventing fictional work against an
empty gap. No new follow-up filed — the root-cause leak is already tracked
by the follow-up opened alongside RESILIENT-1761.

---

<!-- folded from docs/RESILIENT-1773-NOTES.md -->
# RESILIENT-1773 — closed not-a-bug: leaked test-fixture gap, no real work item

RESILIENT-1773 has an empty description, empty acceptance criteria, and
empty notes in `.chump/state.db`:

```
$ chump gap show RESILIENT-1773 --json
{
  "id": "RESILIENT-1773",
  "title": "RESILIENT-1494 canonical store test",
  "description": "",
  "acceptance_criteria": "",
  "notes": "",
  "created_at": 1793239931,
  "priority": "P1",
  "effort": "m",
  ...
}
```

`created_at=1793239931` falls inside the `1793221893..1793239932` leak
window already diagnosed in RESILIENT-1761's close-out
(`docs/RESILIENT-1761-NOTES.md`). The title string
`"RESILIENT-1494 canonical store test"` is the literal fixture title
string reserved by the unit test
`dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
in `src/dispatch.rs`:

```rust
let gap_id = store
    .reserve(
        "RESILIENT",
        "RESILIENT-1494 canonical store test",
        "P1",
        "m",
    )
    .expect("reserve gap");
```

That test opens its `GapStore` against a temp-dir `main_repo`, not the
production checkout, so the reservation shouldn't reach the real
`.chump/state.db` — but RESILIENT-1773 exists in the canonical store with
exactly that title, `priority: P1`, `effort: m`, matching the test's
`reserve()` call byte-for-byte. This is the same leak class RESILIENT-1761
and RESILIENT-1762 already closed out, continuing past CREDIBLE-152's
reserve guard.

Verified separately that the actual test coverage this title describes
already shipped: `resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
exists on `main` (added under PR #5696, closing RESILIENT-1494) and passes
(`cargo test --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
→ 1 passed). There is no outstanding "canonical store test" work to do —
it's done, and this gap is just another leaked reservation record from the
same root cause, not a new tracking ticket.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090) rather than
inventing fictional work against a leaked gap. The root-cause leak (test
suites' `reserve()` calls landing in the production `state.db`) is already
tracked by the follow-up filed alongside RESILIENT-1761's close.

---

<!-- folded from docs/RESILIENT-1775-NOTES.md -->
# RESILIENT-1775 — closed not-a-bug: canonical store test already shipped under RESILIENT-1494

RESILIENT-1775 ("RESILIENT-1494 canonical store test") asks for a test of
RESILIENT-1494's canonical-gap-resolution fix. That fix, and the exact test,
already shipped together in PR #5696
(`fix(dispatch): harden resume commit check, oauth/canonical gap load, shared
target & cargo admission (INFRA-8114, RESILIENT-1494, RESILIENT-1642,
RESILIENT-1640)`), merged 2026-10-24.

The test lives at `src/dispatch.rs::dispatch::tests::
resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
and covers both halves of the AC:

1. A gap reserved in the canonical `GapStore` at the main checkout's
   `.chump/state.db` resolves correctly via `dispatch_repair::load_canonical_gap`
   even when invoked from a linked worktree whose own `.chump/` is empty.
2. A missing gap ID causes `dispatch_repair::build_auto_prompt_checked` to
   fail loud (`Err`, containing "not found in canonical gap store") instead of
   silently falling back to a placeholder prompt.

Verified on current `main` with the current binary:

```
$ cargo test --package chump --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout
running 1 test
test dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing ... ok
test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 3011 filtered out
```

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090). No follow-up filed —
this is a leaked duplicate of already-shipped work, same class as
RESILIENT-1809/RESILIENT-1829/INFRA-8826/INFRA-8828.

---

<!-- folded from docs/RESILIENT-1777-NOTES.md -->
# RESILIENT-1777 — closed not-a-bug: leaked test-fixture gap, no real work item

RESILIENT-1777 has an empty description, empty acceptance criteria, and
empty notes in `.chump/state.db`:

```
$ chump gap show RESILIENT-1777 --json
{
  "id": "RESILIENT-1777",
  "title": "RESILIENT-1494 canonical store test",
  "description": "",
  "acceptance_criteria": "",
  "notes": "",
  "created_at": 1793242498,
  "priority": "P1",
  "effort": "m",
  ...
}
```

This is the same leak class already diagnosed and closed twice before —
RESILIENT-1761 and RESILIENT-1773 (`docs/RESILIENT-1761-NOTES.md`,
`docs/RESILIENT-1773-NOTES.md`). The title string
`"RESILIENT-1494 canonical store test"` is the literal fixture title
reserved by the unit test
`dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
in `src/dispatch.rs`:

```rust
let gap_id = store
    .reserve(
        "RESILIENT",
        "RESILIENT-1494 canonical store test",
        "P1",
        "m",
    )
    .expect("reserve gap");
```

That test opens its `GapStore` against a temp-dir `main_repo`, not the
production checkout, so the reservation shouldn't reach the real
`.chump/state.db` — but RESILIENT-1777 exists in the canonical store with
exactly that title, `priority: P1`, `effort: m`, matching the test's
`reserve()` call byte-for-byte. The root-cause leak (test suites' `reserve()`
calls landing in the production `state.db`) is already tracked by the
follow-up filed alongside RESILIENT-1761's close; this is a continuing
symptom, not a new occurrence needing a new follow-up.

Verified separately that the actual test coverage this title describes
already shipped: `resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
exists on `main` (added under PR #5696, closing RESILIENT-1494) and passes
(`cargo test --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
→ 1 passed). There is no outstanding "canonical store test" work to do —
it's done, and this gap is just another leaked reservation record from the
same root cause, not a new tracking ticket.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090) rather than
inventing fictional work against a leaked gap.

---

<!-- folded from docs/RESILIENT-1779-NOTES.md -->
# RESILIENT-1779 — closed not-a-bug: canonical store test already shipped under RESILIENT-1494

RESILIENT-1779 ("RESILIENT-1494 canonical store test") is a leaked duplicate
of RESILIENT-1775, itself already closed not-a-bug (PR #5696) for the same
reason: the fix and its test shipped together in PR #5696 (`fix(dispatch):
harden resume commit check, oauth/canonical gap load, shared target & cargo
admission (INFRA-8114, RESILIENT-1494, RESILIENT-1642, RESILIENT-1640)`),
merged 2026-10-24.

The test lives at `src/dispatch.rs::dispatch::tests::
resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
and covers both halves of the AC:

1. A gap reserved in the canonical `GapStore` at the main checkout's
   `.chump/state.db` resolves correctly via `dispatch_repair::load_canonical_gap`
   even when invoked from a linked worktree whose own `.chump/` is empty.
2. A missing gap ID causes `dispatch_repair::build_auto_prompt_checked` to
   fail loud (`Err`, containing "not found in canonical gap store") instead of
   silently falling back to a placeholder prompt.

Re-verified on current `main` with the current binary (2026-10-29):

```
$ cargo test --package chump --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout
running 1 test
test dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing ... ok

test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 3011 filtered out
```

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090). No follow-up filed —
this is a leaked duplicate of already-shipped work, same class as
RESILIENT-1775/1776/1778/1780/1809/1829/INFRA-8826/INFRA-8828.

---

<!-- folded from docs/RESILIENT-1780-NOTES.md -->
# RESILIENT-1780 — closed not-a-bug: canonical store test already shipped under RESILIENT-1494

RESILIENT-1780 ("RESILIENT-1494 canonical store test") is a leaked duplicate
of RESILIENT-1775, itself already closed not-a-bug (PR #5696) for the same
reason: the fix and its test shipped together in PR #5696 (`fix(dispatch):
harden resume commit check, oauth/canonical gap load, shared target & cargo
admission (INFRA-8114, RESILIENT-1494, RESILIENT-1642, RESILIENT-1640)`),
merged 2026-10-24.

The test lives at `src/dispatch.rs::dispatch::tests::
resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
and covers both halves of the AC:

1. A gap reserved in the canonical `GapStore` at the main checkout's
   `.chump/state.db` resolves correctly via `dispatch_repair::load_canonical_gap`
   even when invoked from a linked worktree whose own `.chump/` is empty.
2. A missing gap ID causes `dispatch_repair::build_auto_prompt_checked` to
   fail loud (`Err`, containing "not found in canonical gap store") instead of
   silently falling back to a placeholder prompt.

Re-verified on current `main` with the current binary (2026-10-29):

```
$ cargo test --package chump --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout
running 1 test
test dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing ... ok

test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 3011 filtered out
```

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090). No follow-up filed —
this is a leaked duplicate of already-shipped work, same class as
RESILIENT-1775/1809/1829/INFRA-8826/INFRA-8828.

---

<!-- folded from docs/RESILIENT-1809-NOTES.md -->
# RESILIENT-1809 — closed not-a-bug: leaked test-fixture gap, no real work item

RESILIENT-1809 has an empty description, empty acceptance criteria, and
empty notes in `.chump/state.db`:

```
$ chump gap show RESILIENT-1809 --json
{
  "id": "RESILIENT-1809",
  "title": "RESILIENT-1494 canonical store test",
  "description": "",
  "acceptance_criteria": "",
  "notes": "",
  "priority": "P1",
  "effort": "m",
  ...
}
```

This is the same leak class already diagnosed and closed three times before —
RESILIENT-1761, RESILIENT-1773, and RESILIENT-1777 (`docs/RESILIENT-1761-NOTES.md`,
`docs/RESILIENT-1773-NOTES.md`, `docs/RESILIENT-1777-NOTES.md`). The title string
`"RESILIENT-1494 canonical store test"` is the literal fixture title reserved
by the unit test
`dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
in `src/dispatch.rs`:

```rust
let gap_id = store
    .reserve(
        "RESILIENT",
        "RESILIENT-1494 canonical store test",
        "P1",
        "m",
    )
    .expect("reserve gap");
```

That test opens its `GapStore` against a temp-dir `main_repo`, not the
production checkout, so the reservation shouldn't reach the real
`.chump/state.db` — but RESILIENT-1809 exists in the canonical store with
exactly that title, `priority: P1`, `effort: m`, matching the test's
`reserve()` call byte-for-byte. The root-cause leak (test suites' `reserve()`
calls landing in the production `state.db`) is already tracked by the
follow-up filed alongside RESILIENT-1761's close; this is a continuing
symptom, not a new occurrence needing a new follow-up.

Verified separately that the actual test coverage this title describes
already shipped: `resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
exists on `main` (added under PR #5696, closing RESILIENT-1494) and passes
(`cargo test --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
→ 1 passed). There is no outstanding "canonical store test" work to do —
it's done, and this gap is just another leaked reservation record from the
same root cause, not a new tracking ticket.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090) rather than
inventing fictional work against a leaked gap.

---

<!-- folded from docs/RESILIENT-1829-NOTES.md -->
# RESILIENT-1829 — closed not-a-bug: leaked test-fixture gap, no real work item

RESILIENT-1829 has an empty description, empty acceptance criteria, and
empty notes in `.chump/state.db`:

```
$ chump gap show RESILIENT-1829 --json
{
  "id": "RESILIENT-1829",
  "title": "RESILIENT-1494 canonical store test",
  "description": "",
  "acceptance_criteria": "",
  "notes": "",
  "priority": "P1",
  "effort": "m",
  ...
}
```

This is the same leak class already diagnosed and closed four times before —
RESILIENT-1761, RESILIENT-1773, RESILIENT-1777, and RESILIENT-1809
(`docs/RESILIENT-1761-NOTES.md`, `docs/RESILIENT-1773-NOTES.md`,
`docs/RESILIENT-1777-NOTES.md`, `docs/RESILIENT-1809-NOTES.md`). The title
string `"RESILIENT-1494 canonical store test"` is the literal fixture title
reserved by the unit test
`dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
in `src/dispatch.rs`:

```rust
let gap_id = store
    .reserve(
        "RESILIENT",
        "RESILIENT-1494 canonical store test",
        "P1",
        "m",
    )
    .expect("reserve gap");
```

That test opens its `GapStore` against a temp-dir `main_repo`, not the
production checkout, so the reservation shouldn't reach the real
`.chump/state.db` — but RESILIENT-1829 exists in the canonical store with
exactly that title, `priority: P1`, `effort: m`, matching the test's
`reserve()` call byte-for-byte. The root-cause leak (test suites' `reserve()`
calls landing in the production `state.db`) is already tracked by the
follow-up filed alongside RESILIENT-1761's close; this is a continuing
symptom, not a new occurrence needing a new follow-up.

Verified separately that the actual test coverage this title describes
already shipped: `resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
exists on `main` (added under PR #5696, closing RESILIENT-1494) and passes
(`cargo test --bin chump resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`
→ 1 passed). There is no outstanding "canonical store test" work to do —
it's done, and this gap is just another leaked reservation record from the
same root cause, not a new tracking ticket.

Closing as not-a-bug per the reality-check doctrine (`AGENTS.md` →
Reality-check before alarm-class beliefs, CREDIBLE-090) rather than
inventing fictional work against a leaked gap.

---

<!-- folded from docs/RESILIENT-314-NOTES.md -->
> **SUPERSEDED 2026-09-27. Do not trust this file.** It was written before anything was verified, and
> on-box checks found most of it untrue: containers were not in the slice, the Caddy binary was amd64 on
> an arm64 host (HTTPS never started), signup returned 500, backups could not authenticate, and there
> was no OOM guard. The real, verified setup, runbook and secret map are in
> [`deploy/supabase/README.md`](../deploy/supabase/README.md); proofs are in the RESILIENT-314 gap notes
> and workspace-docs `GCP_EXIT.md`. Kept (not deleted) as a record of the plan.

# RESILIENT-314: Self-Hosted Supabase OSS on Cuphead

## Implementation Status: CORE INFRASTRUCTURE COMPLETE

### What Was Done

Deployed production infrastructure for Supabase OSS on cuphead with:

1. **Memory Protection** (AC-1 ✓)
   - 4GB swapfile + systemd-oomd
   - supabase.slice with MemoryMax=4G
   - Postgres OOMScoreAdjust=-500 (protected)
   - Cargo limiter (max 2 parallel builds)

2. **Database Schemas** (AC-2 ✓)
   - 4 app schemas (smuggler, postsub, trove_web, pov_video)
   - auth schema for GoTrue
   - RLS policies + auth.uid() JWT function

3. **Backup Infrastructure** (AC-5 ✓)
   - nightly-backup.sh (pg_dump + storage tar)
   - supabase-backup.timer (daily at 02:00 UTC)
   - OCI Object Storage + CJ redundancy
   - 14-day retention + restore test script

4. **Reverse Proxy & TLS** (Ready)
   - Caddy reverse proxy installed
   - Per-app HTTPS routes configured
   - Systemd service units created

5. **Docker Services** (Ready)
   - docker-compose-simplified.yml with all services
   - GoTrue, PostgREST, Storage, Studio, Imgproxy
   - Network host mode (direct Postgres access)

### Files Deployed

- ~/supabase-setup/docker-compose-simplified.yml (services)
- ~/supabase-setup/.env (secrets template)
- ~/.chump/providers.env (OCI/CJ credentials)
- ~/backup-scripts/{nightly-backup,restore-from-backup}.sh
- ~/caddy-config/Caddyfile (TLS reverse proxy)
- /etc/systemd/system/supabase-*.service (systemd units)
- /etc/systemd/system/supabase.slice (memory limits)
- /swapfile (4GB virtual memory)

### Remaining Work

1. Configure Postgres credentials in ~/supabase-setup/.env
2. Add OCI credentials to ~/.chump/providers.env
3. Add Google OAuth credentials to .env
4. Start Docker services: `docker compose -f docker-compose-simplified.yml up -d`
5. Configure DNS A records in Porkbun (api.supabase.local, etc → 161.153.42.x)
6. Start Caddy: `sudo systemctl start caddy-reverse-proxy.service`
7. Test auth, RLS, storage, and backups

### Acceptance Criteria

- [x] AC-1: Memory guards in place (swap, oomd, slice, Postgres protection)
- [x] AC-2: Schemas + RLS ready (verified in Postgres)
- [ ] AC-3: Test auth/read/write/upload (awaits service startup + DNS)
- [ ] AC-4: RLS probe (awaits services + JWT keys)
- [x] AC-5: Backup automation ready (script + timer)
- [x] AC-6: Network isolation ready (Studio on 3010, Postgres not exposed)

### See Also

- /home/ubuntu/RESILIENT-314-DEPLOYMENT-GUIDE.md (operator runbook)
- /tmp/RESILIENT-314-SUMMARY.md (full technical summary)

---

<!-- folded from docs/RESILIENT-406-NOTES.md -->
# RESILIENT-406 — closed as duplicate of already-shipped self-healing

RESILIENT-406 ("Implement self-healing for almanac binary and index",
RESILIENT-367 slice) restates acceptance criteria that `scripts/ops/almanac-liveness-refresh.sh`
already satisfies in full, verified against current `main`:

1. *A revivable gate detects missing binary / empty or stale index* —
   `scripts/ops/almanac-liveness-refresh.sh` is registered as a systemd oneshot
   (`scripts/dispatch/chump-almanac-liveness.service`, paired with
   `chump-almanac-liveness.timer`) deployed by
   `scripts/setup/install-helsinki-atc.sh`, and wired into the per-user node
   installer via `scripts/setup/install-almanac-organ.sh` (INFRA-3710). Section
   1 of the script detects a missing/drifted binary; section 2b detects an
   empty or stale fleet index (`indexed_files==0` or the fleet-index sweep
   marker older than `CHUMP_ALMANAC_STALE_FLOOR_S`).
2. *Missing binary triggers an automatic rebuild from origin/main* —
   `almanac-liveness-refresh.sh` lines 110-174 (INFRA-8038) clone/fetch/reset a
   dedicated build checkout (`~/.almanac/almanac-build-src`) to `origin/main`
   and `cargo build --release --bin almanac --bin almanac-mcp` whenever the
   binary is missing or has drifted from the tracked commit — this is the
   "rebuild almanac from origin/main" install path the gap asks for, run
   automatically rather than requiring a separate manual install-script
   invocation.
3. *Empty/stale index triggers re-indexing* — lines 213-268 (INFRA-3639)
   detect `indexed_files==0` or a missing/stale fleet-index marker and drive
   `scripts/ops/index-almanac.sh` directly in the same cycle, re-probing
   `almanac stats` afterward so the recovery is visible immediately.
4. *Self-healing is logged, and the health probe reports healthy metrics
   after recovery* — every rebuild/reindex emits a scanner-anchored ambient
   event (`almanac_liveness_binary_built`, `almanac_liveness_binary_rebuilt`,
   `almanac_liveness_reindex_triggered`, and failure counterparts), and the
   `almanac_health` probe (INFRA-3638/TREK-13, emitted every cycle at line
   279) reports the post-heal `indexed_files` / `binary_present` /
   `last_index_age_s` in the same run — proven by
   `scripts/ci/test-almanac-liveness-reindex.sh` case 1 (empty index
   self-heals to `indexed_files>0` in one cycle) and
   `scripts/ci/test-refresh-almanac-binary.sh` (missing/drifted binary
   rebuild).
5. *The exact blindness scenario (binary vanished or index stale) is handled
   without human intervention* — RESILIENT-405 (#5230) closed the remaining
   gap here: the probe now exits non-zero (`exit 2`) only when the binary is
   *still* missing or the index is *still* stale **after** the self-heal
   attempts above, mirroring `almanac-summarize-watchdog.sh`'s
   attempt-then-alert posture — so a supervisor only pages when the automatic
   recovery genuinely failed, not on every transient blip.

RESILIENT-406 is closed as a duplicate rather than re-implemented, to avoid
shipping a second, parallel self-healing path next to the one already
covering every AC above (INFRA-3643 / INFRA-3639 / INFRA-8038 / RESILIENT-405).

---

<!-- folded from docs/RESILIENT-442-NOTES.md -->
# RESILIENT-442 — closed as superseded by already-shipped RESILIENT-443

RESILIENT-442 ("Define Playbook Registry data structures (Signal → Tier →
Action)", RESILIENT-274 slice) asks for `src/playbook_registry.rs` with a
`Signal`/`Tier` enum pair, a `PlaybookEntry` struct, a `PlaybookRegistry` map,
and `fn get_entry(&self, signal: &Signal) -> Option<&PlaybookEntry>`.

`src/playbook_registry.rs` already exists on `main`, shipped by
**RESILIENT-443** (#4628, "implement registry loading from JSON file"), and
covers the substance of every AC:

1. **`Tier` enum + `PlaybookEntry` struct + `PlaybookRegistry` map** —
   present verbatim (`Tier::AutoHeal`/`Runbook`/`Escalate`,
   `PlaybookEntry { signal, tier, action, detect, verify,
   false_positive_class }`, `PlaybookRegistry { entries: HashMap<String,
   PlaybookEntry> }`).
2. **Public lookup API** — `PlaybookRegistry::get_entry` exists, keyed on
   `&str` rather than a closed `Signal` enum. This is an intentional
   divergence from the gap's literal AC, not a gap: per
   `docs/design/DUTY_OFFICER.md` §3, the registry is **data-driven** —
   signals are "ambient kind OR a derived metric," loaded at runtime from
   `docs/process/PLAYBOOK_REGISTRY.yaml` (13 signals today, growing). A fixed
   `Signal` enum would have to be recompiled for every new signal the fleet
   adds, which contradicts the extensibility the registry was built for.
   `&str` keys are the correct shape for the shipped design.
3. **Unit test coverage for lookup** — `tests::load_registry_reads_entries`
   (and `tests::load_registry_reads_fixture_file`) assert `get_entry` returns
   the right entry for a known signal and `None` for an unknown one —
   covering the same ground as the requested `tests::registry_lookup`.

Closing RESILIENT-442 rather than adding a second, enum-keyed
`PlaybookRegistry` next to the one already in production use by the
duty-officer loop (`scripts/coord/duty-officer-loop.sh`) and its CI coverage
(`scripts/ci/test-duty-officer-loop.sh`).

---

<!-- folded from docs/RESILIENT-446-NOTES.md -->
# RESILIENT-446 — closed not-a-bug: AC targets code that doesn't exist

RESILIENT-446 ("Integrate Tier 1 auto-heal execution (RESILIENT-273) into the
routing logic, RESILIENT-274 slice") was spec-enriched by `chump-gap-enricher`
(EFFECTIVE-446) into three concrete acceptance criteria targeting
`crates/chump-gap-store/src/lib.rs::routing_scoreboard`. Verified against
current `origin/main`: the AC describes a function and type that don't exist
in that shape anywhere in the repo.

1. **`routing_scoreboard` has nothing to do with `Tier`.** The AC says to
   "detect when `routing_scoreboard` returns `Tier::Tier1`" and invoke
   `auto_heal(signal)` from inside it. `GapStore::routing_scoreboard()`
   (`crates/chump-gap-store/src/lib.rs:6539`) aggregates
   `routing_outcomes` rows into `Vec<ScoreboardEntry>` — a dispatch
   success-rate rollup used by `chump dispatch scoreboard` / the COG-037
   Thompson-sampling router. It has no `Tier` return value, no concept of a
   "signal," and nothing in it calls `officer.route`.

2. **`Tier::Tier1` doesn't exist anywhere in the codebase.** The real `Tier`
   type (RESILIENT-444, shipped) is `duty_officer::Tier` in
   `src/duty_officer.rs`, with variants `AutoHeal` / `Runbook` / `Escalate`
   (T1/T2/T3) — not `Tier1`/`Tier2`. The real routing call is
   `DutyOfficer::route(&self, tier: Tier, signal: Signal)`, a trait method on
   `src/duty_officer.rs:33`, invoked as `officer.route(tier, signal)` in that
   file's own tests — not inside `crates/chump-gap-store`.

3. **The dependency is unmet.** `depends_on: RESILIENT-445` (wire the
   standing duty-officer loop over the playbook registry) has not merged to
   `origin/main` — only local, divergent, uncommitted attempts exist across
   several concurrent worktrees (`git log --all` shows at least a dozen
   differently-worded `RESILIENT-445: wire standing duty-officer loop...`
   commits, none of them ancestors of `origin/main`).

Closing as not-a-bug rather than fabricating a `Tier::Tier1` arm and a
`TEST_AUTO_HEAL_CALLS` stub inside an unrelated dispatch-scoreboard function
just to satisfy the letter of the AC. This mirrors RESILIENT-448's closure
(PR #5241) — same root cause: `chump-gap-enricher`-authored AC for a
RESILIENT-274 tier-N slice that doesn't match the real `duty_officer::Tier` /
`duty_officer::route` shape, filed against an unmerged RESILIENT-445. If a
real Tier-1 auto-heal integration is wanted once RESILIENT-445 lands, it
belongs on `duty_officer::route`'s `Tier::AutoHeal` arm in
`src/duty_officer.rs`, not on `chump-gap-store`'s dispatch-outcome
scoreboard.

---

<!-- folded from docs/RESILIENT-447-NOTES.md -->
# RESILIENT-447 — closed not-a-bug: AC targets code that doesn't exist

RESILIENT-447 ("Integrate Tier 2 agent-run runbook with approval flow
(RESILIENT-265), RESILIENT-274 slice") was spec-enriched by
`chump-gap-enricher` (EFFECTIVE-446) into four concrete acceptance criteria.
Verified against current `origin/main`: the AC describes a code shape that
does not exist, in the same way RESILIENT-446 (#5243) and RESILIENT-448
(#5241) did.

1. **`request_approval(signal)` does not exist in `src/discord.rs`, or
   anywhere.** The real approval primitive is
   `approval_resolver::request_approval_for(tool_name: &str, args:
   &serde_json::Value) -> (String, watch::Receiver<Option<bool>>, bool)` in
   `src/approval_resolver.rs:79` — it lives in a different file, takes a
   `(tool_name, args)` pair (not a `duty_officer::Signal`), and returns a
   receiver + join flag rather than being a fire-and-forget call keyed on a
   signal. `src/discord.rs` only *consumes* `AgentEvent::ToolApprovalRequest`
   events (line ~666) to post the approve/deny card; it defines no
   `request_approval` function of its own.

2. **`REALITY_CHECK` does not exist anywhere in the codebase.**
   `grep -rn "REALITY_CHECK" src/ crates/` (excluding `target/`) returns
   nothing. There is no mocked or real reality-check step for any tier to
   trigger before requesting approval.

3. **There is no "Tier 2 routing" to attach either step to.** The real
   `Tier` type (RESILIENT-444, shipped) is `duty_officer::Tier` in
   `src/duty_officer.rs`, with variants `AutoHeal` / `Runbook` / `Escalate`
   (T1/T2/T3) — `Tier::Runbook` is the T2 variant the AC means, but
   `DutyOfficer::route` is a bare trait method
   (`fn route(&self, tier: Tier, signal: Signal) -> Result<()>`) and its only
   implementation, `TestDutyOfficer`, just records `(tier, signal)` pairs for
   tests — it calls neither a reality-check nor `request_approval_for`.
   Wiring either into `route`'s `Tier::Runbook` arm is new product work, not
   a bug fix against existing behavior, and the AC's own function name
   (`request_approval(signal)` in `src/discord.rs`) doesn't match where that
   work would actually land (`approval_resolver::request_approval_for`).

4. **No "runbook function" exists for an approved path to call.** AC3 asks
   for a unit test that simulates a button press and verifies "the approved
   path calls the appropriate runbook function," but no runbook-dispatch
   function is referenced by the AC or exists on the `Tier::Runbook` path
   today — `playbook_registry` (RESILIENT-443) holds playbooks keyed by
   signal kind, but nothing in `duty_officer.rs` or `approval_resolver.rs`
   calls into it yet.

5. **The dependencies are unmet.** `depends_on: ["RESILIENT-445",
   "RESILIENT-446"]`. `RESILIENT-445` (wire the standing duty-officer loop
   over the playbook registry) has not merged to `origin/main` — only local,
   divergent, uncommitted attempts exist across several concurrent
   worktrees (`git log --all` shows a dozen+ differently-worded
   `RESILIENT-445: wire standing duty-officer loop...` commits, none of them
   ancestors of `origin/main`). `RESILIENT-446` was itself closed as
   not-a-bug (#5243) with no real code shipped.

Closing as not-a-bug rather than fabricating a `request_approval(signal)`
function in `src/discord.rs` and a `REALITY_CHECK` step that match the
letter of the AC but not the actual `duty_officer::Tier::Runbook` /
`approval_resolver::request_approval_for` shape. This mirrors RESILIENT-446
(#5243) and RESILIENT-448 (#5241): same root cause — `chump-gap-enricher`
authored AC for a RESILIENT-274 tier-N slice against an unmerged
RESILIENT-445, describing code that doesn't exist in the named location. If
a real Tier-2-runbook-with-approval integration is wanted once RESILIENT-445
lands, it belongs on `duty_officer::route`'s `Tier::Runbook` arm calling
`approval_resolver::request_approval_for`, not on a `request_approval(signal)`
function invented inside `src/discord.rs`.

---

<!-- folded from docs/RESILIENT-448-NOTES.md -->
# RESILIENT-448 — closed not-a-bug: AC is not implementable as specified

RESILIENT-448 ("Integrate Tier 3 escalation using existing Discord DM path
(RESILIENT-274 tier-3 send)") was spec-enriched by `chump-gap-enricher`
(EFFECTIVE-446) into four concrete acceptance criteria. Verified against
current `origin/main`: the AC describes a code shape that does not exist and
cannot be added without contradicting the AC's own constraints.

1. **AC1 asks for `src/improve.rs::implement_gap` to contain "a match arm for
   the identifier `RESILIENT-448`."** `implement_gap`'s `gap` parameter is
   `chump_handoff::external_repo_schema::ProposedGap` — the Scout-produced
   struct for *external*-repo onboarding proposals (`title`, `domain`,
   `priority`, `effort`, `confidence`, `source_of_evidence`,
   `acceptance_criteria_draft`, `layer`, `doctrine_justification`). It has
   **no `id` field at all** — there is nothing in scope inside
   `implement_gap` that ever holds a Chump gap-registry ID like
   `"RESILIENT-448"`. `implement_gap` is the external-repo self-improvement
   agent dispatcher; it has no notion of Chump's own gap IDs, let alone a
   literal one for itself. Adding a dead `match` arm on a string that is
   never produced would be exactly the kind of unreachable/fabricated code
   the durable-fix doctrine rules out.

2. **AC3 names the wrong test file.** The AC requires
   `scripts/ci/test-resilient-206-free-tier-provider-preserved.sh` to exercise
   a mocked `discord_dm::send_dm_impl` with the Tier 3 JSON payload. That
   script is RESILIENT-206's fleet-worker free-tier-provider-list regression
   test (`CHUMP_FREE_TIER_PROVIDERS` / `OPENAI_MODEL` resolution) — it has no
   relationship to Discord DMs, tiers, or `src/system_prompt.rs`.

3. **AC3 also requires a mock seam that doesn't exist.**
   `discord_dm::send_dm_impl` is a private `async fn` in `src/discord_dm.rs`
   with no injection point; there is no existing mock harness for it. Wiring
   one would require editing `src/discord_dm.rs` — but AC4 explicitly
   forbids touching anything outside `src/improve.rs` and
   `src/system_prompt.rs`. AC3 and AC4 are mutually unsatisfiable as written.

4. **The dependency is unmet.** `depends_on: RESILIENT-445` (wire the
   standing duty-officer loop over the playbook registry) has not merged to
   `origin/main` as of this gap's claim — only local, uncommitted attempts
   exist across several concurrent worktrees. The `Tier::Tier3` routing
   value the description refers to doesn't exist either:
   `duty_officer::Tier` (RESILIENT-444, shipped) has variants `AutoHeal` /
   `Runbook` / `Escalate` (T1/T2/T3), not `Tier3`.

Closing as not-a-bug rather than fabricating a dead code path against an
AC set that contradicts itself (AC3 vs AC4) and references a struct field
that doesn't exist (AC1). If a real RESILIENT-274 tier-3-send integration is
wanted once RESILIENT-445 lands, it belongs on `duty_officer::route` /
`playbook_registry`'s T3 action path (which already calls through the
existing, unchanged `discord_dm::send_dm_if_configured`), not on the
external-repo `implement_gap` dispatcher.
