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
