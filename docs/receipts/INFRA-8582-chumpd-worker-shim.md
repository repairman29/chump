# INFRA-8582 — verification receipt

Gap: `scripts/dispatch/worker.sh`'s shim resolved `chumpd` from
`$REPO_ROOT/target/{debug,release}/chumpd` then `PATH`, but nodes have no
`target/` since ZERO-WASTE-134 and only `chump` is installed — so the shim
always fell back to the legacy inline loop, meaning the Rust worker loop
never ran in production.

## AC — already shipped on main

PR #5649 (`226101dd8`, `feat(INFRA-8582): install chumpd beside chump and
resolve shared/node bin in worker.sh`) landed the exact fix this gap asks
for, before this claim:

1. **`chump-node-install.sh` installs `chumpd` next to `chump`** —
   `ensure_chumpd_binary` (`scripts/setup/chump-node-install.sh:1018`)
   installs the binary at `$NODE_DIR/bin/chumpd` (same dir `chump` lives
   in), trying a pre-built candidate first and falling back to
   `cargo build --release -p chumpd` if none is found. Called from every
   BINARY-phase branch (lines 1072/1081/1085/1091/1096).

2. **On a node with no `target/` the shim runs the Rust loop** —
   `scripts/dispatch/worker.sh:96-144` resolves `chumpd` via, in order: (a)
   `CHUMPD_BIN` env override, (b) `resolve-cargo-target-dir.sh`'s sibling
   dir (installed-binary location), (c) `PATH`, (d) `~/.cargo/bin`,
   `~/.local/bin`, (e) `${CHUMP_NODE_DIR:-$HOME/.chumpnode}/bin/chumpd` —
   all of which work with no `target/` present — and only falls through to
   a `target/release|debug/chumpd` dev fallback (tagged
   `worker_dev_binary`) as last resort. When resolution succeeds it emits
   `kind=worker_loop_backend backend=rust` (scanner-anchored at line 159)
   and `exec`s `chumpd worker` (line 162).

3. **Legacy fallback only when `chumpd` is truly absent, and says so** —
   when every candidate above (sibling/PATH/cargo-bin/local-bin/node-bin-dir
   *and* the target/ dev fallback) misses, line 164 emits
   `kind=worker_loop_backend backend=legacy bin=none` and line 166 logs
   `"chumpd binary truly absent (checked PATH sibling, ~/.cargo/bin, node
   bin dir, target); running legacy inline loop (INFRA-8575/8582 shim
   fallback)"` before continuing into the inline loop.

## Verdict

No code gap remains. Closing INFRA-8582 as already-shipped by #5649.
