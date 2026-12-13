# Local dev hot-reload (INFRA-2245)

## Local dev hot-reload — bacon

[`bacon`](https://dystroy.org/bacon/) is the modern alternative to `cargo-watch`:
it re-runs a cargo job on every file save and shows a compact error view.

- **Install:** `cargo binstall bacon`
- **Run:** `bacon` in the repo root (uses `bacon.toml`; default job `check`).
- **Switch jobs with single keys:**
  - `c` — `check` (`cargo check --all --workspace`)
  - `l` — `clippy` (`cargo clippy --workspace --all-targets`)
  - `t` — `test-quick` (`cargo nextest run --lib --no-fail-fast`)
- Or start a job directly: `bacon clippy`, `bacon test-quick`.

`cargo watch -x check` still works if you prefer it; bacon is the recommended default.

Bacon is for fast inner-loop feedback only — still run `chump preflight` before every push.
