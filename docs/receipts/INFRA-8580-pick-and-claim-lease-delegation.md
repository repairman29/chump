# INFRA-8580 — verification receipt

Gap (PHASE-R R6, INFRA-8195 AC2): `_pick_and_claim_gap.py` (and the
`_pick_gap.py` shim) should stop writing a session lease directly and
delegate to `chump claim --lease-only`, mirroring the lease-writer gate
shipped for AC1/AC3 in INFRA-8574.

## (a) Rust: `chump claim --lease-only` minimal lease-write path

`crates/chump-atomic-claim/src/atomic_claim.rs`:
- `ClaimArgs.lease_only: bool` (line ~125) parsed from `--lease-only`
  (line ~317), documented in the `--help` text (line ~157).
- `run_claim_lease_only()` (line ~878) is the minimal path: skips
  fetch/import/doctor/main-health/fuzzy/dedup/worktree and does only the
  atomic lease write — marker reservation, `write_or_merge_lease`,
  `write_db_claim`, marker disarm, `gap_claimed` emit. `run_claim` dispatches
  to it when `args.lease_only` is set (line ~984-985).
- Honors `CHUMP_LOCK_DIR` for test parity (used throughout the lease-only
  path, consistent with the rest of the crate).
- Unit tests: `infra_8580_lease_only_parses_and_claims_exclusively` (line
  ~9855, proves competing-session exclusivity) and
  `resilient_2250_lease_only_records_local_repo_root_in_leases_worktree`
  (line ~9901).
- Follow-up hardening landed in the same gap's commit chain:
  `7d478491c` (farmer-gate bypass in `src/main.rs` when `lease_only` is set),
  `dc6554ccd` (dropped redundant `--skip-farmer-gate` from the Python caller
  once the bypass was unconditional on `--lease-only`), `e3d5f4806`
  (registered `CHUMP_SPECULATIVE` in `scripts/ci/env-vars-internal.txt`),
  `5bf5dcb9a` (host-literal removal + unit-test isolation from CI's
  `CHUMP_LOCK_DIR`).

## (b) Python: delegate instead of writing the lease file directly

`scripts/dispatch/_pick_and_claim_gap.py:try_claim_gap()` (line ~821) no
longer touches `.gap-<gap>.lock` or `<session>.json` via `fcntl`/flock. It
shells out to:

```
chump claim <gap_id> --role fleet --session <sid> --lease-only
```

(line ~841-857) and returns `True` iff the subprocess exits 0, with a typed
`(success, reason, stderr_tail)` return (CREDIBLE-1703 AC1) distinguishing
`lease_conflict` (expected race loss) from `cmd_failed` (bad flags / a
stale binary / a crash). The INFRA-676 same-session stale-marker cleanup
that used to live in this function is now performed inside
`chump claim --lease-only` itself, per the function's own docstring.

`_pick_gap.py` is the thin deprecated shim (execs `_pick_and_claim_gap.py
--dry-run`, per the INFRA-8224 one-picker consolidation) and never wrote a
lease of its own to begin with — it inherits the delegation for free.

## (c) Gate: lease-writer invariant covers both write sites

`scripts/ci/test-invariant-boundary.sh` (INFRA-8574, PHASE-R R6) already
enforces the lease-writer narrowing — the "INFRA-8574 lease-writer
invariant (claim-*.json + state.db leases table)" block (line ~159) checks
for both the crate-side atomic marker write and a Python dict carrying
`taken_at`/`heartbeat_at` written under `.chump-locks` outside the crate.
With `_pick_and_claim_gap.py`'s direct file write removed, it is a clean
non-violator of that detector.

## (d) Tests: migrated / retired

- `test-pick-and-claim-atomic.sh` and `test-pick-and-claim-lockdir.sh` are
  present and current — concurrency now rides the crate's atomic marker
  via the `--lease-only` subprocess call, `chump` resolved onto `PATH` for
  the test run (network-free, per the gap's own constraint).
- `test-gap-lock-self-clean.sh` (the INFRA-676 `.gap-*.lock` sweep test)
  and `test-infra-409-atomic-stagger.sh` were retired in `fca2a2078` —
  their subject (file-based `.gap-*.lock` self-clean / stagger behavior)
  no longer exists now that the crate marker + session-lease aliveness
  own that invariant.

## Verdict

All four shape items ((a)-(d)) and both acceptance criteria (new-behavior
test proving the delegation; `cargo fmt`/`clippy -D warnings`/`check` clean)
landed on `main` via `fix(INFRA-8580): delegate _pick_and_claim_gap.py lease
writes to chump claim --lease-only` (`918c886c2`, PR #5697) plus the
follow-up hardening commits listed above — all already on `origin/main`
before this claim. No code or test gap remains; closing INFRA-8580 as
already-shipped so the fleet's picker/detectors stop surfacing it as open.
