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
