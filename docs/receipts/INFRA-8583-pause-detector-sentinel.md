# INFRA-8583 — verification receipt

Gap: the chumpd worker pause gate and every heal-capable monitor must agree
with the ONE shared node-mode pause detector (`CHUMP_NODE_MODE=paused` in
`node.env`, RESILIENT-1615/1652/1653) instead of only checking the
`.chump/fleet-paused` sentinel.

## AC1/AC2 — shared detector in the worker loop, already shipped

`fix(infra): share node-mode pause detector across chumpd worker loop and
heal organs (INFRA-8583)` (`8f08c58f6`, PR #5647) landed before this claim:

- `crates/chumpd/src/worker_loop.rs:261` `WorkerLoopConfig::is_paused()` is
  `self.pause_file.exists() || crate::node_pause::is_paused(&self.state_dir)`
  — the fleet-paused sentinel OR the shared `node_pause::is_paused` detector.
- `crates/chumpd/src/worker_loop.rs:566`
  `worker_loop_idles_when_node_env_paused_without_fleet_paused_file` is the
  AC1 unit test: it writes `CHUMP_NODE_MODE=paused` to `node.env` with no
  `fleet-paused` file present anywhere and asserts the loop idles
  (`tick_cmd` never runs) and the heartbeat/ambient record `paused`.
  Verified live: `cargo test -p chumpd worker_loop_idles_when_node_env_paused`
  passes.
- `src/node_pause.rs` is the ONE paused predicate
  (`node_pause::is_paused`/`pause_signal`) shared by `chump node pause/resume`
  (`src/node_mode.rs::is_paused` delegates to it) and the chumpd worker loop
  above — AC2's "one shared detector" requirement.

## AC3 — fleet-health-sentinel EXPECTED/no-heal fixture, already shipped

`INFRA-8583: AC3 fixture — paused node.env + stopped
chump-organ-reconcile.timer proves fleet-health-sentinel reports EXPECTED and
issues no systemctl start` (`ae1a72711`, PR #6101, merged 2026-12-09) landed
independently (a sibling fleet claim raced this one) before this session's
work finished:

- `scripts/ops/fleet-health-sentinel.sh::_sentinel_node_paused` reads the
  same shared detector (sources `_nc_paused` from `node-converge.sh`, which
  calls `chump node is-paused`, falling back to the same `node.env` /
  `fleet-paused` checks `node_pause::is_paused` uses).
  `scan_and_heal_system_organs` short-circuits to `log "EXPECTED
  (state=paused_expected): SYSTEM organ $u is $state on paused node — never
  healed"` and `continue`s without calling `heal_system_organ` (no
  `sudo systemctl start`/`enable`) when the node is paused.
- `scripts/ci/test-fleet-health-sentinel.sh` case 8 is the exact fixture the
  AC asks for: a paused `node.env` (no `fleet-paused` file) + a stopped
  `chump-organ-reconcile.timer`, asserting the EXPECTED log line, the
  `fleet_health_sentinel_tick` ambient event carries
  `"state":"paused_expected"`, no `start`/`enable` syscall is logged, no page
  fires, no `fleet_health_self_healed` event fires, and the timer's fake
  state is left untouched. Verified live:
  `bash scripts/ci/test-fleet-health-sentinel.sh` — PASS, all 8 cases
  (including case 8) green.

## Verdict

No code or test gap remains. All three ACs are shipped on `main` by #5647
(AC1/AC2) and #6101 (AC3). Closing INFRA-8583 as already-shipped; this
receipt is the pointer so the fleet's picker/detectors stop surfacing it as
open.
