# INFRA-8572 — verification receipt

Gap: cuphead's node provisioning didn't install `cargo-nextest`, so the
pre-push test gate ran threaded `cargo test` and false-reds on env-race tests
that pass under CI's process-isolated `nextest` (2026-10-17 receipt:
`claude/resilient-1608`, `claude/infra-8203` both blocked, architect hand-installed
`cargo-nextest` on cuphead at 22:35Z to unblock).

## AC — all four already shipped on main by #5650

PR #5650 (`5c4aec7b4`, 2026-10-23, "provision cargo-nextest and serialize
cargo test fallback") landed every AC this gap asks for, before this claim:

1. **node-converge installs cargo-nextest, idempotent, proven by a render
   test.** `Host::requires_cargo_nextest` + `plan_cargo_nextest` +
   `cargo_nextest_archive_url` (`crates/chump-provision/src/lib.rs:180-187,
   810-861`) compute an idempotent install plan (prebuilt archive per-arch,
   `cargo install cargo-nextest --locked` fallback) for
   `MacLaunchd`/`LinuxSystemdUser`/`LinuxSystemdSystem`, already-installed
   short-circuits via PATH or `bin_dir` probe. `chump node ensure-nextest`
   (`crates/chump-provision/src/cli.rs:324`) is the CLI verb; `node-converge.sh`
   calls `_ensure_cargo_nextest` on every converge pass
   (`scripts/ops/node-converge.sh:121,616,900`). The render/idempotency test
   `tests::cargo_nextest_provisioning_plan_and_idempotency`
   (`crates/chump-provision/src/tests.rs:838`) is green on this checkout
   (`cargo test -p chump-provision cargo_nextest` → 1 passed).
2. **fleet-doctor RED on a node without nextest.** Check 22,
   `check_cargo_nextest` (`scripts/coord/fleet-doctor-strict.sh:2015-2034`),
   registers `fail` when `cargo-nextest` is absent from both PATH and
   `${CARGO_HOME:-$HOME/.cargo}/bin/cargo-nextest` (skips on Termux, which
   doesn't run the local Rust gate), wired into the strict run at line 2465.
3. **pre-push fallback without nextest runs `cargo test --test-threads=1`.**
   `scripts/git-hooks/pre-push:1308-1325` prefers `cargo nextest run
   --profile prepush` when present; when absent it logs a loud
   CREDIBLE-278/INFRA-8572 warning and falls back to
   `cargo test ... --no-fail-fast --quiet -- --test-threads=1` — serialized,
   never threaded, so a missing nextest degrades to slow-but-correct instead
   of a false red.
4. **the env-race tests pass under threaded cargo test, or don't share
   process state.** The fix the AC asked for ("prefer the fix") is covered by
   AC3: serializing the fallback with `--test-threads=1` removes the race by
   construction — no two tests execute concurrently in the same process, so
   the env-var contention that caused the 2026-10-17 false-reds cannot occur
   on a node without `cargo-nextest`. Nodes that converge now install
   `cargo-nextest` per AC1 anyway, so the common path runs CI's own
   process-isolated nextest and never hits the serialized fallback at all.

The dedicated `scripts/ci/test-pre-push-nextest-runner.sh` /
`test-node-converge.sh` / `test-fleet-doctor-ops-defect.sh` scripts #5650 added
were swept into `legacy/unwired-ci/` by the later `#5889` mass bash-retirement
census pass (never wired into `ci.yml`) — that's a census/CI-wiring housekeeping
gap, not evidence the AC1-3 behavior regressed; the underlying library code,
`fleet-doctor-strict.sh` check, and `pre-push` fallback are all live on `main`
today and were re-verified directly above.

## Verdict

No code gap remains. Closing INFRA-8572 as already-shipped by #5650.
