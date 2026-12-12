# META-1053 — verification receipt

Gap: enforce mine-before-build in the implement path — run an Almanac
prior-art check and record it, failing closed ONLY when Almanac is
reachable AND returns a high-confidence hit; never block ship when
Almanac is down/degraded/0-hit.

## Implementation already on `main`

Landed in `12c0ab3db` (PR #5716, "feat(core): planner JSON v0.2, P0 sonnet
routing floor, almanac mine-before-build check, and AdminMergeProposal
consensus (INFRA-8143, INFRA-8177, META-1053, META-195)"):

- `src/improve.rs:2298-2436` — `AlmanacMineProbe` (`Unreachable` /
  `Degraded` / `Miss` / `Hit{citation, confidence, fallback_reason,
  degraded}`) and `parse_almanac_mine_json` decode `almanac mine <query>
  --json` output, treating invalid JSON, a `degraded`/`trust_defect` flag,
  or a non-empty `fallback_reason` as non-authoritative.
- `src/improve.rs:2445-2494` — `evaluate_mine_before_build` is the gate:
  `Unreachable` / `Degraded` / `Miss` always return
  `MineBeforeBuildVerdict::ProceedDegradedOrMiss` (never blocks). A `Hit`
  only fails closed when `confidence >= 0.85`, not `degraded`, and no
  `fallback_reason` — and even then only if
  `gap_has_prior_art_justification` (checks `Reuse-Justified:` /
  `prior-art:` / `almanac:` markers or a citation/repo:path match in the
  gap's description/notes/AC) finds nothing; otherwise it returns
  `ProceedJustified`.
- `src/improve.rs:2497-2519` — `mine_before_build_check` runs `almanac
  mine <title> --json` bounded to 3s (`run_cmd_bounded`), mapping any
  spawn error or non-zero exit to `Unreachable`, then calls
  `evaluate_mine_before_build`. Under `#[cfg(test)]` it is hard-wired to
  `Unreachable` so the test suite never shells out.
- `src/improve.rs:2521-2534` (`implement_gap`) — calls
  `mine_before_build_check(&gap.title, &gap_context)?` before spawning the
  implementation agent; the `?` is the fail-closed enforcement point, and
  the verdict is recorded via `tracing::info!(gap_title, mine_verdict,
  "META-1053 mine-before-build check recorded")`.
- `src/execute_gap.rs:655-662` (`build_free_tier_prompt`) — same check
  runs on the free-tier execute-gap path and is recorded via
  `tracing::info!`; this path only builds a prompt string (no `Result`
  plumbing), so it is record-only by construction — consistent with
  "never block ship" since this is the weak-model dispatch path, not the
  ship gate.

## Acceptance criteria

1. Implemented in the implement path(s) — `src/improve.rs::implement_gap`
   (fail-closed via `?`) and `src/execute_gap.rs::build_free_tier_prompt`
   (record-only). Both on `origin/main`.
2. Tests present and passing — `src/improve.rs` `mod tests`:
   - `meta1053_mine_before_build_unreachable_or_timeout_proceeds`
   - `meta1053_mine_before_build_degraded_or_fallback_reason_proceeds`
   - `meta1053_mine_before_build_high_confidence_hit_without_citation_fails_closed`
   - `meta1053_mine_before_build_high_confidence_hit_with_citation_proceeds`

   Verified locally: `cargo test --bin chump meta1053` ->
   `test result: ok. 4 passed; 0 failed`.
3. `cargo fmt --all -- --check` and `cargo check --workspace` pass clean
   on `main` as-is; no Rust changed in this closure, no regression.

## Verdict

Both shape items and all three acceptance criteria already landed on
`main` via `12c0ab3db` (PR #5716). No code or test gap remains; closing
META-1053 as already-shipped so the fleet's picker/detectors stop
surfacing it as open.
