//! Intake WIP cap (RESILIENT-2356).
//!
//! Gates NEW gap pickups (the worker loop's `pick_eligible_gap` step) when
//! either:
//!   (a) open Chump PRs in the target repo >= `CHUMP_WIP_CAP` (default 15), or
//!   (b) the operator flag file `~/.chump/INTAKE_PAUSED` exists.
//!
//! Repair, review-organ, and merge paths are untouched by this module — they
//! live in separate scripts/daemons that never call [`pick_eligible_gap`], so
//! pausing intake here cannot block them.

use std::path::PathBuf;

/// Default WIP cap when `CHUMP_WIP_CAP` is unset or unparseable.
pub const DEFAULT_WIP_CAP: usize = 15;

/// Why intake is currently paused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PauseReason {
    WipCap,
    OperatorFlag,
}

impl PauseReason {
    pub fn as_str(&self) -> &'static str {
        match self {
            PauseReason::WipCap => "wip_cap",
            PauseReason::OperatorFlag => "operator_flag",
        }
    }
}

/// `CHUMP_WIP_CAP` env override, falling back to [`DEFAULT_WIP_CAP`].
pub fn wip_cap() -> usize {
    std::env::var("CHUMP_WIP_CAP")
        .ok()
        .and_then(|s| s.parse::<usize>().ok())
        .unwrap_or(DEFAULT_WIP_CAP)
}

/// `~/.chump/INTAKE_PAUSED` — the operator flag file path.
pub fn intake_flag_path() -> PathBuf {
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());
    PathBuf::from(home).join(".chump").join("INTAKE_PAUSED")
}

/// True if the operator flag file currently exists.
pub fn operator_flag_set() -> bool {
    intake_flag_path().exists()
}

/// Pure decision: should intake be paused given this open-PR count, cap, and
/// flag state? Operator flag takes priority in the reason reported, since
/// it's an explicit override regardless of queue depth.
pub fn check_pause(open_prs: usize, cap: usize, flag_set: bool) -> Option<PauseReason> {
    if flag_set {
        Some(PauseReason::OperatorFlag)
    } else if open_prs >= cap {
        Some(PauseReason::WipCap)
    } else {
        None
    }
}

/// Emit the mandated structured log line, once per cycle.
pub fn log_paused(reason: PauseReason, open_prs: usize) {
    eprintln!(
        "intake_paused reason={} open_prs={}",
        reason.as_str(),
        open_prs
    );
}

/// Create the operator flag file (`chump intake pause`). Idempotent.
pub fn pause() -> std::io::Result<()> {
    let path = intake_flag_path();
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::write(path, b"")
}

/// Remove the operator flag file (`chump intake resume`). Idempotent — not
/// finding the file is not an error.
pub fn resume() -> std::io::Result<()> {
    let path = intake_flag_path();
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refused_at_cap() {
        assert_eq!(check_pause(15, 15, false), Some(PauseReason::WipCap));
        assert_eq!(check_pause(20, 15, false), Some(PauseReason::WipCap));
    }

    #[test]
    fn allowed_below_cap_no_flag() {
        assert_eq!(check_pause(14, 15, false), None);
    }

    #[test]
    fn flag_pauses_regardless_of_count() {
        assert_eq!(check_pause(0, 15, true), Some(PauseReason::OperatorFlag));
    }

    #[test]
    fn flag_takes_priority_in_reported_reason() {
        // Both conditions true: flag wins the reported reason.
        assert_eq!(check_pause(99, 15, true), Some(PauseReason::OperatorFlag));
    }

    #[test]
    fn wip_cap_env_override() {
        std::env::set_var("CHUMP_WIP_CAP", "7");
        assert_eq!(wip_cap(), 7);
        std::env::remove_var("CHUMP_WIP_CAP");
        assert_eq!(wip_cap(), DEFAULT_WIP_CAP);
    }

    #[test]
    fn pause_resume_round_trip() {
        let tmp = tempfile::tempdir().unwrap();
        std::env::set_var("HOME", tmp.path());
        assert!(!operator_flag_set());
        pause().unwrap();
        assert!(operator_flag_set());
        resume().unwrap();
        assert!(!operator_flag_set());
        // resume() on an already-absent flag is a no-op, not an error.
        resume().unwrap();
    }
}
