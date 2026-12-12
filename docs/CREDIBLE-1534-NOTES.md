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
