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
