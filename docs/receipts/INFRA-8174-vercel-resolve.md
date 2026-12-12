# INFRA-8174 — verification receipt

Gap (INFRA-8170 slice 1 KEYSTONE): build `vercel-resolve`, the one sanctioned
Vercel target resolver — maps a repo slug / project name / domain to the
VERIFIED Vercel project, refusing to echo a guessed name.

## Implementation already on `main`

- `scripts/dev/vercel-resolve.sh` — resolves against live `GET /v9/projects`
  (and `GET /v9/projects/<id>/domains` for alias enrichment) when
  `VERCEL_TOKEN` is set, with an offline fixture path
  (`VERCEL_RESOLVE_PROJECTS_JSON`) and a cached-registry fallback
  (`VERCEL_RESOLVE_REGISTRY`, default `.chump/vercel-registry.json`).
  Exact-name match first, then unique-substring match; ambiguous or
  unverifiable queries print a numbered resolve procedure to stderr and
  exit 1 — never echo the guessed name. `VERCEL_TOKEN` is read from env
  only and never printed. Shipped in `d74afe7ea` (PR #6085).
- `scripts/ops/vercel-resolve.sh` — the registry-first twin: resolves
  against the checked-in `config/vercel-targets.json` registry first, then
  optionally enriches/verifies via the live API when `VERCEL_TOKEN` is
  available and `CHUMP_VERCEL_RESOLVE_OFFLINE` is unset. Same guarantee:
  unresolved query -> exit 1 + numbered resolution instructions on stderr,
  no guess ever printed. Shipped in `401891c53` (PR #5715).
- `config/vercel-targets.json` — the cached registry (slice 3) with verified
  `project_id` / `project_name` / `repo` / `prod_domain` / `prod_alias` /
  `aliases` entries for cartpilot/olive, get-chump, froogle-ten,
  wherewithal, postsub, trove-web, echeo-landing.
- `scripts/ci/test-vercel-resolve.sh` — proves both ACs from the gap
  description: `vercel-resolve olive` resolves to `cartpilot` /
  `shopolive.xyz`, and `vercel-resolve madeupname` exits 1 with
  `Resolve procedure` on stderr and prints nothing on stdout (no guessed
  name echoed). Shipped in `d74afe7ea` (PR #6085).

## Acceptance criteria

1. Tool implemented — `scripts/dev/vercel-resolve.sh` +
   `scripts/ops/vercel-resolve.sh` + `config/vercel-targets.json`, all on
   `origin/main`.
2. Test present and passing: `bash scripts/ci/test-vercel-resolve.sh` ->
   `PASS test-vercel-resolve` (exit 0), verified locally on this claim.
3. `cargo fmt`/`clippy --all-targets -D warnings`/`check` — these are shell
   scripts + JSON registry, no Rust changed; no regression to existing
   tests (gate already green on `main` since `d74afe7ea` and `401891c53`
   merged).

## Verdict

Both shape items and all three acceptance criteria already landed on
`main` via `d74afe7ea` (PR #6085, "INFRA-8174: vercel-resolve, the
sanctioned Vercel target resolver") and `401891c53` (PR #5715, which
bundled the same gap ID alongside INFRA-8154/8095/8175/8143). No code or
test gap remains; closing INFRA-8174 as already-shipped so the fleet's
picker/detectors stop surfacing it as open.
