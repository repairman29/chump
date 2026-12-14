//! INFRA-3618 (substrate S1): shadow dual-write of gap mutations to the
//! self-hosted `shared_gaps` table (PostgREST via `chump-team`).
//!
//! SAFETY INVARIANT: the shadow write is best-effort. Any failure is logged
//! as `kind=shadow_write_failed` to `.chump-locks/ambient.jsonl` and
//! swallowed; the canonical state.db path never errors, and the caller waits
//! at most [`SHADOW_BUDGET_MS`]. Gated by `CHUMP_STORE_SHADOW=1` (default
//! OFF); `=0`/unset leaves zero residue (no thread, no network, no file).
//! Reads are unchanged (still state.db).

use crate::{GapFieldUpdate, GapRow, GapStore};
use anyhow::Result;
use std::io::Write;
use std::sync::mpsc;
use std::time::Duration;

/// Max time the canonical path will wait on the shadow write.
pub const SHADOW_BUDGET_MS: u64 = 250;

/// True when `CHUMP_STORE_SHADOW=1`.
pub fn enabled() -> bool {
    matches!(std::env::var("CHUMP_STORE_SHADOW").as_deref(), Ok("1"))
}

fn map_status(s: &str) -> &'static str {
    match s {
        "open" => "open",
        "claimed" | "in_progress" => "claimed",
        "blocked" => "blocked",
        "done" | "shipped" => "shipped",
        _ => "superseded",
    }
}

fn csv_to_json(s: &str) -> serde_json::Value {
    serde_json::Value::Array(
        s.split(',')
            .map(str::trim)
            .filter(|x| !x.is_empty())
            .map(|x| serde_json::Value::String(x.to_string()))
            .collect(),
    )
}

fn depends_to_json(s: &str) -> serde_json::Value {
    match serde_json::from_str::<serde_json::Value>(s) {
        Ok(v @ serde_json::Value::Array(_)) => v,
        _ => csv_to_json(s),
    }
}

fn opt(s: &str) -> serde_json::Value {
    if s.trim().is_empty() {
        serde_json::Value::Null
    } else {
        s.into()
    }
}

/// Build the `shared_gaps` row for a local gap. Pure; unit-tested.
pub fn to_shared_row(g: &GapRow, team_id: &str, user_id: &str) -> serde_json::Value {
    let priority = match g.priority.as_str() {
        p @ ("P0" | "P1" | "P2" | "P3") => p,
        _ => "P2",
    };
    let effort = match g.effort.as_str() {
        e @ ("xs" | "s" | "m" | "l") => e,
        _ => "m",
    };
    let shipped_at = g.closed_at.and_then(|t| {
        chrono::DateTime::<chrono::Utc>::from_timestamp(t, 0).map(|d| d.to_rfc3339())
    });
    serde_json::json!({
        "id": g.id,
        "team_id": team_id,
        "title": g.title,
        "domain": g.domain,
        "priority": priority,
        "effort": effort,
        "status": map_status(&g.status),
        "description": opt(&g.description),
        "acceptance_criteria": opt(&g.acceptance_criteria),
        "notes": opt(&g.notes),
        "skills_required": csv_to_json(&g.skills_required),
        "preferred_machine": opt(&g.preferred_machine),
        "depends_on": depends_to_json(&g.depends_on),
        "created_by_user_id": user_id,
        "updated_at": chrono::Utc::now().to_rfc3339(),
        "shipped_at": shipped_at,
        "closed_pr": g.closed_pr,
    })
}

fn emit_failed(repo_root: &std::path::Path, gap_id: &str, err: &str) {
    let dir = repo_root.join(".chump-locks");
    let _ = std::fs::create_dir_all(&dir);
    let line = serde_json::json!({
        "ts": chrono::Utc::now().to_rfc3339(),
        "kind": "shadow_write_failed",
        "gap": gap_id,
        "error": err.chars().take(300).collect::<String>(),
    });
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dir.join("ambient.jsonl"))
    {
        let _ = writeln!(f, "{line}");
    }
}

async fn push(row: serde_json::Value) -> std::result::Result<(), String> {
    let client = chump_team::ChumpTeam::from_env().map_err(|e| e.to_string())?;
    client.upsert_gap_row(row).await.map_err(|e| e.to_string())
}

/// Best-effort: mirror `gap_id` to shared_gaps. Never errors, never panics
/// out, bounded by [`SHADOW_BUDGET_MS`].
fn shadow_sync(store: &GapStore, gap_id: &str) {
    if !enabled() {
        return;
    }
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let g = match store.get(gap_id) {
            Ok(Some(g)) => g,
            Ok(None) => return Err("gap not found locally".to_string()),
            Err(e) => return Err(format!("local read: {e}")),
        };
        let team = std::env::var("CHUMP_TEAM_ID").map_err(|_| "CHUMP_TEAM_ID unset".to_string())?;
        let user = std::env::var("CHUMP_TEAM_USER_ID")
            .unwrap_or_else(|_| "00000000-0000-0000-0000-000000000000".to_string());
        let row = to_shared_row(&g, &team, &user);
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            let r = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|e| e.to_string())
                .and_then(|rt| rt.block_on(push(row)));
            let _ = tx.send(r);
        });
        match rx.recv_timeout(Duration::from_millis(SHADOW_BUDGET_MS)) {
            Ok(r) => r,
            Err(_) => Err(format!("timeout >{SHADOW_BUDGET_MS}ms")),
        }
    }));
    let err = match outcome {
        Ok(Ok(())) => return,
        Ok(Err(e)) => e,
        Err(_) => "panic in shadow write".to_string(),
    };
    emit_failed(store.repo_root(), gap_id, &err);
}

