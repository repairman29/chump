//! Worker module — Rust port of `scripts/dispatch/worker.sh` (INFRA-2002).
//!
//! META-107 sub-gap #6 of 6 (the final one). Backward-compat via the
//! `CHUMP_WORKER_RUST=1` feature flag in the bash shim — the legacy
//! 1807-LOC `worker.sh` body stays in place for a 1-week parallel-run
//! validation window.
//!
//! ## Module map
//!
//! - [`capability`] — `WorkerCapability` struct + env builder + picker filter.
//! - [`loop_body`] — one-cycle entrypoint, `CycleOutcome` enum, `pick_eligible_gap`.
//! - [`worktree`] — `git worktree add/remove` via tokio subprocess.
//!
//! ## Phase 1 NON-goals (deferred)
//!
//! - NATS PUSH (FLEET-034) — env `CHUMP_NATS_URL` is read but consumption stubbed.
//! - KV capability publish (INFRA-1760 follow-up).
//! - Speculative `replicas: N` (INFRA-311).
//! - New ambient event kinds.

pub mod capability;
/// RESILIENT-2356: WIP cap — pause new gap pickups when the open-PR queue
/// is full or the operator has set the intake flag.
pub mod intake;
pub mod loop_body;
/// RESILIENT-334: subscribe+act reactor — closes the Layer 1a loop by
/// reacting to WORK_POSTED bus events with a real atomic claim attempt.
pub mod react;
pub mod worktree;

pub use capability::WorkerCapability;
pub use loop_body::{run_one_cycle, CycleEnv, CycleOutcome, DEFAULT_EXEC_TIMEOUT_S};
pub use react::{react_to_event, ReactOutcome};
pub use worktree::{create_worktree, remove_worktree, worktree_dir_for};
