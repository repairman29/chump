# INFRA-8582 — verification receipt

Gap: `scripts/dispatch/worker.sh`'s loop-control shim resolved `chumpd` from
`$REPO_ROOT/target/{debug,release}/chumpd` then `PATH`, but nodes carry no
`target/` directory (ZERO-WASTE-134) and only `chump` is installed — so the
shim always fell back to the legacy inline loop in production.

## AC1 — chump-node-install.sh installs chumpd alongside chump

`feat(INFRA-8582): install chumpd beside chump and resolve shared/node bin in
worker.sh` (`226101dd8`, PR #5649, merged 2026-10-23) landed before this
claim:

- `scripts/setup/chump-node-install.sh:1018` `ensure_chumpd_binary()` installs
  `chumpd` to `$NODE_DIR/bin/chumpd` beside `$NODE_DIR/bin/chump` — tries the
  resolved cargo target dir, then `$NODE_DIR/repo/target/{release,debug}`,
  then builds `-p chumpd` from source as a last resort.
- Called from all 4 install call sites (`chump-node-install.sh:1072,1081,1085,1091,1096`)
  so every install path (binary download, source build, refresh) ends up with
  `chumpd` installed next to `chump`.

## AC2 — on a node with no target/, the shim runs the Rust loop

`scripts/dispatch/worker.sh:106-167` (the "PHASE-R R6 / INFRA-8575 /
CREDIBLE-1609: loop-control shim") resolves `chumpd` via
`$CHUMPD_BIN` → deployed sibling of `chump` on `PATH` → `~/.cargo/bin` /
`~/.local/bin` → `${CHUMP_NODE_DIR:-$HOME/.chumpnode}/bin/chumpd` →
last-resort `target/{release,debug}` dev fallback — explicitly skipping any
candidate under `*/target/*` or `*shared-target*` in the deployed-sibling
pass. On a resolve hit it emits `kind=worker_loop_backend backend=rust` and
`exec`s the chumpd binary.

## AC3 — legacy fallback only when chumpd is truly absent, and says so

When no candidate resolves, `worker.sh:164-166` emits
`kind=worker_loop_backend backend=legacy` and logs `"chumpd binary truly
absent (checked PATH sibling, ~/.cargo/bin, node bin dir, target); running
legacy inline loop (INFRA-8575/8582 shim fallback)"` before falling through
to the bash body.

## Verified live

`scripts/ci/test-chumpd-worker-loop.sh` Part 3/4 are the exact AC2/AC3
fixtures (no `target/` dir, stub `chumpd` under a fake node bin dir, then a
truly-absent case via `CHUMPD_BIN=<nonexistent>`). Run clean (a polluted
outer shell env — leftover `CHUMP_WORKER_SINGLE_TICK=1` from an earlier
command in this session — caused spurious failures on the first pass; re-run
with `env -i HOME=... PATH=...` to isolate):

```
$ env -i HOME="$HOME" PATH="$HOME/.cargo/bin:/usr/bin:/bin" bash scripts/ci/test-chumpd-worker-loop.sh
...
  PASS: worker.sh shim resolved chumpd from node bin dir with no target/ directory
  PASS: worker.sh shim emitted kind=worker_loop_backend backend=rust
  PASS: worker.sh shim reports when chumpd is truly absent
  PASS: worker.sh shim emitted kind=worker_loop_backend backend=legacy on fallback
=== 12 passed, 0 failed ===
```

## Verdict

No code or test gap remains. All three ACs are shipped on `main` by #5649
(`chump-node-install.sh` AC1) and the pre-existing shim at
`scripts/dispatch/worker.sh:94-168` (AC2/AC3, from the INFRA-8575 PHASE-R R6
work the title names as its own follow-up). Closing INFRA-8582 as
already-shipped; this receipt is the pointer so the fleet's picker/detectors
stop surfacing it as open.