impl GapStore {
    fn repo_root(&self) -> &std::path::Path {
        &self.repo_root
    }

    /// Shadow-wrapped [`GapStore::set_fields_impl`].
    pub fn set_fields(&self, gap_id: &str, fields: GapFieldUpdate) -> Result<()> {
        let r = self.set_fields_impl(gap_id, fields);
        if r.is_ok() {
            shadow_sync(self, gap_id);
        }
        r
    }

    pub fn reserve_with_external(
        &self,
        domain: &str,
        title: &str,
        priority: &str,
        effort: &str,
        extra_used: &[i64],
    ) -> Result<String> {
        let r = self.reserve_with_external_impl(domain, title, priority, effort, extra_used);
        if let Ok(id) = &r {
            shadow_sync(self, id);
        }
        r
    }

    pub fn claim(
        &self,
        gap_id: &str,
        session_id: &str,
        worktree: &str,
        ttl_secs: i64,
    ) -> Result<()> {
        let r = self.claim_impl(gap_id, session_id, worktree, ttl_secs);
        if r.is_ok() {
            shadow_sync(self, gap_id);
        }
        r
    }

    pub fn ship_with_external_repo(
        &self,
        gap_id: &str,
        session_id: &str,
        closed_pr: Option<i64>,
        external_repo: Option<&str>,
    ) -> Result<()> {
        let r = self.ship_with_external_repo_impl(gap_id, session_id, closed_pr, external_repo);
        if r.is_ok() {
            shadow_sync(self, gap_id);
        }
        r
    }

    pub fn close(&self, gap_id: &str, session_id: &str, reason: &str) -> Result<()> {
        let r = self.close_impl(gap_id, session_id, reason);
        if r.is_ok() {
            shadow_sync(self, gap_id);
        }
        r
    }

    pub fn close_not_a_bug(&self, gap_id: &str, session_id: &str, reason: &str) -> Result<()> {
        let r = self.close_not_a_bug_impl(gap_id, session_id, reason);
        if r.is_ok() {
            shadow_sync(self, gap_id);
        }
        r
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serial_test::serial;

    fn store() -> (tempfile::TempDir, GapStore) {
        let d = tempfile::tempdir().unwrap();
        let s = GapStore::open(d.path()).unwrap();
        (d, s)
    }

    #[test]
    fn status_mapping() {
        assert_eq!(map_status("done"), "shipped");
        assert_eq!(map_status("open"), "open");
        assert_eq!(map_status("closed_not_a_bug"), "superseded");
    }

    #[test]
    #[serial]
    fn disabled_leaves_no_residue() {
        std::env::remove_var("CHUMP_STORE_SHADOW");
        let (d, s) = store();
        s.reserve("INFRA", "t", "P2", "s").unwrap();
        assert!(!d.path().join(".chump-locks/ambient.jsonl").exists());
    }

    #[test]
    #[serial]
    fn unreachable_store_does_not_block_canonical_and_emits_failure() {
        struct EnvGuard {
            vars: Vec<(&'static str, Option<String>)>,
        }
        impl Drop for EnvGuard {
            fn drop(&mut self) {
                for (key, orig) in self.vars.drain(..) {
                    match orig {
                        Some(val) => std::env::set_var(key, val),
                        None => std::env::remove_var(key),
                    }
                }
            }
        }
        let _guard = EnvGuard {
            vars: vec![
                (
                    "CHUMP_STORE_SHADOW",
                    std::env::var("CHUMP_STORE_SHADOW").ok(),
                ),
                ("CHUMP_TEAM_URL", std::env::var("CHUMP_TEAM_URL").ok()),
                (
                    "CHUMP_TEAM_API_KEY",
                    std::env::var("CHUMP_TEAM_API_KEY").ok(),
                ),
                ("CHUMP_TEAM_ID", std::env::var("CHUMP_TEAM_ID").ok()),
            ],
        };
        std::env::set_var("CHUMP_STORE_SHADOW", "1");
        std::env::set_var("CHUMP_TEAM_URL", "http://127.0.0.1:1");
        std::env::set_var("CHUMP_TEAM_API_KEY", "k");
        std::env::set_var("CHUMP_TEAM_ID", "00000000-0000-0000-0000-000000000001");
        let (d, s) = store();
        let t = std::time::Instant::now();
        let id = s.reserve("INFRA", "fault inject", "P2", "s").unwrap();
        assert!(t.elapsed() < Duration::from_millis(SHADOW_BUDGET_MS + 1500));
        assert!(
            s.get(&id).unwrap().is_some(),
            "canonical write must persist"
        );
        let log = std::fs::read_to_string(d.path().join(".chump-locks/ambient.jsonl")).unwrap();
        assert!(log.contains("shadow_write_failed"));
    }
}
