# Studio agent autonomy (CREDIBLE-1709)

**Default: safe.** Studio-spawned agents keep permission prompts and Chump hooks. The spawn argv
contains no `--dangerously-skip-permissions`, `--yolo`, `--dangerously-bypass-approvals-and-sandbox`,
or `disableAllHooks`, and `~/.chump/oauth-token.json` is not injected.

**Opt-in:** set `CHUMP_STUDIO_UNSAFE_AUTONOMY=1` to restore the bypass flags and OAuth injection.
Each such spawn emits an ambient event `kind=studio_unsafe_autonomy`.
