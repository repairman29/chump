# Fixture-leak / not-a-bug closures, 2026-10 to 2026-11 (ZERO-WASTE-150)

Before `chump gap close <ID> --not-a-bug --reason '...'` existed (ZERO-WASTE-150),
the only way to record a "this was never a real bug" disposition was to flip
the row by hand and write a `docs/<ID>-NOTES.md` explainer — a no-PR workaround
that still shipped a doc-only PR per closure. 14 such closures landed in 24h at
the peak; 38 `docs/{RESILIENT,INFRA,MISSION}-NNNN-NOTES.md` files had
accumulated on `main` by the time this gap shipped. This doc folds their
content so the rationale survives; the individual files are deleted. Going
forward, use `chump gap close <ID> --not-a-bug --reason '<explanation>'` —
the explanation is recorded on the gap's `notes` column (see
`chump gap show <ID>`), no doc file, no PR.

## Class 1 — test-fixture / detector pollution of the canonical `state.db`

Root cause: test suites and auto-filing detectors reserving gaps against the
production `.chump/state.db` instead of an isolated fixture DB. Tracked
separately by the interim/hardening work referenced in this gap's notes
(cargo `[env]` `CHUMP_STATE_DB` override, per-test tempdir ownership) and by
CREDIBLE-152's reserve-time title guard.

