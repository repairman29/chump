# RESILIENT-1653 — close: already fixed by RESILIENT-1652's pause-verb work

The gap asked for three things; all three are already shipped on `main` under
the RESILIENT-1652 commit series (`src/node_pause.rs`, `src/node_mode.rs`,
`src/cli_dispatch/ops_modes.rs`):

1. **`--help` / `help` / `-h` on `node pause` and `node resume` print usage
   and make zero writes; an unknown flag is a usage error (exit 2), never a
   pause with a default reason.** See `ops_modes.rs`'s shared `print_node_usage`
   closure and the per-subcommand flag loops that `eprintln!` + `exit(2)` on
   any `other` flag instead of falling through to a default-reasoned pause.
   Verified live:
   ```
   chump node pause --help    # prints usage, exit 0, no files touched
   chump node pause --bogus   # "unknown flag '--bogus'", exit 2, no files touched
   ```

2. **One sentinel path, shared by writer and reader.** `node_pause::node_sentinel_path`
   is the single function `chump node pause`/`resume` (writer), the farmer gate
   (`farmer_status::node_is_paused`), `chump node is-paused`, and
   `node-converge.sh`'s `_nc_paused` all resolve the sentinel through. Pinned by
   `node_pause::tests::writer_and_reader_agree_on_node_sentinel_path` and
   `node_mode::tests::test_pause_resume_cycle` (asserts the doubled
   `.chump/.chump/fleet-paused` path is NOT where the sentinel lands/is read).
   This is a deliberately different file from the repo-rooted farmer kill
   switch `<repo>/.chump/fleet-paused` (ci-health-gate's HARD RED) — the two
   are documented as distinct by design, not conflated.

3. **node.env form.** `node_mode::update_or_add_line` normalizes the
   `CHUMP_NODE_MODE` line to the single systemd-compatible bare form
   (INFRA-8588) while leaving every *other* existing line's bare/export form
   untouched. Pinned by `node_mode::tests::pause_preserves_existing_line_forms_of_other_keys`.

All 11 relevant unit tests pass (`cargo test --bin chump -- node_pause node_mode`).
No code change required. Closed as superseded by RESILIENT-1652.
