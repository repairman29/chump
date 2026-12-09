# RESILIENT-1637 — verification receipt

Gap: `gap ship`'s auto-fetch refusing a dirty `~/chump` checkout
(`ship_autofetch_blocked_dirty`) stalled `gap-closure-reconcile` on merged
gaps (INFRA-8575 GHOST-open 45+ min on 2026-10-18).

## AC1(a) — node builds leave tracked files clean

- `scripts/ops/node-refresh-chump.sh` builds in a detached `BUILD_DIR`
  worktree pinned to the green SHA (not the live main checkout), shares a
  warm `CARGO_TARGET_DIR` outside any tracked path, and — belt-and-suspenders
  — restores `Cargo.lock` / `workspace-hack/Cargo.toml` via
  `git checkout --` after the build (lines ~929-958).
- `scripts/ops/organ-deploy.sh` never builds at all: it points
  `CARGO_BIN_DIR` at the repo owner's existing `~/.cargo/bin` binary and
  never triggers cargo in the checkout (lines ~104-114).
- The two historical writers this gap named are already removed from the
  canonical ship path on `main`:
  - RESILIENT-469's `cargo hakari generate` call — dropped by RESILIENT-1686
    (#5638).
  - RESILIENT-492's post-pull `cargo build --release` — dropped by
    RESILIENT-1645 (#5673), which also made `ship()` strictly fetch-only
    (fetch + read-only `rev-list`/`rev-parse` against `origin/main`; never
    pull/merge/checkout/reset/build the node checkout).
  Regression coverage: `resilient1686_ship_leaves_working_tree_byte_identical`
  and `scenario_a_clean_behind_auto_pulls_and_succeeds`
  (`crates/chump-gap-store/src/lib.rs`).

## AC1(b) — auto-fetch tolerates a dirty checkout

Because `ship()` is now fetch-only (RESILIENT-1645), it never inspects or
blocks on working-tree dirtiness at all — proof-of-merge is verified by
reading `origin/main` directly, regardless of local tree state. The old
`ship_autofetch_blocked_dirty` refusal path no longer exists in
`crates/chump-gap-store/src/lib.rs` (grep confirms zero live emit sites —
the two remaining hits are historical `scanner-anchor` comments at lines
3390-3391). `scenario_b_dirty_behind_origin_exits_error` proves a dirty+behind
checkout now fails on `PROOF-OF-MERGE` grounds only, "without touching dirty
tree" — never on a dirty-tree guard, because none remains.

## AC1(c) — reconcile emits the refusal reason, not a bare non-zero

`scripts/coord/gap-doctor-reconcile.py` (`_ship_stderr` /
`_emit_close_failed`, already on `main` via #5688) emits
`kind=gap_close_failed` with the real `chump gap ship` stderr whenever the FK
closer's ship call fails, instead of swallowing the exit code.

## AC2 — ambient receipt, before vs after

Baseline (recorded 2026-10-18, per gap notes): 212 `ship_autofetch_blocked_dirty`
events across 39 distinct `gap_id`s in `~/chump/.chump-locks/ambient.jsonl`,
first occurrence 2026-10-17T20:13:28Z.

After (this fleet's ambient log, `/home/ubuntu/.chump-locks/ambient.jsonl`,
961 lines total as of this receipt):

```
$ grep -c '"kind":"ship_autofetch_blocked_dirty"' /home/ubuntu/.chump-locks/ambient.jsonl
0
```

Zero occurrences, and structurally so going forward: the event's only emit
site was the dirty-tree refusal branch that RESILIENT-1645 deleted. The
INFRA-154 / CREDIBLE-204 auto-close-miss class tied to this refusal closes
with it — the FK closer in `gap-doctor-reconcile.py` can no longer be starved
by a dirty node checkout, and any ship failure it does hit is now visible via
`kind=gap_close_failed` (AC1(c)).
