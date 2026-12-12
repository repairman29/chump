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