- **RESILIENT-1631** — "test slice four", the 4th child reserved by
  `scripts/ci/test-gap-close-decomposed-integration.sh` (CHILD4). Fixed by
  CREDIBLE-1522 (#5589) isolating that test to a temp `CHUMP_REPO`.
- **RESILIENT-1761, RESILIENT-1764** — empty title/description/AC/notes rows,
  `created_at` inside the `1793221893..1793239932` leak window — decompose /
  canonical-store-test fixtures reserved against production `state.db`.
- **RESILIENT-1773, RESILIENT-1777, RESILIENT-1809, RESILIENT-1829** — all
  titled `"RESILIENT-1494 canonical store test"`, matching
  `dispatch::tests::resilient_1494_canonical_gap_resolves_from_main_checkout_and_fails_loud_when_missing`'s
  `store.reserve("RESILIENT", "RESILIENT-1494 canonical store test", "P1", "m")`
  call byte-for-byte. That test opens a temp-dir `GapStore`, so the
  reservation should never have reached the real store. The actual coverage
  shipped once, in PR #5696 (RESILIENT-1494); each of these is a repeat
  leaked reservation record, not independent work.
- **RESILIENT-1775, RESILIENT-1779, RESILIENT-1780** — same
  `"RESILIENT-1494 canonical store test"` title, same root cause, same PR
  #5696 coverage already shipped.

## Class 2 — `pr-stuck-cluster-detector` re-filing on blocked-PR-set drift

Root cause (fixed by INFRA-8182, #5810/#5812): the detector re-filed a new
gap every time the *set* of blocked PRs drifted, instead of recognizing an
already-open cluster gap for the same condition.

- **INFRA-8191, INFRA-8196, INFRA-8200, INFRA-8205, INFRA-8206, INFRA-8213,
  INFRA-8214, INFRA-8215, INFRA-8216, INFRA-8217** — each a duplicate of
  INFRA-8116 (the original cluster-stuck gap), closed once INFRA-8182 shipped
  the skip-while-open-cluster-exists + global-cooldown fix. No code change
  needed per-gap; the detector doesn't re-file post-fix.

## Class 3 — `gap-drift` health check re-filing after its own fix

Root cause (fixed by INFRA-8711 done + INFRA-8712, #5749/#5750): fleet-doctor's
`gap_file` dispatcher's dedup only matches *open* gaps under a tag, so a run
against a stale binary/checkout re-filed the tag after the underlying
`open_with_closed_pr` bug was already fixed.

- **INFRA-8769, INFRA-8771, INFRA-8826, INFRA-8828** — each re-verified
  `open_with_closed_pr == 0` and `fleet-doctor-strict.sh`'s `gap-drift` check
  `PASS` on current `main`; no live drift condition, no code change.

## Class 3b — `p0-budget` health check re-filing after the condition cleared

- **INFRA-8714** — fleet-doctor's `p0-budget` check asked to "review and
  demote lower-priority P0s" because the open P0 count had exceeded 5. By the
  time it was picked, `chump gap audit-priorities` and
  `fleet-doctor-strict.sh` both reported 0 open P0 gaps — other P0s had
  already shipped or been demoted. The `health-check:p0-budget` tag has no
  auto-close path when the underlying check starts passing again, so it sat
  open past the point its premise became stale. No demotion work to do.

## Class 4 — already-shipped work, re-decomposed or re-enriched into a new gap

- **RESILIENT-015** — bot-merge.sh process-lifecycle AC; already on `main`
  (`_bm_cleanup` traps, `_bm_health_init`/`_bm_health_write`, watchdog). Original
  AC lost in an overwrite; no remaining unmet scope.
- **RESILIENT-1207** — design-note deliverable for RESILIENT-1205's
  auto-converge root-cause analysis (fixed in f7ecc113a / #4641: decoupled
  working-tree convergence from binary-pin convergence so the two organs stop
  racing the same checkout). RESILIENT-1215 and RESILIENT-1216 (later
  re-decompositions restating the same 3 AC in different words) verified
  already satisfied by the same fix; closed superseded rather than
  re-implemented.
- **RESILIENT-1633** — CI-red repair organ (`maybe_dispatch_ci_red_repair`)
  shipped in PR #5701; all 4 AC verified against `scripts/ci/test-arm-policy.sh`.
- **RESILIENT-1648** — `compute_at(repo_root, state_dir)` hermetic refactor
  already shipped by RESILIENT-1652 (#5610); no assertions removed.
- **RESILIENT-406** — almanac binary/index self-healing; fully covered by
  `scripts/ops/almanac-liveness-refresh.sh` + RESILIENT-405 (#5230)'s
  attempt-then-alert exit behavior. Closing to avoid a second parallel
  self-healing path.
- **RESILIENT-442** — `PlaybookRegistry`/`Tier`/`get_entry` already shipped by
  RESILIENT-443 (#4628); the gap's enum-keyed `Signal` lookup was an
  intentional divergence from the shipped `&str`-keyed, data-driven design
  (`docs/design/DUTY_OFFICER.md` §3).

- **MISSION-089** — `parse_backlog_file`/`Task`/`BacklogParseError` in
  `src/briefing.rs` already shipped by MISSION-089 itself (PR #5235); the
  `state.db` record just wasn't marked closed, so it resurfaced for a fresh
  claim twice more. Closed the same way each time; no code change.
- **MISSION-122** — build-storm auto-size integration test already shipped
  in PR #5222 (`scripts/ci/test-mission-122-build-storm-autosize.sh`, all 4
  AC covered, 11 passed/0 failed locally).
- **MISSION-123** — node-capacity-planner shed-on-breach (`shed_target()`)
  already shipped in PR #5225, covered by
  `scripts/ci/test-node-capacity-plan.sh` (all 4 AC verified green).
- **MISSION-132** — worker-budget integration already shipped in PR #5247
  (`effective_max()` sizing from `compute_worker_budget`/`plan.json`),
  covered by `scripts/ci/test-mission-132-worker-budget-integration.sh`.

## Class 5 — AC enriched against code that doesn't exist / is unmet-dependency

`chump-gap-enricher` (EFFECTIVE-446) spec-enriched three RESILIENT-274
tier-N slices with AC that didn't match the real shipped shape
(`duty_officer::Tier::{AutoHeal,Runbook,Escalate}`,
`approval_resolver::request_approval_for`) and/or depended on RESILIENT-445,
which never merged to `origin/main`.

- **RESILIENT-446** (Tier 1) — AC asked for a `Tier::Tier1` arm inside
  `GapStore::routing_scoreboard` (a dispatch-outcome scoreboard with no
  concept of tiers or signals); the real type lives in `duty_officer.rs`.
- **RESILIENT-447** (Tier 2) — AC asked for `request_approval(signal)` in
  `src/discord.rs` (doesn't exist there) and a `REALITY_CHECK` step (doesn't
  exist anywhere); the real primitive is
  `approval_resolver::request_approval_for(tool_name, args)`.
- **RESILIENT-448** (Tier 3) — AC's own constraints were mutually
  unsatisfiable (AC3 required editing `src/discord_dm.rs`; AC4 forbade
  touching anything outside `src/improve.rs`/`src/system_prompt.rs`), and
  AC1 named a struct field (`ProposedGap.id`) that doesn't exist.

All three: closing as not-a-bug rather than fabricating dead code paths to
satisfy the letter of enriched AC that didn't match reality. If a real
Tier-N integration is wanted once RESILIENT-445 lands, it belongs on
`duty_officer::route`'s matching `Tier` arm.

## Not fixture leaks — kept for different reasons (moved here anyway, now deleted)

- **RESILIENT-314** — a deployment runbook for self-hosted Supabase that was
  marked **SUPERSEDED 2026-09-27** in its own header (most of its claimed
  state was found untrue on verification). The verified setup lives in
  `deploy/supabase/README.md`; this entry is kept here only as a historical
  pointer to that fact, not as a disposition to re-litigate.
