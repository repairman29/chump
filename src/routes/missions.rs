//! PRODUCT-378: Dream -> Mission Architect -> 1-Click Autonomous Factory API.
//!
//! Wires Chump's existing substrate bricks into a cohesive user-facing product loop:
//!   1. `chump_coord::mission::{Mission, Objective, ObjectiveState, PersistentMission, FileBackedMissionStore}`
//!   2. `crate::standard_missions::{check_l1_missions, l1_missions}` (0->1 L1 Foundation checks)
//!   3. `crate::provider_cascade::build_provider()` (canonical shared LLM service)
//!   4. `crate::gap_store::GapStore` + isolated git worktree execution + anti-cosmetic test gate.

use axonerai::provider::Message;
use axum::extract::Path as AxumPath;
use axum::http::{HeaderMap, StatusCode};
use axum::Json;
use chump_coord::mission::{
    FallbackMode, FileBackedMissionStore, Mission, MissionStore, Objective, ObjectiveState,
    PersistentMission,
};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use super::shared::check_auth;
use crate::repo_path;
use crate::standard_missions::{check_l1_missions, l1_missions, MissionCheckResult};

type ApiErr = (StatusCode, Json<serde_json::Value>);

fn api_err(status: StatusCode, msg: impl Into<String>) -> ApiErr {
    (status, Json(serde_json::json!({ "error": msg.into() })))
}

fn check_csrf_header(headers: &HeaderMap) -> bool {
    let enabled = std::env::var("CHUMP_CSRF_ENABLED")
        .map(|v| v != "0")
        .unwrap_or(true);
    if !enabled {
        return true;
    }
    headers.get("x-csrf-token").is_some()
}

fn now_iso() -> String {
    chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

fn missions_root_dir() -> PathBuf {
    chump_pal::user_home().join(".chump").join("missions")
}

fn meta_path_for(root: &Path, id: &str) -> PathBuf {
    root.join("meta").join(format!("{id}.json"))
}

fn blueprint_path_for(root: &Path, id: &str) -> PathBuf {
    root.join("blueprints").join(format!("{id}.html"))
}

fn save_blueprint_html(root: &Path, id: &str, html: &str) -> anyhow::Result<()> {
    let dir = root.join("blueprints");
    fs::create_dir_all(&dir)?;
    fs::write(blueprint_path_for(root, id), html.as_bytes())?;
    Ok(())
}

#[derive(Clone, Debug, Default)]
struct LiveStepState {
    activity: String,
    step_activities: HashMap<u32, String>,
    log_lines: Vec<String>,
}

fn running_missions() -> &'static Mutex<HashSet<String>> {
    static SET: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
    SET.get_or_init(|| Mutex::new(HashSet::new()))
}

fn paused_missions() -> &'static Mutex<HashSet<String>> {
    static SET: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
    SET.get_or_init(|| Mutex::new(HashSet::new()))
}

fn live_states() -> &'static Mutex<HashMap<String, LiveStepState>> {
    static MAP: OnceLock<Mutex<HashMap<String, LiveStepState>>> = OnceLock::new();
    MAP.get_or_init(|| Mutex::new(HashMap::new()))
}

fn set_live_activity(mission_id: &str, activity: impl Into<String>) {
    if let Ok(mut guard) = live_states().lock() {
        let entry = guard.entry(mission_id.to_string()).or_default();
        entry.activity = activity.into();
    }
}

fn set_step_live_activity(mission_id: &str, step_seq: u32, activity: impl Into<String>) {
    let msg = activity.into();
    if let Ok(mut guard) = live_states().lock() {
        let entry = guard.entry(mission_id.to_string()).or_default();
        entry.step_activities.insert(step_seq, msg.clone());
        entry.activity = msg;
    }
}

fn push_live_log(mission_id: &str, line: impl Into<String>) {
    let text = line.into();
    if text.trim().is_empty() {
        return;
    }
    if let Ok(mut guard) = live_states().lock() {
        let entry = guard.entry(mission_id.to_string()).or_default();
        entry.log_lines.push(text);
        if entry.log_lines.len() > 24 {
            let drain = entry.log_lines.len() - 24;
            entry.log_lines.drain(0..drain);
        }
    }
}

fn clear_live_state(mission_id: &str) {
    if let Ok(mut guard) = live_states().lock() {
        guard.remove(mission_id);
    }
}

// ── Metadata & API Schemas ───────────────────────────────────────────────────

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MissionStepMeta {
    pub id: String,
    pub sequence: u32,
    pub enabled: bool,
    pub title: String,
    pub layer: String,
    pub effort: String,
    pub description: String,
    pub done_criterion: String,
    #[serde(default)]
    pub phase_role: String,
    #[serde(default)]
    pub specialist_role: String,
    #[serde(default)]
    pub parallel_group: u32,
    #[serde(default)]
    pub decision_question: Option<String>,
    #[serde(default)]
    pub decision_options: Vec<String>,
    #[serde(default)]
    pub decision_answer: Option<String>,
    #[serde(default)]
    pub gap_id: Option<String>,
    #[serde(default)]
    pub commit_sha: Option<String>,
    #[serde(default)]
    pub pr_url: Option<String>,
    #[serde(default)]
    pub diff_stat: Option<String>,
    #[serde(default)]
    pub harness_used: Option<String>,
    #[serde(default)]
    pub repair_attempts: u32,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub started_at: Option<String>,
    #[serde(default)]
    pub completed_at: Option<String>,
    #[serde(default)]
    pub log_tail: Vec<String>,
}

fn default_one_u32() -> u32 {
    1
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MissionTurn {
    pub role: String,
    pub text: String,
    #[serde(default)]
    pub ts: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct MissionMeta {
    pub id: String,
    pub title: String,
    pub vision: String,
    pub summary: String,
    pub repo_mode: String,
    pub repo_path: String,
    pub repo_name: String,
    #[serde(default)]
    pub remote_owner_repo: Option<String>,
    pub runner: String,
    pub status: String,
    pub created_at: String,
    pub updated_at: String,
    pub l1_passed: usize,
    pub l1_total: usize,
    #[serde(default = "default_one_u32")]
    pub wave_number: u32,
    #[serde(default = "default_one_u32")]
    pub max_waves: u32,
    #[serde(default)]
    pub artifact_kind: String,
    #[serde(default)]
    pub has_blueprint: bool,
    #[serde(default)]
    pub prototype_generating: bool,
    #[serde(default)]
    pub blueprint_updated_at: Option<String>,
    #[serde(default)]
    pub contract_notes: Vec<String>,
    #[serde(default)]
    pub thread: Vec<MissionTurn>,
    #[serde(default)]
    pub shipped_remote_url: Option<String>,
    #[serde(default)]
    pub pushed_at: Option<String>,
    #[serde(default)]
    pub active_step_id: Option<String>,
    #[serde(default)]
    pub steps: Vec<MissionStepMeta>,
}

#[derive(Clone, Debug, Serialize)]
pub struct DiscoveredRepo {
    pub name: String,
    pub path: String,
    pub remote_owner_repo: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct ArchitectRequest {
    #[serde(default)]
    pub vision: String,
    #[serde(default = "default_repo_mode")]
    pub repo_mode: String,
    #[serde(default)]
    pub repo_path: Option<String>,
    #[serde(default)]
    pub new_repo_name: Option<String>,
    #[serde(default = "default_runner")]
    pub runner: String,
    #[serde(default)]
    pub max_waves: Option<u32>,
}

fn default_repo_mode() -> String {
    "existing".to_string()
}

fn default_runner() -> String {
    "auto".to_string()
}

#[derive(Debug, Default, Deserialize)]
pub struct LaunchMissionRequest {
    #[serde(default)]
    pub max_waves: Option<u32>,
}

#[derive(Debug, Deserialize)]
pub struct ShipMissionRequest {
    #[serde(default = "default_ship_mode")]
    pub mode: String,
    #[serde(default)]
    pub repo_name: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct PublishProjectRequest {
    pub path: String,
    #[serde(default = "default_ship_mode")]
    pub mode: String,
    #[serde(default)]
    pub mission_id: Option<String>,
    #[serde(default)]
    pub repo_name: Option<String>,
}

fn default_ship_mode() -> String {
    "pr".to_string()
}

#[derive(Debug, Deserialize)]
pub struct PatchMissionRequest {
    pub title: Option<String>,
    pub runner: Option<String>,
    pub max_waves: Option<u32>,
    pub steps: Option<Vec<PatchStepItem>>,
    pub step_toggles: Option<Vec<PatchStepItem>>,
    pub add_step: Option<NewStepInput>,
}

#[derive(Debug, Deserialize)]
pub struct PatchStepItem {
    pub id: String,
    pub enabled: Option<bool>,
    pub title: Option<String>,
    pub description: Option<String>,
    pub done_criterion: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct NewStepInput {
    pub title: String,
    #[serde(default)]
    pub layer: Option<String>,
    #[serde(default)]
    pub effort: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub done_criterion: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct ControlMissionRequest {
    pub action: String,
    #[serde(default)]
    pub step_id: Option<String>,
    #[serde(default)]
    pub decision_answer: Option<String>,
}

// ── Persistence Helpers ──────────────────────────────────────────────────────

fn save_mission_pair(
    root: &Path,
    pm: &PersistentMission,
    meta: &MissionMeta,
) -> anyhow::Result<()> {
    let store = FileBackedMissionStore::new(root);
    store.save(pm)?;
    let meta_dir = root.join("meta");
    fs::create_dir_all(&meta_dir)?;
    let bytes = serde_json::to_vec_pretty(meta)?;
    fs::write(meta_path_for(root, &meta.id), bytes)?;
    Ok(())
}

fn load_mission_pair(root: &Path, id: &str) -> anyhow::Result<(PersistentMission, MissionMeta)> {
    let store = FileBackedMissionStore::new(root);
    let pm = store.load(id)?;
    let bytes = fs::read(meta_path_for(root, id))?;
    let meta: MissionMeta = serde_json::from_slice(&bytes)?;
    Ok((pm, meta))
}

fn validate_mission_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

pub fn validate_new_repo_slug(name: &str) -> Result<String, String> {
    let trimmed = name.trim();
    if trimmed.is_empty() || trimmed.len() > 64 {
        return Err("Repository name must be 1–64 characters".to_string());
    }
    let first_ok = trimmed
        .chars()
        .next()
        .is_some_and(|c| c.is_ascii_alphanumeric());
    let all_ok = trimmed
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
    if !first_ok || !all_ok {
        return Err(
            "Repository name must start with a letter/number and contain only [A-Za-z0-9_-]"
                .to_string(),
        );
    }
    Ok(trimmed.to_string())
}

pub fn specialist_role_for_phase(phase_role: &str, sequence: u32) -> &'static str {
    match phase_role {
        "steel_thread" => "Lead Architect",
        "qa_security" => "QA & Security Auditor",
        "design_critic" => "Principal Design Director",
        "brick" => "Staff Full-Stack Engineer",
        _ if sequence == 1 => "Lead Architect",
        _ => "Staff Full-Stack Engineer",
    }
}

pub fn compute_duration_secs(started_at: Option<&str>, completed_at: Option<&str>) -> Option<u64> {
    let s = started_at?.trim();
    let c = completed_at?.trim();
    if s.is_empty() || c.is_empty() {
        return None;
    }
    let start_dt = chrono::DateTime::parse_from_rfc3339(s).ok()?;
    let end_dt = chrono::DateTime::parse_from_rfc3339(c).ok()?;
    let secs = (end_dt - start_dt).num_seconds();
    if secs < 0 {
        None
    } else {
        Some(secs as u64)
    }
}

fn format_mission_view(pm: &PersistentMission, meta: &MissionMeta) -> serde_json::Value {
    let enabled_steps: Vec<&MissionStepMeta> = meta.steps.iter().filter(|s| s.enabled).collect();
    let total_enabled = enabled_steps.len();
    let mut completed_count = 0usize;
    let mut in_progress_count = 0usize;
    let mut failed_count = 0usize;
    let mut total_repairs = 0u32;
    let mut qa_audited = false;
    let mut design_reviewed = false;
    let mut harnesses_used: Vec<String> = Vec::new();
    let mut completed_highlights: Vec<String> = Vec::new();
    let mut commits_count = 0usize;
    let mut total_step_secs = 0u64;
    let mut timed_steps = 0u64;
    let mut parallel_steps_count = 0usize;
    let mut earliest_start: Option<chrono::DateTime<chrono::FixedOffset>> = None;
    let mut latest_end: Option<chrono::DateTime<chrono::FixedOffset>> = None;

    let is_live_running = running_missions()
        .lock()
        .ok()
        .is_some_and(|g| g.contains(&meta.id));
    let live_snap = live_states()
        .lock()
        .ok()
        .and_then(|g| g.get(&meta.id).cloned());

    struct RoleBucket {
        id: &'static str,
        label: &'static str,
        active: usize,
        done: usize,
        failed: usize,
        queued: usize,
        harness: Option<String>,
    }
    let mut roster = [
        RoleBucket {
            id: "steel_thread",
            label: "Lead Architect",
            active: 0,
            done: 0,
            failed: 0,
            queued: 0,
            harness: None,
        },
        RoleBucket {
            id: "brick",
            label: "Full-Stack Engineers",
            active: 0,
            done: 0,
            failed: 0,
            queued: 0,
            harness: None,
        },
        RoleBucket {
            id: "qa_security",
            label: "QA & Security",
            active: 0,
            done: 0,
            failed: 0,
            queued: 0,
            harness: None,
        },
        RoleBucket {
            id: "design_critic",
            label: "Design Director",
            active: 0,
            done: 0,
            failed: 0,
            queued: 0,
            harness: None,
        },
    ];

    let steps_json: Vec<serde_json::Value> = meta
        .steps
        .iter()
        .map(|s| {
            let state = pm.current_state(&s.id).unwrap_or(ObjectiveState::Pending);
            let state_str = match state {
                ObjectiveState::Pending => "pending",
                ObjectiveState::InProgress => "in_progress",
                ObjectiveState::Completed => "completed",
                ObjectiveState::Failed => "failed",
                ObjectiveState::Skipped => "skipped",
            };
            let phase_role = if s.phase_role.trim().is_empty() {
                if s.sequence == 1 {
                    "steel_thread"
                } else {
                    "brick"
                }
            } else {
                s.phase_role.as_str()
            };
            let specialist_role = if s.specialist_role.trim().is_empty() {
                specialist_role_for_phase(phase_role, s.sequence)
            } else {
                s.specialist_role.as_str()
            };

            let step_duration_secs =
                compute_duration_secs(s.started_at.as_deref(), s.completed_at.as_deref());

            if s.enabled {
                if s.parallel_group > 0 && phase_role == "brick" {
                    parallel_steps_count += 1;
                }
                if let Some(d) = step_duration_secs {
                    total_step_secs = total_step_secs.saturating_add(d);
                    timed_steps += 1;
                }
                if let Some(st_dt) = s
                    .started_at
                    .as_deref()
                    .and_then(|v| chrono::DateTime::parse_from_rfc3339(v).ok())
                {
                    if earliest_start.is_none_or(|cur| st_dt < cur) {
                        earliest_start = Some(st_dt);
                    }
                }
                if let Some(en_dt) = s
                    .completed_at
                    .as_deref()
                    .and_then(|v| chrono::DateTime::parse_from_rfc3339(v).ok())
                {
                    if latest_end.is_none_or(|cur| en_dt > cur) {
                        latest_end = Some(en_dt);
                    }
                }
                total_repairs = total_repairs.saturating_add(s.repair_attempts);
                if let Some(ref h) = s.harness_used {
                    if !h.trim().is_empty() && !harnesses_used.contains(h) {
                        harnesses_used.push(h.clone());
                    }
                }
                let bucket_idx = match phase_role {
                    "steel_thread" => 0,
                    "qa_security" => 2,
                    "design_critic" => 3,
                    _ => 1,
                };
                if let Some(ref h) = s.harness_used {
                    if !h.trim().is_empty() {
                        roster[bucket_idx].harness = Some(h.clone());
                    }
                }
                match state {
                    ObjectiveState::Completed => {
                        completed_count += 1;
                        roster[bucket_idx].done += 1;
                        if s.commit_sha.as_deref().is_some_and(|c| !c.is_empty()) {
                            commits_count += 1;
                        }
                        if phase_role == "qa_security" {
                            qa_audited = true;
                        }
                        if phase_role == "design_critic" {
                            design_reviewed = true;
                        }
                        if completed_highlights.len() < 6 {
                            completed_highlights.push(s.title.clone());
                        }
                    }
                    ObjectiveState::InProgress => {
                        in_progress_count += 1;
                        roster[bucket_idx].active += 1;
                    }
                    ObjectiveState::Failed => {
                        failed_count += 1;
                        roster[bucket_idx].failed += 1;
                    }
                    ObjectiveState::Pending => {
                        roster[bucket_idx].queued += 1;
                    }
                    ObjectiveState::Skipped => {}
                }
            }
            let logs = if meta.active_step_id.as_deref() == Some(s.id.as_str())
                || state == ObjectiveState::InProgress
            {
                if let Some(ref ls) = live_snap {
                    if !ls.log_lines.is_empty() {
                        ls.log_lines.clone()
                    } else {
                        s.log_tail.clone()
                    }
                } else {
                    s.log_tail.clone()
                }
            } else {
                s.log_tail.clone()
            };

            let step_live_activity = if state == ObjectiveState::InProgress {
                live_snap
                    .as_ref()
                    .and_then(|ls| ls.step_activities.get(&s.sequence).cloned())
            } else {
                None
            };

            serde_json::json!({
                "id": s.id,
                "sequence": s.sequence,
                "enabled": s.enabled,
                "state": state_str,
                "title": s.title,
                "layer": s.layer,
                "effort": s.effort,
                "phase_role": phase_role,
                "specialist_role": specialist_role,
                "parallel_group": s.parallel_group,
                "description": s.description,
                "done_criterion": s.done_criterion,
                "decision_question": s.decision_question,
                "decision_options": s.decision_options,
                "decision_answer": s.decision_answer,
                "gap_id": s.gap_id,
                "commit_sha": s.commit_sha,
                "pr_url": s.pr_url,
                "diff_stat": s.diff_stat,
                "harness_used": s.harness_used,
                "repair_attempts": s.repair_attempts,
                "error": s.error,
                "started_at": s.started_at,
                "completed_at": s.completed_at,
                "duration_secs": step_duration_secs,
                "live_activity": step_live_activity,
                "log_tail": logs,
            })
        })
        .collect();

    let team_roster_json: Vec<serde_json::Value> = roster
        .iter()
        .filter(|b| b.active + b.done + b.failed + b.queued > 0)
        .map(|b| {
            let status = if b.active > 0 {
                "working"
            } else if b.failed > 0 {
                "failed"
            } else if b.queued == 0 && b.done > 0 {
                "done"
            } else {
                "queued"
            };
            serde_json::json!({
                "id": b.id,
                "label": b.label,
                "status": status,
                "active": b.active,
                "done": b.done,
                "failed": b.failed,
                "queued": b.queued,
                "harness": b.harness,
            })
        })
        .collect();

    let progress_pct = (completed_count * 100)
        .checked_div(total_enabled)
        .unwrap_or(0)
        .min(100);

    let effective_status = if meta.status == "running" && !is_live_running {
        if total_enabled > 0 && completed_count == total_enabled {
            "completed"
        } else if failed_count > 0 {
            "failed"
        } else {
            "paused"
        }
    } else {
        meta.status.as_str()
    };

    let pending_decision = meta.steps.iter().find(|s| {
        s.enabled
            && s.decision_question
                .as_ref()
                .is_some_and(|q| !q.trim().is_empty())
            && s.decision_answer.as_deref().unwrap_or("").trim().is_empty()
    });

    let blueprint_url = if meta.has_blueprint {
        let rev = meta
            .blueprint_updated_at
            .as_deref()
            .unwrap_or(&meta.updated_at);
        Some(format!("/api/missions/blueprint/{}?v={rev}", meta.id))
    } else {
        None
    };

    let pending_decision_json = pending_decision.map(|s| {
        serde_json::json!({
            "step_id": s.id,
            "step_title": s.title,
            "question": s.decision_question,
            "options": s.decision_options,
        })
    });
    let wall_duration_secs = match (earliest_start, latest_end) {
        (Some(st), Some(en)) if en >= st => Some((en - st).num_seconds() as u64),
        _ if total_step_secs > 0 => Some(total_step_secs),
        _ => None,
    };
    let avg_step_secs = total_step_secs.checked_div(timed_steps);

    let ship_brief_json = serde_json::json!({
        "completed_steps": completed_count,
        "total_steps": total_enabled,
        "commits_count": commits_count,
        "self_healed_count": total_repairs,
        "qa_audited": qa_audited,
        "design_reviewed": design_reviewed,
        "harnesses_used": harnesses_used,
        "highlights": completed_highlights,
        "total_duration_secs": wall_duration_secs,
        "avg_step_secs": avg_step_secs,
        "parallel_steps_count": parallel_steps_count,
        "ready_to_publish": total_enabled > 0 && completed_count == total_enabled && failed_count == 0,
    });
    let artifact_kind_str = if meta.artifact_kind.is_empty() {
        "ui_wireframe"
    } else {
        meta.artifact_kind.as_str()
    };

    serde_json::json!({
        "id": meta.id,
        "title": meta.title,
        "vision": meta.vision,
        "summary": meta.summary,
        "repo_mode": meta.repo_mode,
        "repo_path": meta.repo_path,
        "repo_name": meta.repo_name,
        "remote_owner_repo": meta.remote_owner_repo,
        "runner": meta.runner,
        "status": effective_status,
        "is_running": is_live_running,
        "created_at": meta.created_at,
        "updated_at": meta.updated_at,
        "l1_passed": meta.l1_passed,
        "l1_total": meta.l1_total,
        "wave_number": meta.wave_number.max(1),
        "max_waves": meta.max_waves.max(1),
        "artifact_kind": artifact_kind_str,
        "has_blueprint": meta.has_blueprint,
        "prototype_generating": meta.prototype_generating,
        "blueprint_url": blueprint_url,
        "contract_notes": meta.contract_notes,
        "thread": meta.thread,
        "shipped_remote_url": meta.shipped_remote_url,
        "pushed_at": meta.pushed_at,
        "completed_steps": completed_count,
        "in_progress_steps": in_progress_count,
        "failed_steps": failed_count,
        "total_steps": total_enabled,
        "progress_pct": progress_pct,
        "active_step_id": meta.active_step_id,
        "live_activity": live_snap.map(|l| l.activity),
        "pending_decision": pending_decision_json,
        "team_roster": team_roster_json,
        "ship_brief": ship_brief_json,
        "steps": steps_json,
    })
}

// ── Local Projects Auto-Discovery ────────────────────────────────────────────

fn parse_github_owner_repo(repo_dir: &Path) -> Option<String> {
    let git_dir = repo_dir.join(".git");
    let config_path = if git_dir.is_dir() {
        git_dir.join("config")
    } else {
        return None;
    };
    let text = fs::read_to_string(config_path).ok()?;
    for line in text.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("url =") {
            let url = rest.trim();
            if let Some(idx) = url.find("github.com") {
                let after = &url[idx + "github.com".len()..];
                let clean = after
                    .trim_start_matches([':', '/'])
                    .trim_end_matches('/')
                    .trim_end_matches(".git");
                let parts: Vec<&str> = clean.split('/').filter(|p| !p.is_empty()).collect();
                if parts.len() == 2 {
                    return Some(format!("{}/{}", parts[0], parts[1]));
                }
            }
        }
    }
    None
}

fn discover_local_repos() -> Vec<DiscoveredRepo> {
    let mut by_path: HashMap<String, DiscoveredRepo> = HashMap::new();

    for (name, p) in repo_path::repo_profiles_list() {
        let pb = PathBuf::from(&p);
        if pb.join(".git").exists() {
            by_path.insert(
                p.clone(),
                DiscoveredRepo {
                    name,
                    remote_owner_repo: parse_github_owner_repo(&pb),
                    path: p,
                },
            );
        }
    }

    let current = repo_path::repo_root();
    if current.join(".git").exists() {
        let p_str = current.display().to_string();
        let name = current
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("workspace")
            .to_string();
        by_path.entry(p_str.clone()).or_insert(DiscoveredRepo {
            name,
            remote_owner_repo: parse_github_owner_repo(&current),
            path: p_str,
        });
    }

    let projects_dir = chump_pal::user_home().join("Projects");
    if let Ok(entries) = fs::read_dir(&projects_dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            // Require `.git` to be a real directory (excluding secondary git worktree checkouts
            // whose `.git` is a pointer file, e.g. `almanac-mining-work` / `almanac-gc-rebuild`).
            if !path.is_dir() || !path.join(".git").is_dir() {
                continue;
            }
            let Some(raw_name) = path.file_name().and_then(|s| s.to_str()) else {
                continue;
            };
            if raw_name.starts_with('.') || raw_name.trim().is_empty() {
                continue;
            }
            let p_str = path.display().to_string();
            by_path.entry(p_str.clone()).or_insert(DiscoveredRepo {
                name: raw_name.trim().to_string(),
                remote_owner_repo: parse_github_owner_repo(&path),
                path: p_str,
            });
        }
    }

    let mut out: Vec<DiscoveredRepo> = by_path.into_values().collect();
    out.sort_by_key(|a| a.name.to_lowercase());
    out.truncate(150);
    out
}

// ── Repo Evidence Scanner + Architect LLM Synthesis ──────────────────────────

struct RepoScanSnapshot {
    l1_passed: usize,
    l1_total: usize,
    unmet_l1: Vec<(String, String, String)>,
    evidence_digest: String,
}

fn scan_existing_repo(repo_dir: &Path) -> RepoScanSnapshot {
    let missions = l1_missions();
    let results = check_l1_missions(repo_dir, missions);
    let mut l1_passed = 0usize;
    let mut unmet_l1 = Vec::new();
    for (m, r) in missions.iter().zip(results) {
        match r {
            MissionCheckResult::Met => l1_passed += 1,
            MissionCheckResult::Unmet { why, .. } => {
                unmet_l1.push((m.title.to_string(), why, m.done_criterion.to_string()));
            }
        }
    }

    let mut sections: Vec<String> = Vec::new();
    if let Ok(entries) = fs::read_dir(repo_dir) {
        let mut names: Vec<String> = entries
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok())
            .filter(|n| !n.starts_with('.'))
            .collect();
        names.sort();
        names.truncate(35);
        sections.push(format!("Top-level files/dirs: {}", names.join(", ")));
    }

    for readme in ["README.md", "readme.md", "README.txt", "docs/MISSION.md"] {
        let p = repo_dir.join(readme);
        if let Ok(txt) = fs::read_to_string(&p) {
            let clipped: String = txt.chars().take(3200).collect();
            sections.push(format!("--- {readme} (excerpt) ---\n{clipped}"));
            break;
        }
    }

    for manifest in [
        "Cargo.toml",
        "package.json",
        "pyproject.toml",
        "go.mod",
        "Makefile",
    ] {
        let p = repo_dir.join(manifest);
        if let Ok(txt) = fs::read_to_string(&p) {
            let clipped: String = txt.chars().take(1600).collect();
            sections.push(format!("--- {manifest} (excerpt) ---\n{clipped}"));
            break;
        }
    }

    if let Ok(out) = std::process::Command::new("git")
        .args(["log", "-n", "8", "--oneline"])
        .current_dir(repo_dir)
        .output()
    {
        if out.status.success() {
            let log = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if !log.is_empty() {
                sections.push(format!("--- Recent git commits ---\n{log}"));
            }
        }
    }

    RepoScanSnapshot {
        l1_passed,
        l1_total: missions.len(),
        unmet_l1,
        evidence_digest: sections.join("\n\n"),
    }
}

#[derive(Debug, Deserialize)]
struct LlmPlanPayload {
    #[serde(default)]
    mission_title: String,
    #[serde(default)]
    summary: String,
    #[serde(default)]
    artifact_kind: String,
    #[serde(default)]
    contract_notes: Vec<String>,
    #[serde(default)]
    steps: Vec<LlmStepItem>,
}

#[derive(Debug, Deserialize)]
struct LlmStepItem {
    #[serde(default)]
    title: String,
    #[serde(default)]
    layer: String,
    #[serde(default)]
    effort: String,
    #[serde(default)]
    phase_role: String,
    #[serde(default)]
    parallel_group: u32,
    #[serde(default)]
    description: String,
    #[serde(default)]
    done_criterion: String,
    #[serde(default)]
    decision_question: Option<String>,
    #[serde(default)]
    decision_options: Vec<String>,
}

struct SynthesizedPlan {
    title: String,
    summary: String,
    artifact_kind: String,
    contract_notes: Vec<String>,
    steps: Vec<MissionStepMeta>,
}

pub fn extract_json_object(raw: &str) -> Option<&str> {
    let trimmed = raw.trim();
    let start = trimmed.find('{')?;
    let end = trimmed.rfind('}')?;
    if end <= start {
        return None;
    }
    Some(&trimmed[start..=end])
}

pub fn extract_html_document(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let lower = trimmed.to_ascii_lowercase();
    let start = lower
        .find("<!doctype html")
        .or_else(|| lower.find("<html"))?;
    let end_tag = "</html>";
    if let Some(end) = lower.rfind(end_tag) {
        if end > start {
            let doc = trimmed[start..end + end_tag.len()].trim().to_string();
            if doc.len() >= 80 {
                return Some(doc);
            }
        }
    }
    let slice = trimmed[start..].trim().trim_end_matches("```").trim();
    if slice.len() > 400 && slice.to_ascii_lowercase().contains("<body") {
        return Some(format!("{slice}\n</body>\n</html>"));
    }
    None
}

pub fn condense_vision_for_blueprint(vision: &str) -> String {
    let trimmed = vision.trim();
    if trimmed.is_empty() {
        return "Inspect the repository and design the highest-leverage next product improvement."
            .to_string();
    }
    let total_chars = trimmed.chars().count();
    if total_chars <= 3800 {
        return trimmed.to_string();
    }
    let head: String = trimmed.chars().take(2600).collect();
    let tail_src: String = trimmed.chars().skip(2600).collect();
    let mut highlights = Vec::new();
    let mut extra_chars = 0usize;
    for line in tail_src.lines() {
        let l = line.trim();
        if l.is_empty() {
            continue;
        }
        let is_heading_or_bullet = l.starts_with('#')
            || l.starts_with('•')
            || l.starts_with("- ")
            || l.starts_with("* ")
            || (l.len() < 95
                && l.chars().next().is_some_and(|c| c.is_ascii_digit())
                && (l.contains(". ") || l.contains(") ")));
        if is_heading_or_bullet {
            let clipped: String = l.chars().take(160).collect();
            extra_chars += clipped.len() + 1;
            highlights.push(clipped);
            if extra_chars >= 1400 {
                break;
            }
        }
    }
    if highlights.is_empty() {
        head
    } else {
        format!(
            "{head}\n\n[Additional Specification Highlights]\n{}",
            highlights.join("\n")
        )
    }
}

fn escape_html(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(ch),
        }
    }
    out
}

pub fn infer_artifact_kind(repo_mode: &str, vision: &str, repo_has_ui: bool) -> &'static str {
    let v = vision.to_ascii_lowercase();
    let ui_words = [
        "web",
        "ui",
        "app",
        "dashboard",
        "page",
        "frontend",
        "interface",
        "view",
        "screen",
        "chart",
        "tracker",
        "timer",
        "budget",
        "form",
        "button",
        "browser",
        "studio",
        "chat",
    ];
    let sys_words = [
        "cli",
        "crate",
        "library",
        "sdk",
        "daemon",
        "compiler",
        "parser",
        "driver",
        "kernel",
        "protocol",
        "pipeline",
        "benchmark",
    ];
    let mentions_ui = ui_words.iter().any(|w| v.contains(w));
    let mentions_sys = sys_words.iter().any(|w| v.contains(w));

    if mentions_sys && !mentions_ui {
        return "system_spec";
    }
    if mentions_ui {
        return "ui_wireframe";
    }
    if repo_mode == "new" {
        return "ui_wireframe";
    }
    if repo_has_ui {
        "ui_wireframe"
    } else {
        "system_spec"
    }
}

fn normalize_artifact_kind(raw: &str, fallback: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        "system_spec" | "spec" | "cli" | "backend" => "system_spec".to_string(),
        "ui_wireframe" | "ui" | "wireframe" | "web" => "ui_wireframe".to_string(),
        _ => fallback.to_string(),
    }
}

fn normalize_layer(raw: &str) -> String {
    let up = raw.trim().to_uppercase();
    if up.starts_with("L1") {
        "L1".to_string()
    } else if up.starts_with("L3") {
        "L3".to_string()
    } else {
        "L2".to_string()
    }
}

fn normalize_effort(raw: &str) -> String {
    match raw.trim().to_lowercase().as_str() {
        "xs" | "s" | "small" => "s".to_string(),
        "l" | "xl" | "large" => "l".to_string(),
        _ => "m".to_string(),
    }
}

pub fn ensure_qa_security_audit_step(steps: &mut Vec<MissionStepMeta>, repo_name: &str) {
    if steps.is_empty() {
        return;
    }

    let max_brick_group = steps
        .iter()
        .filter(|s| s.phase_role != "design_critic" && s.phase_role != "qa_security")
        .map(|s| s.parallel_group)
        .max()
        .unwrap_or(1);
    let qa_group = (max_brick_group + 1).max(2);

    let existing_idx = steps.iter().position(|s| {
        if s.phase_role == "qa_security" {
            return true;
        }
        let tl = s.title.to_ascii_lowercase();
        s.sequence > 1
            && (tl.contains("qa & security")
                || tl.contains("security audit")
                || tl.contains("e2e & security"))
    });

    if let Some(idx) = existing_idx {
        steps[idx].phase_role = "qa_security".to_string();
        steps[idx].specialist_role = "QA & Security Auditor".to_string();
        steps[idx].layer = "L2".to_string();
        steps[idx].parallel_group = qa_group;
        if !steps[idx].done_criterion.contains(".chump-qa-report.json") {
            steps[idx].done_criterion = format!(
                "{} Writes .chump-qa-report.json with all QA and security checks passing.",
                steps[idx].done_criterion.trim_end_matches('.')
            );
        }
        let qa_step = steps.remove(idx);
        let insert_at = steps
            .iter()
            .position(|s| s.phase_role == "design_critic")
            .unwrap_or(steps.len());
        steps.insert(insert_at, qa_step);
    } else {
        let insert_at = steps
            .iter()
            .position(|s| s.phase_role == "design_critic")
            .unwrap_or(steps.len());
        let seq = (insert_at + 1) as u32;
        steps.insert(
            insert_at,
            MissionStepMeta {
                id: format!("step-{seq:02}"),
                sequence: seq,
                enabled: true,
                title: format!("QA, Edge-Case & Security Audit for {repo_name}"),
                layer: "L2".to_string(),
                effort: "s".to_string(),
                phase_role: "qa_security".to_string(),
                specialist_role: "QA & Security Auditor".to_string(),
                parallel_group: qa_group,
                description: "Act as Principal QA & Security Auditor: inspect every route, \
                    handler, state mutation, and input boundary for edge-case bugs, unhandled \
                    errors, XSS/injection/path-traversal flaws, or hardcoded secrets; add missing \
                    negative-case/integration tests, fix any real defects in place, write \
                    .chump-qa-report.json at repo root, and confirm the full build and test suite \
                    pass cleanly."
                    .to_string(),
                done_criterion: "Full build and test suite pass including negative/edge-case \
                    tests, zero hardcoded secrets or security issues remain, and \
                    .chump-qa-report.json receipt is written."
                    .to_string(),
                decision_question: None,
                decision_options: Vec::new(),
                decision_answer: None,
                gap_id: None,
                commit_sha: None,
                pr_url: None,
                diff_stat: None,
                harness_used: None,
                repair_attempts: 0,
                error: None,
                started_at: None,
                completed_at: None,
                log_tail: Vec::new(),
            },
        );
    }

    for (i, st) in steps.iter_mut().enumerate() {
        let seq = (i + 1) as u32;
        st.sequence = seq;
        st.id = format!("step-{seq:02}");
    }
}

pub fn ensure_l3_design_critic_step(
    steps: &mut Vec<MissionStepMeta>,
    repo_name: &str,
    artifact_kind: &str,
) {
    if artifact_kind == "system_spec" || steps.is_empty() {
        return;
    }

    let max_brick_group = steps
        .iter()
        .filter(|s| s.phase_role != "design_critic")
        .map(|s| s.parallel_group)
        .max()
        .unwrap_or(1);
    let critic_group = (max_brick_group + 1).max(2);

    let existing_idx = steps.iter().position(|s| {
        if s.phase_role == "design_critic" {
            return true;
        }
        let tl = s.title.to_ascii_lowercase();
        s.sequence > 1
            && (tl.contains("design critic")
                || tl.contains("ui/ux polish")
                || tl.contains("visual polish")
                || tl.contains("l3 design"))
    });

    if let Some(idx) = existing_idx {
        steps[idx].phase_role = "design_critic".to_string();
        steps[idx].specialist_role = "Principal Design Director".to_string();
        steps[idx].layer = "L3".to_string();
        steps[idx].parallel_group = critic_group;
        if !steps[idx]
            .done_criterion
            .contains(".chump-design-review.json")
        {
            steps[idx].done_criterion = format!(
                "{} Writes .chump-design-review.json with all 6 L3 design criteria passing.",
                steps[idx].done_criterion.trim_end_matches('.')
            ) + ".";
        }
        // Keep the critic step at the very end of the wave sequence.
        if idx + 1 < steps.len() {
            let critic = steps.remove(idx);
            steps.push(critic);
        }
        for (i, st) in steps.iter_mut().enumerate() {
            let seq = (i + 1) as u32;
            st.sequence = seq;
            st.id = format!("step-{seq:02}");
        }
        return;
    }

    let seq = (steps.len() + 1) as u32;
    steps.push(MissionStepMeta {
        id: format!("step-{seq:02}"),
        sequence: seq,
        enabled: true,
        title: format!("L3 Design Critic & Flagship UI/UX Polish for {repo_name}"),
        layer: "L3".to_string(),
        effort: "s".to_string(),
        phase_role: "design_critic".to_string(),
        specialist_role: "Principal Design Director".to_string(),
        parallel_group: critic_group,
        description: "Audit the integrated UI against the 6-point ChumpOS L3 Design Checklist \
            (populated first-paint composition, cohesive :root CSS token palette & WCAG AA contrast, \
            clamp() display typography + tabular numerics, tactile 160ms micro-interactions & \
            focus/empty/toast states, responsive desktop + <=640px mobile layout with zero horizontal \
            overflow, and semantic HTML/ARIA accessibility), elevate any sparse or basic surfaces \
            in-place, write .chump-design-review.json, and verify all tests stay green."
            .to_string(),
        done_criterion: "All 6 L3 Design Checklist criteria pass with upgraded CSS/DOM craft, \
            .chump-design-review.json receipt written, and full test suite green."
            .to_string(),
        decision_question: None,
        decision_options: Vec::new(),
        decision_answer: None,
        gap_id: None,
        commit_sha: None,
        pr_url: None,
        diff_stat: None,
        harness_used: None,
        repair_attempts: 0,
        error: None,
        started_at: None,
        completed_at: None,
        log_tail: Vec::new(),
    });
}

fn build_fallback_plan(
    repo_name: &str,
    vision: &str,
    repo_mode: &str,
    scan: Option<&RepoScanSnapshot>,
    default_artifact_kind: &str,
) -> SynthesizedPlan {
    let title = if vision.trim().is_empty() {
        format!("{repo_name}: 0→1 Foundation & Fulfillment Arc")
    } else {
        let line = vision.lines().next().unwrap_or(vision).trim();
        let short: String = line.chars().take(68).collect();
        format!("{repo_name}: {short}")
    };

    let core_goal = if vision.trim().is_empty() {
        format!("Audit documented features in {repo_name} and implement missing core behavior")
    } else {
        vision.trim().to_string()
    };

    let mut steps: Vec<MissionStepMeta> = Vec::new();
    let mut seq = 1u32;

    // Step 1 is ALWAYS the vertical Steel Thread (1 thin end-to-end real path + test).
    let (st_title, st_desc, st_done) = if default_artifact_kind == "ui_wireframe" {
        (
            format!("Ship end-to-end interactive steel thread for {repo_name}"),
            format!(
                "Deliver one complete, working vertical slice (clean web UI + real state/handler + smoke test) for: {core_goal}"
            ),
            "Interactive UI renders cleanly and passes an automated end-to-end smoke check."
                .to_string(),
        )
    } else {
        (
            format!("Ship end-to-end executable steel thread for {repo_name}"),
            format!(
                "Deliver one complete, runnable vertical slice (CLI/API entrypoint -> core logic -> passing integration test) for: {core_goal}"
            ),
            "Clean build and end-to-end integration test pass from a fresh checkout.".to_string(),
        )
    };

    steps.push(MissionStepMeta {
        id: format!("step-{seq:02}"),
        sequence: seq,
        enabled: true,
        title: st_title,
        layer: "L1".to_string(),
        effort: "m".to_string(),
        phase_role: "steel_thread".to_string(),
        specialist_role: "Lead Architect".to_string(),
        parallel_group: 0,
        description: st_desc,
        done_criterion: st_done,
        decision_question: None,
        decision_options: Vec::new(),
        decision_answer: None,
        gap_id: None,
        commit_sha: None,
        pr_url: None,
        diff_stat: None,
        harness_used: None,
        repair_attempts: 0,
        error: None,
        started_at: None,
        completed_at: None,
        log_tail: Vec::new(),
    });
    seq += 1;

    if repo_mode != "new" {
        if let Some(s) = scan {
            for (t, why, done) in s.unmet_l1.iter().take(2) {
                steps.push(MissionStepMeta {
                    id: format!("step-{seq:02}"),
                    sequence: seq,
                    enabled: true,
                    title: t.clone(),
                    layer: "L1".to_string(),
                    effort: "s".to_string(),
                    phase_role: "brick".to_string(),
                    specialist_role: "Staff Full-Stack Engineer".to_string(),
                    parallel_group: 1,
                    description: format!("Resolve L1 foundation gap: {why}"),
                    done_criterion: done.clone(),
                    decision_question: None,
                    decision_options: Vec::new(),
                    decision_answer: None,
                    gap_id: None,
                    commit_sha: None,
                    pr_url: None,
                    diff_stat: None,
                    harness_used: None,
                    repair_attempts: 0,
                    error: None,
                    started_at: None,
                    completed_at: None,
                    log_tail: Vec::new(),
                });
                seq += 1;
            }
        }
    }

    let followups = [
        (
            "L2",
            "m",
            1u32,
            format!("Build domain persistence and validation bricks in {repo_name}"),
            format!("Implement durable state, input validation, and unit tests for: {core_goal}"),
            "Unit tests cover core domain types, persistence roundtrip, and invalid input handling."
                .to_string(),
        ),
        (
            "L2",
            "m",
            1u32,
            format!("Add secondary workflows, filtering, and error resilience in {repo_name}"),
            "Implement filtering/search, structured error recovery, and regression tests."
                .to_string(),
            "All existing and new regression tests pass with zero warnings.".to_string(),
        ),
        (
            "L3",
            "s",
            2u32,
            format!("Polish UX/CLI ergonomics and verify {repo_name} quickstart"),
            "Refine empty/loading states or CLI help output and verify README quickstart against tests."
                .to_string(),
            "Documented commands and user flows match the tested implementation.".to_string(),
        ),
    ];

    for (layer, effort, pgroup, fb_title, desc, done) in followups {
        if steps.len() >= 6 {
            break;
        }
        steps.push(MissionStepMeta {
            id: format!("step-{seq:02}"),
            sequence: seq,
            enabled: true,
            title: fb_title,
            layer: layer.to_string(),
            effort: effort.to_string(),
            phase_role: "brick".to_string(),
            specialist_role: "Staff Full-Stack Engineer".to_string(),
            parallel_group: pgroup,
            description: desc,
            done_criterion: done,
            decision_question: None,
            decision_options: Vec::new(),
            decision_answer: None,
            gap_id: None,
            commit_sha: None,
            pr_url: None,
            diff_stat: None,
            harness_used: None,
            repair_attempts: 0,
            error: None,
            started_at: None,
            completed_at: None,
            log_tail: Vec::new(),
        });
        seq += 1;
    }

    ensure_qa_security_audit_step(&mut steps, repo_name);
    ensure_l3_design_critic_step(&mut steps, repo_name, default_artifact_kind);

    let summary = match scan {
        Some(s) => format!(
            "Designed a steel-thread + {}-brick plan for {repo_name} ({}/{} foundation checks passing).",
            steps.len().saturating_sub(1),
            s.l1_passed,
            s.l1_total,
        ),
        None => format!(
            "Designed a steel-thread + {}-brick plan to align fast and ship {repo_name} with real tests.",
            steps.len().saturating_sub(1),
        ),
    };

    let contract_notes = vec![
        format!("Primary goal: {core_goal}"),
        "Step 1 ships a real end-to-end vertical steel thread (zero mock strawmen).".to_string(),
        "Follow-up bricks land in isolated git worktrees behind automated verification gates."
            .to_string(),
    ];

    SynthesizedPlan {
        title,
        summary,
        artifact_kind: default_artifact_kind.to_string(),
        contract_notes,
        steps,
    }
}

pub fn build_fallback_blueprint_html(
    title: &str,
    summary: &str,
    artifact_kind: &str,
    contract_notes: &[String],
    steps: &[MissionStepMeta],
) -> String {
    let esc_title = escape_html(title);
    let esc_summary = escape_html(summary);
    let notes_html: String = if contract_notes.is_empty() {
        "<li>End-to-end verified behavior with zero hardcoded stubs.</li>".to_string()
    } else {
        contract_notes
            .iter()
            .map(|n| format!("<li>{}</li>", escape_html(n)))
            .collect::<Vec<_>>()
            .join("")
    };
    let steps_html: String = steps
        .iter()
        .map(|s| {
            let badge = if s.sequence == 1 || s.phase_role == "steel_thread" {
                "<span class=\"tag steel\">Steel Thread</span>"
            } else if s.phase_role == "design_critic" {
                "<span class=\"tag brick\">L3 Design Critic</span>"
            } else if s.parallel_group > 0 {
                "<span class=\"tag brick\">Parallel Brick</span>"
            } else {
                "<span class=\"tag brick\">Brick</span>"
            };
            format!(
                "<div class=\"row\"><div class=\"row-top\"><strong>{}. {}</strong>{badge}</div><div class=\"muted\">✓ {}</div></div>",
                s.sequence,
                escape_html(&s.title),
                escape_html(&s.done_criterion)
            )
        })
        .collect::<Vec<_>>()
        .join("");

    if artifact_kind == "system_spec" {
        format!(
            r#"<!DOCTYPE html>
<html lang="en" data-chump-fallback="1">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>{esc_title} — System Blueprint</title>"#,
        ) + &format!(
            r#"
<style>
  :root {{ --bg:#f5f4f0; --surface:#ffffff; --elev:#eceae3; --fg:#161816; --muted:#595d57; --accent:#22402f; --border:#e2dfd7; }}
  * {{ box-sizing:border-box; margin:0; padding:0; }}
  body {{ font-family:-apple-system,BlinkMacSystemFont,"Inter",sans-serif; background:var(--bg); color:var(--fg); padding:32px; line-height:1.5; }}
  .wrap {{ max-width:760px; margin:0 auto; display:flex; flex-direction:column; gap:20px; }}
  .kicker {{ font-size:11px; font-weight:600; text-transform:uppercase; letter-spacing:0.07em; color:var(--accent); }}
  h1 {{ font-size:24px; letter-spacing:-0.02em; margin-top:4px; }}
  .lead {{ color:var(--muted); font-size:14px; margin-top:6px; }}
  .card {{ background:var(--surface); border:1px solid var(--border); border-radius:10px; padding:18px 20px; display:flex; flex-direction:column; gap:12px; }}
  .card h2 {{ font-size:13px; text-transform:uppercase; letter-spacing:0.05em; color:var(--muted); }}
  ul {{ padding-left:18px; display:flex; flex-direction:column; gap:6px; font-size:13.5px; }}
  .row {{ padding:10px 12px; border:1px solid var(--border); border-radius:8px; background:var(--bg); display:flex; flex-direction:column; gap:4px; }}
  .row-top {{ display:flex; align-items:center; justify-content:space-between; gap:8px; font-size:13.5px; }}
  .muted {{ font-size:12px; color:var(--muted); }}
  .tag {{ font-size:11px; font-weight:600; padding:2px 8px; border-radius:999px; background:var(--elev); color:var(--fg); white-space:nowrap; }}
  .tag.steel {{ background:var(--accent); color:#fff; }}
</style>
</head>
<body>
  <div class="wrap">
    <header>
      <div class="kicker">Architecture &amp; Verification Blueprint</div>
      <h1>{esc_title}</h1>
      <p class="lead">{esc_summary}</p>
    </header>
    <section class="card">
      <h2>Engineering Contracts</h2>
      <ul>{notes_html}</ul>
    </section>
    <section class="card">
      <h2>Execution Spine (Steel Thread → Bricks)</h2>
      {steps_html}
    </section>
  </div>
</body>
</html>"#
        )
    } else {
        let _ = steps_html;
        format!(
            r#"<!DOCTYPE html>
<html lang="en" data-chump-fallback="1">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>{esc_title}</title>
<style>
  :root {{ --bg:#f6f5f1; --surface:#ffffff; --elev:#eeece5; --fg:#151715; --muted:#5c615a; --accent:#1f3d2b; --border:#e3e0d7; }}
  * {{ box-sizing:border-box; margin:0; padding:0; }}
  body {{ font-family:-apple-system,BlinkMacSystemFont,"Inter",system-ui,sans-serif; background:var(--bg); color:var(--fg); min-height:100vh; display:flex; align-items:center; justify-content:center; padding:32px; }}
  .shell {{ max-width:640px; width:100%; background:var(--surface); border:1px solid var(--border); border-radius:16px; padding:28px 30px; box-shadow:0 12px 32px rgba(20,20,18,0.05); display:flex; flex-direction:column; gap:14px; }}
  .eyebrow {{ font-size:11px; font-weight:600; text-transform:uppercase; letter-spacing:0.08em; color:var(--accent); }}
  h1 {{ font-size:24px; letter-spacing:-0.025em; line-height:1.2; }}
  p {{ font-size:14px; line-height:1.55; color:var(--muted); }}
  ul {{ padding-left:18px; display:flex; flex-direction:column; gap:6px; font-size:13.5px; color:var(--fg); margin-top:4px; }}
</style>
</head>
<body>
  <div class="shell">
    <div class="eyebrow">Product Specification Ready</div>
    <h1>{esc_title}</h1>
    <p>{esc_summary}</p>
    <ul>{notes_html}</ul>
  </div>
</body>
</html>"#
        )
    }
}

pub fn is_flagship_prototype_html(html: &str, artifact_kind: &str) -> bool {
    let lower = html.to_ascii_lowercase();
    if lower.contains("data-chump-fallback")
        || lower.contains("sample item 1")
        || lower.contains("planned ui &amp; backend contract")
        || lower.contains("planned ui & backend contract")
    {
        return false;
    }
    if artifact_kind == "system_spec" {
        return html.len() >= 1_800 && lower.contains("<style") && lower.contains("--");
    }
    html.len() >= 3_800
        && lower.contains("<style")
        && html.contains("--")
        && lower.contains("<svg")
        && lower.contains("<script")
}

async fn try_frontier_design_claude(system: &str, user_msg: &str) -> Option<String> {
    use tokio::process::Command as TokioCommand;

    if std::env::var("CHUMP_LOCAL_ONLY").ok().as_deref() == Some("1") {
        return None;
    }
    let claude_bin = find_executable(&["claude"])?;
    let mut cmd = TokioCommand::new(claude_bin);
    cmd.args([
        "-p",
        "--safe-mode",
        "--tools",
        "",
        "--no-session-persistence",
        "--model",
        "sonnet",
        "--system-prompt",
        system,
        user_msg,
    ])
    .env("PATH", expanded_path_env())
    .stdin(std::process::Stdio::null())
    .stdout(std::process::Stdio::piped())
    .stderr(std::process::Stdio::null())
    .kill_on_drop(true);
    if let Some(tok) = load_claude_oauth_token_if_needed() {
        cmd.env("CLAUDE_CODE_OAUTH_TOKEN", tok);
    }

    let out = tokio::time::timeout(Duration::from_secs(140), cmd.output())
        .await
        .ok()?
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let txt = String::from_utf8_lossy(&out.stdout);
    extract_html_document(&txt)
}

#[allow(clippy::too_many_arguments)]
async fn generate_llm_blueprint_html(
    repo_name: &str,
    repo_mode: &str,
    vision: &str,
    artifact_kind: &str,
    scan: Option<&RepoScanSnapshot>,
    prior_blueprint_html: Option<&str>,
    latest_instruction: Option<&str>,
    plan_context: Option<&str>,
) -> Option<String> {
    let system = if artifact_kind == "system_spec" {
        "You are an elite staff systems architect & developer-experience designer (Stripe Docs / Linear / Raycast caliber). \
Generate a SINGLE self-contained HTML5 document (`<!DOCTYPE html>...</html>`) that renders a crisp, interactive \
**Engineering & Contract Studio** for a CLI, library, backend, or systems repository.\n\
Rules:\n\
1. Output ONLY the HTML5 document — zero markdown prose outside `<!DOCTYPE html>...</html>`.\n\
2. Honor ALL user instructions (theme, flags, endpoints, architecture changes) literally and prominently.\n\
3. Design a refined CSS custom-property palette (`:root` variables, monospace + sans typography, `tabular-nums`, crisp 1px borders) with:\n\
   - Interactive CLI / API Contract Playground (clickable command/request presets showing realistic live input -> structured output)\n\
   - Clean inline `<svg>` or structured architecture topology diagram\n\
   - Key module boundaries & verification invariants.\n\
4. Zero external CDN dependencies; write 240–420 lines of rich, self-contained HTML5 + CSS + vanilla JS."
    } else {
        "You are a Principal Product Designer & Creative Frontend Technologist (Apple Design Award, Linear, Airbnb, Raycast, Stripe caliber). \
Generate a SINGLE self-contained HTML5 document (`<!DOCTYPE html>...</html>`) that renders a **breathtaking, shippable, deeply interactive Product Prototype** \
of the user's application — NEVER a basic wireframe, skeleton, empty canvas, or 2014 admin table!\n\
Mandatory Design & Craft Standards:\n\
1. Output ONLY the complete HTML5 document (`<!DOCTYPE html>...</html>`) — zero markdown explanation outside HTML.\n\
2. **Honor User Instructions First:** If a `CRITICAL LATEST USER INSTRUCTION` is present, apply every visual, layout, theme, or feature change literally and unmistakably.\n\
3. **Domain-Authentic Aesthetic & CSS Token System:** Choose an intentional, high-taste aesthetic tailored to the product's mood via `:root` CSS custom properties \
(e.g., sleek atmospheric obsidian `#0b0d11` + `#131720` elevated cards + luminous emerald/amber/cyan accents for live radar/nightlife/audio/analytics; warm editorial alabaster `#f6f5f1` + `#ffffff` cards + deep forest/terracotta for recipes/notes/reading/wellness; crisp precision studio `#fafafa` + ink `#111315` for productivity/workflows) — plus a working theme or mode toggle when helpful. NEVER use generic Bootstrap blue, garish primary `#ff0000`/`#00ff00` blocks, or unstyled browser inputs!\n\
4. **POPULATED FIRST-PAINT SPATIAL COMPOSITION (CRITICAL — NEVER AN EMPTY VIEWPORT):**\n\
   - On initial load (`1440x900` desktop and responsive mobile), the viewport MUST immediately showcase a **dense, balanced, richly populated product workspace** (top navigation header + live summary metrics/filter bar + a **2-column split or multi-panel bento layout**).\n\
   - **BOTH** the interactive visual centerpiece **AND** the visible list of 5–7 rich item cards + an **already-selected detail / quick-action panel** MUST be visible on first paint! NEVER hide all cards inside a collapsed off-screen drawer on initial load, and NEVER draw an empty box with giant placeholder words like `'Map'` or `'Chart'` — if the domain involves a map/radar/chart/canvas, draw a rich multi-layer `<svg>` (street grid lines, water/park blocks, concentric radar rings, animated pulse halos, labeled neighborhood pins)!\n\
5. **Typography, Spacing & Micro-Craft:** Expressive display scale (`clamp()`, `-0.03em` heading letter-spacing), clear metadata hierarchy, `font-variant-numeric: tabular-nums` on all live numbers/timestamps/decibels/scores, refined `1px` hairline borders, subtle layered elevation, and smooth `160ms` hover/active/focus transitions.\n\
6. **Rich, Realistic Seeded Data (5–7 Believable Items):** Populate 5 to 7 domain-authentic, realistic items (real-sounding venue/item names, neighborhoods/categories, live metrics like dB/wait-time/occupancy bars, verified badges, relative timestamps) so the product feels alive immediately. NEVER write `'Sample item 1'`, `'Venue 1'`, `'Test'`, or `'Lorem ipsum'`.\n\
7. **Complete Tactile Vanilla-JS Workflows:** Wire real working client-side state for category/mode filter pills, instant search/sort, clicking any card/pin to inspect it, AND a primary interactive action (e.g., 1-tap live check-in / item creation / slider / modal) that updates live counters, visuals, and timestamps immediately with a subtle confirmation toast.\n\
8. **Zero Meta/Debug Leakage:** NEVER display words like `'Wireframe'`, `'Prototype'`, `'Planned UI & Backend Contract'`, `'Steel Thread'`, or `'Parallel Brick'` anywhere in the UI — design it as the real launched flagship product (keep code crisp and self-contained at 320–420 lines of HTML5 + CSS + SVG + JS, zero external CDNs)."
    };

    let repo_ctx = scan
        .map(|s| {
            let brief: String = s.evidence_digest.chars().take(1000).collect();
            format!("\nExisting Repo Context:\n{brief}")
        })
        .unwrap_or_default();

    let plan_block = plan_context
        .filter(|s| !s.trim().is_empty())
        .map(|p| format!("\nProduct Architecture & Feature Scope to Embody:\n{p}\n"))
        .unwrap_or_default();

    let latest_block = latest_instruction
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|inst| {
            format!(
                "CRITICAL LATEST USER INSTRUCTION (MUST APPLY VISIBLY TO THE PROTOTYPE NOW):\n{inst}\n\n"
            )
        })
        .unwrap_or_default();

    let prior_bp_block = prior_blueprint_html
        .filter(|h| !h.contains("data-chump-fallback"))
        .map(|h| {
            let excerpt: String = h.chars().take(7500).collect();
            format!("\nCurrent Prototype HTML to Evolve (preserve its high-craft design system while applying the Latest User Instruction):\n{excerpt}\n")
        })
        .unwrap_or_default();

    let condensed_vision = condense_vision_for_blueprint(vision);
    let user_msg = format!(
        "{latest_block}Project: {repo_name} ({repo_mode})\nProduct Vision:\n{condensed_vision}\n{plan_block}{prior_bp_block}{repo_ctx}",
    );

    // Prefer frontier Claude Sonnet single-shot design synthesis (~12-22s, zero tools) when available
    // for Lovable/Linear-caliber spatial composition & typography; fall back seamlessly to ProviderCascade.
    if let Some(frontier_doc) = try_frontier_design_claude(system, &user_msg).await {
        if is_flagship_prototype_html(&frontier_doc, artifact_kind) || latest_instruction.is_some()
        {
            return Some(frontier_doc);
        }
    }

    let provider = crate::provider_cascade::build_provider();
    let messages = vec![Message {
        role: "user".to_string(),
        content: user_msg,
    }];

    // Generous 12,288 token budget so reasoning models have full room for thinking + 350–500 lines of flagship HTML/CSS/SVG/JS.
    let call = tokio::time::timeout(
        Duration::from_secs(55),
        provider.complete(messages, None, Some(12288), Some(system.to_string())),
    )
    .await;

    let first_doc = if let Ok(Ok(resp)) = call {
        resp.text.and_then(|txt| extract_html_document(&txt))
    } else {
        None
    };

    if let Some(doc) = first_doc {
        if is_flagship_prototype_html(&doc, artifact_kind) || latest_instruction.is_some() {
            return Some(doc);
        }
        // Second-pass Design Critic & Elevation: if the initial draft came back thin or lacked
        // custom CSS tokens / inline SVG / rich interactivity, upgrade it automatically!
        let polish_msg = format!(
            "The initial prototype draft below is too basic/minimal and would disappoint users.\n\
             Elevate and rewrite it into a **flagship 2026 interactive product UI** (320–500 lines of self-contained HTML5 + CSS + inline SVG + vanilla JS) \
             with bespoke `:root` CSS tokens, crisp typography (`tabular-nums`), custom `<svg>` icons and visual centerpiece, \
             6 realistic domain-authentic seeded items, working filter pills + search + primary interactive action + toast feedback, \
             and zero wireframe/contract meta-labels.\n\n\
             Product Vision:\n{condensed_vision}\n{plan_block}\n\
             Thin Draft to Replace:\n{}",
            doc.chars().take(4500).collect::<String>()
        );
        let polish_call = tokio::time::timeout(
            Duration::from_secs(55),
            provider.complete(
                vec![Message {
                    role: "user".to_string(),
                    content: polish_msg,
                }],
                None,
                Some(12288),
                Some(system.to_string()),
            ),
        )
        .await;
        if let Ok(Ok(resp2)) = polish_call {
            if let Some(doc2) = resp2.text.and_then(|t| extract_html_document(&t)) {
                return Some(doc2);
            }
        }
        return Some(doc);
    }
    None
}

fn prior_waves_digest(root: &Path, repo_path: &str) -> (u32, Option<String>) {
    let norm = repo_path.trim_end_matches('/');
    let store = FileBackedMissionStore::new(root);
    let Ok(ids) = store.list() else {
        return (1, None);
    };
    let mut matching: Vec<(PersistentMission, MissionMeta)> = ids
        .iter()
        .filter_map(|id| load_mission_pair(root, id).ok())
        .filter(|(_, m)| m.repo_path.trim_end_matches('/') == norm)
        .collect();
    if matching.is_empty() {
        return (1, None);
    }
    matching.sort_by_key(|(_, m)| (m.wave_number, m.created_at.clone()));
    let max_wave = matching
        .iter()
        .enumerate()
        .map(|(i, (_, m))| m.wave_number.max((i + 1) as u32))
        .max()
        .unwrap_or(0);

    let mut lines = Vec::new();
    for (idx, (pm, m)) in matching.iter().enumerate() {
        let w = m.wave_number.max((idx + 1) as u32);
        let done_titles: Vec<String> = m
            .steps
            .iter()
            .filter(|s| pm.current_state(&s.id) == Some(ObjectiveState::Completed))
            .map(|s| format!("  • {}", s.title))
            .collect();
        if !done_titles.is_empty() || m.status == "completed" {
            lines.push(format!(
                "- Wave {w} (\"{}\", {}):\n{}",
                m.title,
                m.status,
                done_titles.join("\n")
            ));
        }
    }
    let digest = if lines.is_empty() {
        None
    } else {
        Some(lines.join("\n"))
    };
    (max_wave + 1, digest)
}

async fn synthesize_mission_plan(
    repo_name: &str,
    repo_mode: &str,
    vision: &str,
    scan: Option<&RepoScanSnapshot>,
    prior_waves: Option<&str>,
    default_artifact_kind: &str,
) -> SynthesizedPlan {
    let system = "You are Chump, an AI software architect that separates fast alignment from real engineering \
bricklaying (never fake strawman code). Design a vertical-slice Steel Thread + Parallel Bricks build plan \
in plain, jargon-free English.\n\n\
Rules:\n\
1. Output STRICT JSON ONLY (no markdown prose outside JSON) matching this exact schema:\n\
{\n\
  \"mission_title\": \"Clean 2-6 word product/feature title (e.g. 'Habit Tracker App' or 'Almanac Query Engine')\",\n\
  \"summary\": \"1-2 warm, plain-English sentences explaining what you will build\",\n\
  \"artifact_kind\": \"ui_wireframe\" | \"system_spec\",\n\
  \"contract_notes\": [\n\
    \"3 to 5 crisp, concrete engineering contracts (exact routes/CLI flags, state persistence, key UI interactions or invariants)\"\n\
  ],\n\
  \"steps\": [\n\
    {\n\
      \"title\": \"Plain-English step title (NO 'L1/L2/INFRA' prefixes, max 85 chars)\",\n\
      \"layer\": \"L1\" | \"L2\" | \"L3\",\n\
      \"effort\": \"s\" | \"m\" | \"l\",\n\
      \"phase_role\": \"steel_thread\" | \"brick\",\n\
      \"parallel_group\": 0,\n\
      \"description\": \"Clear description of the real user-visible behavior and production code to implement\",\n\
      \"done_criterion\": \"Concrete automated test or verification check proving this step works\",\n\
      \"decision_question\": null,\n\
      \"decision_options\": []\n\
    }\n\
  ]\n\
}\n\
2. STEP 1 MUST BE A FLAGSHIP STEEL THREAD (`\"phase_role\": \"steel_thread\"`, `\"parallel_group\": 0`): \
Do NOT waste Step 1 on empty scaffolding OR on an ugly single-item developer toy! Step 1 MUST deliver a 100%-real \
end-to-end vertical slice WITH **flagship out-of-the-box 2026 visual & UX craft** (for `ui_wireframe`: a polished, \
responsive multi-item interface with bespoke CSS custom-property design tokens, custom inline SVG iconography, \
5–6 realistic domain-seeded initial records persisted in the real backend store, working filter/search + primary \
read/write flow + passing integration test; for `system_spec`: a real runnable CLI/API command -> core logic -> passing test).\n\
3. STEPS 2..N ARE REAL BRICKS (`\"phase_role\": \"brick\"`): Produce 3 to 5 bricks total. Assign `\"parallel_group\": 1` \
to 2 independent bricks that touch separate modules/concerns on top of Step 1's spine so Chump can build & verify \
them concurrently in isolated git worktrees, and `\"parallel_group\": 2` (or `0`) for deeper domain features & verification.\n\
4. NEVER DEFER BASELINE UI/UX POLISH TO WAVE 2: Users judge the product in the first 5 seconds. Responsive grids, \
cohesive color/theme craft, typography hierarchy, tactile micro-interactions, and realistic multi-item presentation \
belong in Wave 1 out of the box.\n\
5. Leave `decision_question` as `null` unless a genuine product question truly requires user input.";

    let user_prompt = match (repo_mode, scan) {
        ("existing", Some(s)) => {
            let unmet_summary = if s.unmet_l1.is_empty() {
                "All 5 L1 foundation checks are already passing.".to_string()
            } else {
                s.unmet_l1
                    .iter()
                    .map(|(t, why, _)| format!("- {t}: {why}"))
                    .collect::<Vec<_>>()
                    .join("\n")
            };
            let goal_block = if vision.trim().is_empty() {
                "Founder requested an autonomous 0->1 Revival & Improvement Arc: ship a vertical steel thread \
first, resolve any unmet foundation checks, and lay real tested product bricks."
                    .to_string()
            } else {
                format!("Founder Vision / Goal:\n{}", vision.trim())
            };
            let prior_section = prior_waves
                .map(|pw| {
                    format!(
                        "\n\nPreviously Shipped Waves on This Codebase (ALREADY COMPLETED — DO NOT repeat these; \
                         design the NEXT higher-leverage wave of features, UX improvements, or reliability):\n{pw}"
                    )
                })
                .unwrap_or_default();
            format!(
                "Target Repository: {repo_name} (existing git repo, default artifact kind: {default_artifact_kind})\n\
L1 Foundation Status ({}/{} passing):\n{unmet_summary}\n\n\
{goal_block}{prior_section}\n\n\
Repository Evidence:\n{}",
                s.l1_passed, s.l1_total, s.evidence_digest
            )
        }
        _ => format!(
            "Target Repository: {repo_name} (brand-new greenfield repository, default artifact kind: {default_artifact_kind})\n\n\
Founder Vision / Dream Spec:\n{}",
            vision.trim()
        ),
    };

    let provider = crate::provider_cascade::build_provider();
    let messages = vec![Message {
        role: "user".to_string(),
        content: user_prompt,
    }];

    let call = tokio::time::timeout(
        Duration::from_secs(35),
        provider.complete(messages, None, Some(6144), Some(system.to_string())),
    )
    .await;

    if let Ok(Ok(resp)) = call {
        let raw = resp.text.unwrap_or_default();
        if let Some(json_slice) = extract_json_object(&raw) {
            if let Ok(parsed) = serde_json::from_str::<LlmPlanPayload>(json_slice) {
                let mut valid_steps: Vec<MissionStepMeta> = parsed
                    .steps
                    .into_iter()
                    .filter(|s| !s.title.trim().is_empty())
                    .take(10)
                    .enumerate()
                    .map(|(idx, s)| {
                        let seq = (idx + 1) as u32;
                        let title = s.title.trim().chars().take(160).collect::<String>();
                        let desc = if s.description.trim().is_empty() {
                            title.clone()
                        } else {
                            s.description.trim().to_string()
                        };
                        let done = if s.done_criterion.trim().is_empty() {
                            "Automated tests and build pass with zero regressions.".to_string()
                        } else {
                            s.done_criterion.trim().to_string()
                        };
                        let phase_role = if seq == 1 {
                            "steel_thread".to_string()
                        } else {
                            "brick".to_string()
                        };
                        let specialist_role =
                            specialist_role_for_phase(&phase_role, seq).to_string();
                        let decision_options: Vec<String> = s
                            .decision_options
                            .into_iter()
                            .map(|opt| opt.trim().to_string())
                            .filter(|opt| !opt.is_empty())
                            .take(4)
                            .collect();
                        let parallel_group = if seq == 1 { 0 } else { s.parallel_group.min(5) };
                        MissionStepMeta {
                            id: format!("step-{seq:02}"),
                            sequence: seq,
                            enabled: true,
                            title,
                            layer: normalize_layer(&s.layer),
                            effort: normalize_effort(&s.effort),
                            phase_role,
                            specialist_role,
                            parallel_group,
                            description: desc,
                            done_criterion: done,
                            decision_question: s
                                .decision_question
                                .map(|q| q.trim().to_string())
                                .filter(|q| !q.is_empty()),
                            decision_options,
                            decision_answer: None,
                            gap_id: None,
                            commit_sha: None,
                            pr_url: None,
                            diff_stat: None,
                            harness_used: None,
                            repair_attempts: 0,
                            error: None,
                            started_at: None,
                            completed_at: None,
                            log_tail: Vec::new(),
                        }
                    })
                    .collect();

                if valid_steps.len() >= 2 {
                    let artifact_kind =
                        normalize_artifact_kind(&parsed.artifact_kind, default_artifact_kind);
                    ensure_qa_security_audit_step(&mut valid_steps, repo_name);
                    ensure_l3_design_critic_step(&mut valid_steps, repo_name, &artifact_kind);
                    let final_title = if parsed.mission_title.trim().is_empty() {
                        format!("{repo_name}: Mission Arc")
                    } else {
                        parsed.mission_title.trim().to_string()
                    };
                    let final_summary = if parsed.summary.trim().is_empty() {
                        format!(
                            "Steel-thread + {}-brick delivery plan for {repo_name}.",
                            valid_steps.len().saturating_sub(1)
                        )
                    } else {
                        parsed.summary.trim().to_string()
                    };
                    let contract_notes: Vec<String> = parsed
                        .contract_notes
                        .into_iter()
                        .map(|n| n.trim().to_string())
                        .filter(|n| !n.is_empty())
                        .take(6)
                        .collect();
                    return SynthesizedPlan {
                        title: final_title,
                        summary: final_summary,
                        artifact_kind,
                        contract_notes,
                        steps: valid_steps,
                    };
                }
            }
        }
    }

    build_fallback_plan(repo_name, vision, repo_mode, scan, default_artifact_kind)
}

fn format_plan_context_for_prototype(
    title: &str,
    summary: &str,
    contract_notes: &[String],
    steps: &[MissionStepMeta],
) -> String {
    format!(
        "Title: {title}\nSummary: {summary}\nKey Contracts:\n{}\nPlanned Milestones:\n{}",
        contract_notes
            .iter()
            .map(|c| format!("- {c}"))
            .collect::<Vec<_>>()
            .join("\n"),
        steps
            .iter()
            .map(|s| format!("- {}: {}", s.title, s.description))
            .collect::<Vec<_>>()
            .join("\n")
    )
}

#[allow(clippy::too_many_arguments)]
fn spawn_background_prototype_task(
    mission_id: String,
    repo_name: String,
    repo_mode: String,
    vision: String,
    artifact_kind: String,
    title: String,
    summary: String,
    contract_notes: Vec<String>,
    steps: Vec<MissionStepMeta>,
    scan_opt: Option<RepoScanSnapshot>,
    prior_blueprint_html: Option<String>,
    latest_instruction: Option<String>,
) {
    tokio::spawn(async move {
        let plan_context =
            format_plan_context_for_prototype(&title, &summary, &contract_notes, &steps);
        let llm_html_opt = generate_llm_blueprint_html(
            &repo_name,
            &repo_mode,
            &vision,
            &artifact_kind,
            scan_opt.as_ref(),
            prior_blueprint_html.as_deref(),
            latest_instruction.as_deref(),
            Some(&plan_context),
        )
        .await;

        let html = match llm_html_opt {
            Some(h) => h,
            None => generate_llm_blueprint_html(
                &repo_name,
                &repo_mode,
                &plan_context,
                &artifact_kind,
                scan_opt.as_ref(),
                prior_blueprint_html.as_deref(),
                latest_instruction.as_deref(),
                None,
            )
            .await
            .unwrap_or_else(|| {
                build_fallback_blueprint_html(
                    &title,
                    &summary,
                    &artifact_kind,
                    &contract_notes,
                    &steps,
                )
            }),
        };

        let root = missions_root_dir();
        let has_bp = save_blueprint_html(&root, &mission_id, &html).is_ok();
        if let Ok((pm_cur, mut meta_cur)) = load_mission_pair(&root, &mission_id) {
            meta_cur.prototype_generating = false;
            if has_bp {
                meta_cur.has_blueprint = true;
                meta_cur.blueprint_updated_at =
                    Some(chrono::Utc::now().timestamp_millis().to_string());
            }
            meta_cur.updated_at = now_iso();
            let _ = save_mission_pair(&root, &pm_cur, &meta_cur);
        }
    });
}

#[allow(clippy::too_many_arguments)]
async fn synthesize_plan_and_blueprint(
    repo_name: &str,
    repo_mode: &str,
    vision: &str,
    repo_has_ui: bool,
    scan: Option<&RepoScanSnapshot>,
    prior_waves: Option<&str>,
    prior_blueprint_html: Option<&str>,
    latest_instruction: Option<&str>,
) -> (SynthesizedPlan, String) {
    let default_kind = infer_artifact_kind(repo_mode, vision, repo_has_ui);
    let plan = synthesize_mission_plan(
        repo_name,
        repo_mode,
        vision,
        scan,
        prior_waves,
        default_kind,
    )
    .await;

    let plan_context = format_plan_context_for_prototype(
        &plan.title,
        &plan.summary,
        &plan.contract_notes,
        &plan.steps,
    );

    let llm_html_opt = generate_llm_blueprint_html(
        repo_name,
        repo_mode,
        vision,
        &plan.artifact_kind,
        scan,
        prior_blueprint_html,
        latest_instruction,
        Some(&plan_context),
    )
    .await;

    let html = match llm_html_opt {
        Some(h) => h,
        None => generate_llm_blueprint_html(
            repo_name,
            repo_mode,
            &plan_context,
            &plan.artifact_kind,
            scan,
            prior_blueprint_html,
            latest_instruction,
            None,
        )
        .await
        .unwrap_or_else(|| {
            build_fallback_blueprint_html(
                &plan.title,
                &plan.summary,
                &plan.artifact_kind,
                &plan.contract_notes,
                &plan.steps,
            )
        }),
    };
    (plan, html)
}

fn build_persistent_mission_from_meta(meta: &MissionMeta) -> PersistentMission {
    let objectives: Vec<Objective> = meta
        .steps
        .iter()
        .map(|s| Objective {
            id: s.id.clone(),
            description: s.title.clone(),
            resource_cost: match s.effort.as_str() {
                "s" => 4_000,
                "l" => 24_000,
                _ => 12_000,
            },
            duration_secs: match s.effort.as_str() {
                "s" => 300,
                "l" => 1200,
                _ => 600,
            },
            target: s.decision_question.clone(),
            sequence: s.sequence,
        })
        .collect();

    let mission = Mission {
        id: meta.id.clone(),
        name: meta.title.clone(),
        objectives,
        fallback_behavior: FallbackMode::QueryAuthority,
        timestamp_issued: meta.created_at.clone(),
        ttl_seconds: 86_400,
        version: 1,
    };
    PersistentMission::new(mission)
}

// ── HTTP Handlers ────────────────────────────────────────────────────────────

/// GET /api/missions — list all missions (newest first) + auto-discovered local git repos.
pub async fn handle_missions_list(headers: HeaderMap) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    let root = missions_root_dir();
    let store = FileBackedMissionStore::new(&root);
    let ids = store.list().unwrap_or_default();

    let mut items: Vec<(String, serde_json::Value)> = Vec::new();
    for id in ids {
        if let Ok((pm, meta)) = load_mission_pair(&root, &id) {
            let sort_key = meta.updated_at.clone();
            items.push((sort_key, format_mission_view(&pm, &meta)));
        }
    }
    items.sort_by(|a, b| b.0.cmp(&a.0));
    let missions: Vec<serde_json::Value> = items.into_iter().map(|(_, v)| v).collect();
    let repos = discover_local_repos();
    let available_harnesses = detect_available_harnesses();

    Ok(Json(serde_json::json!({
        "missions": missions,
        "repos": repos,
        "available_harnesses": available_harnesses,
    })))
}

pub fn derive_slug_from_vision(vision: &str, projects_dir: &Path) -> String {
    let stop_words = [
        "build",
        "create",
        "make",
        "design",
        "write",
        "develop",
        "implement",
        "app",
        "application",
        "the",
        "and",
        "with",
        "for",
        "that",
        "from",
        "into",
        "new",
        "simple",
        "clean",
        "modern",
        "minimal",
        "minimalist",
        "comprehensive",
        "blueprint",
        "specification",
        "executive",
        "summary",
        "overview",
        "living",
        "platform",
        "system",
    ];
    let allowed_two_char = [
        "ai", "ui", "ux", "os", "db", "go", "js", "ts", "ml", "3d", "2d", "vr", "ar", "ci", "qa",
    ];
    let is_good_token = |w: &str| -> bool {
        let lower = w.to_ascii_lowercase();
        if stop_words.contains(&lower.as_str()) {
            return false;
        }
        lower.len() >= 3 || allowed_two_char.contains(&lower.as_str())
    };

    let mut words: Vec<String> = Vec::new();

    // 1. Prefer an explicit quoted product name on the opening title line (e.g. `"Vibe & Crowd" Radar`).
    if let Some(first_line) = vision.lines().map(str::trim).find(|l| !l.is_empty()) {
        let header_part = first_line.split(':').next().unwrap_or(first_line);
        let normalized_quotes: String = header_part
            .chars()
            .map(|c| if matches!(c, '“' | '”') { '"' } else { c })
            .collect();
        if let Some(q1) = normalized_quotes.find('"') {
            let after_q1 = &normalized_quotes[q1 + 1..];
            if let Some(q2) = after_q1.find('"') {
                let quoted_and_suffix = &after_q1[..after_q1.len().min(q2 + 24)];
                for raw_w in quoted_and_suffix
                    .split(|c: char| !c.is_ascii_alphanumeric())
                    .filter(|s| !s.is_empty())
                {
                    if is_good_token(raw_w) {
                        words.push(raw_w.to_ascii_lowercase());
                        if words.len() >= 3 {
                            break;
                        }
                    }
                }
            }
        }
    }

    // 2. General fallback: take the first 3 meaningful product words (>=3 chars or valid 2-char tech acronym).
    if words.len() < 2 {
        words.clear();
        for raw_w in vision
            .split(|c: char| !c.is_ascii_alphanumeric())
            .filter(|s| !s.is_empty())
        {
            if is_good_token(raw_w) {
                let lower = raw_w.to_ascii_lowercase();
                if !words.contains(&lower) {
                    words.push(lower);
                }
                if words.len() >= 3 {
                    break;
                }
            }
        }
    }
    let base = if words.is_empty() {
        "new-project".to_string()
    } else {
        let joined = words.join("-");
        joined
            .chars()
            .take(36)
            .collect::<String>()
            .trim_end_matches('-')
            .to_string()
    };
    if !projects_dir.join(&base).exists() {
        return base;
    }
    for n in 2..=99 {
        let candidate = format!("{base}-{n}");
        if !projects_dir.join(&candidate).exists() {
            return candidate;
        }
    }
    format!("{base}-{}", std::process::id())
}

/// POST /api/missions/architect — scan repo (or greenfield spec) & generate a Mission Plan.
pub async fn handle_missions_architect(
    headers: HeaderMap,
    Json(body): Json<ArchitectRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }

    let requested_mode = if body.repo_mode.trim().eq_ignore_ascii_case("new") {
        "new"
    } else {
        "existing"
    };

    // If Studio sends `existing` for an uncreated ~/Projects/<slug> folder (e.g. after canceling
    // a greenfield draft and typing a fresh instruction), seamlessly promote it to `new`!
    let projects_dir = chump_pal::user_home().join("Projects");
    let (repo_mode, repo_path_str, repo_name, remote_owner_repo, scan_opt) =
        if requested_mode == "new" {
            if body.vision.trim().is_empty() {
                return Err(api_err(
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "Describe what you want to build so Chump can plan your project.",
                ));
            }
            let provided_slug = body.new_repo_name.as_deref().unwrap_or("").trim();
            let slug = if provided_slug.is_empty() {
                derive_slug_from_vision(&body.vision, &projects_dir)
            } else {
                validate_new_repo_slug(provided_slug)
                    .map_err(|e| api_err(StatusCode::UNPROCESSABLE_ENTITY, e))?
            };
            let target_dir = projects_dir.join(&slug);
            if target_dir.exists() {
                return Err(api_err(
                    StatusCode::CONFLICT,
                    format!("Project `{slug}` already exists — select it from your projects list."),
                ));
            }
            ("new", target_dir.display().to_string(), slug, None, None)
        } else {
            let raw_path = body
                .repo_path
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(PathBuf::from)
                .unwrap_or_else(repo_path::repo_root);
            if !raw_path.exists() {
                let maybe_slug = raw_path
                    .file_name()
                    .and_then(|s| s.to_str())
                    .and_then(|s| validate_new_repo_slug(s).ok());
                let under_projects = raw_path
                    .parent()
                    .and_then(|p| p.canonicalize().ok())
                    .zip(projects_dir.canonicalize().ok())
                    .is_some_and(|(a, b)| a == b);
                if under_projects {
                    if let Some(slug) = maybe_slug {
                        let target_dir = projects_dir.join(&slug);
                        ("new", target_dir.display().to_string(), slug, None, None)
                    } else {
                        return Err(api_err(
                            StatusCode::BAD_REQUEST,
                            format!("Repository path not found: {}", raw_path.display()),
                        ));
                    }
                } else {
                    return Err(api_err(
                        StatusCode::BAD_REQUEST,
                        format!("Repository path not found: {}", raw_path.display()),
                    ));
                }
            } else {
                let canon = raw_path.canonicalize().map_err(|_| {
                    api_err(
                        StatusCode::BAD_REQUEST,
                        format!("Repository path not found: {}", raw_path.display()),
                    )
                })?;
                if !canon.join(".git").exists() {
                    return Err(api_err(
                        StatusCode::UNPROCESSABLE_ENTITY,
                        format!("{} is not a git repository (.git missing)", canon.display()),
                    ));
                }
                let name = canon
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("repo")
                    .to_string();
                let owner_repo = parse_github_owner_repo(&canon);
                let scan = scan_existing_repo(&canon);
                (
                    "existing",
                    canon.display().to_string(),
                    name,
                    owner_repo,
                    Some(scan),
                )
            }
        };

    let root = missions_root_dir();
    let (wave_number, prior_waves) = if repo_mode == "existing" {
        prior_waves_digest(&root, &repo_path_str)
    } else {
        (1, None)
    };

    let repo_has_ui = if repo_mode == "existing" {
        let p = PathBuf::from(&repo_path_str);
        detect_static_web_root(&p).is_some() || has_npm_dev_script(&p)
    } else {
        true
    };

    let default_kind = infer_artifact_kind(repo_mode, &body.vision, repo_has_ui);
    let plan = synthesize_mission_plan(
        &repo_name,
        repo_mode,
        &body.vision,
        scan_opt.as_ref(),
        prior_waves.as_deref(),
        default_kind,
    )
    .await;

    let short_uuid: String = uuid::Uuid::new_v4()
        .simple()
        .to_string()
        .chars()
        .take(8)
        .collect();
    let mission_id = format!("msn-{short_uuid}");
    let ts = now_iso();

    let (l1_passed, l1_total) = scan_opt
        .as_ref()
        .map(|s| (s.l1_passed, s.l1_total))
        .unwrap_or((0, 5));

    let runner = match body.runner.trim().to_lowercase().as_str() {
        "claude" | "agy" | "cascade" | "ollama" => body.runner.trim().to_lowercase(),
        _ => "auto".to_string(),
    };
    let max_waves = body
        .max_waves
        .unwrap_or(wave_number)
        .clamp(wave_number, wave_number + 9);

    let mut initial_thread: Vec<MissionTurn> = Vec::new();
    if !body.vision.trim().is_empty() {
        initial_thread.push(MissionTurn {
            role: "user".to_string(),
            text: body.vision.trim().to_string(),
            ts: ts.clone(),
        });
    }
    initial_thread.push(MissionTurn {
        role: "assistant".to_string(),
        text: plan.summary.clone(),
        ts: ts.clone(),
    });

    let meta = MissionMeta {
        id: mission_id.clone(),
        title: plan.title.clone(),
        vision: body.vision.trim().to_string(),
        summary: plan.summary.clone(),
        repo_mode: repo_mode.to_string(),
        repo_path: repo_path_str,
        repo_name: repo_name.clone(),
        remote_owner_repo,
        runner,
        status: "draft".to_string(),
        created_at: ts.clone(),
        updated_at: ts,
        l1_passed,
        l1_total,
        wave_number,
        max_waves,
        artifact_kind: plan.artifact_kind.clone(),
        has_blueprint: false,
        prototype_generating: true,
        blueprint_updated_at: None,
        contract_notes: plan.contract_notes.clone(),
        thread: initial_thread,
        shipped_remote_url: None,
        pushed_at: None,
        active_step_id: None,
        steps: plan.steps.clone(),
    };

    let pm = build_persistent_mission_from_meta(&meta);
    save_mission_pair(&root, &pm, &meta).map_err(|e| {
        api_err(
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("Failed to persist mission plan: {e}"),
        )
    })?;

    let latest_inst = if body.vision.trim().is_empty() {
        None
    } else {
        Some(body.vision.trim().to_string())
    };
    spawn_background_prototype_task(
        mission_id.clone(),
        repo_name,
        repo_mode.to_string(),
        body.vision.clone(),
        plan.artifact_kind,
        plan.title,
        plan.summary,
        plan.contract_notes,
        plan.steps,
        scan_opt,
        None,
        latest_inst,
    );

    tracing::info!(
        mission_id = %mission_id,
        steps = meta.steps.len(),
        "PRODUCT-378: architected mission plan"
    );

    Ok(Json(serde_json::json!({
        "ok": true,
        "mission": format_mission_view(&pm, &meta),
    })))
}

/// PATCH /api/missions/{id} — edit steps, toggle steps on/off, or add a step before/during pause.
pub async fn handle_mission_patch(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
    Json(body): Json<PatchMissionRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    if !validate_mission_id(&id) {
        return Err(api_err(StatusCode::BAD_REQUEST, "invalid mission id"));
    }

    let root = missions_root_dir();
    let (mut pm, mut meta) =
        load_mission_pair(&root, &id).map_err(|_| api_err(StatusCode::NOT_FOUND, "not found"))?;

    if let Some(t) = body
        .title
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        meta.title = t.to_string();
        pm.mission.name = t.to_string();
    }
    if let Some(r) = body
        .runner
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        meta.runner = r.to_lowercase();
    }
    if let Some(mw) = body.max_waves {
        meta.max_waves = mw.clamp(meta.wave_number.max(1), meta.wave_number.max(1) + 9);
    }

    let combined_patches = body
        .steps
        .into_iter()
        .flatten()
        .chain(body.step_toggles.into_iter().flatten());
    for p in combined_patches {
        if let Some(step) = meta.steps.iter_mut().find(|s| s.id == p.id) {
            if let Some(en) = p.enabled {
                step.enabled = en;
            }
            if let Some(t) = p.title.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                step.title = t.to_string();
            }
            if let Some(d) = p.description.as_deref().map(str::trim) {
                if !d.is_empty() {
                    step.description = d.to_string();
                }
            }
            if let Some(dc) = p.done_criterion.as_deref().map(str::trim) {
                if !dc.is_empty() {
                    step.done_criterion = dc.to_string();
                }
            }
        }
    }

    if let Some(new_step) = body.add_step {
        let trimmed_title = new_step.title.trim();
        if !trimmed_title.is_empty() {
            let next_seq = meta.steps.iter().map(|s| s.sequence).max().unwrap_or(0) + 1;
            let step_id = format!("step-{next_seq:02}");
            let step_meta = MissionStepMeta {
                id: step_id.clone(),
                sequence: next_seq,
                enabled: true,
                title: trimmed_title.to_string(),
                layer: normalize_layer(new_step.layer.as_deref().unwrap_or("L2")),
                effort: normalize_effort(new_step.effort.as_deref().unwrap_or("m")),
                phase_role: "brick".to_string(),
                specialist_role: "Staff Full-Stack Engineer".to_string(),
                parallel_group: 0,
                description: new_step
                    .description
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .unwrap_or(trimmed_title)
                    .to_string(),
                done_criterion: new_step
                    .done_criterion
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .unwrap_or("Automated tests and build pass with zero regressions.")
                    .to_string(),
                decision_question: None,
                decision_options: Vec::new(),
                decision_answer: None,
                gap_id: None,
                commit_sha: None,
                pr_url: None,
                diff_stat: None,
                harness_used: None,
                repair_attempts: 0,
                error: None,
                started_at: None,
                completed_at: None,
                log_tail: Vec::new(),
            };
            pm.mission.objectives.push(Objective {
                id: step_id,
                description: step_meta.title.clone(),
                resource_cost: 12_000,
                duration_secs: 600,
                target: None,
                sequence: next_seq,
            });
            pm.mission.version += 1;
            meta.steps.push(step_meta);
        }
    }

    meta.updated_at = now_iso();
    save_mission_pair(&root, &pm, &meta).map_err(|e| {
        api_err(
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("Failed to save mission: {e}"),
        )
    })?;

    Ok(Json(serde_json::json!({
        "ok": true,
        "mission": format_mission_view(&pm, &meta),
    })))
}

/// DELETE /api/missions/{id} — remove a draft/paused/completed mission.
pub async fn handle_mission_delete(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    if !validate_mission_id(&id) {
        return Err(api_err(StatusCode::BAD_REQUEST, "invalid mission id"));
    }
    if running_missions()
        .lock()
        .ok()
        .is_some_and(|g| g.contains(&id))
    {
        return Err(api_err(
            StatusCode::CONFLICT,
            "Pause the running mission before deleting it.",
        ));
    }
    let root = missions_root_dir();
    let _ = fs::remove_file(root.join(format!("{id}.json")));
    let _ = fs::remove_file(meta_path_for(&root, &id));
    let _ = fs::remove_file(blueprint_path_for(&root, &id));
    clear_live_state(&id);
    Ok(Json(serde_json::json!({ "ok": true })))
}

/// Initialize a brand-new git repository at `repo_dir` when launching a greenfield dream.
pub fn ensure_greenfield_repo_initialized(
    repo_dir: &Path,
    meta: &MissionMeta,
) -> Result<(), String> {
    if repo_dir.join(".git").exists() {
        return Ok(());
    }
    fs::create_dir_all(repo_dir)
        .map_err(|e| format!("Failed to create {}: {e}", repo_dir.display()))?;

    let init = std::process::Command::new("git")
        .args(["init", "-b", "main"])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| format!("Failed to run git init: {e}"))?;
    if !init.status.success() {
        let fallback = std::process::Command::new("git")
            .arg("init")
            .current_dir(repo_dir)
            .output()
            .map_err(|e| format!("Failed to run git init: {e}"))?;
        if !fallback.status.success() {
            return Err(format!(
                "git init failed: {}",
                String::from_utf8_lossy(&fallback.stderr)
            ));
        }
    }

    let step_lines: String = meta
        .steps
        .iter()
        .filter(|s| s.enabled)
        .map(|s| format!("- **[{}]** {} — _{}_", s.layer, s.title, s.done_criterion))
        .collect::<Vec<_>>()
        .join("\n");

    let readme = format!(
        "# {}\n\n{}\n\n## Vision\n\n{}\n\n## Mission Roadmap\n\n{}\n",
        meta.repo_name, meta.summary, meta.vision, step_lines
    );
    fs::write(repo_dir.join("README.md"), readme)
        .map_err(|e| format!("Failed to write README.md: {e}"))?;
    fs::write(
        repo_dir.join(".gitignore"),
        "/target\n/node_modules\n/.venv\n.DS_Store\n.env\n.vercel\n.chump-locks\n",
    )
    .map_err(|e| format!("Failed to write .gitignore: {e}"))?;

    let noreply = resolve_github_noreply_email();
    configure_privacy_safe_git_identity(repo_dir, &noreply);

    let _ = std::process::Command::new("git")
        .args(["add", "README.md", ".gitignore"])
        .current_dir(repo_dir)
        .output();

    let commit = std::process::Command::new("git")
        .args([
            "-c",
            "user.name=Chump Mission Factory",
            "-c",
            &format!("user.email={noreply}"),
            "commit",
            "-m",
            "chore: initialize repository from Chump Mission Vision",
        ])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| format!("Failed to create initial commit: {e}"))?;
    if !commit.status.success() {
        return Err(format!(
            "Initial commit failed: {}",
            String::from_utf8_lossy(&commit.stderr)
        ));
    }
    Ok(())
}

/// POST /api/missions/{id}/launch — approve plan, scaffold greenfield repo if needed, reserve gaps & run arc.
pub async fn handle_mission_launch(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
    body_opt: Option<Json<LaunchMissionRequest>>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    if !validate_mission_id(&id) {
        return Err(api_err(StatusCode::BAD_REQUEST, "invalid mission id"));
    }

    let root = missions_root_dir();
    let (pm, mut meta) =
        load_mission_pair(&root, &id).map_err(|_| api_err(StatusCode::NOT_FOUND, "not found"))?;

    if let Some(Json(lb)) = body_opt {
        if let Some(mw) = lb.max_waves {
            let base_w = meta.wave_number.max(1);
            meta.max_waves = mw.clamp(base_w, base_w + 9);
        }
    }

    if !meta.steps.iter().any(|s| s.enabled) {
        return Err(api_err(
            StatusCode::UNPROCESSABLE_ENTITY,
            "Enable at least one step before launching the mission.",
        ));
    }

    let repo_dir = PathBuf::from(&meta.repo_path);
    if meta.repo_mode == "new" {
        ensure_greenfield_repo_initialized(&repo_dir, &meta)
            .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e))?;
    } else if !repo_dir.join(".git").exists() {
        return Err(api_err(
            StatusCode::BAD_REQUEST,
            format!("Target repository missing .git: {}", repo_dir.display()),
        ));
    }

    // Reserve verified GapStore entries for traceability across Chump's ledger.
    let runtime_root = repo_path::runtime_base();
    if let Ok(gap_store) = crate::gap_store::GapStore::open(&runtime_root) {
        let session_tag = format!("mission-{id}");
        for step in meta
            .steps
            .iter_mut()
            .filter(|s| s.enabled && s.gap_id.is_none())
        {
            let short_title: String = format!("[{}] {}", meta.repo_name, step.title)
                .chars()
                .take(190)
                .collect();
            if let Ok(gap_id) = gap_store.reserve_verified(
                "PRODUCT",
                &short_title,
                "P2",
                &step.effort,
                &session_tag,
            ) {
                let ac_json =
                    serde_json::to_string(&vec![step.done_criterion.clone()]).unwrap_or_default();
                let ext = if repo_dir != runtime_root {
                    Some(format!("external_repo:{}", meta.repo_path))
                } else {
                    None
                };
                let _ = gap_store.set_fields(
                    &gap_id,
                    crate::gap_store::GapFieldUpdate {
                        description: Some(step.description.clone()),
                        acceptance_criteria: Some(ac_json),
                        skills_required: ext,
                        ..Default::default()
                    },
                );
                step.gap_id = Some(gap_id);
            }
        }
    }

    if let Ok(mut paused) = paused_missions().lock() {
        paused.remove(&id);
    }
    meta.status = "running".to_string();
    meta.updated_at = now_iso();
    save_mission_pair(&root, &pm, &meta).map_err(|e| {
        api_err(
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("Failed to update mission state: {e}"),
        )
    })?;

    spawn_mission_runner_if_idle(id.clone());

    Ok(Json(serde_json::json!({
        "ok": true,
        "mission": format_mission_view(&pm, &meta),
    })))
}

/// POST /api/missions/{id}/control — pause, resume, retry_step, skip_step, resolve_decision.
pub async fn handle_mission_control(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
    Json(body): Json<ControlMissionRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    if !validate_mission_id(&id) {
        return Err(api_err(StatusCode::BAD_REQUEST, "invalid mission id"));
    }

    let root = missions_root_dir();
    let (mut pm, mut meta) =
        load_mission_pair(&root, &id).map_err(|_| api_err(StatusCode::NOT_FOUND, "not found"))?;

    let action = body.action.trim().to_lowercase();
    let ts = now_iso();

    match action.as_str() {
        "pause" => {
            if let Ok(mut p) = paused_missions().lock() {
                p.insert(id.clone());
            }
            meta.status = "paused".to_string();
            set_live_activity(
                &id,
                "Pause requested — finishing current checkpoint cleanly…",
            );
        }
        "resume" => {
            if let Ok(mut p) = paused_missions().lock() {
                p.remove(&id);
            }
            let is_running_now = running_missions()
                .lock()
                .ok()
                .is_some_and(|g| g.contains(&id));
            if !is_running_now {
                reconcile_steps_before_resume(&mut pm, &mut meta, &ts);
            }
            meta.status = "running".to_string();
            meta.updated_at = ts;
            save_mission_pair(&root, &pm, &meta)
                .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
            spawn_mission_runner_if_idle(id.clone());
            return Ok(Json(serde_json::json!({
                "ok": true,
                "mission": format_mission_view(&pm, &meta),
            })));
        }
        "retry_step" => {
            let Some(step_id) = body.step_id.as_deref() else {
                return Err(api_err(StatusCode::BAD_REQUEST, "step_id required"));
            };
            if pm.current_state(step_id) == Some(ObjectiveState::Failed) {
                let _ = pm.checkpoint(step_id, ObjectiveState::Pending, &ts);
            }
            if let Some(s) = meta.steps.iter_mut().find(|s| s.id == step_id) {
                s.error = None;
            }
            if let Ok(mut p) = paused_missions().lock() {
                p.remove(&id);
            }
            meta.status = "running".to_string();
            meta.updated_at = ts;
            save_mission_pair(&root, &pm, &meta)
                .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
            spawn_mission_runner_if_idle(id.clone());
            return Ok(Json(serde_json::json!({
                "ok": true,
                "mission": format_mission_view(&pm, &meta),
            })));
        }
        "skip_step" => {
            let Some(step_id) = body.step_id.as_deref() else {
                return Err(api_err(StatusCode::BAD_REQUEST, "step_id required"));
            };
            let cur = pm.current_state(step_id).unwrap_or(ObjectiveState::Pending);
            if cur.can_transition_to(ObjectiveState::Skipped) {
                let _ = pm.checkpoint(step_id, ObjectiveState::Skipped, &ts);
            } else if cur == ObjectiveState::Failed {
                let _ = pm.checkpoint(step_id, ObjectiveState::Pending, &ts);
                let _ = pm.checkpoint(step_id, ObjectiveState::Skipped, &ts);
            }
        }
        "resolve_decision" => {
            let answer = body.decision_answer.as_deref().map(str::trim).unwrap_or("");
            if answer.is_empty() {
                return Err(api_err(
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "Please enter a decision answer to unblock the mission.",
                ));
            }
            let target_step = if let Some(ref sid) = body.step_id {
                meta.steps.iter_mut().find(|s| &s.id == sid)
            } else {
                meta.steps.iter_mut().find(|s| {
                    s.enabled
                        && s.decision_question.is_some()
                        && s.decision_answer.as_deref().unwrap_or("").is_empty()
                })
            };
            if let Some(s) = target_step {
                s.decision_answer = Some(answer.to_string());
            }
            if let Ok(mut p) = paused_missions().lock() {
                p.remove(&id);
            }
            meta.status = "running".to_string();
            meta.updated_at = ts;
            save_mission_pair(&root, &pm, &meta)
                .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
            spawn_mission_runner_if_idle(id.clone());
            return Ok(Json(serde_json::json!({
                "ok": true,
                "mission": format_mission_view(&pm, &meta),
            })));
        }
        _ => {
            return Err(api_err(
                StatusCode::BAD_REQUEST,
                format!("Unsupported control action: {action}"),
            ))
        }
    }

    meta.updated_at = now_iso();
    save_mission_pair(&root, &pm, &meta)
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    Ok(Json(serde_json::json!({
        "ok": true,
        "mission": format_mission_view(&pm, &meta),
    })))
}

// ── Autonomous Multi-Step Mission Runner ─────────────────────────────────────

fn reconcile_steps_before_resume(pm: &mut PersistentMission, meta: &mut MissionMeta, ts: &str) {
    for step in &mut meta.steps {
        if !step.enabled {
            continue;
        }
        let cur = pm
            .current_state(&step.id)
            .unwrap_or(ObjectiveState::Pending);
        if step.commit_sha.is_some() && cur != ObjectiveState::Completed {
            // A prior run already landed a commit for this step before a server restart or retry.
            match cur {
                ObjectiveState::Pending => {
                    let _ = pm.checkpoint(&step.id, ObjectiveState::InProgress, ts);
                    let _ = pm.checkpoint(&step.id, ObjectiveState::Completed, ts);
                }
                ObjectiveState::InProgress => {
                    let _ = pm.checkpoint(&step.id, ObjectiveState::Completed, ts);
                }
                ObjectiveState::Failed => {
                    let _ = pm.checkpoint(&step.id, ObjectiveState::Pending, ts);
                    let _ = pm.checkpoint(&step.id, ObjectiveState::InProgress, ts);
                    let _ = pm.checkpoint(&step.id, ObjectiveState::Completed, ts);
                }
                _ => {}
            }
            step.error = None;
            continue;
        }
        match cur {
            ObjectiveState::Failed => {
                let _ = pm.checkpoint(&step.id, ObjectiveState::Pending, ts);
                step.error = None;
            }
            ObjectiveState::InProgress => {
                // Orphaned InProgress from an interrupted server process: reset to Pending cleanly.
                let _ = pm.checkpoint(&step.id, ObjectiveState::Failed, ts);
                let _ = pm.checkpoint(&step.id, ObjectiveState::Pending, ts);
                step.error = None;
            }
            _ => {}
        }
    }
}

fn shared_cargo_target_dir(repo_name: &str) -> PathBuf {
    let safe: String = repo_name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '-'
            }
        })
        .collect();
    let slug = if safe.is_empty() { "default" } else { &safe };
    chump_pal::user_home()
        .join(".chump")
        .join("mission-cargo-cache")
        .join(slug)
}

fn ingest_agent_stdout_line(mission_id: &str, step_seq: u32, raw_line: &str) {
    let trimmed = raw_line.trim();
    if trimmed.is_empty() {
        return;
    }
    if !trimmed.starts_with('{') {
        push_live_log(mission_id, raw_line.to_string());
        return;
    }
    let Ok(v) = serde_json::from_str::<serde_json::Value>(trimmed) else {
        push_live_log(mission_id, raw_line.to_string());
        return;
    };
    match v.get("type").and_then(|t| t.as_str()).unwrap_or("") {
        "assistant" => {
            if let Some(items) = v
                .get("message")
                .and_then(|m| m.get("content"))
                .and_then(|c| c.as_array())
            {
                for item in items {
                    let itype = item.get("type").and_then(|t| t.as_str()).unwrap_or("");
                    if itype == "tool_use" {
                        let name = item.get("name").and_then(|n| n.as_str()).unwrap_or("Tool");
                        let inp = item.get("input");
                        let short_path = inp
                            .and_then(|i| {
                                i.get("file_path")
                                    .or_else(|| i.get("path"))
                                    .and_then(|p| p.as_str())
                            })
                            .map(|p| {
                                Path::new(p)
                                    .file_name()
                                    .and_then(|f| f.to_str())
                                    .unwrap_or(p)
                            });
                        let activity = match name {
                            "Read" => format!(
                                "Step {step_seq}: Reading {}…",
                                short_path.unwrap_or("files")
                            ),
                            "Edit" | "MultiEdit" => format!(
                                "Step {step_seq}: Editing {}…",
                                short_path.unwrap_or("code")
                            ),
                            "Write" => format!(
                                "Step {step_seq}: Writing {}…",
                                short_path.unwrap_or("file")
                            ),
                            "Bash" => {
                                let cmd_str = inp
                                    .and_then(|i| i.get("description").or_else(|| i.get("command")))
                                    .and_then(|c| c.as_str())
                                    .unwrap_or("check");
                                let brief: String = cmd_str
                                    .lines()
                                    .next()
                                    .unwrap_or("check")
                                    .chars()
                                    .take(56)
                                    .collect();
                                format!("Step {step_seq}: Running `{brief}`…")
                            }
                            "Grep" | "Glob" => {
                                format!("Step {step_seq}: Searching codebase…")
                            }
                            _ => format!("Step {step_seq}: Working ({name})…"),
                        };
                        set_step_live_activity(mission_id, step_seq, &activity);
                        push_live_log(mission_id, format!("  · {activity}"));
                    } else if itype == "text" {
                        if let Some(txt) = item.get("text").and_then(|t| t.as_str()) {
                            for l in txt.lines().take(12) {
                                push_live_log(mission_id, l.to_string());
                            }
                        }
                    }
                }
            }
        }
        "result" => {
            if let Some(res_txt) = v.get("result").and_then(|r| r.as_str()) {
                for l in res_txt.lines().take(10) {
                    push_live_log(mission_id, l.to_string());
                }
            }
        }
        _ => {}
    }
}

async fn chain_next_autopilot_wave(prev_meta: MissionMeta) -> anyhow::Result<()> {
    let repo_dir = PathBuf::from(&prev_meta.repo_path);
    if !repo_dir.join(".git").exists() {
        return Ok(());
    }
    let root = missions_root_dir();
    let (next_wave, prior_waves) = prior_waves_digest(&root, &prev_meta.repo_path);
    if next_wave > prev_meta.max_waves {
        return Ok(());
    }

    let scan = scan_existing_repo(&repo_dir);
    let repo_has_ui = detect_static_web_root(&repo_dir).is_some() || has_npm_dev_script(&repo_dir);
    let autopilot_vision = format!(
        "Autonomous Wave {next_wave} of {}: inspect the freshly updated codebase, identify the highest-value \
         next user-facing feature, UX improvement, or test-coverage hardening NOT covered in prior waves, \
         and ship it cleanly end-to-end.",
        prev_meta.max_waves
    );
    let (plan, blueprint_html) = synthesize_plan_and_blueprint(
        &prev_meta.repo_name,
        "existing",
        &autopilot_vision,
        repo_has_ui,
        Some(&scan),
        prior_waves.as_deref(),
        None,
        None,
    )
    .await;

    let short_uuid: String = uuid::Uuid::new_v4()
        .simple()
        .to_string()
        .chars()
        .take(8)
        .collect();
    let next_id = format!("msn-{short_uuid}");
    let ts = now_iso();
    let has_blueprint = save_blueprint_html(&root, &next_id, &blueprint_html).is_ok();

    let next_meta = MissionMeta {
        id: next_id.clone(),
        title: format!("Wave {next_wave}: {}", plan.title),
        vision: autopilot_vision,
        summary: plan.summary,
        repo_mode: "existing".to_string(),
        repo_path: prev_meta.repo_path.clone(),
        repo_name: prev_meta.repo_name.clone(),
        remote_owner_repo: prev_meta.remote_owner_repo.clone(),
        runner: prev_meta.runner.clone(),
        status: "running".to_string(),
        created_at: ts.clone(),
        updated_at: ts.clone(),
        l1_passed: scan.l1_passed,
        l1_total: scan.l1_total,
        wave_number: next_wave,
        max_waves: prev_meta.max_waves,
        artifact_kind: plan.artifact_kind,
        has_blueprint,
        prototype_generating: false,
        blueprint_updated_at: if has_blueprint { Some(ts) } else { None },
        contract_notes: plan.contract_notes,
        thread: Vec::new(),
        shipped_remote_url: None,
        pushed_at: None,
        active_step_id: None,
        steps: plan.steps,
    };

    let next_pm = build_persistent_mission_from_meta(&next_meta);
    save_mission_pair(&root, &next_pm, &next_meta)?;
    tracing::info!(
        mission_id = %next_id,
        wave = next_wave,
        max_waves = prev_meta.max_waves,
        "PRODUCT-378: autopilot chained next wave automatically"
    );
    spawn_mission_runner_if_idle(next_id);
    Ok(())
}

fn spawn_mission_runner_if_idle(mission_id: String) {
    let acquired = match running_missions().lock() {
        Ok(mut set) => set.insert(mission_id.clone()),
        Err(_) => false,
    };
    if !acquired {
        return;
    }

    tokio::spawn(async move {
        tracing::info!(mission_id = %mission_id, "PRODUCT-378: autonomous mission runner started");
        if let Err(e) = run_mission_arc(&mission_id).await {
            tracing::warn!(mission_id = %mission_id, error = %e, "PRODUCT-378: mission runner stopped");
        }
        if let Ok(mut set) = running_missions().lock() {
            set.remove(&mission_id);
        }
    });
}

fn is_mission_paused(mission_id: &str) -> bool {
    paused_missions()
        .lock()
        .ok()
        .is_some_and(|s| s.contains(mission_id))
}

fn max_parallel_bricks() -> usize {
    std::env::var("CHUMP_STUDIO_MAX_PARALLEL_BRICKS")
        .ok()
        .and_then(|v| v.trim().parse::<usize>().ok())
        .map(|n| n.clamp(1, 4))
        .unwrap_or(2)
}

fn step_needs_decision(step: &MissionStepMeta) -> bool {
    step.decision_question
        .as_ref()
        .is_some_and(|q| !q.trim().is_empty())
        && step
            .decision_answer
            .as_deref()
            .unwrap_or("")
            .trim()
            .is_empty()
}

async fn run_mission_arc(mission_id: &str) -> anyhow::Result<()> {
    let root = missions_root_dir();

    // If the user clicked Start Building while the frontier interactive prototype is still
    // rendering in the background, wait up to 95s so Step 1 inherits its visual design system!
    for _ in 0..95 {
        let Ok((_, cur_meta)) = load_mission_pair(&root, mission_id) else {
            break;
        };
        if !cur_meta.prototype_generating || is_mission_paused(mission_id) {
            break;
        }
        set_live_activity(
            mission_id,
            "Finalizing interactive prototype design before laying Step 1…",
        );
        tokio::time::sleep(Duration::from_secs(1)).await;
    }

    loop {
        if is_mission_paused(mission_id) {
            let (pm, mut meta) = load_mission_pair(&root, mission_id)?;
            meta.status = "paused".to_string();
            meta.active_step_id = None;
            meta.updated_at = now_iso();
            save_mission_pair(&root, &pm, &meta)?;
            clear_live_state(mission_id);
            return Ok(());
        }

        let (mut pm, mut meta) = load_mission_pair(&root, mission_id)?;

        // Locate next Pending enabled step.
        let next_idx = meta.steps.iter().position(|s| {
            if !s.enabled {
                return false;
            }
            let st = pm.current_state(&s.id).unwrap_or(ObjectiveState::Pending);
            st == ObjectiveState::Pending
        });

        let Some(step_idx) = next_idx else {
            // All enabled steps are terminal!
            let any_failed = meta
                .steps
                .iter()
                .any(|s| s.enabled && pm.current_state(&s.id) == Some(ObjectiveState::Failed));
            meta.status = if any_failed {
                "failed".to_string()
            } else {
                "completed".to_string()
            };
            meta.active_step_id = None;
            meta.updated_at = now_iso();
            save_mission_pair(&root, &pm, &meta)?;
            clear_live_state(mission_id);
            tracing::info!(
                mission_id = %mission_id,
                status = %meta.status,
                wave = meta.wave_number,
                max_waves = meta.max_waves,
                "PRODUCT-378: mission arc finished"
            );
            if !any_failed {
                let qa_repo = PathBuf::from(&meta.repo_path);
                if qa_repo.is_dir() {
                    tokio::spawn(async move {
                        let _ = run_browser_qa_for_repo(&qa_repo).await;
                    });
                }
            }
            if !any_failed
                && !is_mission_paused(mission_id)
                && meta.wave_number.max(1) < meta.max_waves.max(1)
            {
                let finished_meta = meta.clone();
                tokio::spawn(async move {
                    if let Err(e) = chain_next_autopilot_wave(finished_meta).await {
                        tracing::warn!(error = %e, "PRODUCT-378: autopilot next-wave handoff stopped");
                    }
                });
            }
            return Ok(());
        };

        // Pause if this step requires an unanswered founder decision.
        if step_needs_decision(&meta.steps[step_idx]) {
            meta.status = "needs_decision".to_string();
            meta.active_step_id = Some(meta.steps[step_idx].id.clone());
            meta.updated_at = now_iso();
            save_mission_pair(&root, &pm, &meta)?;
            set_live_activity(
                mission_id,
                "Paused for founder product/architecture decision",
            );
            return Ok(());
        }

        // Collect parallelizable brick batch when parallel_group > 0.
        let first_pgroup = meta.steps[step_idx].parallel_group;
        let max_par = max_parallel_bricks();
        let mut batch_indices: Vec<usize> = vec![step_idx];
        if first_pgroup > 0 && max_par > 1 {
            for idx in (step_idx + 1)..meta.steps.len() {
                if batch_indices.len() >= max_par {
                    break;
                }
                let cand = &meta.steps[idx];
                if !cand.enabled || cand.parallel_group != first_pgroup {
                    continue;
                }
                if pm
                    .current_state(&cand.id)
                    .unwrap_or(ObjectiveState::Pending)
                    != ObjectiveState::Pending
                {
                    continue;
                }
                if step_needs_decision(cand) {
                    break;
                }
                batch_indices.push(idx);
            }
        }

        let completed_context: Vec<String> = meta
            .steps
            .iter()
            .filter(|s| pm.current_state(&s.id) == Some(ObjectiveState::Completed))
            .map(|s| format!("- [DONE] {}: {}", s.title, s.done_criterion))
            .collect();

        if batch_indices.len() == 1 {
            let step_snapshot = meta.steps[step_idx].clone();
            let ts_start = now_iso();
            let _ = pm.checkpoint(&step_snapshot.id, ObjectiveState::InProgress, &ts_start);
            meta.status = "running".to_string();
            meta.active_step_id = Some(step_snapshot.id.clone());
            meta.steps[step_idx].started_at = Some(ts_start);
            meta.steps[step_idx].error = None;
            meta.updated_at = now_iso();
            save_mission_pair(&root, &pm, &meta)?;

            let outcome =
                execute_single_mission_step(mission_id, &meta, &step_snapshot, &completed_context)
                    .await;

            let (mut pm_after, mut meta_after) = load_mission_pair(&root, mission_id)?;
            let ts_end = now_iso();
            let live_tail = live_states()
                .lock()
                .ok()
                .and_then(|g| g.get(mission_id).map(|s| s.log_lines.clone()))
                .unwrap_or_default();

            match outcome {
                Ok(receipt) => {
                    let _ =
                        pm_after.checkpoint(&step_snapshot.id, ObjectiveState::Completed, &ts_end);
                    if let Some(s) = meta_after
                        .steps
                        .iter_mut()
                        .find(|s| s.id == step_snapshot.id)
                    {
                        s.commit_sha = Some(receipt.commit_sha);
                        s.diff_stat = Some(receipt.diff_stat);
                        if !receipt.harness_used.is_empty() {
                            s.harness_used = Some(receipt.harness_used);
                        }
                        s.repair_attempts = receipt.repair_attempts;
                        s.completed_at = Some(ts_end);
                        s.error = None;
                        s.log_tail = live_tail;
                    }
                    meta_after.updated_at = now_iso();
                    save_mission_pair(&root, &pm_after, &meta_after)?;
                }
                Err(err_msg) => {
                    let _ = pm_after.checkpoint(&step_snapshot.id, ObjectiveState::Failed, &ts_end);
                    if let Some(s) = meta_after
                        .steps
                        .iter_mut()
                        .find(|s| s.id == step_snapshot.id)
                    {
                        s.error = Some(err_msg.clone());
                        s.log_tail = live_tail;
                    }
                    meta_after.status = "failed".to_string();
                    meta_after.active_step_id = None;
                    meta_after.updated_at = now_iso();
                    save_mission_pair(&root, &pm_after, &meta_after)?;
                    clear_live_state(mission_id);
                    return Err(anyhow::anyhow!(err_msg));
                }
            }
        } else {
            // Parallel worktree bricklaying across disjoint modules!
            let ts_start = now_iso();
            let mut batch_steps: Vec<MissionStepMeta> = Vec::with_capacity(batch_indices.len());
            for &bidx in &batch_indices {
                let sid = meta.steps[bidx].id.clone();
                let _ = pm.checkpoint(&sid, ObjectiveState::InProgress, &ts_start);
                meta.steps[bidx].started_at = Some(ts_start.clone());
                meta.steps[bidx].error = None;
                batch_steps.push(meta.steps[bidx].clone());
            }
            meta.status = "running".to_string();
            meta.active_step_id = Some(batch_steps[0].id.clone());
            meta.updated_at = now_iso();
            save_mission_pair(&root, &pm, &meta)?;

            if let Ok(mut guard) = live_states().lock() {
                guard.insert(
                    mission_id.to_string(),
                    LiveStepState {
                        activity: format!(
                            "Laying {} bricks in parallel worktrees…",
                            batch_steps.len()
                        ),
                        step_activities: HashMap::new(),
                        log_lines: vec![format!(
                            "⚡ Parallel brick wave {}: running {} isolated worktrees concurrently…",
                            first_pgroup,
                            batch_steps.len()
                        )],
                    },
                );
            }

            let mut join_set = tokio::task::JoinSet::new();
            for step_snap in batch_steps.clone() {
                let mid = mission_id.to_string();
                let meta_cl = meta.clone();
                let ctx_cl = completed_context.clone();
                join_set.spawn(async move {
                    let res = develop_step_in_worktree(&mid, &meta_cl, &step_snap, &ctx_cl).await;
                    (step_snap, res)
                });
            }

            let mut dev_results: Vec<(MissionStepMeta, Result<PreparedStepBranch, String>)> =
                Vec::with_capacity(batch_steps.len());
            while let Some(joined) = join_set.join_next().await {
                if let Ok(pair) = joined {
                    dev_results.push(pair);
                }
            }
            dev_results.sort_by_key(|(s, _)| s.sequence);

            let mut first_failure: Option<String> = None;
            for (idx_in_batch, (step_snap, dev_res)) in dev_results.into_iter().enumerate() {
                let final_outcome: Result<StepReceipt, String> = match dev_res {
                    Ok(PreparedStepBranch::AlreadySatisfied(receipt)) => Ok(receipt),
                    Ok(PreparedStepBranch::Ready {
                        repo_dir,
                        target_branch,
                        base_sha,
                        wt_branch,
                        wt_sha,
                        diff_stat,
                        harness_used,
                        repair_attempts,
                    }) => {
                        match integrate_prepared_branch(
                            mission_id,
                            &meta.repo_name,
                            step_snap.sequence,
                            &step_snap.gap_id,
                            &repo_dir,
                            &target_branch,
                            &wt_branch,
                            &wt_sha,
                            &diff_stat,
                            &harness_used,
                            repair_attempts,
                            idx_in_batch > 0,
                        )
                        .await
                        {
                            Ok(r) => Ok(r),
                            Err(_conflict_reason) => {
                                // Optimistic parallel bricks touched overlapping code: cleanly replay
                                // this brick sequentially on top of the freshly updated HEAD!
                                push_live_log(
                                    mission_id,
                                    format!(
                                        "↻ Brick {} overlapped with sibling diff — replaying cleanly on updated HEAD…",
                                        step_snap.sequence
                                    ),
                                );
                                let _ = std::process::Command::new("git")
                                    .args(["branch", "-D", &wt_branch])
                                    .current_dir(&repo_dir)
                                    .output();
                                let _ = base_sha;
                                execute_single_mission_step(
                                    mission_id,
                                    &meta,
                                    &step_snap,
                                    &completed_context,
                                )
                                .await
                            }
                        }
                    }
                    Err(e) => Err(e),
                };

                let (mut pm_after, mut meta_after) = load_mission_pair(&root, mission_id)?;
                let ts_end = now_iso();
                let live_tail = live_states()
                    .lock()
                    .ok()
                    .and_then(|g| g.get(mission_id).map(|s| s.log_lines.clone()))
                    .unwrap_or_default();

                match final_outcome {
                    Ok(receipt) => {
                        let _ =
                            pm_after.checkpoint(&step_snap.id, ObjectiveState::Completed, &ts_end);
                        if let Some(s) = meta_after.steps.iter_mut().find(|s| s.id == step_snap.id)
                        {
                            s.commit_sha = Some(receipt.commit_sha);
                            s.diff_stat = Some(receipt.diff_stat);
                            if !receipt.harness_used.is_empty() {
                                s.harness_used = Some(receipt.harness_used);
                            }
                            s.repair_attempts = receipt.repair_attempts;
                            s.completed_at = Some(ts_end);
                            s.error = None;
                            s.log_tail = live_tail;
                        }
                        meta_after.updated_at = now_iso();
                        save_mission_pair(&root, &pm_after, &meta_after)?;
                    }
                    Err(err_msg) => {
                        let _ = pm_after.checkpoint(&step_snap.id, ObjectiveState::Failed, &ts_end);
                        if let Some(s) = meta_after.steps.iter_mut().find(|s| s.id == step_snap.id)
                        {
                            s.error = Some(err_msg.clone());
                            s.log_tail = live_tail;
                        }
                        save_mission_pair(&root, &pm_after, &meta_after)?;
                        if first_failure.is_none() {
                            first_failure = Some(err_msg);
                        }
                    }
                }
            }

            if let Some(err_msg) = first_failure {
                let (pm_fail, mut meta_fail) = load_mission_pair(&root, mission_id)?;
                meta_fail.status = "failed".to_string();
                meta_fail.active_step_id = None;
                meta_fail.updated_at = now_iso();
                save_mission_pair(&root, &pm_fail, &meta_fail)?;
                clear_live_state(mission_id);
                return Err(anyhow::anyhow!(err_msg));
            }
        }
    }
}

struct StepReceipt {
    commit_sha: String,
    diff_stat: String,
    harness_used: String,
    repair_attempts: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HarnessKind {
    Claude,
    Agy,
    Codex,
    OpenCode,
    Cascade,
    Ollama,
}

impl HarnessKind {
    pub fn id(self) -> &'static str {
        match self {
            HarnessKind::Claude => "claude",
            HarnessKind::Agy => "agy",
            HarnessKind::Codex => "codex",
            HarnessKind::OpenCode => "opencode",
            HarnessKind::Cascade => "cascade",
            HarnessKind::Ollama => "ollama",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            HarnessKind::Claude => "Claude Ultra",
            HarnessKind::Agy => "Gemini (agy)",
            HarnessKind::Codex => "Codex CLI",
            HarnessKind::OpenCode => "OpenCode",
            HarnessKind::Cascade => "Chump Cascade",
            HarnessKind::Ollama => "Local Offline (Ollama)",
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct HarnessDescriptor {
    pub id: String,
    pub label: String,
    pub installed: bool,
    pub role_hint: String,
}

pub fn detect_available_harnesses() -> Vec<HarnessDescriptor> {
    let claude_ok = find_executable(&["claude"]).is_some();
    let agy_ok = find_executable(&["agy"]).is_some();
    let codex_ok = find_executable(&["codex"]).is_some();
    let opencode_ok = find_executable(&["opencode"]).is_some();
    vec![
        HarnessDescriptor {
            id: "auto".to_string(),
            label: "Auto Team (Failover)".to_string(),
            installed: true,
            role_hint:
                "Automatically rotates across installed AI engineers on rate limits or errors"
                    .to_string(),
        },
        HarnessDescriptor {
            id: "claude".to_string(),
            label: "Claude Ultra".to_string(),
            installed: claude_ok,
            role_hint: "Primary full-stack & architecture CLI".to_string(),
        },
        HarnessDescriptor {
            id: "agy".to_string(),
            label: "Gemini (agy)".to_string(),
            installed: agy_ok,
            role_hint: "Multimodal UI, design & rapid parallel builder".to_string(),
        },
        HarnessDescriptor {
            id: "codex".to_string(),
            label: "Codex CLI".to_string(),
            installed: codex_ok,
            role_hint: "Autonomous code & verification agent".to_string(),
        },
        HarnessDescriptor {
            id: "opencode".to_string(),
            label: "OpenCode".to_string(),
            installed: opencode_ok,
            role_hint: "Multi-provider coding CLI".to_string(),
        },
        HarnessDescriptor {
            id: "cascade".to_string(),
            label: "Chump Cascade".to_string(),
            installed: true,
            role_hint: "Built-in multi-provider API fallback".to_string(),
        },
        HarnessDescriptor {
            id: "ollama".to_string(),
            label: "Local Offline (Ollama)".to_string(),
            installed: true,
            role_hint: "100% local private model execution (no cloud failover)".to_string(),
        },
    ]
}

/// Pure failover ladder resolution so an autonomous CEO build never stalls on a single
/// provider's rate limit, quota exhaustion, or auth expiry.
pub fn resolve_harness_ladder(
    runner_pref: &str,
    claude_installed: bool,
    agy_installed: bool,
    codex_installed: bool,
    opencode_installed: bool,
) -> Vec<HarnessKind> {
    let pref = runner_pref.trim().to_ascii_lowercase();
    if pref == "ollama" {
        // Explicit offline/local privacy mode: never fail over to cloud harnesses.
        return vec![HarnessKind::Ollama];
    }

    let mut installed: Vec<HarnessKind> = Vec::new();
    if claude_installed {
        installed.push(HarnessKind::Claude);
    }
    if agy_installed {
        installed.push(HarnessKind::Agy);
    }
    if codex_installed {
        installed.push(HarnessKind::Codex);
    }
    if opencode_installed {
        installed.push(HarnessKind::OpenCode);
    }
    installed.push(HarnessKind::Cascade);

    let preferred = match pref.as_str() {
        "claude" => Some(HarnessKind::Claude),
        "agy" | "gemini" => Some(HarnessKind::Agy),
        "codex" => Some(HarnessKind::Codex),
        "opencode" => Some(HarnessKind::OpenCode),
        "cascade" => Some(HarnessKind::Cascade),
        _ => None,
    };

    if let Some(first) = preferred {
        if let Some(pos) = installed.iter().position(|&k| k == first) {
            let item = installed.remove(pos);
            installed.insert(0, item);
        }
    }
    installed
}

fn expanded_path_env() -> String {
    let home = chump_pal::user_home();
    let local_bin = home.join(".local").join("bin");
    let cargo_bin = home.join(".cargo").join("bin");
    let current = std::env::var("PATH").unwrap_or_default();
    format!(
        "{}:{}:/opt/homebrew/bin:/usr/local/bin:{}",
        local_bin.display(),
        cargo_bin.display(),
        current
    )
}

fn find_executable(candidates: &[&str]) -> Option<PathBuf> {
    let home = chump_pal::user_home();
    for c in candidates {
        let local = home.join(".local").join("bin").join(c);
        if local.is_file() {
            return Some(local);
        }
        let brew = PathBuf::from("/opt/homebrew/bin").join(c);
        if brew.is_file() {
            return Some(brew);
        }
        if let Ok(out) = std::process::Command::new("which").arg(c).output() {
            if out.status.success() {
                let p = PathBuf::from(String::from_utf8_lossy(&out.stdout).trim());
                if p.is_file() {
                    return Some(p);
                }
            }
        }
    }
    None
}

fn load_claude_oauth_token_if_needed() -> Option<String> {
    if std::env::var_os("CLAUDE_CODE_OAUTH_TOKEN").is_some()
        || std::env::var_os("ANTHROPIC_API_KEY").is_some()
    {
        return None;
    }
    let path = chump_pal::user_home()
        .join(".chump")
        .join("oauth-token.json");
    let raw = fs::read_to_string(path).ok()?;
    let v: serde_json::Value = serde_json::from_str(&raw).ok()?;
    v.get("access_token")
        .or_else(|| v.get("oauth_token"))
        .or_else(|| v.get("token"))
        .and_then(|t| t.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToString::to_string)
}

/// Env opt-in for bypass flags (CREDIBLE-1709). Default OFF: Studio-spawned agents keep
/// permission prompts and Chump hooks. Set `CHUMP_STUDIO_UNSAFE_AUTONOMY=1` to restore
/// the old bypass-everything behaviour (and OAuth token injection).
fn studio_unsafe_autonomy_enabled() -> bool {
    matches!(
        std::env::var("CHUMP_STUDIO_UNSAFE_AUTONOMY").as_deref(),
        Ok("1") | Ok("true")
    )
}

fn emit_studio_unsafe_autonomy(mission_id: &str, harness: &str) {
    use std::io::Write;
    let root = std::env::var_os("CHUMP_REPO")
        .map(PathBuf::from)
        .or_else(|| std::env::current_dir().ok())
        .unwrap_or_else(|| PathBuf::from("."));
    let dir = root.join(".chump-locks");
    let _ = fs::create_dir_all(&dir);
    let line = serde_json::json!({
        "ts": chrono::Utc::now().format("%Y-%m-%dT%H:%M:%SZ").to_string(),
        "kind": "studio_unsafe_autonomy",
        "mission_id": mission_id,
        "harness": harness,
    });
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dir.join("ambient.jsonl"))
    {
        let _ = writeln!(f, "{line}");
    }
}

/// Argv for a harness spawn. Bypass flags only when `unsafe_mode` (CREDIBLE-1709).
fn harness_argv(kind: HarnessKind, prompt: &str, unsafe_mode: bool) -> Vec<String> {
    let mut v: Vec<String> = Vec::new();
    match kind {
        HarnessKind::Claude => {
            v.push("-p".into());
            if unsafe_mode {
                v.push("--dangerously-skip-permissions".into());
            }
            v.extend(
                ["--setting-sources", "project,local", "--strict-mcp-config"].map(String::from),
            );
            if unsafe_mode {
                v.push("--settings".into());
                v.push(r#"{"disableAllHooks":true}"#.into());
            }
            v.extend(["--output-format", "stream-json", "--verbose"].map(String::from));
            v.push(prompt.into());
        }
        HarnessKind::Agy => {
            v.extend(["--mode", "auto"].map(String::from));
            if unsafe_mode {
                v.push("--dangerously-skip-permissions".into());
            }
            v.push("-p".into());
            v.push(prompt.into());
        }
        HarnessKind::Codex => {
            v.push("exec".into());
            if unsafe_mode {
                v.push("--dangerously-bypass-approvals-and-sandbox".into());
            }
            v.push(prompt.into());
        }
        _ => v.push(prompt.into()),
    }
    v
}

async fn run_single_harness_attempt(
    mission_id: &str,
    meta: &MissionMeta,
    step_seq: u32,
    wt_dir: &Path,
    prompt: &str,
    activity_suffix: &str,
    kind: HarnessKind,
) -> Result<&'static str, String> {
    use tokio::io::{AsyncBufReadExt, BufReader};
    use tokio::process::Command as TokioCommand;

    let exe_bin = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("chump"));
    let harness_label = kind.label();
    let unsafe_mode = studio_unsafe_autonomy_enabled();
    if unsafe_mode {
        emit_studio_unsafe_autonomy(mission_id, harness_label);
    }

    let mut cmd = match kind {
        HarnessKind::Claude => {
            let claude = find_executable(&["claude"]).unwrap_or_else(|| PathBuf::from("claude"));
            let mut c = TokioCommand::new(claude);
            c.args(harness_argv(kind, prompt, unsafe_mode));
            if unsafe_mode {
                if let Some(tok) = load_claude_oauth_token_if_needed() {
                    c.env("CLAUDE_CODE_OAUTH_TOKEN", tok);
                }
            }
            c
        }
        HarnessKind::Agy => {
            let agy = find_executable(&["agy"]).unwrap_or_else(|| PathBuf::from("agy"));
            let mut c = TokioCommand::new(agy);
            c.args(harness_argv(kind, prompt, unsafe_mode));
            c
        }
        HarnessKind::Codex => {
            let codex = find_executable(&["codex"]).unwrap_or_else(|| PathBuf::from("codex"));
            let mut c = TokioCommand::new(codex);
            c.args(harness_argv(kind, prompt, unsafe_mode));
            c
        }
        HarnessKind::OpenCode => {
            let opencode =
                find_executable(&["opencode"]).unwrap_or_else(|| PathBuf::from("opencode"));
            let mut c = TokioCommand::new(opencode);
            c.args(["run", prompt]);
            c
        }
        HarnessKind::Ollama => {
            let mut c = TokioCommand::new(&exe_bin);
            c.env("CHUMP_LOCAL_ONLY", "1");
            c.args(["gen", prompt]);
            c
        }
        HarnessKind::Cascade => {
            let mut c = TokioCommand::new(&exe_bin);
            c.args(["gen", prompt]);
            c
        }
    };

    set_step_live_activity(
        mission_id,
        step_seq,
        format!("Step {step_seq}: {harness_label} {activity_suffix}"),
    );
    push_live_log(mission_id, format!("▶ Invoking {harness_label} agent…"));

    cmd.current_dir(wt_dir)
        .env("PATH", expanded_path_env())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .kill_on_drop(true);
    if wt_dir.join("Cargo.toml").exists() {
        cmd.env("CARGO_TARGET_DIR", shared_cargo_target_dir(&meta.repo_name));
    }

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("Failed to spawn {harness_label}: {e}"))?;

    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let mid_out = mission_id.to_string();
    let mid_err = mission_id.to_string();

    let out_task = tokio::spawn(async move {
        if let Some(s) = stdout {
            let mut lines = BufReader::new(s).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                ingest_agent_stdout_line(&mid_out, step_seq, &line);
            }
        }
    });
    let err_task = tokio::spawn(async move {
        if let Some(s) = stderr {
            let mut lines = BufReader::new(s).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                push_live_log(&mid_err, line);
            }
        }
    });

    let wait_res = tokio::time::timeout(Duration::from_secs(900), child.wait()).await;
    if wait_res.is_err() {
        let _ = child.kill().await;
    }
    // Reap any orphaned background server/test child processes spawned inside `wt_dir`
    // so they never hold stdout/stderr pipes open after the agent finishes!
    reap_worktree_background_processes(wt_dir);
    let _ = tokio::time::timeout(Duration::from_secs(2), out_task).await;
    let _ = tokio::time::timeout(Duration::from_secs(2), err_task).await;

    match wait_res {
        Err(_) => Err(format!("{harness_label} timed out after 15 minutes")),
        Ok(Err(e)) => Err(format!("{harness_label} wait error: {e}")),
        Ok(Ok(status)) if !status.success() => {
            Err(format!("{harness_label} exited with status {status}"))
        }
        Ok(Ok(_)) => Ok(harness_label),
    }
}

async fn run_coding_harness_once(
    mission_id: &str,
    meta: &MissionMeta,
    step_seq: u32,
    wt_dir: &Path,
    prompt: &str,
    activity_suffix: &str,
) -> Result<String, String> {
    let ladder = resolve_harness_ladder(
        &meta.runner,
        find_executable(&["claude"]).is_some(),
        find_executable(&["agy"]).is_some(),
        find_executable(&["codex"]).is_some(),
        find_executable(&["opencode"]).is_some(),
    );

    let mut errors: Vec<String> = Vec::new();
    for (idx, kind) in ladder.iter().copied().enumerate() {
        if idx > 0 {
            push_live_log(
                mission_id,
                format!(
                    "↻ Automatic harness failover: switching Step {step_seq} to {}…",
                    kind.label()
                ),
            );
        }
        match run_single_harness_attempt(
            mission_id,
            meta,
            step_seq,
            wt_dir,
            prompt,
            activity_suffix,
            kind,
        )
        .await
        {
            Ok(label) => return Ok(label.to_string()),
            Err(err) => {
                push_live_log(mission_id, format!("⚠ {} failed: {err}", kind.label()));
                errors.push(err);
            }
        }
    }

    Err(errors
        .last()
        .cloned()
        .unwrap_or_else(|| "All configured coding harnesses failed".to_string()))
}

fn stage_and_commit_if_dirty(wt_dir: &Path, layer: &str, title: &str) -> Result<(), String> {
    let status_out = std::process::Command::new("git")
        .args(["status", "--porcelain"])
        .current_dir(wt_dir)
        .output()
        .map_err(|e| format!("git status failed: {e}"))?;
    if !String::from_utf8_lossy(&status_out.stdout)
        .trim()
        .is_empty()
    {
        let _ = std::process::Command::new("git")
            .args(["add", "-A"])
            .current_dir(wt_dir)
            .output();
        let commit_msg = format!("feat({}): {}", layer.to_lowercase(), title);
        let email_cfg = format!("user.email={}", resolve_github_noreply_email());
        let _ = std::process::Command::new("git")
            .args([
                "-c",
                "user.name=Chump Mission Factory",
                "-c",
                &email_cfg,
                "commit",
                "-m",
                &commit_msg,
            ])
            .current_dir(wt_dir)
            .output();
    }
    Ok(())
}

fn git_repo_op_lock() -> &'static Mutex<()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
}

fn mission_worktrees_root() -> PathBuf {
    let dir = chump_pal::user_home()
        .join(".chump")
        .join("mission-worktrees");
    let _ = fs::create_dir_all(&dir);
    dir
}

fn format_blueprint_contract_from_dir(
    bp_dir: &Path,
    mission_id: &str,
    meta: &MissionMeta,
) -> String {
    let mut sections: Vec<String> = Vec::new();
    if !meta.contract_notes.is_empty() {
        let bullets = meta
            .contract_notes
            .iter()
            .map(|n| format!("  - {n}"))
            .collect::<Vec<_>>()
            .join("\n");
        sections.push(format!("Engineering Contracts:\n{bullets}"));
    }
    let bp_path = blueprint_path_for(bp_dir, mission_id);
    if let Ok(raw_html) = fs::read_to_string(bp_path) {
        // Never feed offline fallback cards (`data-chump-fallback="1"`) into the coding agent —
        // otherwise internal summary boxes leak into user-facing `index.html`!
        if !raw_html.contains("data-chump-fallback") {
            let compact: String = raw_html
                .lines()
                .map(str::trim_end)
                .filter(|l| !l.trim().is_empty())
                .collect::<Vec<_>>()
                .join("\n")
                .chars()
                .take(22000)
                .collect();
            if !compact.is_empty() {
                let label = if meta.artifact_kind == "system_spec" {
                    "Approved System Architecture Prototype (preserve CLI/API contracts & test invariants; write real tests + code)"
                } else {
                    "Approved Flagship UI Prototype (preserve this visual design system — `:root` CSS tokens, palette, typography, SVG iconography, responsive layout — while wiring every control to the real backend/persistence and automated tests; NEVER include internal Chump planning labels)"
                };
                sections.push(format!("{label}:\n{compact}"));
            }
        }
    }
    if sections.is_empty() {
        String::new()
    } else {
        format!("\n{}\n", sections.join("\n\n"))
    }
}

fn load_blueprint_contract_excerpt(mission_id: &str, meta: &MissionMeta) -> String {
    format_blueprint_contract_from_dir(&missions_root_dir(), mission_id, meta)
}

enum PreparedStepBranch {
    AlreadySatisfied(StepReceipt),
    Ready {
        repo_dir: PathBuf,
        target_branch: String,
        base_sha: String,
        wt_branch: String,
        wt_sha: String,
        diff_stat: String,
        harness_used: String,
        repair_attempts: u32,
    },
}

async fn develop_step_in_worktree(
    mission_id: &str,
    meta: &MissionMeta,
    step: &MissionStepMeta,
    completed_context: &[String],
) -> Result<PreparedStepBranch, String> {
    let repo_dir = PathBuf::from(&meta.repo_path);
    if !repo_dir.join(".git").exists() {
        return Err(format!("Repository missing .git at {}", repo_dir.display()));
    }

    set_step_live_activity(
        mission_id,
        step.sequence,
        format!(
            "Step {}: Provisioning isolated git worktree…",
            step.sequence
        ),
    );
    push_live_log(
        mission_id,
        format!(
            "▶ Starting Step {} [{}]: {}",
            step.sequence, step.layer, step.title
        ),
    );

    let short_id = mission_id.trim_start_matches("msn-");
    let wt_branch = format!("chump/msn-{short_id}-s{:02}", step.sequence);
    let wt_dir =
        mission_worktrees_root().join(format!("chump-msn-{short_id}-s{:02}", step.sequence));

    let (base_sha, target_branch) = {
        let _guard = git_repo_op_lock().lock().ok();
        let noreply = resolve_github_noreply_email();
        configure_privacy_safe_git_identity(&repo_dir, &noreply);

        let head_out = std::process::Command::new("git")
            .args(["rev-parse", "HEAD"])
            .current_dir(&repo_dir)
            .output()
            .map_err(|e| format!("git rev-parse HEAD failed: {e}"))?;
        if !head_out.status.success() {
            return Err("Target repository has no initial commit yet.".to_string());
        }
        let b_sha = String::from_utf8_lossy(&head_out.stdout).trim().to_string();

        let branch_out = std::process::Command::new("git")
            .args(["rev-parse", "--abbrev-ref", "HEAD"])
            .current_dir(&repo_dir)
            .output()
            .ok();
        let t_branch = branch_out
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
            .filter(|b| !b.is_empty() && b != "HEAD")
            .unwrap_or_else(|| "main".to_string());

        let _ = std::process::Command::new("git")
            .args([
                "worktree",
                "remove",
                "--force",
                &wt_dir.display().to_string(),
            ])
            .current_dir(&repo_dir)
            .output();
        let _ = fs::remove_dir_all(&wt_dir);
        let _ = std::process::Command::new("git")
            .args(["branch", "-D", &wt_branch])
            .current_dir(&repo_dir)
            .output();

        let wt_add = std::process::Command::new("git")
            .args([
                "worktree",
                "add",
                "-b",
                &wt_branch,
                &wt_dir.display().to_string(),
                &b_sha,
            ])
            .current_dir(&repo_dir)
            .output()
            .map_err(|e| format!("git worktree add failed: {e}"))?;
        if !wt_add.status.success() {
            return Err(format!(
                "Failed to create isolated worktree: {}",
                String::from_utf8_lossy(&wt_add.stderr).trim()
            ));
        }
        (b_sha, t_branch)
    };

    push_live_log(
        mission_id,
        format!(
            "✓ Worktree isolated at {} (branch {wt_branch})",
            wt_dir.display()
        ),
    );

    let prior_block = if completed_context.is_empty() {
        "None yet (this is the Steel Thread milestone).".to_string()
    } else {
        completed_context.join("\n")
    };
    let decision_block = match (&step.decision_question, &step.decision_answer) {
        (Some(q), Some(a)) => format!("\nFounder Decision ({q}): {a}\n"),
        _ => String::new(),
    };
    let contract_block = load_blueprint_contract_excerpt(mission_id, meta);
    let role_guidance = if step.sequence == 1 || step.phase_role == "steel_thread" {
        "Role: LEAD ARCHITECT & FLAGSHIP STEEL THREAD (Step 1) — Deliver a 100%-REAL end-to-end vertical slice WITH shippable, modern 2026 visual & UX craft out of the box. Wire real backend/state persistence and automated tests; NEVER leave static mock arrays, fake stubs, or basic developer-test layouts."
    } else if step.phase_role == "qa_security" {
        "Role: PRINCIPAL QA & SECURITY AUDITOR — Audit the integrated codebase like a skeptical \
         staff engineer & security reviewer before shipping to real users:\n\
         1. Run the full build and test suite, then inspect every route, handler, state mutation, \
            and form/API input for edge-case crashes, null/empty inputs, XSS (`innerHTML` with \
            unsanitized user text), SQL/command injection, path traversal, or unhandled promise rejections.\n\
         2. Verify zero hardcoded API keys, tokens, or secrets exist anywhere in tracked files \
            (use environment variables and `.env.example` instead).\n\
         3. Add missing negative-case / boundary / integration tests covering the most critical user \
            flows and fix every real defect you discover in place.\n\
         4. Write `.chump-qa-report.json` at the repo root (`{\"schema\":\"chumpos.qa_security.v1\",\
            \"passed\":true,\"checks\":{\"tests_pass\":true,\"edge_cases_covered\":true,\
            \"secrets_clean\":true,\"api_validation\":true,\"error_handling\":true},\
            \"findings_fixed\":[...]}`) and re-run all tests to prove 100% green."
    } else if step.phase_role == "design_critic" {
        "Role: PRINCIPAL L3 DESIGN CRITIC & UI/UX POLISH DIRECTOR (EFFECTIVE-358) — \
         Audit the entire integrated application UI as a discerning first-time user, then directly \
         upgrade CSS, layout composition, inline SVGs, micro-interactions, contrast, responsive \
         breakpoints, and ARIA semantics so nothing looks sparse, dated, or developer-basic:\n\
         1. Populated First-Paint & Visual Signature (`first_paint`): Ensure the centerpiece visualization (multi-layer `<svg>` radar/map/chart/canvas) + card list + primary controls feel alive and balanced on initial load.\n\
         2. Cohesive `:root` Design Tokens & Contrast (`tokens_contrast`): Consolidate hardcoded colors into semantic `:root` custom properties with WCAG AA contrast across light/dark themes.\n\
         3. Expressive Typography & Tabular Numerics (`typography`): Fluid `clamp()` display headings (`-0.025em` tracking), crisp uppercase kickers, and `font-variant-numeric: tabular-nums` on live metrics/timestamps.\n\
         4. Tactile Micro-Interactions & States (`interactions`): Smooth `160ms` hover/active transitions, visible `:focus-visible` rings, clear active filter/toggle states, and non-blocking inline feedback.\n\
         5. Responsive Desktop + Mobile (`responsive`): Zero horizontal overflow at `<= 640px` and `>= 1024px`, `>= 40px` touch targets, adaptive grid columns.\n\
         6. Accessibility & Receipt (`a11y`): Semantic `<button>`/`<label>`/`aria-live` controls, then write `.chump-design-review.json` at the repo root (`{\"schema\":\"chumpos.l3_design_review.v1\",\"passed\":true,\"criteria\":{\"first_paint\":true,\"tokens_contrast\":true,\"typography\":true,\"interactions\":true,\"responsive\":true,\"a11y\":true},\"improvements\":[...]}`) and re-run all tests to prove zero regressions."
    } else {
        "Role: ENGINEERING BRICK — Build real production functionality, tactile UI polish, and automated tests cleanly on top of the existing Steel Thread spine."
    };

    let ui_craft_rules = if meta.artifact_kind == "system_spec" {
        ""
    } else {
        "\nOut-of-the-Box Product Design & UX Craft Bar (MANDATORY IN WAVE 1):\n\
- **Flagship 2026 Visual Polish:** Build at Linear / Airbnb / Raycast / Apple Design Award quality from Commit 1 — intentional `:root` CSS custom-property palette suited to the domain, expressive typography (`clamp()`, `-0.025em` display tracking, `font-variant-numeric: tabular-nums`), refined `1px` hairline borders, subtle layered elevation, smooth `160ms` transitions, accessible focus/ARIA states, and clean responsive desktop + mobile layout.\n\
- **Populated First-Paint Composition (Never an Empty Canvas):** Render a rich, balanced split or bento workspace on initial load where BOTH the visual centerpiece (e.g., detailed multi-layer `<svg>` street grid / radar / chart — never a blank div with placeholder text like `'Map'`) AND the visible list of cards + active detail/action controls are visible immediately (never hide all cards inside a collapsed off-screen drawer on first load).\n\
- **Custom Inline `<svg>` & Visual Signature:** Use crisp inline `<svg>` icons (`stroke-width=\"1.75\"`) and domain-tailored visual indicators (status badges, density/progress meters, live counters, empty/loading/toast states) — NEVER unstyled browser inputs, garish primary `#ff0000`/`#00ff00` blocks, or raw JSON debug dumps.\n\
- **Alive on First Paint (5–6 Realistic Seeded Records):** Initialize the real persistent backend store with 5–6 believable, domain-authentic seed items (real-sounding names, neighborhoods/categories, realistic metrics & timestamps — NEVER `'Sample item 1'` or a lonely single test record) while ensuring all API mutations persist cleanly.\n\
- **Serverless & Local Dual-Mode Entrypoint (Vercel Ready):** Whenever building a Node/Express server (`server.js`), export a synchronous `express()` `app` instance (`module.exports = app`), gate `.listen(PORT)` behind `if (require.main === module && !process.env.VERCEL)`, fall back any local data directory to `os.tmpdir()` when `process.env.VERCEL` is set, and close SSE handshake responses cleanly under `process.env.VERCEL` so 1-click `@vercel/express` deploys never fail with `EROFS` or `FUNCTION_INVOCATION_FAILED`.\n\
- **Zero Internal Chump Meta-Leakage:** NEVER render internal planning labels (`'Planned UI & Backend Contract'`, `'Steel Thread'`, `'Parallel Brick'`, `'Wireframe'`) anywhere in user-facing HTML!\n"
    };

    let agent_prompt = format!(
        "You are an autonomous Principal Product Designer & Staff Software Engineer executing Step {} of Mission \"{}\" in repository `{}`.\n\
{role_guidance}\n\
{ui_craft_rules}\n\
Overall Mission Vision:\n{}\n\
{contract_block}\n\
Completed Prior Milestones:\n{}\n\
{}\n\
Current Milestone to Implement & Ship NOW:\n\
- Title: {}\n\
- Layer: {}\n\
- Scope: {}\n\
- Done Criterion (MUST BE PROVEN BY TESTS): {}\n\n\
Execution Rules:\n\
1. Inspect the repository files, implement the complete working code (matching the Flagship UI/UX Craft Bar) AND automated unit/integration tests proving the Done Criterion.\n\
2. Run the project's build and test commands locally inside this worktree (ensure any test servers shut down cleanly after tests) and fix any compilation, lint, or test errors until green.\n\
3. Do NOT leave placeholder stubs or TODOs, and do NOT push to remote — commit your verified changes cleanly to the current git branch.",
        step.sequence,
        meta.title,
        meta.repo_name,
        if meta.vision.is_empty() { &meta.summary } else { &meta.vision },
        prior_block,
        decision_block,
        step.title,
        step.layer,
        step.description,
        step.done_criterion
    );

    set_step_live_activity(
        mission_id,
        step.sequence,
        format!(
            "Step {}: Coding & testing in isolated worktree…",
            step.sequence
        ),
    );
    let harness_res = run_coding_harness_once(
        mission_id,
        meta,
        step.sequence,
        &wt_dir,
        &agent_prompt,
        "coding & testing in isolated worktree…",
    )
    .await;
    let mut harness_used = harness_res.as_ref().cloned().unwrap_or_default();
    let harness_err = harness_res.err();

    let _ = stage_and_commit_if_dirty(&wt_dir, &step.layer, &step.title);

    let head_wt = std::process::Command::new("git")
        .args(["rev-parse", "HEAD"])
        .current_dir(&wt_dir)
        .output()
        .map_err(|e| format!("git rev-parse failed: {e}"))?;
    let mut wt_sha = String::from_utf8_lossy(&head_wt.stdout).trim().to_string();
    if wt_sha.is_empty() || wt_sha == base_sha {
        if let Some(err) = harness_err {
            cleanup_mission_worktree(&repo_dir, &wt_dir, &wt_branch, true);
            return Err(err);
        }
        set_step_live_activity(
            mission_id,
            step.sequence,
            format!(
                "Step {}: Checking if already satisfied on HEAD…",
                step.sequence
            ),
        );
        if run_repo_verification_gate(mission_id, &meta.repo_name, &wt_dir)
            .await
            .is_ok()
        {
            cleanup_mission_worktree(&repo_dir, &wt_dir, &wt_branch, true);
            let short_base: String = base_sha.chars().take(10).collect();
            push_live_log(
                mission_id,
                format!(
                    "✓ Step {} already satisfied on HEAD ({short_base}) — verification green.",
                    step.sequence
                ),
            );
            return Ok(PreparedStepBranch::AlreadySatisfied(StepReceipt {
                commit_sha: short_base,
                diff_stat: step
                    .diff_stat
                    .clone()
                    .unwrap_or_else(|| "already satisfied on HEAD".to_string()),
                harness_used,
                repair_attempts: 0,
            }));
        }
        cleanup_mission_worktree(&repo_dir, &wt_dir, &wt_branch, true);
        return Err(
            "Anti-cosmetic gate held merge: agent produced zero repository changes.".to_string(),
        );
    }

    set_step_live_activity(
        mission_id,
        step.sequence,
        format!(
            "Step {}: Running automated verification gate…",
            step.sequence
        ),
    );
    const MAX_AUTO_REPAIR_PASSES: u32 = 2;
    let mut repair_attempts: u32 = 0;
    let mut verify_res = run_repo_verification_gate(mission_id, &meta.repo_name, &wt_dir).await;
    while let Err(verify_err) = verify_res {
        if repair_attempts >= MAX_AUTO_REPAIR_PASSES {
            cleanup_mission_worktree(&repo_dir, &wt_dir, &wt_branch, false);
            return Err(verify_err);
        }
        repair_attempts += 1;
        push_live_log(
            mission_id,
            format!(
                "↻ Step {} verification spotted an issue — running self-healing pass {}/{}…",
                step.sequence, repair_attempts, MAX_AUTO_REPAIR_PASSES
            ),
        );
        let repair_prompt = format!(
            "Step {} (\"{}\") in `{}` produced repository changes, \
             but the automated verification check failed (self-healing attempt {}/{}) with:\n\n{}\n\n\
             Inspect the exact failure in this worktree, fix the root cause (code, syntax, build, \
             secret leak, or test), run the build & test commands locally to confirm green, \
             and commit your fix cleanly to the current git branch.",
            step.sequence,
            step.title,
            meta.repo_name,
            repair_attempts,
            MAX_AUTO_REPAIR_PASSES,
            verify_err
        );
        match run_coding_harness_once(
            mission_id,
            meta,
            step.sequence,
            &wt_dir,
            &repair_prompt,
            &format!("self-healing pass {repair_attempts}/{MAX_AUTO_REPAIR_PASSES}…"),
        )
        .await
        {
            Ok(label) => {
                if !label.is_empty() {
                    harness_used = label;
                }
                let _ = stage_and_commit_if_dirty(&wt_dir, &step.layer, &step.title);
                if let Ok(h2) = std::process::Command::new("git")
                    .args(["rev-parse", "HEAD"])
                    .current_dir(&wt_dir)
                    .output()
                {
                    let sha2 = String::from_utf8_lossy(&h2.stdout).trim().to_string();
                    if !sha2.is_empty() {
                        wt_sha = sha2;
                    }
                }
                set_step_live_activity(
                    mission_id,
                    step.sequence,
                    format!(
                        "Step {}: Re-verifying after self-heal pass {}…",
                        step.sequence, repair_attempts
                    ),
                );
                verify_res = run_repo_verification_gate(mission_id, &meta.repo_name, &wt_dir).await;
            }
            Err(_) => {
                cleanup_mission_worktree(&repo_dir, &wt_dir, &wt_branch, false);
                return Err(verify_err);
            }
        }
    }

    let diff_stat = std::process::Command::new("git")
        .args(["diff", "--shortstat", &base_sha, &wt_sha])
        .current_dir(&wt_dir)
        .output()
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();

    {
        let _guard = git_repo_op_lock().lock().ok();
        let _ = std::process::Command::new("git")
            .args([
                "worktree",
                "remove",
                "--force",
                &wt_dir.display().to_string(),
            ])
            .current_dir(&repo_dir)
            .output();
        let _ = fs::remove_dir_all(&wt_dir);
    }

    Ok(PreparedStepBranch::Ready {
        repo_dir,
        target_branch,
        base_sha,
        wt_branch,
        wt_sha,
        diff_stat,
        harness_used,
        repair_attempts,
    })
}

#[allow(clippy::too_many_arguments)]
async fn integrate_prepared_branch(
    mission_id: &str,
    repo_name: &str,
    step_seq: u32,
    gap_id: &Option<String>,
    repo_dir: &Path,
    target_branch: &str,
    wt_branch: &str,
    wt_sha: &str,
    diff_stat: &str,
    harness_used: &str,
    repair_attempts: u32,
    verify_combined_tree: bool,
) -> Result<StepReceipt, String> {
    set_step_live_activity(
        mission_id,
        step_seq,
        format!("Step {step_seq}: Verification green — integrating onto {target_branch}…"),
    );

    let pre_merge_head = std::process::Command::new("git")
        .args(["rev-parse", "HEAD"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();

    let (merged_cleanly, final_sha) = {
        let _guard = git_repo_op_lock().lock().ok();
        let ff_out = std::process::Command::new("git")
            .args(["merge", "--ff-only", "--autostash", wt_branch])
            .current_dir(repo_dir)
            .output();
        match ff_out {
            Ok(o) if o.status.success() => {
                let _ = std::process::Command::new("git")
                    .args(["branch", "-d", wt_branch])
                    .current_dir(repo_dir)
                    .output();
                (true, wt_sha.chars().take(10).collect::<String>())
            }
            _ => {
                let email_cfg = format!("user.email={}", resolve_github_noreply_email());
                let m2 = std::process::Command::new("git")
                    .args([
                        "-c",
                        "user.name=Chump Mission Factory",
                        "-c",
                        &email_cfg,
                        "merge",
                        "--no-edit",
                        "--autostash",
                        wt_branch,
                    ])
                    .current_dir(repo_dir)
                    .output();
                match m2 {
                    Ok(o2) if o2.status.success() => {
                        let new_head = std::process::Command::new("git")
                            .args(["rev-parse", "--short=10", "HEAD"])
                            .current_dir(repo_dir)
                            .output()
                            .ok()
                            .map(|h| String::from_utf8_lossy(&h.stdout).trim().to_string())
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| wt_sha.chars().take(10).collect());
                        (true, new_head)
                    }
                    _ => {
                        let _ = std::process::Command::new("git")
                            .args(["merge", "--abort"])
                            .current_dir(repo_dir)
                            .output();
                        (false, String::new())
                    }
                }
            }
        }
    };

    if !merged_cleanly {
        if verify_combined_tree {
            return Err("parallel_merge_conflict".to_string());
        }
        let fallback_ref = format!("{wt_branch} ({})", &wt_sha[..wt_sha.len().min(8)]);
        push_live_log(
            mission_id,
            format!(
                "Note: local edits conflicted with merge; verified branch preserved at {wt_branch}"
            ),
        );
        return Ok(StepReceipt {
            commit_sha: fallback_ref,
            diff_stat: diff_stat.to_string(),
            harness_used: harness_used.to_string(),
            repair_attempts,
        });
    }

    // Hydrate gitignored Node dependencies in `repo_dir` after merging an isolated worktree
    // so parallel combined-tree verification (`npm test`) and Live App Preview work out of the box.
    {
        let hydrate_dir = repo_dir.to_path_buf();
        let _ = tokio::task::spawn_blocking(move || {
            ensure_node_dependencies_hydrated(&hydrate_dir);
        })
        .await;
    }

    if verify_combined_tree {
        set_step_live_activity(
            mission_id,
            step_seq,
            format!("Step {step_seq}: Verifying combined parallel bricks…"),
        );
        if run_repo_verification_gate(mission_id, repo_name, repo_dir)
            .await
            .is_err()
        {
            if !pre_merge_head.is_empty() {
                let _guard = git_repo_op_lock().lock().ok();
                let _ = std::process::Command::new("git")
                    .args(["reset", "--hard", &pre_merge_head])
                    .current_dir(repo_dir)
                    .output();
            }
            return Err("parallel_semantic_conflict".to_string());
        }
        let _guard = git_repo_op_lock().lock().ok();
        let _ = std::process::Command::new("git")
            .args(["branch", "-D", wt_branch])
            .current_dir(repo_dir)
            .output();
    }

    push_live_log(
        mission_id,
        format!("✓ Step {step_seq} shipped ({final_sha}) — {diff_stat}"),
    );

    if let Some(ref gid) = gap_id {
        if let Ok(gs) = crate::gap_store::GapStore::open(&repo_path::runtime_base()) {
            let _ = gs.set_fields(
                gid,
                crate::gap_store::GapFieldUpdate {
                    notes: Some(format!("Shipped via Mission {mission_id} ({final_sha})")),
                    ..Default::default()
                },
            );
        }
    }

    Ok(StepReceipt {
        commit_sha: final_sha,
        diff_stat: diff_stat.to_string(),
        harness_used: harness_used.to_string(),
        repair_attempts,
    })
}

async fn execute_single_mission_step(
    mission_id: &str,
    meta: &MissionMeta,
    step: &MissionStepMeta,
    completed_context: &[String],
) -> Result<StepReceipt, String> {
    if let Ok(mut guard) = live_states().lock() {
        guard.insert(mission_id.to_string(), LiveStepState::default());
    }
    match develop_step_in_worktree(mission_id, meta, step, completed_context).await? {
        PreparedStepBranch::AlreadySatisfied(receipt) => Ok(receipt),
        PreparedStepBranch::Ready {
            repo_dir,
            target_branch,
            base_sha: _,
            wt_branch,
            wt_sha,
            diff_stat,
            harness_used,
            repair_attempts,
        } => {
            integrate_prepared_branch(
                mission_id,
                &meta.repo_name,
                step.sequence,
                &step.gap_id,
                &repo_dir,
                &target_branch,
                &wt_branch,
                &wt_sha,
                &diff_stat,
                &harness_used,
                repair_attempts,
                false,
            )
            .await
        }
    }
}

fn reap_worktree_background_processes(wt_dir: &Path) {
    #[cfg(unix)]
    {
        let pat = wt_dir.display().to_string();
        if pat.contains("mission-worktrees/") && pat.len() > 24 {
            let _ = std::process::Command::new("pkill")
                .args(["-f", &pat])
                .output();
        }
    }
    #[cfg(not(unix))]
    {
        let _ = wt_dir;
    }
}

fn cleanup_mission_worktree(repo_dir: &Path, wt_dir: &Path, wt_branch: &str, delete_branch: bool) {
    reap_worktree_background_processes(wt_dir);
    let _guard = git_repo_op_lock().lock().ok();
    let _ = std::process::Command::new("git")
        .args([
            "worktree",
            "remove",
            "--force",
            &wt_dir.display().to_string(),
        ])
        .current_dir(repo_dir)
        .output();
    let _ = fs::remove_dir_all(wt_dir);
    if delete_branch {
        let _ = std::process::Command::new("git")
            .args(["branch", "-D", wt_branch])
            .current_dir(repo_dir)
            .output();
    }
}

/// Walk tracked/source files in `repo_dir` (skipping heavy/ignored dirs) and scan for leaked
/// secrets via `chump_git_hooks::pre_commit::SecretPatternGuard::scan_text`.
pub fn scan_worktree_for_secrets(wt_dir: &Path) -> Result<(), String> {
    let files = collect_project_file_tree(wt_dir, 240);
    for rel in files {
        let lower = rel.to_ascii_lowercase();
        if lower.ends_with(".lock")
            || lower.ends_with(".png")
            || lower.ends_with(".jpg")
            || lower.ends_with(".jpeg")
            || lower.ends_with(".gif")
            || lower.ends_with(".ico")
            || lower.ends_with(".woff2")
            || lower.ends_with(".wasm")
            || lower.ends_with(".zip")
            || lower.ends_with(".pdf")
        {
            continue;
        }
        let full = wt_dir.join(&rel);
        let Ok(meta) = fs::metadata(&full) else {
            continue;
        };
        if !meta.is_file() || meta.len() > 262_144 {
            continue;
        }
        let Ok(content) = fs::read_to_string(&full) else {
            continue;
        };
        if let Some(reason) =
            chump_git_hooks::pre_commit::SecretPatternGuard::scan_text(&rel, &content)
        {
            return Err(format!(
                "Security gate blocked merge: {reason} detected in `{rel}`. Move credentials to environment variables and `.env.example`."
            ));
        }
    }
    Ok(())
}

/// Syntax-check `.js` / `.mjs` files via `node --check` when `node` is available so static
/// HTML/JS apps and Node servers without a test script still fail fast on syntax errors.
pub fn check_worktree_js_syntax(wt_dir: &Path) -> Result<(), String> {
    let Some(node_bin) = find_executable(&["node"]) else {
        return Ok(());
    };
    let files = collect_project_file_tree(wt_dir, 240);
    let mut checked = 0usize;
    for rel in files {
        if !(rel.ends_with(".js") || rel.ends_with(".mjs") || rel.ends_with(".cjs")) {
            continue;
        }
        if rel.ends_with(".min.js") {
            continue;
        }
        checked += 1;
        if checked > 40 {
            break;
        }
        let full = wt_dir.join(&rel);
        let Ok(out) = std::process::Command::new(&node_bin)
            .args(["--check", &full.display().to_string()])
            .current_dir(wt_dir)
            .output()
        else {
            continue;
        };
        if !out.status.success() {
            let stderr = String::from_utf8_lossy(&out.stderr);
            let tail: Vec<&str> = stderr.lines().take(20).collect();
            return Err(format!(
                "JavaScript syntax check (`node --check {rel}`) failed:\n{}",
                tail.join("\n")
            ));
        }
    }
    Ok(())
}

fn package_json_has_script(wt_dir: &Path, script_name: &str) -> bool {
    let Ok(raw) = fs::read_to_string(wt_dir.join("package.json")) else {
        return false;
    };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return false;
    };
    v.get("scripts")
        .and_then(|s| s.get(script_name))
        .and_then(|s| s.as_str())
        .is_some_and(|s| !s.trim().is_empty())
}

async fn run_repo_verification_gate(
    mission_id: &str,
    repo_name: &str,
    wt_dir: &Path,
) -> Result<(), String> {
    use tokio::process::Command as TokioCommand;

    // Layer 1: Secret-leak security gate (reuses chump-git-hooks SecretPatternGuard).
    {
        let dir_cl = wt_dir.to_path_buf();
        let secret_res = tokio::task::spawn_blocking(move || scan_worktree_for_secrets(&dir_cl))
            .await
            .map_err(|e| format!("Secret scan task failed: {e}"))?;
        if let Err(err) = secret_res {
            push_live_log(mission_id, format!("✗ {err}"));
            return Err(err);
        }
    }

    // Layer 2: JavaScript/ESM syntax verification (`node --check`).
    {
        let dir_cl = wt_dir.to_path_buf();
        let syntax_res = tokio::task::spawn_blocking(move || check_worktree_js_syntax(&dir_cl))
            .await
            .map_err(|e| format!("JS syntax check task failed: {e}"))?;
        if let Err(err) = syntax_res {
            push_live_log(mission_id, format!("✗ {err}"));
            return Err(err);
        }
    }

    let path_env = expanded_path_env();

    // Layer 3: Production build verification (`npm run build`) when package.json defines `build`.
    if wt_dir.join("package.json").exists() && package_json_has_script(wt_dir, "build") {
        let npm_bin = find_executable(&["npm"]).unwrap_or_else(|| PathBuf::from("npm"));
        push_live_log(mission_id, "▶ Running build gate: npm run build");
        let mut build_cmd = TokioCommand::new(&npm_bin);
        build_cmd
            .args(["run", "build"])
            .current_dir(wt_dir)
            .env("PATH", &path_env)
            .kill_on_drop(true);
        match tokio::time::timeout(Duration::from_secs(240), build_cmd.output()).await {
            Err(_) => {
                return Err("Build gate `npm run build` timed out after 4 minutes".to_string());
            }
            Ok(Err(e)) => {
                return Err(format!("Failed to execute `npm run build`: {e}"));
            }
            Ok(Ok(out)) if !out.status.success() => {
                let combined = format!(
                    "{}\n{}",
                    String::from_utf8_lossy(&out.stdout),
                    String::from_utf8_lossy(&out.stderr)
                );
                let tail: Vec<&str> = combined
                    .lines()
                    .rev()
                    .take(35)
                    .collect::<Vec<_>>()
                    .into_iter()
                    .rev()
                    .collect();
                let snippet = tail.join("\n");
                push_live_log(mission_id, format!("✗ Build failed:\n{snippet}"));
                return Err(format!("Build gate `npm run build` failed:\n{snippet}"));
            }
            Ok(Ok(_)) => {
                push_live_log(mission_id, "✓ Build gate `npm run build` passed.");
            }
        }
    }

    let local_venv_pytest = wt_dir.join(".venv").join("bin").join("pytest");

    // Layer 4: Automated test suite execution.
    let check_cmd: Option<(PathBuf, Vec<String>, String)> = if wt_dir.join("Cargo.toml").exists() {
        Some((
            find_executable(&["cargo"]).unwrap_or_else(|| PathBuf::from("cargo")),
            vec!["test".to_string(), "--quiet".to_string()],
            "cargo test --quiet".to_string(),
        ))
    } else if wt_dir.join("package.json").exists() {
        Some((
            find_executable(&["npm"]).unwrap_or_else(|| PathBuf::from("npm")),
            vec!["test".to_string(), "--if-present".to_string()],
            "npm test --if-present".to_string(),
        ))
    } else if wt_dir.join("go.mod").exists() {
        Some((
            find_executable(&["go"]).unwrap_or_else(|| PathBuf::from("go")),
            vec!["test".to_string(), "./...".to_string()],
            "go test ./...".to_string(),
        ))
    } else if wt_dir.join("pyproject.toml").exists() || wt_dir.join("pytest.ini").exists() {
        if local_venv_pytest.is_file() {
            Some((
                local_venv_pytest,
                vec!["-q".to_string()],
                ".venv/bin/pytest -q".to_string(),
            ))
        } else if wt_dir.join("poetry.lock").exists() {
            if let Some(poetry) = find_executable(&["poetry"]) {
                let _ = TokioCommand::new(&poetry)
                    .args(["install", "--no-interaction", "--quiet"])
                    .current_dir(wt_dir)
                    .env("PATH", &path_env)
                    .output()
                    .await;
                Some((
                    poetry,
                    vec!["run".to_string(), "pytest".to_string(), "-q".to_string()],
                    "poetry run pytest -q".to_string(),
                ))
            } else {
                find_executable(&["pytest"])
                    .map(|p| (p, vec!["-q".to_string()], "pytest -q".to_string()))
            }
        } else if wt_dir.join("uv.lock").exists() {
            if let Some(uv) = find_executable(&["uv"]) {
                Some((
                    uv,
                    vec!["run".to_string(), "pytest".to_string(), "-q".to_string()],
                    "uv run pytest -q".to_string(),
                ))
            } else {
                find_executable(&["pytest"])
                    .map(|p| (p, vec!["-q".to_string()], "pytest -q".to_string()))
            }
        } else {
            find_executable(&["pytest"])
                .map(|p| (p, vec!["-q".to_string()], "pytest -q".to_string()))
        }
    } else {
        None
    };

    let Some((bin, args, display_label)) = check_cmd else {
        push_live_log(
            mission_id,
            "✓ Verification check: secrets clean, syntax checked, git diff verified.",
        );
        return Ok(());
    };

    push_live_log(
        mission_id,
        format!("▶ Running verification gate: {display_label}"),
    );

    let mut cmd = TokioCommand::new(&bin);
    cmd.args(&args)
        .current_dir(wt_dir)
        .env("PATH", &path_env)
        .kill_on_drop(true);
    if wt_dir.join("Cargo.toml").exists() {
        cmd.env("CARGO_TARGET_DIR", shared_cargo_target_dir(repo_name));
    }
    let res = tokio::time::timeout(Duration::from_secs(300), cmd.output()).await;
    match res {
        Err(_) => Err(format!(
            "Verification gate `{display_label}` timed out after 5 minutes"
        )),
        Ok(Err(e)) => Err(format!("Failed to execute `{display_label}`: {e}")),
        Ok(Ok(out)) if out.status.success() => {
            push_live_log(
                mission_id,
                format!("✓ Verification gate `{display_label}` passed."),
            );
            Ok(())
        }
        Ok(Ok(out)) => {
            let combined = format!(
                "{}\n{}",
                String::from_utf8_lossy(&out.stdout),
                String::from_utf8_lossy(&out.stderr)
            );
            let tail: Vec<&str> = combined
                .lines()
                .rev()
                .take(35)
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect();
            let snippet = tail.join("\n");
            push_live_log(mission_id, format!("✗ Verification failed:\n{snippet}"));
            Err(format!(
                "Verification gate `{display_label}` failed:\n{snippet}"
            ))
        }
    }
}

// ── Live Studio Preview, Follow-Up Chat & Project Info (PRODUCT-378) ────────

#[derive(Debug, Deserialize)]
pub struct FollowupRequest {
    pub message: String,
    #[serde(default)]
    pub auto_run: Option<bool>,
}

fn is_launch_intent(msg: &str) -> bool {
    let norm: String = msg
        .trim()
        .to_ascii_lowercase()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || c.is_ascii_whitespace())
        .collect();
    matches!(
        norm.trim(),
        "build"
            | "build it"
            | "start"
            | "start building"
            | "ship it"
            | "go"
            | "go ahead"
            | "looks good"
            | "looks good build it"
            | "lets build"
            | "lets build it"
            | "lgtm"
            | "approve"
    )
}

/// POST /api/missions/{id}/followup — append a conversational follow-up request & run it.
pub async fn handle_mission_followup(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
    Json(body): Json<FollowupRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    if !validate_mission_id(&id) {
        return Err(api_err(StatusCode::BAD_REQUEST, "invalid mission id"));
    }
    let msg = body.message.trim();
    if msg.is_empty() {
        return Err(api_err(
            StatusCode::UNPROCESSABLE_ENTITY,
            "Enter a message describing what to build or change.",
        ));
    }

    let root = missions_root_dir();
    let (mut pm, mut meta) =
        load_mission_pair(&root, &id).map_err(|_| api_err(StatusCode::NOT_FOUND, "not found"))?;

    // Natural-language launch trigger when user types "build it" / "start building" on a draft!
    if meta.status == "draft" && is_launch_intent(msg) {
        let ts = now_iso();
        let repo_dir = PathBuf::from(&meta.repo_path);
        if meta.repo_mode == "new" {
            ensure_greenfield_repo_initialized(&repo_dir, &meta)
                .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e))?;
        }
        if let Ok(mut p) = paused_missions().lock() {
            p.remove(&id);
        }
        meta.thread.push(MissionTurn {
            role: "user".to_string(),
            text: msg.to_string(),
            ts: ts.clone(),
        });
        meta.thread.push(MissionTurn {
            role: "assistant".to_string(),
            text: "Starting the build now — laying the Steel Thread first, then parallel bricks."
                .to_string(),
            ts: ts.clone(),
        });
        meta.status = "running".to_string();
        meta.updated_at = ts;
        save_mission_pair(&root, &pm, &meta)
            .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
        spawn_mission_runner_if_idle(id.clone());
        return Ok(Json(serde_json::json!({
            "ok": true,
            "mission": format_mission_view(&pm, &meta),
        })));
    }

    // Fast Draft Refinement Loop (~4-6s, zero git churn):
    // While in `draft` (before Start Building), chat messages iterate on the Blueprint & Plan!
    if meta.status == "draft" && body.auto_run != Some(true) {
        let combined_vision = if meta.vision.trim().is_empty() {
            msg.to_string()
        } else {
            format!("{}\n\nRefinement: {msg}", meta.vision.trim())
        };
        let repo_dir = PathBuf::from(&meta.repo_path);
        let (scan_opt, repo_has_ui) = if meta.repo_mode == "existing"
            && repo_dir.join(".git").exists()
        {
            let s = scan_existing_repo(&repo_dir);
            let ui = detect_static_web_root(&repo_dir).is_some() || has_npm_dev_script(&repo_dir);
            (Some(s), ui)
        } else {
            (None, true)
        };
        let (_wnum, prior_waves) = if meta.repo_mode == "existing" {
            prior_waves_digest(&root, &meta.repo_path)
        } else {
            (1, None)
        };
        let existing_bp = fs::read_to_string(blueprint_path_for(&root, &id)).ok();

        let default_kind = infer_artifact_kind(&meta.repo_mode, &combined_vision, repo_has_ui);
        let plan = synthesize_mission_plan(
            &meta.repo_name,
            &meta.repo_mode,
            &combined_vision,
            scan_opt.as_ref(),
            prior_waves.as_deref(),
            default_kind,
        )
        .await;

        let ts = now_iso();
        if meta.thread.is_empty() && !meta.vision.trim().is_empty() {
            meta.thread.push(MissionTurn {
                role: "user".to_string(),
                text: meta.vision.trim().to_string(),
                ts: meta.created_at.clone(),
            });
        }
        meta.thread.push(MissionTurn {
            role: "user".to_string(),
            text: msg.to_string(),
            ts: ts.clone(),
        });
        meta.thread.push(MissionTurn {
            role: "assistant".to_string(),
            text: format!(
                "Updated build plan — applying your instruction to the interactive prototype now: {}",
                plan.summary
            ),
            ts: ts.clone(),
        });
        meta.title = plan.title.clone();
        meta.vision = combined_vision.clone();
        meta.summary = plan.summary.clone();
        meta.artifact_kind = plan.artifact_kind.clone();
        meta.prototype_generating = true;
        meta.contract_notes = plan.contract_notes.clone();
        meta.steps = plan.steps.clone();
        meta.updated_at = ts;

        let refreshed_pm = build_persistent_mission_from_meta(&meta);
        save_mission_pair(&root, &refreshed_pm, &meta)
            .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

        spawn_background_prototype_task(
            id.clone(),
            meta.repo_name.clone(),
            meta.repo_mode.clone(),
            combined_vision,
            plan.artifact_kind,
            plan.title,
            plan.summary,
            plan.contract_notes,
            plan.steps,
            scan_opt,
            existing_bp,
            Some(msg.to_string()),
        );

        return Ok(Json(serde_json::json!({
            "ok": true,
            "mission": format_mission_view(&refreshed_pm, &meta),
        })));
    }

    let next_seq = meta.steps.iter().map(|s| s.sequence).max().unwrap_or(0) + 1;
    let step_id = format!("step-{next_seq:02}");
    let first_line = msg.lines().next().unwrap_or(msg).trim();
    let short_title: String = first_line.chars().take(96).collect();

    let step_meta = MissionStepMeta {
        id: step_id.clone(),
        sequence: next_seq,
        enabled: true,
        title: short_title.clone(),
        layer: "L3".to_string(),
        effort: "m".to_string(),
        phase_role: "brick".to_string(),
        specialist_role: "Staff Full-Stack Engineer".to_string(),
        parallel_group: 0,
        description: msg.to_string(),
        done_criterion: "Requested behavior is implemented cleanly and existing checks pass."
            .to_string(),
        decision_question: None,
        decision_options: Vec::new(),
        decision_answer: None,
        gap_id: None,
        commit_sha: None,
        pr_url: None,
        diff_stat: None,
        harness_used: None,
        repair_attempts: 0,
        error: None,
        started_at: None,
        completed_at: None,
        log_tail: Vec::new(),
    };

    pm.mission.objectives.push(Objective {
        id: step_id,
        description: short_title.clone(),
        resource_cost: 12_000,
        duration_secs: 600,
        target: None,
        sequence: next_seq,
    });
    pm.mission.version += 1;
    meta.steps.push(step_meta);
    let ts_turn = now_iso();
    meta.thread.push(MissionTurn {
        role: "user".to_string(),
        text: msg.to_string(),
        ts: ts_turn.clone(),
    });
    meta.thread.push(MissionTurn {
        role: "assistant".to_string(),
        text: format!("Added step {next_seq}: {short_title}"),
        ts: ts_turn,
    });

    let should_run = body.auto_run.unwrap_or(meta.status != "draft");
    if should_run {
        let repo_dir = PathBuf::from(&meta.repo_path);
        if meta.repo_mode == "new" {
            ensure_greenfield_repo_initialized(&repo_dir, &meta)
                .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e))?;
        }
        if let Ok(mut p) = paused_missions().lock() {
            p.remove(&id);
        }
        meta.status = "running".to_string();
    }

    meta.updated_at = now_iso();
    save_mission_pair(&root, &pm, &meta)
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    if should_run {
        spawn_mission_runner_if_idle(id.clone());
    }

    Ok(Json(serde_json::json!({
        "ok": true,
        "mission": format_mission_view(&pm, &meta),
    })))
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RunnableWebCommand {
    pub script: String,
    pub pass_vite_flags: bool,
    pub is_hmr_dev: bool,
}

struct RunningDevServer {
    port: u16,
    head_sha: String,
    is_hmr_dev: bool,
    child: std::process::Child,
    logs: Arc<Mutex<Vec<String>>>,
    last_error: Arc<Mutex<Option<String>>>,
}

#[derive(Clone, Debug, Default)]
struct DevServerDiagnostics {
    logs: Vec<String>,
    error: Option<String>,
}

fn dev_servers() -> &'static Mutex<HashMap<String, RunningDevServer>> {
    static MAP: OnceLock<Mutex<HashMap<String, RunningDevServer>>> = OnceLock::new();
    MAP.get_or_init(|| Mutex::new(HashMap::new()))
}

fn dev_server_last_diagnostics() -> &'static Mutex<HashMap<String, DevServerDiagnostics>> {
    static MAP: OnceLock<Mutex<HashMap<String, DevServerDiagnostics>>> = OnceLock::new();
    MAP.get_or_init(|| Mutex::new(HashMap::new()))
}

fn looks_like_runtime_error_line(line: &str) -> bool {
    let l = line.trim();
    if l.is_empty() {
        return false;
    }
    l.contains("SyntaxError:")
        || l.contains("ReferenceError:")
        || l.contains("TypeError:")
        || l.contains("RangeError:")
        || l.contains("Error: Cannot find module")
        || l.contains("ERR_MODULE_NOT_FOUND")
        || l.contains("EADDRINUSE")
        || l.contains("UnhandledPromiseRejection")
        || l.contains("FATAL ERROR")
        || l.contains("Failed to resolve import")
        || l.contains("Pre-transform error:")
        || l.contains("Internal server error:")
}

fn push_dev_server_log_line(
    logs: &Arc<Mutex<Vec<String>>>,
    last_error: &Arc<Mutex<Option<String>>>,
    prefix: &str,
    line: String,
) {
    let trimmed = line.trim_end();
    if trimmed.is_empty() {
        return;
    }
    let formatted = if prefix.is_empty() {
        trimmed.to_string()
    } else {
        format!("{prefix}{trimmed}")
    };
    if looks_like_runtime_error_line(trimmed) {
        if let Ok(mut err_g) = last_error.lock() {
            *err_g = Some(trimmed.chars().take(400).collect());
        }
    }
    if let Ok(mut g) = logs.lock() {
        g.push(formatted);
        if g.len() > 60 {
            let drain = g.len() - 60;
            g.drain(0..drain);
        }
    }
}

fn stop_running_dev_server(mut srv: RunningDevServer) {
    let pid = srv.child.id();
    let _ = chump_pal::process::terminate_process_group(pid, false);
    let _ = srv.child.kill();
    let _ = srv.child.wait();
}

fn snapshot_dev_server_diagnostics(repo_key: &str) -> DevServerDiagnostics {
    if let Ok(mut map) = dev_servers().lock() {
        if let Some(srv) = map.get_mut(repo_key) {
            let logs = srv.logs.lock().ok().map(|g| g.clone()).unwrap_or_default();
            let mut err = srv.last_error.lock().ok().and_then(|g| g.clone());
            if let Ok(Some(status)) = srv.child.try_wait() {
                if !status.success() && err.is_none() {
                    let tail = logs
                        .iter()
                        .rev()
                        .take(5)
                        .cloned()
                        .collect::<Vec<_>>()
                        .into_iter()
                        .rev()
                        .collect::<Vec<_>>()
                        .join("\n");
                    err = Some(if tail.is_empty() {
                        format!("Preview server exited unexpectedly ({status})")
                    } else {
                        format!("Preview server exited ({status}):\n{tail}")
                    });
                }
            }
            return DevServerDiagnostics { logs, error: err };
        }
    }
    dev_server_last_diagnostics()
        .lock()
        .ok()
        .and_then(|m| m.get(repo_key).cloned())
        .unwrap_or_default()
}

fn current_repo_head_sha(repo_dir: &Path) -> String {
    std::process::Command::new("git")
        .args(["rev-parse", "--short=10", "HEAD"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default()
}

fn package_json_has_external_deps(v: &serde_json::Value) -> bool {
    let has_nonempty_obj = |key: &str| {
        v.get(key)
            .and_then(|o| o.as_object())
            .is_some_and(|m| !m.is_empty())
    };
    has_nonempty_obj("dependencies") || has_nonempty_obj("devDependencies")
}

fn ensure_node_dependencies_hydrated(repo_dir: &Path) {
    let pkg = repo_dir.join("package.json");
    if !pkg.is_file() || repo_dir.join("node_modules").is_dir() {
        return;
    }
    let Ok(raw) = fs::read_to_string(&pkg) else {
        return;
    };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return;
    };
    if !package_json_has_external_deps(&v) {
        return;
    }
    let path_env = expanded_path_env();
    let has_lock = repo_dir.join("package-lock.json").is_file();
    if has_lock {
        let ci_ok = std::process::Command::new("npm")
            .args(["ci", "--prefer-offline", "--no-audit", "--no-fund"])
            .env("PATH", &path_env)
            .current_dir(repo_dir)
            .output()
            .is_ok_and(|o| o.status.success());
        if ci_ok && repo_dir.join("node_modules").is_dir() {
            return;
        }
    }
    let _ = std::process::Command::new("npm")
        .args(["install", "--prefer-offline", "--no-audit", "--no-fund"])
        .env("PATH", &path_env)
        .current_dir(repo_dir)
        .output();
}

fn resolve_allowed_project_dir(repo_name_or_path: &str) -> Option<PathBuf> {
    let projects_root = chump_pal::user_home()
        .join("Projects")
        .canonicalize()
        .ok()?;
    let candidate = if repo_name_or_path.starts_with('/') {
        PathBuf::from(repo_name_or_path)
    } else {
        projects_root.join(repo_name_or_path)
    };
    let canon = candidate.canonicalize().ok()?;
    if canon.starts_with(&projects_root) {
        return Some(canon);
    }
    if let Ok(rt) = repo_path::runtime_base().canonicalize() {
        if canon == rt {
            return Some(canon);
        }
    }
    None
}

fn detect_static_web_root(repo_dir: &Path) -> Option<(PathBuf, String)> {
    let candidates = [
        ("", "index.html"),
        ("dist", "index.html"),
        ("public", "index.html"),
        ("server/web", "index.html"),
        ("client/web", "index.html"),
        ("frontend/dist", "index.html"),
        ("frontend", "index.html"),
        ("web/site", "index.html"),
        ("web", "index.html"),
        ("app", "index.html"),
        ("docs", "index.html"),
    ];
    for (sub, entry) in candidates {
        let dir = if sub.is_empty() {
            repo_dir.to_path_buf()
        } else {
            repo_dir.join(sub)
        };
        if dir.join(entry).is_file() {
            return Some((dir, entry.to_string()));
        }
    }
    None
}

pub fn detect_runnable_web_command(repo_dir: &Path) -> Option<RunnableWebCommand> {
    let pkg = repo_dir.join("package.json");
    let raw = fs::read_to_string(pkg).ok()?;
    let v = serde_json::from_str::<serde_json::Value>(&raw).ok()?;
    let scripts = v.get("scripts")?.as_object()?;

    if let Some(dev_cmd) = scripts
        .get("dev")
        .and_then(|s| s.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let lower = dev_cmd.to_ascii_lowercase();
        let pass_vite_flags =
            lower.contains("vite") || lower.contains("astro") || lower.contains("svelte-kit");
        let is_hmr_dev = pass_vite_flags
            || lower.contains("next")
            || lower.contains("nodemon")
            || lower.contains("--watch")
            || lower.contains("tsx watch");
        return Some(RunnableWebCommand {
            script: "dev".to_string(),
            pass_vite_flags,
            is_hmr_dev,
        });
    }

    if let Some(start_cmd) = scripts
        .get("start")
        .and_then(|s| s.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let web_server_deps = [
            "express",
            "fastify",
            "koa",
            "hono",
            "next",
            "vite",
            "react",
            "vue",
            "svelte",
            "ws",
            "socket.io",
            "polka",
            "micro",
        ];
        let has_web_dep = ["dependencies", "devDependencies"].iter().any(|sec| {
            v.get(*sec)
                .and_then(|o| o.as_object())
                .is_some_and(|m| web_server_deps.iter().any(|d| m.contains_key(*d)))
        });
        let lower = start_cmd.to_ascii_lowercase();
        let has_server_entry = repo_dir.join("server.js").is_file()
            || repo_dir.join("src/server.js").is_file()
            || repo_dir.join("src/server.ts").is_file()
            || lower.contains("server")
            || lower.contains("http");
        if detect_static_web_root(repo_dir).is_some() || has_web_dep || has_server_entry {
            return Some(RunnableWebCommand {
                script: "start".to_string(),
                pass_vite_flags: false,
                is_hmr_dev: lower.contains("--watch") || lower.contains("nodemon"),
            });
        }
    }

    None
}

fn has_npm_dev_script(repo_dir: &Path) -> bool {
    detect_runnable_web_command(repo_dir).is_some()
}

fn wait_for_local_port(port: u16, max_wait_ms: u64) -> bool {
    use std::net::{SocketAddr, TcpStream};
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let step = Duration::from_millis(75);
    let mut elapsed = 0u64;
    while elapsed < max_wait_ms {
        if TcpStream::connect_timeout(&addr, Duration::from_millis(60)).is_ok() {
            return true;
        }
        std::thread::sleep(step);
        elapsed += 75;
    }
    TcpStream::connect_timeout(&addr, Duration::from_millis(60)).is_ok()
}

fn ensure_dev_server_running(canon: &Path) -> Result<Option<String>, String> {
    let Some(cmd_spec) = detect_runnable_web_command(canon) else {
        return Ok(None);
    };

    ensure_node_dependencies_hydrated(canon);
    let head_sha = current_repo_head_sha(canon);
    let key = canon.display().to_string();

    let mut reuse_port: Option<u16> = None;
    if let Ok(mut map) = dev_servers().lock() {
        if let Some(srv) = map.get_mut(&key) {
            let alive = matches!(srv.child.try_wait(), Ok(None));
            let needs_reload = !srv.is_hmr_dev && !head_sha.is_empty() && srv.head_sha != head_sha;
            if alive && !needs_reload {
                return Ok(Some(format!("http://127.0.0.1:{}/", srv.port)));
            }
            reuse_port = Some(srv.port);
            if let Some(old) = map.remove(&key) {
                stop_running_dev_server(old);
            }
        }
    }

    let mut chosen_port =
        reuse_port.filter(|&p| std::net::TcpListener::bind(("127.0.0.1", p)).is_ok());
    if chosen_port.is_none() {
        for p in 18510u16..=18590 {
            if std::net::TcpListener::bind(("127.0.0.1", p)).is_ok() {
                chosen_port = Some(p);
                break;
            }
        }
    }
    let Some(port) = chosen_port else {
        return Err("No free preview port available".to_string());
    };

    let path_env = expanded_path_env();
    let port_str = port.to_string();
    let mut cmd = std::process::Command::new("npm");
    if cmd_spec.script == "start" {
        cmd.arg("start");
    } else {
        cmd.args(["run", &cmd_spec.script]);
        if cmd_spec.pass_vite_flags {
            cmd.args(["--", "--port", &port_str, "--host", "127.0.0.1"]);
        }
    }
    cmd.env("PATH", &path_env)
        .env("PORT", &port_str)
        .env("HOST", "127.0.0.1")
        .current_dir(canon)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped());
    chump_pal::process::configure_isolated_child(&mut cmd);

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("npm {} failed: {e}", cmd_spec.script))?;

    let logs = Arc::new(Mutex::new(Vec::<String>::new()));
    let last_error = Arc::new(Mutex::new(None::<String>));
    if let Some(stdout) = child.stdout.take() {
        let logs_cl = Arc::clone(&logs);
        let err_cl = Arc::clone(&last_error);
        std::thread::spawn(move || {
            use std::io::{BufRead, BufReader};
            for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                push_dev_server_log_line(&logs_cl, &err_cl, "", line);
            }
        });
    }
    if let Some(stderr) = child.stderr.take() {
        let logs_cl = Arc::clone(&logs);
        let err_cl = Arc::clone(&last_error);
        std::thread::spawn(move || {
            use std::io::{BufRead, BufReader};
            for line in BufReader::new(stderr).lines().map_while(Result::ok) {
                push_dev_server_log_line(&logs_cl, &err_cl, "[stderr] ", line);
            }
        });
    }

    let ready = wait_for_local_port(port, 2500);
    if !ready && !matches!(child.try_wait(), Ok(None)) {
        // Give stderr reader thread a brief moment to flush crash lines.
        std::thread::sleep(Duration::from_millis(80));
        let captured_logs = logs.lock().ok().map(|g| g.clone()).unwrap_or_default();
        let captured_tail = captured_logs
            .iter()
            .rev()
            .take(12)
            .cloned()
            .collect::<Vec<_>>()
            .into_iter()
            .rev()
            .collect::<Vec<_>>()
            .join("\n");
        let err_msg = if captured_tail.is_empty() {
            format!(
                "App preview server (`npm {}`) exited before binding port {port}",
                cmd_spec.script
            )
        } else {
            format!(
                "App preview server (`npm {}`) crashed before binding port {port}:\n{captured_tail}",
                cmd_spec.script
            )
        };
        if let Ok(mut diag_map) = dev_server_last_diagnostics().lock() {
            diag_map.insert(
                key,
                DevServerDiagnostics {
                    logs: captured_logs,
                    error: Some(err_msg.clone()),
                },
            );
        }
        return Err(err_msg);
    }

    if let Ok(mut diag_map) = dev_server_last_diagnostics().lock() {
        diag_map.remove(&key);
    }
    if let Ok(mut map) = dev_servers().lock() {
        map.insert(
            key,
            RunningDevServer {
                port,
                head_sha,
                is_hmr_dev: cmd_spec.is_hmr_dev,
                child,
                logs,
                last_error,
            },
        );
    }

    Ok(Some(format!("http://127.0.0.1:{port}/")))
}

/// Collect a clean, sorted recursive list of relative file paths inside a project repo
/// using breadth-first traversal so root docs and every sibling product directory are always
/// discovered before diving deep into any single large subfolder (e.g. monorepos).
pub fn collect_project_file_tree(repo_dir: &Path, max_files: usize) -> Vec<String> {
    use std::collections::VecDeque;

    let mut out: Vec<String> = Vec::new();
    let mut queue: VecDeque<(PathBuf, usize)> = VecDeque::new();
    queue.push_back((repo_dir.to_path_buf(), 0));

    while let Some((dir, depth)) = queue.pop_front() {
        if out.len() >= max_files || depth > 6 {
            continue;
        }
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        let mut sorted: Vec<fs::DirEntry> = entries.flatten().collect();
        sorted.sort_by(|a, b| {
            a.file_name()
                .to_string_lossy()
                .to_ascii_lowercase()
                .cmp(&b.file_name().to_string_lossy().to_ascii_lowercase())
        });

        let mut files_in_dir = 0usize;
        let per_dir_cap = if depth == 0 {
            max_files
        } else if depth == 1 {
            12
        } else {
            8
        };

        for entry in sorted {
            if out.len() >= max_files {
                break;
            }
            let Ok(name) = entry.file_name().into_string() else {
                continue;
            };
            if name == ".git"
                || name == "node_modules"
                || name == "target"
                || name == ".next"
                || name == "dist"
                || name == "build"
                || name == "__pycache__"
                || name == ".venv"
                || name == ".DS_Store"
            {
                continue;
            }
            let path = entry.path();
            if path.is_symlink() {
                continue;
            }
            if path.is_dir() {
                if name.starts_with('.') && name != ".github" {
                    continue;
                }
                if depth < 6 {
                    queue.push_back((path, depth + 1));
                }
            } else if path.is_file() {
                if name.starts_with('.')
                    && name != ".env.example"
                    && name != ".gitignore"
                    && name != ".chump-qa-report.json"
                    && name != ".chump-design-review.json"
                {
                    continue;
                }
                if files_in_dir >= per_dir_cap {
                    continue;
                }
                if let Ok(rel) = path.strip_prefix(repo_dir) {
                    let s = rel.to_string_lossy().replace('\\', "/");
                    out.push(s);
                    files_in_dir += 1;
                }
            }
        }
    }

    out.sort();
    out
}

fn language_hint_for_file(rel: &str) -> &'static str {
    let ext = Path::new(rel)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match ext.as_str() {
        "rs" => "rust",
        "js" | "mjs" | "cjs" => "javascript",
        "ts" | "tsx" => "typescript",
        "jsx" => "jsx",
        "html" | "htm" => "html",
        "css" => "css",
        "json" => "json",
        "md" => "markdown",
        "py" => "python",
        "go" => "go",
        "toml" => "toml",
        "yaml" | "yml" => "yaml",
        "sh" | "bash" => "bash",
        "sql" => "sql",
        "svg" => "svg",
        _ => "text",
    }
}

/// CREDIBLE-1706: secret-bearing files are never served by the Code Inspector,
/// whatever directory they live in. Matches on the final path component only,
/// case-insensitively: dotenv files, private keys, credential stores, and
/// `*secret*` / `*credential*` config files.
pub fn is_secret_bearing_path(clean: &str) -> bool {
    let name = clean
        .rsplit('/')
        .next()
        .unwrap_or(clean)
        .to_ascii_lowercase();
    if name.is_empty() {
        return false;
    }
    let dotenv = String::from(".") + "env";
    let config_ext = [".json", ".yaml", ".yml", ".toml", ".ini", dotenv.as_str()]
        .iter()
        .any(|ext| name.ends_with(ext));
    name == dotenv
        || name.starts_with(&(dotenv.clone() + "."))
        || name.ends_with(&dotenv)
        || name.ends_with(".pem")
        || name.ends_with(".key")
        || name.ends_with(".p12")
        || name.ends_with(".pfx")
        || name.ends_with(".jks")
        || name.ends_with(".keystore")
        || name.starts_with("id_rsa")
        || name.starts_with("id_dsa")
        || name.starts_with("id_ecdsa")
        || name.starts_with("id_ed25519")
        || name == ".netrc"
        || name == ".npmrc"
        || name == ".pypirc"
        || name == ".git-credentials"
        || name == ".htpasswd"
        || name == "credentials"
        || name == "credentials.json"
        || name == "service-account.json"
        || name == "oauth-token.json"
        || config_ext && (name.contains("secret") || name.contains("credential"))
}

/// Safe canonicalized project file reader for the CEO Studio Code Inspector.
pub fn read_project_file_safe(
    repo_dir: &Path,
    rel_file: &str,
) -> Result<serde_json::Value, (StatusCode, String)> {
    let clean = rel_file.trim().trim_start_matches("./");
    if clean.is_empty()
        || clean.starts_with('/')
        || clean.contains("..")
        || clean.contains('\0')
        || clean == ".git"
        || clean.starts_with(".git/")
    {
        return Err((StatusCode::BAD_REQUEST, "Invalid file path".to_string()));
    }
    if is_secret_bearing_path(clean) {
        return Err((
            StatusCode::FORBIDDEN,
            "Secret-bearing files (dotenv, keys, credential stores) are never served".to_string(),
        ));
    }
    let canon_repo = repo_dir.canonicalize().map_err(|_| {
        (
            StatusCode::NOT_FOUND,
            "Project directory not found".to_string(),
        )
    })?;
    let target = canon_repo.join(clean);
    let canon_target = target
        .canonicalize()
        .map_err(|_| (StatusCode::NOT_FOUND, format!("File `{clean}` not found")))?;
    if !canon_target.starts_with(&canon_repo) || !canon_target.is_file() {
        return Err((
            StatusCode::FORBIDDEN,
            "Requested file is outside the project directory".to_string(),
        ));
    }
    if let Some(file_name) = canon_target.file_name().and_then(|n| n.to_str()) {
        if is_secret_bearing_path(file_name) {
            return Err((
                StatusCode::FORBIDDEN,
                "Secret-bearing files (dotenv, keys, credential stores) are never served"
                    .to_string(),
            ));
        }
    }
    let bytes = fs::read(&canon_target).map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("Read failed: {e}"),
        )
    })?;
    let size_bytes = bytes.len();
    let sample_len = bytes.len().min(1024);
    let is_binary = bytes[..sample_len].contains(&0);
    if is_binary {
        return Ok(serde_json::json!({
            "ok": true,
            "file": clean,
            "size_bytes": size_bytes,
            "binary": true,
            "truncated": false,
            "language": language_hint_for_file(clean),
            "content": null,
        }));
    }
    const MAX_BYTES: usize = 128 * 1024;
    let truncated = bytes.len() > MAX_BYTES;
    let slice = if truncated {
        &bytes[..MAX_BYTES]
    } else {
        &bytes[..]
    };
    let content = String::from_utf8_lossy(slice).to_string();
    Ok(serde_json::json!({
        "ok": true,
        "file": clean,
        "size_bytes": size_bytes,
        "binary": false,
        "truncated": truncated,
        "language": language_hint_for_file(clean),
        "content": content,
    }))
}

fn validate_git_sha_or_head(sha: &str) -> Result<String, String> {
    let trimmed = sha.trim();
    if trimmed.eq_ignore_ascii_case("HEAD") {
        return Ok("HEAD".to_string());
    }
    if trimmed.len() < 4 || trimmed.len() > 40 || !trimmed.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err("Invalid commit SHA".to_string());
    }
    Ok(trimmed.to_string())
}

/// Safe commit diff reader (`git show --stat --patch --no-color`) for CEO Studio Inspector.
pub fn read_project_commit_diff(
    repo_dir: &Path,
    sha: &str,
) -> Result<serde_json::Value, (StatusCode, String)> {
    let clean_sha = validate_git_sha_or_head(sha).map_err(|e| (StatusCode::BAD_REQUEST, e))?;
    let meta_out = std::process::Command::new("git")
        .args(["show", "-s", "--pretty=format:%h|%H|%s|%cr", &clean_sha])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git show failed: {e}"),
            )
        })?;
    if !meta_out.status.success() {
        return Err((
            StatusCode::NOT_FOUND,
            format!("Commit `{clean_sha}` not found in repository"),
        ));
    }
    let meta_line = String::from_utf8_lossy(&meta_out.stdout).trim().to_string();
    let mut parts = meta_line.splitn(4, '|');
    let short_sha = parts.next().unwrap_or(&clean_sha).to_string();
    let full_sha = parts.next().unwrap_or(&clean_sha).to_string();
    let subject = parts.next().unwrap_or("").to_string();
    let rel_time = parts.next().unwrap_or("").to_string();

    let stat_out = std::process::Command::new("git")
        .args(["show", "--stat", "--format=", &full_sha])
        .current_dir(repo_dir)
        .output()
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();

    let patch_out = std::process::Command::new("git")
        .args(["show", "--patch", "--no-color", "--format=", &full_sha])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git diff failed: {e}"),
            )
        })?;
    let raw_patch = String::from_utf8_lossy(&patch_out.stdout).to_string();
    const MAX_PATCH_CHARS: usize = 96_000;
    let truncated = raw_patch.len() > MAX_PATCH_CHARS;
    let diff: String = if truncated {
        raw_patch.chars().take(MAX_PATCH_CHARS).collect()
    } else {
        raw_patch
    };

    Ok(serde_json::json!({
        "ok": true,
        "sha": short_sha,
        "full_sha": full_sha,
        "subject": subject,
        "rel_time": rel_time,
        "stat": stat_out,
        "diff": diff,
        "truncated": truncated,
    }))
}

/// Safe non-destructive 1-click checkpoint rollback:
/// 1. Commits any dirty changes first so zero work is lost.
/// 2. Records `refs/chump-undo/<unix_ts>` pointing to current `HEAD`.
/// 3. Restores the exact git tree of `sha` (`git read-tree -u --reset <target>`) and commits it
///    as a new forward commit on the current branch (preserving full history & undoability).
pub fn rollback_project_to_sha(
    repo_dir: &Path,
    sha: &str,
) -> Result<serde_json::Value, (StatusCode, String)> {
    let clean_sha = validate_git_sha_or_head(sha).map_err(|e| (StatusCode::BAD_REQUEST, e))?;
    if !repo_dir.join(".git").exists() {
        return Err((
            StatusCode::BAD_REQUEST,
            "Repository has no git history yet".to_string(),
        ));
    }

    let _guard = git_repo_op_lock().lock().ok();
    let verify_out = std::process::Command::new("git")
        .args(["rev-parse", "--verify", &format!("{clean_sha}^{{commit}}")])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git rev-parse failed: {e}"),
            )
        })?;
    if !verify_out.status.success() {
        return Err((
            StatusCode::NOT_FOUND,
            format!("Checkpoint `{clean_sha}` does not exist"),
        ));
    }
    let target_full = String::from_utf8_lossy(&verify_out.stdout)
        .trim()
        .to_string();
    let target_short: String = target_full.chars().take(10).collect();

    // Never lose uncommitted edits before restoring a checkpoint.
    let _ = stage_and_commit_if_dirty(repo_dir, "checkpoint", "pre-restore safety snapshot");

    let head_out = std::process::Command::new("git")
        .args(["rev-parse", "HEAD"])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git rev-parse HEAD failed: {e}"),
            )
        })?;
    let prev_head = String::from_utf8_lossy(&head_out.stdout).trim().to_string();

    let ts = chrono::Utc::now().timestamp();
    let undo_ref = format!("refs/chump-undo/{ts}");
    if !prev_head.is_empty() {
        let _ = std::process::Command::new("git")
            .args(["update-ref", &undo_ref, &prev_head])
            .current_dir(repo_dir)
            .output();
    }

    let rt_out = std::process::Command::new("git")
        .args(["read-tree", "-u", "--reset", &target_full])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git read-tree failed: {e}"),
            )
        })?;
    if !rt_out.status.success() {
        return Err((
            StatusCode::INTERNAL_SERVER_ERROR,
            format!(
                "Failed to restore checkpoint tree: {}",
                String::from_utf8_lossy(&rt_out.stderr).trim()
            ),
        ));
    }

    // Check if the tree actually differs from HEAD before committing.
    let diff_cached = std::process::Command::new("git")
        .args(["diff", "--cached", "--quiet"])
        .current_dir(repo_dir)
        .status();
    if matches!(diff_cached, Ok(st) if st.success()) {
        return Ok(serde_json::json!({
            "ok": true,
            "already_at_checkpoint": true,
            "restored_sha": target_short,
            "new_head_sha": prev_head.chars().take(10).collect::<String>(),
            "undo_ref": undo_ref,
            "message": format!("Project is already identical to checkpoint {target_short}."),
        }));
    }

    let email_cfg = format!("user.email={}", resolve_github_noreply_email());
    let commit_msg =
        format!("chore(checkpoint): restore checkpoint {target_short} (backup: {undo_ref})");
    let commit_out = std::process::Command::new("git")
        .args([
            "-c",
            "user.name=Chump Mission Factory",
            "-c",
            &email_cfg,
            "commit",
            "-m",
            &commit_msg,
        ])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| {
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git commit failed: {e}"),
            )
        })?;
    if !commit_out.status.success() {
        return Err((
            StatusCode::INTERNAL_SERVER_ERROR,
            format!(
                "Checkpoint restore commit failed: {}",
                String::from_utf8_lossy(&commit_out.stderr).trim()
            ),
        ));
    }

    let new_head = current_repo_head_sha(repo_dir);
    Ok(serde_json::json!({
        "ok": true,
        "already_at_checkpoint": false,
        "restored_sha": target_short,
        "new_head_sha": new_head,
        "undo_ref": undo_ref,
        "message": format!("Restored project to checkpoint {target_short} (saved backup at {undo_ref})."),
    }))
}

#[derive(Debug, Deserialize)]
pub struct ProjectFileQuery {
    pub path: String,
    pub file: String,
}

/// GET /api/missions/file?path=...&file=... — read a single file inside ~/Projects safely.
pub async fn handle_project_file(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectFileQuery>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let file = q.file.clone();
    let res = tokio::task::spawn_blocking(move || read_project_file_safe(&canon, &file))
        .await
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    match res {
        Ok(val) => Ok(Json(val)),
        Err((status, msg)) => Err(api_err(status, msg)),
    }
}

#[derive(Debug, Deserialize)]
pub struct ProjectDiffQuery {
    pub path: String,
    pub sha: String,
}

/// GET /api/missions/diff?path=...&sha=... — view unified diff & stat for any commit SHA.
pub async fn handle_project_diff(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectDiffQuery>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let sha = q.sha.clone();
    let res = tokio::task::spawn_blocking(move || read_project_commit_diff(&canon, &sha))
        .await
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    match res {
        Ok(val) => Ok(Json(val)),
        Err((status, msg)) => Err(api_err(status, msg)),
    }
}

#[derive(Debug, Deserialize)]
pub struct ProjectRollbackRequest {
    pub path: String,
    pub sha: String,
}

/// POST /api/missions/rollback — safe 1-click checkpoint restore with automatic undo backup ref.
pub async fn handle_project_rollback(
    headers: HeaderMap,
    Json(body): Json<ProjectRollbackRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let Some(canon) = resolve_allowed_project_dir(&body.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let key = canon.display().to_string();
    let sha = body.sha.clone();
    let canon_bg = canon.clone();
    let res = tokio::task::spawn_blocking(move || rollback_project_to_sha(&canon_bg, &sha))
        .await
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    match res {
        Ok(val) => {
            // Stop any running preview server so the next reload boots on the restored checkpoint.
            if let Ok(mut map) = dev_servers().lock() {
                if let Some(old) = map.remove(&key) {
                    stop_running_dev_server(old);
                }
            }
            Ok(Json(val))
        }
        Err((status, msg)) => Err(api_err(status, msg)),
    }
}

// ── Phase 2 (PRODUCT-423): Studio Secrets, Browser QA + Screenshots & Holler Feedback ──

pub fn validate_env_key(raw: &str) -> Result<String, String> {
    let k = raw.trim();
    if k.is_empty() || k.len() > 64 {
        return Err("Secret key must be 1–64 characters".to_string());
    }
    let mut chars = k.chars();
    let Some(first) = chars.next() else {
        return Err("Secret key cannot be empty".to_string());
    };
    if !first.is_ascii_uppercase() {
        return Err(
            "Secret key must start with an uppercase ASCII letter (e.g. STRIPE_SECRET_KEY)"
                .to_string(),
        );
    }
    if !chars.all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == '_') {
        return Err("Secret key may only contain A–Z, 0–9, and underscores".to_string());
    }
    Ok(k.to_string())
}

pub fn mask_secret_value(raw: &str) -> String {
    let v = raw.trim();
    if v.is_empty() {
        return String::new();
    }
    let chars: Vec<char> = v.chars().collect();
    if chars.len() <= 8 {
        return "••••••".to_string();
    }
    let head: String = chars[..3].iter().collect();
    let tail: String = chars[chars.len() - 4..].iter().collect();
    format!("{head}••••{tail}")
}

pub fn parse_dotenv_entries(raw: &str) -> Vec<(String, String)> {
    let mut out: Vec<(String, String)> = Vec::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let cleaned = trimmed.strip_prefix("export ").unwrap_or(trimmed).trim();
        let Some((k_raw, v_raw)) = cleaned.split_once('=') else {
            continue;
        };
        let key = k_raw.trim();
        if key.is_empty() {
            continue;
        }
        let mut val = v_raw.trim().to_string();
        if (val.starts_with('"') && val.ends_with('"') && val.len() >= 2)
            || (val.starts_with('\'') && val.ends_with('\'') && val.len() >= 2)
        {
            val = val[1..val.len() - 1].to_string();
        }
        if let Some(slot) = out.iter_mut().find(|(ek, _)| ek == key) {
            slot.1 = val;
        } else {
            out.push((key.to_string(), val));
        }
    }
    out
}

fn ensure_env_gitignored(repo_dir: &Path) {
    ensure_git_info_exclude(repo_dir, &[".env", ".env.local", ".env.*.local"]);
    let gi_path = repo_dir.join(".gitignore");
    let existing = fs::read_to_string(&gi_path).unwrap_or_default();
    let has_env = existing.lines().any(|l| {
        let t = l.trim();
        t == ".env" || t == "/.env"
    });
    if !has_env {
        let mut next = existing;
        if !next.is_empty() && !next.ends_with('\n') {
            next.push('\n');
        }
        next.push_str("# Local environment secrets (never commit)\n.env\n.env.local\n");
        let _ = fs::write(&gi_path, next);
    }
}

fn format_dotenv_value(val: &str) -> String {
    let clean = val.replace(['\r', '\n'], "");
    if clean.contains(' ') || clean.contains('#') || clean.contains('"') || clean.contains('\'') {
        let escaped = clean.replace('\\', "\\\\").replace('"', "\\\"");
        format!("\"{escaped}\"")
    } else {
        clean
    }
}

/// Read project `.env` & `.env.example` metadata without ever returning plaintext secret values.
pub fn list_project_secrets(repo_dir: &Path) -> serde_json::Value {
    let env_path = repo_dir.join(".env");
    let example_path = repo_dir.join(".env.example");
    let has_env_file = env_path.is_file();
    let has_vercel_project = repo_dir.join(".vercel").join("project.json").is_file()
        || find_executable(&["vercel"]).is_some();

    let env_entries = fs::read_to_string(&env_path)
        .map(|s| parse_dotenv_entries(&s))
        .unwrap_or_default();
    let example_entries = fs::read_to_string(&example_path)
        .map(|s| parse_dotenv_entries(&s))
        .unwrap_or_default();

    let env_map: HashMap<String, String> = env_entries.iter().cloned().collect();
    let example_map: HashMap<String, String> = example_entries.iter().cloned().collect();

    let mut ordered_keys: Vec<String> = Vec::new();
    for (k, _) in &example_entries {
        if !ordered_keys.contains(k) {
            ordered_keys.push(k.clone());
        }
    }
    for (k, _) in &env_entries {
        if !ordered_keys.contains(k) {
            ordered_keys.push(k.clone());
        }
    }

    let mut configured_count = 0usize;
    let mut missing_required_count = 0usize;
    let mut secrets: Vec<serde_json::Value> = Vec::new();

    for key in ordered_keys {
        let raw_val = env_map.get(&key).map(String::as_str).unwrap_or("");
        let configured = !raw_val.trim().is_empty();
        let from_example = example_map.contains_key(&key);
        if configured {
            configured_count += 1;
        } else if from_example {
            missing_required_count += 1;
        }
        secrets.push(serde_json::json!({
            "key": key,
            "configured": configured,
            "masked_preview": mask_secret_value(raw_val),
            "from_example": from_example,
        }));
    }

    serde_json::json!({
        "ok": true,
        "has_env_file": has_env_file,
        "has_vercel_project": has_vercel_project,
        "configured_count": configured_count,
        "missing_required_count": missing_required_count,
        "secrets": secrets,
    })
}

/// Safely add, update, or delete a secret in `<repo>/.env` (`0o600` atomic write) while keeping
/// `.env` strictly gitignored and documenting new keys as empty placeholders in `.env.example`.
pub fn upsert_project_secret(
    repo_dir: &Path,
    raw_key: &str,
    value: Option<&str>,
    delete: bool,
) -> Result<serde_json::Value, (StatusCode, String)> {
    let key = validate_env_key(raw_key).map_err(|e| (StatusCode::BAD_REQUEST, e))?;
    ensure_env_gitignored(repo_dir);

    let env_path = repo_dir.join(".env");
    let existing = fs::read_to_string(&env_path).unwrap_or_default();
    let mut entries = parse_dotenv_entries(&existing);

    if delete {
        entries.retain(|(k, _)| k != &key);
    } else {
        let clean_val = value.unwrap_or("").trim().replace(['\r', '\n'], "");
        if clean_val.is_empty() {
            return Err((
                StatusCode::BAD_REQUEST,
                "Secret value cannot be empty (use delete to remove)".to_string(),
            ));
        }
        if let Some(slot) = entries.iter_mut().find(|(k, _)| k == &key) {
            slot.1 = clean_val;
        } else {
            entries.push((key.clone(), clean_val));
        }

        // Document the key name (never the secret value) in `.env.example`.
        let ex_path = repo_dir.join(".env.example");
        let ex_existing = fs::read_to_string(&ex_path).unwrap_or_default();
        let ex_entries = parse_dotenv_entries(&ex_existing);
        if !ex_entries.iter().any(|(k, _)| k == &key) {
            let mut next_ex = ex_existing;
            if !next_ex.is_empty() && !next_ex.ends_with('\n') {
                next_ex.push('\n');
            }
            next_ex.push_str(&format!("{key}=\n"));
            let _ = fs::write(&ex_path, next_ex);
        }
    }

    let mut out_body = String::from("# Managed by Chump Studio Secrets (gitignored)\n");
    for (k, v) in &entries {
        out_body.push_str(&format!("{k}={}\n", format_dotenv_value(v)));
    }

    let tmp_path = repo_dir.join(format!(".env.chump.tmp.{}", std::process::id()));
    fs::write(&tmp_path, out_body.as_bytes()).map_err(|e| {
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("Failed to write .env: {e}"),
        )
    })?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp_path, fs::Permissions::from_mode(0o600));
    }
    fs::rename(&tmp_path, &env_path).map_err(|e| {
        let _ = fs::remove_file(&tmp_path);
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("Failed to finalize .env: {e}"),
        )
    })?;

    Ok(list_project_secrets(repo_dir))
}

fn sync_secret_to_vercel_env(repo_dir: &Path, key: &str, value: &str) -> Result<String, String> {
    let Some(vercel_bin) = find_executable(&["vercel"]) else {
        return Err("Vercel CLI not installed".to_string());
    };
    if !repo_dir.join(".vercel").join("project.json").is_file() {
        return Err(
            "Project not linked to Vercel yet (deploy once via Publish → Vercel)".to_string(),
        );
    }
    let path_env = expanded_path_env();
    for env_target in ["preview", "production"] {
        let mut child = std::process::Command::new(&vercel_bin)
            .args(["env", "add", key, env_target, "--force"])
            .current_dir(repo_dir)
            .env("PATH", &path_env)
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .spawn()
            .map_err(|e| format!("Failed to invoke vercel env add: {e}"))?;
        if let Some(mut stdin) = child.stdin.take() {
            use std::io::Write;
            let _ = stdin.write_all(value.as_bytes());
        }
        let out = child
            .wait_with_output()
            .map_err(|e| format!("vercel env add wait error: {e}"))?;
        if !out.status.success() {
            let err_txt = String::from_utf8_lossy(&out.stderr);
            return Err(format!(
                "Vercel sync ({env_target}) failed: {}",
                err_txt.trim().chars().take(240).collect::<String>()
            ));
        }
    }
    Ok(format!("Synced {key} to Vercel preview & production"))
}

#[derive(Debug, Deserialize)]
pub struct ProjectSecretsQuery {
    pub path: String,
}

/// GET /api/missions/secrets?path=... — inspect masked `.env` & `.env.example` secrets.
pub async fn handle_project_secrets_list(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectSecretsQuery>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let val = tokio::task::spawn_blocking(move || list_project_secrets(&canon))
        .await
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    Ok(Json(val))
}

#[derive(Debug, Deserialize)]
pub struct UpsertSecretRequest {
    pub path: String,
    pub key: String,
    #[serde(default)]
    pub value: Option<String>,
    #[serde(default)]
    pub delete: bool,
    #[serde(default)]
    pub sync_vercel: bool,
}

/// POST /api/missions/secrets — safely save/delete an env secret in `.env` + optional Vercel sync.
pub async fn handle_project_secrets_upsert(
    headers: HeaderMap,
    Json(body): Json<UpsertSecretRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let Some(canon) = resolve_allowed_project_dir(&body.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let key = body.key.clone();
    let value = body.value.clone();
    let delete = body.delete;
    let sync_vercel = body.sync_vercel && !delete;
    let canon_bg = canon.clone();

    let res = tokio::task::spawn_blocking(move || {
        let mut summary = upsert_project_secret(&canon_bg, &key, value.as_deref(), delete)?;
        if sync_vercel {
            if let Some(ref val) = value {
                let validated_key = validate_env_key(&key).unwrap_or(key);
                match sync_secret_to_vercel_env(&canon_bg, &validated_key, val.trim()) {
                    Ok(msg) => {
                        summary["vercel_sync"] = serde_json::json!({ "ok": true, "message": msg });
                    }
                    Err(err) => {
                        summary["vercel_sync"] = serde_json::json!({ "ok": false, "message": err });
                    }
                }
            }
        }
        Ok::<serde_json::Value, (StatusCode, String)>(summary)
    })
    .await
    .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    match res {
        Ok(val) => Ok(Json(val)),
        Err((status, msg)) => Err(api_err(status, msg)),
    }
}

/// Discover Chrome / Chromium / Playwright headless shell for real browser QA + PNG screenshots.
pub fn find_headless_browser_binary() -> Option<PathBuf> {
    let direct_paths = [
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
        "/usr/bin/google-chrome",
        "/usr/bin/chromium",
        "/usr/bin/chromium-browser",
    ];
    for p in direct_paths {
        let pb = PathBuf::from(p);
        if pb.is_file() {
            return Some(pb);
        }
    }
    if let Some(found) = find_executable(&["google-chrome", "chromium", "chromium-browser"]) {
        return Some(found);
    }
    let home = chump_pal::user_home();
    for cache_root in [
        home.join("Library/Caches/ms-playwright"),
        home.join(".cache/ms-playwright"),
    ] {
        let Ok(entries) = fs::read_dir(&cache_root) else {
            continue;
        };
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            if !name.starts_with("chromium") {
                continue;
            }
            let base = entry.path();
            let candidates = [
                base.join("chrome-mac/Chromium.app/Contents/MacOS/Chromium"),
                base.join("chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"),
                base.join("chrome-headless-shell-mac-arm64/chrome-headless-shell"),
                base.join("chrome-linux/chrome"),
                base.join("chrome-headless-shell-linux64/chrome-headless-shell"),
            ];
            for c in candidates {
                if c.is_file() {
                    return Some(c);
                }
            }
        }
    }
    None
}

/// Pure DOM analyzer for rendered HTML returned by headless browser or HTTP smoke check.
pub fn inspect_dom_for_qa(html: &str) -> serde_json::Value {
    let lower = html.to_ascii_lowercase();
    let interactive_controls = lower.matches("<button").count()
        + lower.matches("<input").count()
        + lower.matches("<select").count()
        + lower.matches("<textarea").count()
        + lower.matches("<a ").count();

    let mut error_signals: Vec<String> = Vec::new();
    let bad_markers = [
        ("Cannot GET /", "Root route returned 404 (Cannot GET /)"),
        (
            "Internal Server Error",
            "Server rendered Internal Server Error",
        ),
        ("SyntaxError:", "JavaScript SyntaxError surfaced in DOM"),
        (
            "ReferenceError:",
            "JavaScript ReferenceError surfaced in DOM",
        ),
        ("TypeError:", "JavaScript TypeError surfaced in DOM"),
        (
            "Failed to resolve import",
            "Bundler failed to resolve module import",
        ),
        ("Pre-transform error:", "Vite pre-transform build error"),
    ];
    for (needle, msg) in bad_markers {
        if html.contains(needle) {
            error_signals.push(msg.to_string());
        }
    }

    let body_non_empty = html.trim().len() >= 40;
    let has_title = lower.contains("<title>") || lower.contains("<h1");
    serde_json::json!({
        "body_non_empty": body_non_empty,
        "has_title": has_title,
        "html_bytes": html.len(),
        "interactive_controls": interactive_controls,
        "error_signals": error_signals,
    })
}

fn artifact_urls_for_repo(canon: &Path, repo_name: &str) -> serde_json::Value {
    let art_dir = canon.join(".chump-artifacts");
    let make_url = |fname: &str| -> Option<String> {
        let p = art_dir.join(fname);
        if !p.is_file() {
            return None;
        }
        let mtime = fs::metadata(&p)
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs())
            .unwrap_or(0);
        Some(format!(
            "/api/missions/artifact/{repo_name}/{fname}?v={mtime}"
        ))
    };
    serde_json::json!({
        "desktop_screenshot": make_url("desktop.png"),
        "mobile_screenshot": make_url("mobile.png"),
    })
}

/// Run real headless Browser QA (desktop 1280×800 + mobile 390×844 screenshots + DOM audit)
/// against `target_url`, saving screenshots under `.chump-artifacts/` (git-excluded) and updating
/// `.chump-qa-report.json`.
pub async fn run_browser_qa_on_url(repo_dir: &Path, target_url: &str) -> serde_json::Value {
    let art_dir = repo_dir.join(".chump-artifacts");
    let _ = fs::create_dir_all(&art_dir);
    ensure_git_info_exclude(repo_dir, &[".chump-artifacts", ".chump-artifacts/"]);

    // Step 1: Real HTTP smoke check
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(8))
        .build()
        .unwrap_or_else(|_| reqwest::Client::new());
    let (http_status, http_body, http_err) = match client.get(target_url).send().await {
        Ok(resp) => {
            let st = resp.status().as_u16();
            let body = resp.text().await.unwrap_or_default();
            (Some(st), body, None)
        }
        Err(e) => (None, String::new(), Some(e.to_string())),
    };

    let browser_bin = find_headless_browser_binary();
    let desktop_path = art_dir.join("desktop.png");
    let mobile_path = art_dir.join("mobile.png");

    let mut mode = "http_smoke".to_string();
    let mut desktop_ok = false;
    let mut mobile_ok = false;
    let mut rendered_html = http_body.clone();

    if let Some(browser) = browser_bin {
        if http_status.is_some_and(|s| s < 500) {
            mode = "headless_chromium".to_string();
            let browser_cl = browser.clone();
            let url_cl = target_url.to_string();
            let desk_cl = desktop_path.clone();
            let mob_cl = mobile_path.clone();
            let capture = tokio::task::spawn_blocking(move || {
                let run_shot = |size: &str, out_file: &Path| -> bool {
                    let shot_arg = format!("--screenshot={}", out_file.display());
                    let size_arg = format!("--window-size={size}");
                    let status = std::process::Command::new(&browser_cl)
                        .args([
                            "--headless=new",
                            "--disable-gpu",
                            "--no-sandbox",
                            "--hide-scrollbars",
                            "--virtual-time-budget=3000",
                            &size_arg,
                            &shot_arg,
                            &url_cl,
                        ])
                        .stdout(std::process::Stdio::null())
                        .stderr(std::process::Stdio::null())
                        .status();
                    status.is_ok_and(|s| s.success()) && out_file.is_file()
                };
                let d_ok = run_shot("1280,800", &desk_cl);
                let m_ok = run_shot("390,844", &mob_cl);
                let dom = std::process::Command::new(&browser_cl)
                    .args([
                        "--headless=new",
                        "--disable-gpu",
                        "--no-sandbox",
                        "--virtual-time-budget=2500",
                        "--dump-dom",
                        &url_cl,
                    ])
                    .output()
                    .ok()
                    .filter(|o| o.status.success())
                    .map(|o| String::from_utf8_lossy(&o.stdout).to_string());
                (d_ok, m_ok, dom)
            })
            .await;

            if let Ok((d_ok, m_ok, dom_opt)) = capture {
                desktop_ok = d_ok;
                mobile_ok = m_ok;
                if let Some(dom) = dom_opt {
                    if !dom.trim().is_empty() {
                        rendered_html = dom;
                    }
                }
            }
        }
    }

    let dom_audit = inspect_dom_for_qa(&rendered_html);
    let err_signals = dom_audit
        .get("error_signals")
        .and_then(|v| v.as_array())
        .map(|a| a.len())
        .unwrap_or(0);
    let body_ok = dom_audit
        .get("body_non_empty")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let passed = http_err.is_none()
        && http_status.is_some_and(|s| (200..400).contains(&s))
        && body_ok
        && err_signals == 0;

    let browser_qa = serde_json::json!({
        "passed": passed,
        "mode": mode,
        "checked_at": now_iso(),
        "http_status": http_status,
        "http_error": http_err,
        "desktop_screenshot_captured": desktop_ok,
        "mobile_screenshot_captured": mobile_ok,
        "dom": dom_audit,
    });

    // Merge browser_qa receipt into `.chump-qa-report.json` cleanly without erasing existing fields.
    let qa_path = repo_dir.join(".chump-qa-report.json");
    let mut qa_doc = fs::read_to_string(&qa_path)
        .ok()
        .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
        .unwrap_or_else(|| {
            serde_json::json!({
                "schema": "chumpos.qa_security.v1",
                "passed": passed,
                "checks": {
                    "tests_pass": passed,
                    "secrets_clean": true,
                    "browser_qa": passed,
                },
                "findings_fixed": [],
            })
        });
    if let Some(obj) = qa_doc.as_object_mut() {
        obj.insert("browser_qa".to_string(), browser_qa.clone());
        if !passed {
            obj.insert("passed".to_string(), serde_json::Value::Bool(false));
        }
        if let Some(checks) = obj.get_mut("checks").and_then(|c| c.as_object_mut()) {
            checks.insert("browser_qa".to_string(), serde_json::Value::Bool(passed));
        }
    }
    if let Ok(bytes) = serde_json::to_vec_pretty(&qa_doc) {
        let _ = fs::write(&qa_path, bytes);
    }

    browser_qa
}

#[derive(Debug, Deserialize)]
pub struct ProjectQaRunRequest {
    pub path: String,
}

/// Run live Browser QA + desktop/mobile screenshot capture for either a runnable Node/Vite
/// dev server OR a static web app (using an ephemeral loopback static server).
async fn run_browser_qa_for_repo(canon: &Path) -> Result<(String, serde_json::Value), String> {
    if has_npm_dev_script(canon) {
        let canon_bg = canon.to_path_buf();
        let dev_url = tokio::task::spawn_blocking(move || ensure_dev_server_running(&canon_bg))
            .await
            .map_err(|e| e.to_string())??;
        if let Some(url) = dev_url {
            let qa = run_browser_qa_on_url(canon, &url).await;
            return Ok((url, qa));
        }
    }

    if let Some((web_root, entry)) = detect_static_web_root(canon) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| e.to_string())?;
        let port = listener.local_addr().map_err(|e| e.to_string())?.port();
        let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel::<()>();
        let root_cl = web_root.clone();
        let entry_cl = entry.clone();
        let router = axum::Router::new().fallback(move |uri: axum::http::Uri| {
            let root = root_cl.clone();
            let def_entry = entry_cl.clone();
            async move {
                use axum::http::header;
                use axum::response::IntoResponse;
                let rel = uri.path().trim_start_matches('/');
                if rel.contains("..") {
                    return (StatusCode::BAD_REQUEST, "bad path").into_response();
                }
                let target = if rel.is_empty() {
                    root.join(&def_entry)
                } else {
                    let p = root.join(rel);
                    if p.is_dir() {
                        p.join("index.html")
                    } else {
                        p
                    }
                };
                let (Ok(cf), Ok(cr)) = (target.canonicalize(), root.canonicalize()) else {
                    return (StatusCode::NOT_FOUND, "not found").into_response();
                };
                if !cf.starts_with(&cr) || !cf.is_file() {
                    return (StatusCode::FORBIDDEN, "forbidden").into_response();
                }
                let Ok(bytes) = fs::read(&cf) else {
                    return (StatusCode::INTERNAL_SERVER_ERROR, "read err").into_response();
                };
                let mime = mime_guess::from_path(&cf).first_or_octet_stream();
                (
                    StatusCode::OK,
                    [(header::CONTENT_TYPE, mime.as_ref().to_string())],
                    bytes,
                )
                    .into_response()
            }
        });

        let srv_handle = tokio::spawn(async move {
            let _ = axum::serve(listener, router)
                .with_graceful_shutdown(async {
                    let _ = shutdown_rx.await;
                })
                .await;
        });

        let url = format!("http://127.0.0.1:{port}/{entry}");
        let qa = run_browser_qa_on_url(canon, &url).await;
        let _ = shutdown_tx.send(());
        let _ = tokio::time::timeout(Duration::from_secs(2), srv_handle).await;
        return Ok((url, qa));
    }

    Err("No runnable web server or static index.html found to run Browser QA on.".to_string())
}

/// POST /api/missions/qa-run — run live Browser QA + capture desktop & mobile PNG screenshots.
pub async fn handle_project_qa_run(
    headers: HeaderMap,
    Json(body): Json<ProjectQaRunRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let Some(canon) = resolve_allowed_project_dir(&body.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let repo_name = canon
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project")
        .to_string();

    let (url, qa) = run_browser_qa_for_repo(&canon)
        .await
        .map_err(|e| api_err(StatusCode::UNPROCESSABLE_ENTITY, e))?;
    let artifacts = artifact_urls_for_repo(&canon, &repo_name);
    Ok(Json(serde_json::json!({
        "ok": true,
        "url_checked": url,
        "browser_qa": qa,
        "artifacts": artifacts,
    })))
}

/// GET /api/missions/artifact/{repo}/{file} — serve `.chump-artifacts/` PNG screenshots safely.
pub async fn handle_project_artifact(
    AxumPath((repo, file)): AxumPath<(String, String)>,
    headers: HeaderMap,
) -> axum::response::Response {
    use axum::http::header;
    use axum::response::IntoResponse;

    if !check_auth(&headers) {
        return (StatusCode::UNAUTHORIZED, "unauthorized").into_response();
    }
    if repo.contains("..")
        || repo.contains('/')
        || file.contains("..")
        || file.contains('/')
        || file.contains('\\')
        || file.contains('\0')
    {
        return (StatusCode::BAD_REQUEST, "invalid artifact path").into_response();
    }
    let lower = file.to_ascii_lowercase();
    if !(lower.ends_with(".png")
        || lower.ends_with(".jpg")
        || lower.ends_with(".webp")
        || lower.ends_with(".json"))
    {
        return (StatusCode::BAD_REQUEST, "unsupported artifact type").into_response();
    }
    let Some(canon_repo) = resolve_allowed_project_dir(&repo) else {
        return (StatusCode::NOT_FOUND, "project not found").into_response();
    };
    let art_root = canon_repo.join(".chump-artifacts");
    let target = art_root.join(&file);
    let (Ok(canon_file), Ok(canon_root)) = (target.canonicalize(), art_root.canonicalize()) else {
        return (StatusCode::NOT_FOUND, "artifact not found").into_response();
    };
    if !canon_file.starts_with(&canon_root) || !canon_file.is_file() {
        return (StatusCode::FORBIDDEN, "outside artifacts directory").into_response();
    }
    let Ok(bytes) = fs::read(&canon_file) else {
        return (StatusCode::INTERNAL_SERVER_ERROR, "read failed").into_response();
    };
    let mime = mime_guess::from_path(&canon_file).first_or_octet_stream();
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, mime.as_ref().to_string()),
            (header::CACHE_CONTROL, "no-store".to_string()),
        ],
        bytes,
    )
        .into_response()
}

fn resolve_project_env_var(repo_dir: &Path, key: &str) -> Option<String> {
    if let Ok(raw) = fs::read_to_string(repo_dir.join(".env")) {
        for (k, v) in parse_dotenv_entries(&raw) {
            if k == key && !v.trim().is_empty() {
                return Some(v.trim().to_string());
            }
        }
    }
    std::env::var(key)
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

pub fn detect_holler_widget_wired(repo_dir: &Path) -> bool {
    let files = collect_project_file_tree(repo_dir, 80);
    for rel in files {
        let lower = rel.to_ascii_lowercase();
        if lower.ends_with("holler.js") || lower.ends_with("holler.mjs") {
            return true;
        }
        if lower.ends_with(".html")
            || lower.ends_with(".js")
            || lower.ends_with(".jsx")
            || lower.ends_with(".tsx")
        {
            if let Ok(text) = fs::read_to_string(repo_dir.join(&rel)) {
                if text.contains("initFeedbackWidget")
                    || text.contains("HollerWidget")
                    || text.contains("feedback_events")
                {
                    return true;
                }
            }
        }
    }
    false
}

#[derive(Debug, Deserialize)]
pub struct ProjectFeedbackQuery {
    pub path: String,
}

/// GET /api/missions/feedback?path=... — stream live post-launch user feedback (Holler contract)
/// when `HOLLER_SUPABASE_URL` + `HOLLER_SERVICE_KEY` are configured in `.env` or environment.
pub async fn handle_project_feedback(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectFeedbackQuery>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let repo_name = canon
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project")
        .to_string();
    let widget_wired = detect_holler_widget_wired(&canon);
    let url_opt = resolve_project_env_var(&canon, "HOLLER_SUPABASE_URL");
    let key_opt = resolve_project_env_var(&canon, "HOLLER_SERVICE_KEY");

    let (Some(base_url), Some(service_key)) = (url_opt, key_opt) else {
        let mut missing = Vec::new();
        if resolve_project_env_var(&canon, "HOLLER_SUPABASE_URL").is_none() {
            missing.push("HOLLER_SUPABASE_URL");
        }
        if resolve_project_env_var(&canon, "HOLLER_SERVICE_KEY").is_none() {
            missing.push("HOLLER_SERVICE_KEY");
        }
        return Ok(Json(serde_json::json!({
            "ok": true,
            "configured": false,
            "widget_wired": widget_wired,
            "project": repo_name,
            "missing_keys": missing,
            "items": [],
            "setup_hint": "Add HOLLER_SUPABASE_URL and HOLLER_SERVICE_KEY in the Secrets tab to stream live user bug reports & feature ideas directly into Studio.",
        })));
    };

    let clean_base = base_url.trim_end_matches('/');
    if !(clean_base.starts_with("https://") || clean_base.starts_with("http://127.0.0.1")) {
        return Err(api_err(
            StatusCode::BAD_REQUEST,
            "HOLLER_SUPABASE_URL must start with https://",
        ));
    }

    let endpoint = format!(
        "{clean_base}/rest/v1/feedback_inbox?select=*&order=created_at.desc&limit=25&project=eq.{repo_name}"
    );
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(8))
        .build()
        .unwrap_or_else(|_| reqwest::Client::new());
    let resp = client
        .get(&endpoint)
        .header("apikey", &service_key)
        .header("Authorization", format!("Bearer {service_key}"))
        .send()
        .await;

    match resp {
        Ok(r) if r.status().is_success() => {
            let rows: Vec<serde_json::Value> = r.json().await.unwrap_or_default();
            Ok(Json(serde_json::json!({
                "ok": true,
                "configured": true,
                "widget_wired": widget_wired,
                "project": repo_name,
                "items": rows,
            })))
        }
        Ok(r) => Ok(Json(serde_json::json!({
            "ok": true,
            "configured": true,
            "widget_wired": widget_wired,
            "project": repo_name,
            "items": [],
            "error": format!("Feedback inbox returned HTTP {}", r.status().as_u16()),
        }))),
        Err(e) => Ok(Json(serde_json::json!({
            "ok": true,
            "configured": true,
            "widget_wired": widget_wired,
            "project": repo_name,
            "items": [],
            "error": format!("Feedback inbox unreachable: {e}"),
        }))),
    }
}

// ── Studio Ask Mode (PRODUCT-424): Read-Only Grounded Project Q&A ────────────

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ProjectQaTurn {
    pub role: String,
    pub text: String,
    #[serde(default)]
    pub cited_files: Vec<String>,
    #[serde(default)]
    pub ts: String,
}

fn qa_thread_path_for(root: &Path, canon_repo: &Path) -> PathBuf {
    use std::collections::hash_map::DefaultHasher;
    use std::hash::{Hash, Hasher};
    let slug = canon_repo
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project")
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .take(40)
        .collect::<String>();
    let mut hasher = DefaultHasher::new();
    canon_repo.to_string_lossy().hash(&mut hasher);
    let h = hasher.finish();
    root.join("qa").join(format!("{slug}-{h:08x}.json"))
}

fn load_project_qa_thread(root: &Path, canon_repo: &Path) -> Vec<ProjectQaTurn> {
    let p = qa_thread_path_for(root, canon_repo);
    fs::read_to_string(&p)
        .ok()
        .and_then(|s| serde_json::from_str::<Vec<ProjectQaTurn>>(&s).ok())
        .unwrap_or_default()
}

fn save_project_qa_thread(
    root: &Path,
    canon_repo: &Path,
    turns: &[ProjectQaTurn],
) -> anyhow::Result<()> {
    let dir = root.join("qa");
    fs::create_dir_all(&dir)?;
    let trimmed = if turns.len() > 30 {
        &turns[turns.len() - 30..]
    } else {
        turns
    };
    let bytes = serde_json::to_vec_pretty(trimmed)?;
    fs::write(qa_thread_path_for(root, canon_repo), bytes)?;
    Ok(())
}

/// Detect pure read-only project questions vs build/mutation instructions so CEOs asking
/// "how does auth work?" or "what's in this repo?" get an instant CTO answer instead of
/// accidentally spawning code edits or a new build wave.
pub fn is_project_question_intent(raw: &str) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return false;
    }
    let lower = trimmed.to_ascii_lowercase();

    // Explicit build / mutation imperatives ALWAYS stay in Build mode.
    let mutation_prefixes = [
        "build ",
        "create ",
        "make ",
        "add ",
        "fix ",
        "change ",
        "update ",
        "implement ",
        "refactor ",
        "remove ",
        "delete ",
        "wire ",
        "polish ",
        "deploy ",
        "ship ",
        "edit ",
        "modify ",
        "replace ",
        "upgrade ",
        "rewrite ",
        "install ",
        "scaffold ",
        "generate ",
        "design and build",
        "start building",
        "please build",
        "please add",
        "please fix",
        "please create",
        "please change",
        "please update",
        "can you build",
        "can you add",
        "can you fix",
        "can you create",
        "can you change",
        "can you update",
        "can you implement",
        "can you refactor",
        "can you remove",
        "can you wire",
        "could you build",
        "could you add",
        "could you fix",
        "could you create",
        "could you update",
        "let's build",
        "lets build",
        "let's add",
        "lets add",
        "let's fix",
        "lets fix",
    ];
    if mutation_prefixes.iter().any(|p| lower.starts_with(p)) {
        return false;
    }

    let question_prefixes = [
        "what ",
        "what's ",
        "whats ",
        "how ",
        "how's ",
        "why ",
        "where ",
        "which ",
        "who ",
        "when ",
        "is ",
        "are ",
        "does ",
        "do ",
        "did ",
        "has ",
        "have ",
        "explain ",
        "describe ",
        "summarize ",
        "summary ",
        "tell me ",
        "walk me through",
        "can you explain",
        "can you tell me",
        "can you describe",
        "can you summarize",
        "could you explain",
        "show me ",
        "list ",
        "audit ",
        "review ",
    ];
    if question_prefixes.iter().any(|p| lower.starts_with(p)) {
        return true;
    }

    trimmed.ends_with('?')
}

fn extract_question_keywords(question: &str) -> Vec<String> {
    let stop = [
        "what", "where", "when", "which", "that", "this", "with", "from", "have", "does", "about",
        "into", "your", "there", "their", "would", "could", "should", "please", "explain", "tell",
        "show", "work", "works", "working", "project", "repo", "code", "codebase", "file", "files",
        "app", "using", "used", "being", "some", "more", "most", "much", "many", "just", "like",
    ];
    let mut out: Vec<String> = Vec::new();
    for tok in question
        .split(|c: char| !c.is_ascii_alphanumeric() && c != '_' && c != '-')
        .filter(|s| s.len() >= 3)
    {
        let low = tok.to_ascii_lowercase();
        if !stop.contains(&low.as_str()) && !out.contains(&low) {
            out.push(low);
            if out.len() >= 10 {
                break;
            }
        }
    }
    out
}

fn one_line_summary_for_dir(dir: &Path) -> Option<String> {
    if let Ok(raw) = fs::read_to_string(dir.join("package.json")) {
        if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
            if let Some(desc) = v
                .get("description")
                .and_then(|d| d.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                return Some(desc.chars().take(80).collect());
            }
        }
    }
    if let Ok(raw) = fs::read_to_string(dir.join("Cargo.toml")) {
        for line in raw.lines() {
            let t = line.trim();
            if let Some(rest) = t.strip_prefix("description") {
                if let Some((_, val)) = rest.split_once('=') {
                    let clean = val.trim().trim_matches('"').trim_matches('\'').trim();
                    if !clean.is_empty() {
                        return Some(clean.chars().take(80).collect());
                    }
                }
            }
        }
    }
    for readme in ["README.md", "readme.md", "SKILL.md"] {
        if let Ok(raw) = fs::read_to_string(dir.join(readme)) {
            let mut heading = String::new();
            for line in raw.lines() {
                let t = line.trim();
                if t.is_empty()
                    || t.starts_with("![")
                    || t.starts_with("---")
                    || t.starts_with("```")
                {
                    continue;
                }
                let cleaned = t.trim_start_matches('#').trim();
                if cleaned.is_empty() {
                    continue;
                }
                if heading.is_empty() {
                    heading = cleaned.to_string();
                } else {
                    return Some(format!("{heading} — {cleaned}").chars().take(88).collect());
                }
            }
            if !heading.is_empty() {
                return Some(heading.chars().take(80).collect());
            }
        }
    }
    None
}

/// Inventory all top-level non-hidden subdirectories (products, tools, services, crates) so
/// Ask Mode sees the full breadth of monorepos & multi-product workspaces like Froogle.
pub fn summarize_top_level_subprojects(repo_dir: &Path) -> Vec<String> {
    let Ok(entries) = fs::read_dir(repo_dir) else {
        return Vec::new();
    };
    let mut dirs: Vec<(String, PathBuf)> = Vec::new();
    for entry in entries.flatten() {
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if name.starts_with('.')
            || name == "node_modules"
            || name == "target"
            || name == "dist"
            || name == "build"
            || name == "__pycache__"
            || name == ".venv"
        {
            continue;
        }
        let path = entry.path();
        if path.is_dir() && !path.is_symlink() {
            dirs.push((name, path));
        }
    }
    dirs.sort_by_key(|a| a.0.to_ascii_lowercase());

    dirs.into_iter()
        .take(120)
        .map(|(name, path)| {
            let mut tags: Vec<&'static str> = Vec::new();
            if path.join("package.json").is_file() {
                tags.push("Node/JS");
            }
            if path.join("Cargo.toml").is_file() {
                tags.push("Rust");
            }
            if path.join("pyproject.toml").is_file() || path.join("requirements.txt").is_file() {
                tags.push("Python");
            }
            if path.join("go.mod").is_file() {
                tags.push("Go");
            }
            if path.join("SKILL.md").is_file() {
                tags.push("Skill");
            }
            let tag_str = if tags.is_empty() {
                String::new()
            } else {
                format!(" [{}]", tags.join(", "))
            };
            match one_line_summary_for_dir(&path) {
                Some(desc) => format!("- `{name}/`{tag_str}: {desc}"),
                None => format!("- `{name}/`{tag_str}"),
            }
        })
        .collect()
}

/// Assemble a compact, strictly read-only context packet from the actual repo files,
/// top-level product/sub-project inventory, commits, QA/design reports, server logs,
/// masked secrets summary, and mission history.
pub fn gather_project_qa_context(repo_dir: &Path, question: &str) -> (String, Vec<String>) {
    let repo_name = repo_dir
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project");
    let scan = scan_existing_repo(repo_dir);
    let subprojects = summarize_top_level_subprojects(repo_dir);
    let tree = collect_project_file_tree(repo_dir, 180);
    let keywords = extract_question_keywords(question);

    let mut scored: Vec<(usize, String)> = Vec::new();
    let root_priority_files = [
        "README.md",
        "readme.md",
        "ROADMAP-TOOLS.md",
        "ROADMAP.md",
        "tools.json",
        "PROJECTS.md",
        "package.json",
        "Cargo.toml",
        "pyproject.toml",
        "go.mod",
        "AGENTS.md",
        "server.js",
        "src/server.js",
        "src/main.rs",
        "src/app.js",
        "index.html",
        "public/index.html",
        "web/index.html",
    ];

    // Always seed existing root overview/manifest files directly even in huge monorepos.
    // Deduplicate case-insensitively so macOS APFS does not load both `README.md` and `readme.md`.
    for rf in root_priority_files {
        let rf_low = rf.to_ascii_lowercase();
        if scored
            .iter()
            .any(|(_, existing)| existing.to_ascii_lowercase() == rf_low)
        {
            continue;
        }
        if repo_dir.join(rf).is_file() {
            let base_score = if rf.eq_ignore_ascii_case("README.md")
                || rf == "ROADMAP-TOOLS.md"
                || rf == "tools.json"
                || rf == "ROADMAP.md"
            {
                24
            } else {
                12
            };
            scored.push((base_score, rf.to_string()));
        }
    }

    for rel in &tree {
        let lower = rel.to_ascii_lowercase();
        if lower.ends_with(".lock")
            || lower.ends_with(".png")
            || lower.ends_with(".jpg")
            || lower.ends_with(".ico")
            || lower.ends_with(".woff2")
            || lower.ends_with(".svg")
        {
            continue;
        }
        let mut score = 0usize;
        for kw in &keywords {
            if lower.contains(kw) {
                score += 10;
            }
        }
        if score > 0
            && !scored
                .iter()
                .any(|(_, existing)| existing.to_ascii_lowercase() == lower)
        {
            scored.push((score, rel.clone()));
        }
    }

    // If few path-level matches were found, inspect small source files for content matches.
    let path_hits = scored
        .iter()
        .filter(|(sc, r)| *sc >= 10 && !root_priority_files.contains(&r.as_str()))
        .count();
    if path_hits < 3 && !keywords.is_empty() {
        let mut scanned = 0usize;
        for rel in &tree {
            if scanned >= 60 {
                break;
            }
            let lower = rel.to_ascii_lowercase();
            if !(lower.ends_with(".rs")
                || lower.ends_with(".js")
                || lower.ends_with(".mjs")
                || lower.ends_with(".ts")
                || lower.ends_with(".tsx")
                || lower.ends_with(".jsx")
                || lower.ends_with(".py")
                || lower.ends_with(".go")
                || lower.ends_with(".html")
                || lower.ends_with(".css")
                || lower.ends_with(".json")
                || lower.ends_with(".toml")
                || lower.ends_with(".md"))
            {
                continue;
            }
            if scored.iter().any(|(_, r)| r.to_ascii_lowercase() == lower) {
                continue;
            }
            let full = repo_dir.join(rel);
            let Ok(meta) = fs::metadata(&full) else {
                continue;
            };
            if meta.len() > 36_000 {
                continue;
            }
            scanned += 1;
            let Ok(content) = fs::read_to_string(&full) else {
                continue;
            };
            let content_low = content.to_ascii_lowercase();
            let hits: usize = keywords
                .iter()
                .filter(|kw| content_low.contains(kw.as_str()))
                .count();
            if hits > 0 {
                scored.push((hits * 6, rel.clone()));
            }
        }
    }

    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    let mut selected_files: Vec<String> = Vec::new();
    let mut excerpts = String::new();
    // Stay well inside 8192-token local models (e.g., Ollama num_ctx) while still giving
    // cloud models rich excerpts alongside the full monorepo sub-project inventory.
    const MAX_EXCERPT_BUDGET: usize = 11_000;

    for (_, rel) in scored {
        let rel_low = rel.to_ascii_lowercase();
        if selected_files
            .iter()
            .any(|s| s.to_ascii_lowercase() == rel_low)
            || excerpts.len() >= MAX_EXCERPT_BUDGET
        {
            continue;
        }
        let full = repo_dir.join(&rel);
        let Ok(raw) = fs::read_to_string(&full) else {
            continue;
        };
        let remaining = MAX_EXCERPT_BUDGET.saturating_sub(excerpts.len());
        if remaining < 300 {
            break;
        }
        let cap_for_file = if rel.eq_ignore_ascii_case("README.md")
            || rel == "ROADMAP-TOOLS.md"
            || rel == "tools.json"
        {
            3200
        } else {
            1800
        };
        let take_chars = remaining.min(cap_for_file);
        let snippet: String = raw.chars().take(take_chars).collect();
        excerpts.push_str(&format!("\n--- FILE: {rel} ---\n{snippet}\n"));
        selected_files.push(rel);
        if selected_files.len() >= 8 {
            break;
        }
    }

    let commits = std::process::Command::new("git")
        .args(["log", "-n", "10", "--pretty=format:%h %s (%cr)"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();

    let diag = snapshot_dev_server_diagnostics(&repo_dir.display().to_string());
    let secrets = list_project_secrets(repo_dir);
    let secret_keys: Vec<String> = secrets["secrets"]
        .as_array()
        .map(|arr| {
            arr.iter()
                .filter_map(|item| {
                    let k = item["key"].as_str()?;
                    let cfg = item["configured"].as_bool().unwrap_or(false);
                    Some(format!("{k} ({})", if cfg { "set" } else { "missing" }))
                })
                .take(20)
                .collect()
        })
        .unwrap_or_default();

    let qa_summary = fs::read_to_string(repo_dir.join(".chump-qa-report.json"))
        .ok()
        .map(|s| s.chars().take(1200).collect::<String>())
        .unwrap_or_default();
    let design_summary = fs::read_to_string(repo_dir.join(".chump-design-review.json"))
        .ok()
        .map(|s| s.chars().take(1000).collect::<String>())
        .unwrap_or_default();

    let mut ctx = format!(
        "Project: {repo_name} ({})\n\
         L1 Foundation Checks: {}/{} passing\n\
         Sampled Files ({} breadth-first): {}\n",
        repo_dir.display(),
        scan.l1_passed,
        scan.l1_total,
        tree.len(),
        tree.iter().take(60).cloned().collect::<Vec<_>>().join(", ")
    );
    if !subprojects.is_empty() {
        ctx.push_str(&format!(
            "\nTop-Level Sub-Projects & Directories ({} total):\n{}\n",
            subprojects.len(),
            subprojects.join("\n")
        ));
    }
    if !scan.unmet_l1.is_empty() {
        let unmet = scan
            .unmet_l1
            .iter()
            .map(|(t, why, _)| format!("- {t}: {why}"))
            .collect::<Vec<_>>()
            .join("\n");
        ctx.push_str(&format!("\nUnmet L1 Checks:\n{unmet}\n"));
    }
    if !commits.is_empty() {
        ctx.push_str(&format!("\nRecent Commits:\n{commits}\n"));
    }
    if !secret_keys.is_empty() {
        ctx.push_str(&format!(
            "\nEnvironment Keys (names/status only, never values): {}\n",
            secret_keys.join(", ")
        ));
    }
    if let Some(ref err) = diag.error {
        ctx.push_str(&format!("\nLive Preview Server Error:\n{err}\n"));
    } else if !diag.logs.is_empty() {
        let tail = diag
            .logs
            .iter()
            .rev()
            .take(10)
            .cloned()
            .collect::<Vec<_>>()
            .into_iter()
            .rev()
            .collect::<Vec<_>>()
            .join("\n");
        ctx.push_str(&format!("\nLive Preview Server Recent Logs:\n{tail}\n"));
    }
    if !qa_summary.is_empty() {
        ctx.push_str(&format!("\nQA & Security Report:\n{qa_summary}\n"));
    }
    if !design_summary.is_empty() {
        ctx.push_str(&format!("\nDesign Review Report:\n{design_summary}\n"));
    }
    if !excerpts.is_empty() {
        ctx.push_str(&format!("\nRelevant File Excerpts:{excerpts}\n"));
    }

    (ctx, selected_files)
}

fn build_offline_qa_fallback(repo_dir: &Path, question: &str, cited_files: &[String]) -> String {
    let repo_name = repo_dir
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project");
    let scan = scan_existing_repo(repo_dir);
    let subprojects = summarize_top_level_subprojects(repo_dir);
    let tree = collect_project_file_tree(repo_dir, 40);
    let files_preview = if cited_files.is_empty() {
        tree.iter().take(10).cloned().collect::<Vec<_>>().join(", ")
    } else {
        cited_files.join(", ")
    };
    let unmet = if scan.unmet_l1.is_empty() {
        "All L1 foundation checks are passing.".to_string()
    } else {
        format!(
            "Unmet checks: {}.",
            scan.unmet_l1
                .iter()
                .map(|(t, _, _)| t.as_str())
                .collect::<Vec<_>>()
                .join("; ")
        )
    };
    let sub_block = if subprojects.is_empty() {
        String::new()
    } else {
        format!(
            "\n- Top-level directories & sub-projects ({} total):\n{}\n",
            subprojects.len(),
            subprojects.join("\n")
        )
    };
    format!(
        "Read-only snapshot for `{repo_name}` (LLM provider unavailable right now, answering from local repo scan for \"{question}\"):\n\
         - Foundation status: {}/{} checks passing. {unmet}{sub_block}\n\
         - Most relevant files to inspect: {files_preview}\n\
         - Tip: Click any file chip below to inspect its exact source code, or switch to Build mode if you want the team to make changes.",
        scan.l1_passed, scan.l1_total
    )
}

#[derive(Debug, Deserialize)]
pub struct ProjectAskRequest {
    pub path: String,
    pub question: String,
    #[serde(default)]
    pub mission_id: Option<String>,
}

/// POST /api/missions/ask — read-only CTO Q&A grounded in actual repo files, commits, QA & logs.
/// NEVER edits files, NEVER creates build steps, NEVER creates new mission waves.
pub async fn handle_project_ask(
    headers: HeaderMap,
    Json(body): Json<ProjectAskRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let question = body.question.trim();
    if question.is_empty() {
        return Err(api_err(StatusCode::BAD_REQUEST, "Question cannot be empty"));
    }
    let Some(canon) = resolve_allowed_project_dir(&body.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };

    let root = missions_root_dir();
    let canon_cl = canon.clone();
    let q_cl = question.to_string();
    let (mut ctx, cited_files) =
        tokio::task::spawn_blocking(move || gather_project_qa_context(&canon_cl, &q_cl))
            .await
            .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    // Include active/recent mission wave status if this project has missions.
    let norm_canon = canon.display().to_string();
    let store = FileBackedMissionStore::new(&root);
    let mut wave_lines: Vec<String> = Vec::new();
    for id in store.list().unwrap_or_default() {
        if let Ok((pm, meta)) = load_mission_pair(&root, &id) {
            if meta.repo_path.trim_end_matches('/') == norm_canon.trim_end_matches('/')
                || body.mission_id.as_deref() == Some(id.as_str())
            {
                let step_states = meta
                    .steps
                    .iter()
                    .map(|s| {
                        let st = pm.current_state(&s.id).unwrap_or(ObjectiveState::Pending);
                        let err_s = s
                            .error
                            .as_deref()
                            .map(|e| {
                                format!(" (error: {})", e.chars().take(120).collect::<String>())
                            })
                            .unwrap_or_default();
                        format!("  - Step {} [{:?}] {}{}", s.sequence, st, s.title, err_s)
                    })
                    .collect::<Vec<_>>()
                    .join("\n");
                wave_lines.push(format!(
                    "Wave {} ({}) — {}:\n{}",
                    meta.wave_number, meta.status, meta.title, step_states
                ));
                if wave_lines.len() >= 2 {
                    break;
                }
            }
        }
    }
    if !wave_lines.is_empty() {
        ctx.push_str(&format!(
            "\nRecent Studio Mission Waves:\n{}\n",
            wave_lines.join("\n")
        ));
    }

    let mut history = load_project_qa_thread(&root, &canon);
    let system = "You are Chump's Principal CTO & Staff Engineer advisor in READ-ONLY Ask mode. \
        The founder/CEO is asking a question about their project — do NOT claim you modified any \
        files or ran any builds. Answer clearly, directly, and concisely in plain English grounded \
        strictly in the provided repository files, commits, QA/design reports, server logs, and \
        mission status. Cite exact file paths (e.g. `src/server.js`) when referencing code. If the \
        needed detail isn't in the provided excerpts, say so plainly. Keep answers scannable with \
        short paragraphs or crisp bullets, and if a follow-up code change would help, end with a \
        1-line suggestion the CEO can optionally build.";

    let mut messages: Vec<Message> = Vec::new();
    messages.push(Message {
        role: "user".to_string(),
        content: format!("Repository Ground-Truth Context:\n{ctx}"),
    });
    messages.push(Message {
        role: "assistant".to_string(),
        content: "Got it — I have inspected the repository files, commits, diagnostics, and mission status. What would you like to know?".to_string(),
    });
    for turn in history.iter().rev().take(6).rev() {
        messages.push(Message {
            role: if turn.role == "user" {
                "user".to_string()
            } else {
                "assistant".to_string()
            },
            content: turn.text.chars().take(1500).collect(),
        });
    }
    messages.push(Message {
        role: "user".to_string(),
        content: question.to_string(),
    });

    let provider = crate::provider_cascade::build_provider();
    // Give ProviderCascade enough room for a 60s primary slot timeout + fast cloud failover.
    let call = tokio::time::timeout(
        Duration::from_secs(90),
        provider.complete(messages, None, Some(3072), Some(system.to_string())),
    )
    .await;

    let answer = match call {
        Ok(Ok(resp)) => {
            let txt = resp.text.unwrap_or_default().trim().to_string();
            if txt.is_empty() {
                build_offline_qa_fallback(&canon, question, &cited_files)
            } else {
                txt
            }
        }
        _ => build_offline_qa_fallback(&canon, question, &cited_files),
    };

    let ts = now_iso();
    history.push(ProjectQaTurn {
        role: "user".to_string(),
        text: question.to_string(),
        cited_files: Vec::new(),
        ts: ts.clone(),
    });
    history.push(ProjectQaTurn {
        role: "assistant".to_string(),
        text: answer.clone(),
        cited_files: cited_files.clone(),
        ts,
    });
    let _ = save_project_qa_thread(&root, &canon, &history);

    Ok(Json(serde_json::json!({
        "ok": true,
        "mode": "ask",
        "answer": answer,
        "cited_files": cited_files,
        "qa_thread": history,
    })))
}

#[derive(Debug, Deserialize)]
pub struct ProjectAskClearQuery {
    pub path: String,
}

/// DELETE /api/missions/ask?path=... — clear persisted read-only Q&A chat history for a project.
pub async fn handle_project_ask_clear(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectAskClearQuery>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let p = qa_thread_path_for(&missions_root_dir(), &canon);
    let _ = fs::remove_file(p);
    Ok(Json(serde_json::json!({ "ok": true, "qa_thread": [] })))
}

#[derive(Debug, Deserialize)]
pub struct ProjectInfoQuery {
    pub path: String,
}

/// GET /api/missions/project-info?path=... — inspect preview capabilities, files & recent changes.
pub async fn handle_project_info(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectInfoQuery>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }

    let raw_pb = PathBuf::from(q.path.trim());
    if !raw_pb.exists() {
        let name = raw_pb
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("new-project");
        return Ok(Json(serde_json::json!({
            "exists": false,
            "name": name,
            "has_web_preview": false,
            "preview_url": null,
            "has_dev_script": false,
            "dev_server_url": null,
            "readme_excerpt": null,
            "files": [],
            "recent_commits": [],
        })));
    }

    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };
    let repo_name = canon
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project")
        .to_string();

    let static_entry = detect_static_web_root(&canon);
    let preview_url = static_entry
        .as_ref()
        .map(|(_, entry)| format!("/api/missions/preview-static/{repo_name}/{entry}"));

    let has_dev = has_npm_dev_script(&canon);
    let mut dev_boot_err: Option<String> = None;
    let dev_url = if has_dev {
        let canon_bg = canon.clone();
        match tokio::task::spawn_blocking(move || ensure_dev_server_running(&canon_bg)).await {
            Ok(Ok(url)) => url,
            Ok(Err(err)) => {
                dev_boot_err = Some(err);
                None
            }
            Err(_) => None,
        }
    } else {
        None
    };

    let diag = snapshot_dev_server_diagnostics(&canon.display().to_string());
    let dev_server_error = dev_boot_err.or(diag.error);
    let dev_server_logs = diag.logs;

    let readme_excerpt = ["README.md", "readme.md"]
        .iter()
        .find_map(|f| fs::read_to_string(canon.join(f)).ok())
        .map(|s| s.chars().take(1800).collect::<String>());

    let files = collect_project_file_tree(&canon, 150);
    let file_count = files.len();

    let qa_report: Option<serde_json::Value> =
        fs::read_to_string(canon.join(".chump-qa-report.json"))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok());
    let design_review: Option<serde_json::Value> =
        fs::read_to_string(canon.join(".chump-design-review.json"))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok());

    let mut recent_commits: Vec<serde_json::Value> = Vec::new();
    if let Ok(out) = std::process::Command::new("git")
        .args(["log", "-n", "16", "--pretty=format:%h|%H|%s|%cr"])
        .current_dir(&canon)
        .output()
    {
        if out.status.success() {
            for line in String::from_utf8_lossy(&out.stdout).lines() {
                let mut parts = line.splitn(4, '|');
                let sha = parts.next().unwrap_or("");
                let full_sha = parts.next().unwrap_or("");
                let subj = parts.next().unwrap_or("");
                let rel = parts.next().unwrap_or("");
                if !sha.is_empty() {
                    recent_commits.push(serde_json::json!({
                        "sha": sha,
                        "full_sha": full_sha,
                        "subject": subj,
                        "rel_time": rel,
                    }));
                }
            }
        }
    }

    let git_sync = inspect_git_sync_status(&canon);
    let artifacts = artifact_urls_for_repo(&canon, &repo_name);
    let secrets_doc = list_project_secrets(&canon);
    let secrets_summary = serde_json::json!({
        "configured": secrets_doc["configured_count"],
        "missing": secrets_doc["missing_required_count"],
        "has_vercel_project": secrets_doc["has_vercel_project"],
    });
    let holler_widget_wired = detect_holler_widget_wired(&canon);
    let holler_configured = resolve_project_env_var(&canon, "HOLLER_SUPABASE_URL").is_some()
        && resolve_project_env_var(&canon, "HOLLER_SERVICE_KEY").is_some();
    let qa_thread = load_project_qa_thread(&missions_root_dir(), &canon);

    Ok(Json(serde_json::json!({
        "exists": true,
        "name": repo_name,
        "has_web_preview": preview_url.is_some() || dev_url.is_some(),
        "preview_url": dev_url.clone().or(preview_url),
        "has_dev_script": has_dev,
        "dev_server_url": dev_url,
        "dev_server_error": dev_server_error,
        "dev_server_logs": dev_server_logs,
        "readme_excerpt": readme_excerpt,
        "files": files,
        "file_count": file_count,
        "qa_report": qa_report,
        "design_review": design_review,
        "artifacts": artifacts,
        "secrets_summary": secrets_summary,
        "holler": {
            "widget_wired": holler_widget_wired,
            "configured": holler_configured,
        },
        "qa_thread": qa_thread,
        "recent_commits": recent_commits,
        "git_sync": git_sync,
    })))
}

pub fn next_release_semver_tag(tags: &[String]) -> String {
    let mut best: Option<(u32, u32, u32)> = None;
    for raw in tags {
        let t = raw.trim().trim_start_matches('v').trim_start_matches('V');
        let core = t.split('-').next().unwrap_or(t);
        let mut parts = core.split('.');
        if let (Some(ma), Some(mi), Some(pa), None) = (
            parts.next().and_then(|s| s.parse::<u32>().ok()),
            parts.next().and_then(|s| s.parse::<u32>().ok()),
            parts.next().and_then(|s| s.parse::<u32>().ok()),
            parts.next(),
        ) {
            let tup = (ma, mi, pa);
            if best.is_none_or(|cur| tup > cur) {
                best = Some(tup);
            }
        }
    }
    match best {
        Some((ma, mi, pa)) => format!("v{ma}.{mi}.{}", pa.saturating_add(1)),
        None => "v0.1.0".to_string(),
    }
}

fn list_git_tags(repo_dir: &Path) -> Vec<String> {
    std::process::Command::new("git")
        .arg("tag")
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| {
            String::from_utf8_lossy(&o.stdout)
                .lines()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToString::to_string)
                .collect()
        })
        .unwrap_or_default()
}

pub fn build_git_archive_zip_bytes(repo_dir: &Path, repo_name: &str) -> Result<Vec<u8>, String> {
    let safe_prefix: String = repo_name
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
        .take(64)
        .collect();
    let prefix = if safe_prefix.is_empty() {
        "project/".to_string()
    } else {
        format!("{safe_prefix}/")
    };
    let out = std::process::Command::new("git")
        .args([
            "archive",
            "--format=zip",
            &format!("--prefix={prefix}"),
            "HEAD",
        ])
        .current_dir(repo_dir)
        .output()
        .map_err(|e| format!("git archive failed: {e}"))?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(format!("git archive failed: {stderr}"));
    }
    if out.stdout.len() < 4 || &out.stdout[..2] != b"PK" {
        return Err("git archive returned an empty or invalid zip payload".to_string());
    }
    Ok(out.stdout)
}

fn parse_github_slug_from_url(url: &str) -> Option<String> {
    let idx = url.find("github.com")?;
    let after = &url[idx + "github.com".len()..];
    let clean = after
        .trim_start_matches([':', '/'])
        .trim_end_matches('/')
        .trim_end_matches(".git");
    let parts: Vec<&str> = clean.split('/').filter(|p| !p.is_empty()).collect();
    if parts.len() == 2 {
        Some(format!("{}/{}", parts[0], parts[1]))
    } else {
        None
    }
}

pub fn ensure_git_info_exclude(repo_dir: &Path, entries: &[&str]) {
    let info_dir = repo_dir.join(".git").join("info");
    if !info_dir.exists() && fs::create_dir_all(&info_dir).is_err() {
        return;
    }
    let exclude_path = info_dir.join("exclude");
    let existing = fs::read_to_string(&exclude_path).unwrap_or_default();
    let mut lines_to_add: Vec<&str> = Vec::new();
    for entry in entries {
        if !existing.lines().any(|l| l.trim() == *entry) {
            lines_to_add.push(*entry);
        }
    }
    if lines_to_add.is_empty() {
        return;
    }
    let mut updated = existing;
    if !updated.is_empty() && !updated.ends_with('\n') {
        updated.push('\n');
    }
    for e in lines_to_add {
        updated.push_str(e);
        updated.push('\n');
    }
    let _ = fs::write(&exclude_path, updated);
}

pub fn read_saved_live_deploy_url(repo_dir: &Path) -> Option<String> {
    let raw = fs::read_to_string(repo_dir.join(".chump-live-url")).ok()?;
    let trimmed = raw.lines().next()?.trim();
    if trimmed.starts_with("https://") || trimmed.starts_with("http://") {
        Some(trimmed.to_string())
    } else {
        None
    }
}

/// Locate the real `gh` binary (preferring `/opt/homebrew/bin/gh` and `/usr/local/bin/gh`
/// over `~/.local/bin/gh` so Studio never triggers Chump's fleet `gh-shim` `.chump-locks/`
/// side effects inside user project directories).
fn find_real_gh_executable() -> Option<PathBuf> {
    for candidate in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"] {
        let p = PathBuf::from(candidate);
        if p.is_file() {
            return Some(p);
        }
    }
    find_executable(&["gh"])
}

fn resolve_github_noreply_email() -> String {
    static CACHED_NOREPLY: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    CACHED_NOREPLY
        .get_or_init(|| {
            if let Some(gh_bin) = find_real_gh_executable() {
                if let Ok(out) = std::process::Command::new(gh_bin)
                    .args([
                        "api",
                        "user",
                        "--jq",
                        r#""\(.id)+\(.login)@users.noreply.github.com""#,
                    ])
                    .stdin(std::process::Stdio::null())
                    .output()
                {
                    if out.status.success() {
                        let s = String::from_utf8_lossy(&out.stdout)
                            .trim()
                            .trim_matches('"')
                            .to_string();
                        if s.ends_with("@users.noreply.github.com") && !s.starts_with('+') {
                            return s;
                        }
                    }
                }
            }
            "chump-studio@users.noreply.github.com".to_string()
        })
        .clone()
}

pub fn configure_privacy_safe_git_identity(repo_dir: &Path, noreply_email: &str) {
    let cur_email = std::process::Command::new("git")
        .args(["config", "--local", "--get", "user.email"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();

    if !cur_email.ends_with("@users.noreply.github.com") {
        let _ = std::process::Command::new("git")
            .args(["config", "--local", "user.email", noreply_email])
            .current_dir(repo_dir)
            .output();
    }

    let cur_name = std::process::Command::new("git")
        .args(["config", "--local", "--get", "user.name"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default();
    if cur_name.is_empty() {
        let _ = std::process::Command::new("git")
            .args(["config", "--local", "user.name", "Chump Studio"])
            .current_dir(repo_dir)
            .output();
    }
}

/// Rewrite unpushed local commits so private personal emails never trigger GitHub `GH007` push rejections.
pub fn rewrite_unpushed_commits_to_noreply(
    repo_dir: &Path,
    remote_name: &str,
    branch: &str,
    noreply_email: &str,
) -> Result<(), String> {
    let remote_ref = format!("refs/remotes/{remote_name}/{branch}");
    let has_remote_branch = std::process::Command::new("git")
        .args(["rev-parse", "--verify", &remote_ref])
        .current_dir(repo_dir)
        .output()
        .is_ok_and(|o| o.status.success());

    // CREDIBLE-1707: never `--all`. A first push has no remote branch to diff
    // against, so rewrite only the current branch's history (HEAD), never every
    // ref in a user's repository.
    let rev_arg = if has_remote_branch {
        format!("{remote_name}/{branch}..HEAD")
    } else {
        "HEAD".to_string()
    };

    let safe_email: String = noreply_email
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '_' | '.' | '@'))
        .collect();
    if safe_email.is_empty() {
        return Err("invalid noreply email".to_string());
    }

    let env_filter = format!(
        "case \"$GIT_AUTHOR_EMAIL\" in *@users.noreply.github.com) ;; *) export GIT_AUTHOR_EMAIL=\"{safe_email}\" ;; esac; \
         case \"$GIT_COMMITTER_EMAIL\" in *@users.noreply.github.com) ;; *) export GIT_COMMITTER_EMAIL=\"{safe_email}\" ;; esac"
    );

    let out = std::process::Command::new("git")
        .args([
            "filter-branch",
            "-f",
            "--env-filter",
            &env_filter,
            "--",
            &rev_arg,
        ])
        .current_dir(repo_dir)
        .env("FILTER_BRANCH_SQUELCH_WARNING", "1")
        .output()
        .map_err(|e| format!("git filter-branch failed: {e}"))?;

    // Clean up `refs/original/*` backup refs left by `git filter-branch`.
    if let Ok(refs_out) = std::process::Command::new("git")
        .args(["for-each-ref", "--format=%(refname)", "refs/original/"])
        .current_dir(repo_dir)
        .output()
    {
        for r in String::from_utf8_lossy(&refs_out.stdout)
            .lines()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            let _ = std::process::Command::new("git")
                .args(["update-ref", "-d", r])
                .current_dir(repo_dir)
                .output();
        }
    }

    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(format!("Failed to rewrite private commit email: {stderr}"));
    }
    Ok(())
}

async fn push_with_gh007_auto_heal(
    repo_dir: &Path,
    remote_name: &str,
    branch_for_range: &str,
    refspec: &str,
    force_with_lease: bool,
    path_env: &str,
) -> Result<(), ApiErr> {
    use tokio::process::Command as TokioCommand;

    let mut args: Vec<String> = vec!["push".to_string(), "-u".to_string()];
    if force_with_lease {
        args.push("--force-with-lease".to_string());
    }
    args.push(remote_name.to_string());
    args.push(refspec.to_string());

    let push_out = TokioCommand::new("git")
        .args(&args)
        .current_dir(repo_dir)
        .env("PATH", path_env)
        .output()
        .await
        .map_err(|e| {
            api_err(
                StatusCode::INTERNAL_SERVER_ERROR,
                format!("git push failed: {e}"),
            )
        })?;

    if push_out.status.success() {
        return Ok(());
    }

    let stderr = String::from_utf8_lossy(&push_out.stderr).trim().to_string();
    let lower = stderr.to_ascii_lowercase();
    if lower.contains("gh007")
        || lower.contains("email privacy")
        || lower.contains("private email address")
    {
        let noreply = resolve_github_noreply_email();
        configure_privacy_safe_git_identity(repo_dir, &noreply);
        let repo_cl = repo_dir.to_path_buf();
        let rem_cl = remote_name.to_string();
        let br_cl = branch_for_range.to_string();
        let nr_cl = noreply.clone();
        let rewrite_res = tokio::task::spawn_blocking(move || {
            rewrite_unpushed_commits_to_noreply(&repo_cl, &rem_cl, &br_cl, &nr_cl)
        })
        .await
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

        if let Err(e) = rewrite_res {
            return Err(api_err(StatusCode::UNPROCESSABLE_ENTITY, e));
        }

        let retry_out = TokioCommand::new("git")
            .args(&args)
            .current_dir(repo_dir)
            .env("PATH", path_env)
            .output()
            .await
            .map_err(|e| {
                api_err(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    format!("git push retry failed: {e}"),
                )
            })?;
        if retry_out.status.success() {
            return Ok(());
        }
        let retry_err = String::from_utf8_lossy(&retry_out.stderr)
            .trim()
            .to_string();
        return Err(api_err(
            StatusCode::UNPROCESSABLE_ENTITY,
            format!("git push rejected after GH007 email auto-heal: {retry_err}"),
        ));
    }

    Err(api_err(
        StatusCode::UNPROCESSABLE_ENTITY,
        format!("git push rejected: {stderr}"),
    ))
}

fn inspect_git_sync_status(repo_dir: &Path) -> serde_json::Value {
    let branch = std::process::Command::new("git")
        .args(["rev-parse", "--abbrev-ref", "HEAD"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_else(|| "main".to_string());

    let remotes: Vec<String> = std::process::Command::new("git")
        .arg("remote")
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| {
            String::from_utf8_lossy(&o.stdout)
                .lines()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToString::to_string)
                .collect()
        })
        .unwrap_or_default();

    let remote_name = if remotes.iter().any(|r| r == "origin") {
        Some("origin".to_string())
    } else {
        remotes.first().cloned()
    };

    let remote_url = remote_name.as_ref().and_then(|rn| {
        std::process::Command::new("git")
            .args(["config", "--get", &format!("remote.{rn}.url")])
            .current_dir(repo_dir)
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
    });

    let owner_repo = remote_url
        .as_deref()
        .and_then(parse_github_slug_from_url)
        .or_else(|| parse_github_owner_repo(repo_dir));

    let ahead_commits: u32 = std::process::Command::new("git")
        .args(["rev-list", "--count", "@{u}..HEAD"])
        .current_dir(repo_dir)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| {
            String::from_utf8_lossy(&o.stdout)
                .trim()
                .parse::<u32>()
                .ok()
        })
        .or_else(|| {
            let rn = remote_name.as_deref()?;
            std::process::Command::new("git")
                .args(["rev-list", "--count", &format!("{rn}/{branch}..HEAD")])
                .current_dir(repo_dir)
                .output()
                .ok()
                .filter(|o| o.status.success())
                .and_then(|o| {
                    String::from_utf8_lossy(&o.stdout)
                        .trim()
                        .parse::<u32>()
                        .ok()
                })
        })
        .unwrap_or(0);

    let github_repo_url = owner_repo
        .as_ref()
        .map(|s| format!("https://github.com/{s}"));
    let next_release_tag = next_release_semver_tag(&list_git_tags(repo_dir));
    let live_deploy_url = read_saved_live_deploy_url(repo_dir);

    serde_json::json!({
        "branch": branch,
        "remote_name": remote_name,
        "remote_owner_repo": owner_repo,
        "github_repo_url": github_repo_url,
        "ahead_commits": ahead_commits,
        "can_push": remote_name.is_some(),
        "has_gh_cli": find_executable(&["gh"]).is_some(),
        "has_vercel_cli": find_executable(&["vercel"]).is_some(),
        "has_wrangler_cli": find_executable(&["wrangler"]).is_some(),
        "live_deploy_url": live_deploy_url,
        "next_release_tag": next_release_tag,
    })
}

/// CREDIBLE-1708: publish visibility is private unless the mode is explicitly `github_public`.
fn github_visibility_flag(mode: &str) -> &'static str {
    if mode == "github_public" {
        "--public"
    } else {
        "--private"
    }
}

/// CREDIBLE-1708: `vercel_preview` deploys a preview; only `vercel_prod` promotes to production.
fn vercel_deploy_args(mode: &str) -> Vec<&'static str> {
    if mode == "vercel_prod" {
        vec!["deploy", "--prod", "--yes"]
    } else {
        vec!["deploy", "--yes"]
    }
}

/// CREDIBLE-1708: modes that expose the tree publicly must pass the secret scan first.
fn publish_mode_needs_secret_scan(mode: &str) -> bool {
    matches!(mode, "github_public" | "vercel_preview" | "vercel_prod")
}

/// CREDIBLE-1708: only `vercel_prod` promotes the production project alias;
/// `vercel_preview` must probe and report its own preview deployment URL.
fn pick_deploy_url(mode: &str, alias_candidate: Option<String>, raw_deploy_url: String) -> String {
    if mode == "vercel_prod" {
        alias_candidate.unwrap_or(raw_deploy_url)
    } else {
        raw_deploy_url
    }
}

/// CREDIBLE-1708: classify a post-deploy HTTP probe; auth walls / failures are NOT verified.
fn classify_deploy_probe(code: u16) -> Result<(), String> {
    match code {
        200..=399 => Ok(()),
        401 | 403 => Err(format!(
            "HTTP {code} (auth wall) — deployment NOT verified publicly reachable"
        )),
        0 => Err("no HTTP response — deployment NOT verified".to_string()),
        c => Err(format!("HTTP {c} — deployment NOT verified")),
    }
}

async fn execute_project_publish(
    repo_dir: &Path,
    raw_mode: &str,
    repo_name_override: Option<&str>,
    mission_ctx: Option<&(PersistentMission, MissionMeta)>,
) -> Result<(String, String, Option<String>), ApiErr> {
    use tokio::process::Command as TokioCommand;

    if !repo_dir.join(".git").exists() {
        return Err(api_err(
            StatusCode::BAD_REQUEST,
            "Project git repository not found",
        ));
    }

    let mode = raw_mode.trim().to_ascii_lowercase();
    let path_env = expanded_path_env();
    let default_repo_name = repo_dir
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("chump-project")
        .to_string();

    if publish_mode_needs_secret_scan(&mode) {
        let dir_cl = repo_dir.to_path_buf();
        let scan = tokio::task::spawn_blocking(move || scan_worktree_for_secrets(&dir_cl))
            .await
            .map_err(|e| {
                api_err(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    format!("secret scan failed to run: {e}"),
                )
            })?;
        if let Err(finding) = scan {
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                format!("Publish refused: {finding}"),
            ));
        }
    }

    // 0. 1-Click Cloud Live Preview Deploy via Vercel (`use-vercel` preview-first doctrine, #5831).
    if mode == "vercel_preview" || mode == "vercel_prod" {
        let Some(vercel_bin) = find_executable(&["vercel"]) else {
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                "Vercel CLI (`vercel`) not found in PATH — install with `npm i -g vercel` or `brew install vercel-cli`.",
            ));
        };
        // Keep `.vercel/` link metadata and `.chump-live-url` out of git status cleanly.
        ensure_git_info_exclude(repo_dir, &[".vercel", ".vercel/", ".chump-live-url"]);

        let mut cmd = TokioCommand::new(vercel_bin);
        // `vercel_prod` deploys with `--prod --yes` (updates the production project alias);
        // `vercel_preview` deploys a preview URL without touching production.
        cmd.args(vercel_deploy_args(&mode))
            .current_dir(repo_dir)
            .env("PATH", &path_env)
            .env("CI", "1")
            .env("NO_UPDATE_NOTIFIER", "1")
            .stdin(std::process::Stdio::null());

        let out = tokio::time::timeout(std::time::Duration::from_secs(180), cmd.output())
            .await
            .map_err(|_| {
                api_err(
                    StatusCode::GATEWAY_TIMEOUT,
                    "Vercel deployment timed out after 180s.",
                )
            })?
            .map_err(|e| {
                api_err(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    format!("Failed to execute `vercel deploy`: {e}"),
                )
            })?;

        let stdout = String::from_utf8_lossy(&out.stdout).to_string();
        let stderr = String::from_utf8_lossy(&out.stderr).to_string();
        if !out.status.success() {
            let detail = if stderr.trim().is_empty() {
                stdout.trim()
            } else {
                stderr.trim()
            };
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                format!("Vercel deploy failed: {detail}"),
            ));
        }

        let raw_deploy_url = stdout
            .split_whitespace()
            .chain(stderr.split_whitespace())
            .rfind(|tok| tok.starts_with("https://"))
            .map(|tok| tok.trim_end_matches(['.', ',', ')']).to_string())
            .ok_or_else(|| {
                api_err(
                    StatusCode::UNPROCESSABLE_ENTITY,
                    "Vercel deploy succeeded but returned no https:// deployment URL.",
                )
            })?;

        // Only `vercel_prod` updates `https://<projectName>.vercel.app`; previews must keep raw_deploy_url.
        let alias_candidate = fs::read_to_string(repo_dir.join(".vercel").join("project.json"))
            .ok()
            .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
            .and_then(|v| {
                v.get("projectName")
                    .and_then(|p| p.as_str())
                    .map(|p| format!("https://{p}.vercel.app"))
            });
        let deploy_url = pick_deploy_url(&mode, alias_candidate, raw_deploy_url);

        // Verify post-deploy HTTP status (use-vercel Rule 8) — never report success on HTTP 500!
        let probe_out = TokioCommand::new("curl")
            .args([
                "-sSL",
                "-o",
                "/dev/null",
                "-w",
                "%{http_code}",
                "--max-time",
                "12",
                &deploy_url,
            ])
            .stdin(std::process::Stdio::null())
            .output()
            .await;

        {
            let code_num = probe_out
                .ok()
                .and_then(|po| {
                    String::from_utf8_lossy(&po.stdout)
                        .trim()
                        .parse::<u16>()
                        .ok()
                })
                .unwrap_or(0);
            if let Err(why) = classify_deploy_probe(code_num) {
                return Err(api_err(
                    StatusCode::UNPROCESSABLE_ENTITY,
                    format!("Vercel deployed {deploy_url}, but verification failed: {why}."),
                ));
            }
        }

        let _ = fs::write(repo_dir.join(".chump-live-url"), format!("{deploy_url}\n"));
        let sync_now = inspect_git_sync_status(repo_dir);
        let owner_repo = sync_now["remote_owner_repo"]
            .as_str()
            .map(ToString::to_string);
        let target_label = if mode == "vercel_prod" {
            "vercel-prod".to_string()
        } else {
            "vercel-preview".to_string()
        };
        return Ok((deploy_url, target_label, owner_repo));
    }

    // 1. Create a brand-new Private or Public GitHub repository via `gh repo create` and push!
    if mode == "github_private" || mode == "github_public" {
        let sync_before = inspect_git_sync_status(repo_dir);
        let cur_branch = sync_before["branch"].as_str().unwrap_or("main").to_string();

        if let Some(existing_remote) = sync_before["remote_name"].as_str() {
            // Idempotent: if origin is already wired, push the current branch cleanly (with GH007 auto-heal).
            push_with_gh007_auto_heal(
                repo_dir,
                existing_remote,
                &cur_branch,
                &cur_branch,
                false,
                &path_env,
            )
            .await?;
            let owner_repo = sync_before["remote_owner_repo"]
                .as_str()
                .map(ToString::to_string);
            let url = owner_repo
                .as_ref()
                .map(|slug| format!("https://github.com/{slug}"))
                .unwrap_or_else(|| format!("{existing_remote}/{cur_branch}"));
            return Ok((url, cur_branch, owner_repo));
        }

        let Some(gh_bin) = find_real_gh_executable() else {
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                "GitHub CLI (`gh`) is not installed on this machine — install `gh` and run `gh auth login`, or use Download .zip Archive.",
            ));
        };

        let target_slug = match repo_name_override.map(str::trim).filter(|s| !s.is_empty()) {
            Some(custom) => validate_new_repo_slug(custom)
                .map_err(|e| api_err(StatusCode::UNPROCESSABLE_ENTITY, e))?,
            None => validate_new_repo_slug(&default_repo_name)
                .unwrap_or_else(|_| "chump-app".to_string()),
        };

        let visibility_flag = github_visibility_flag(&mode);

        let desc_clean: String = mission_ctx
            .map(|(_, m)| m.summary.as_str())
            .unwrap_or("")
            .lines()
            .next()
            .unwrap_or("")
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(140)
            .collect();

        // Step 1a: Create the repository + configure `origin` (without `--push` so GH007 email
        // healing can run cleanly on the push step if needed).
        let mut gh_cmd = TokioCommand::new(&gh_bin);
        gh_cmd.args([
            "repo",
            "create",
            &target_slug,
            visibility_flag,
            "--source=.",
            "--remote=origin",
        ]);
        if !desc_clean.is_empty() {
            gh_cmd.args(["--description", &desc_clean]);
        }
        let out = gh_cmd
            .current_dir(repo_dir)
            .env("PATH", &path_env)
            .stdin(std::process::Stdio::null())
            .output()
            .await
            .map_err(|e| {
                api_err(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    format!("gh repo create failed: {e}"),
                )
            })?;

        if !out.status.success() {
            let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
            let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
            let detail = if !stderr.is_empty() { stderr } else { stdout };
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                format!("Could not create GitHub repository `{target_slug}`: {detail}"),
            ));
        }

        // Step 1b: Push current branch to `origin` with automatic GH007 private-email healing!
        push_with_gh007_auto_heal(
            repo_dir,
            "origin",
            &cur_branch,
            &cur_branch,
            false,
            &path_env,
        )
        .await?;

        let sync_after = inspect_git_sync_status(repo_dir);
        let owner_repo = sync_after["remote_owner_repo"]
            .as_str()
            .map(ToString::to_string);
        let stdout_url = String::from_utf8_lossy(&out.stdout)
            .lines()
            .map(str::trim)
            .find(|l| l.starts_with("https://github.com/"))
            .map(ToString::to_string);
        let url = stdout_url
            .or_else(|| {
                owner_repo
                    .as_ref()
                    .map(|s| format!("https://github.com/{s}"))
            })
            .unwrap_or_else(|| format!("https://github.com/{target_slug}"));
        return Ok((url, cur_branch, owner_repo));
    }

    // 2. Modes requiring an existing git remote (`push`, `pr`, `release`):
    let sync = inspect_git_sync_status(repo_dir);
    let Some(remote_name) = sync["remote_name"].as_str().map(ToString::to_string) else {
        return Err(api_err(
            StatusCode::UNPROCESSABLE_ENTITY,
            "No git remote configured yet — choose Create Private/Public GitHub Repo first.",
        ));
    };
    let cur_branch = sync["branch"].as_str().unwrap_or("main").to_string();
    let owner_repo = sync["remote_owner_repo"].as_str().map(ToString::to_string);

    if mode == "push" {
        push_with_gh007_auto_heal(
            repo_dir,
            &remote_name,
            &cur_branch,
            &cur_branch,
            false,
            &path_env,
        )
        .await?;
        let url = owner_repo
            .as_ref()
            .map(|slug| format!("https://github.com/{slug}/tree/{cur_branch}"))
            .unwrap_or_else(|| format!("{remote_name}/{cur_branch}"));
        return Ok((url, cur_branch, owner_repo));
    }

    if mode == "release" {
        let tag = next_release_semver_tag(&list_git_tags(repo_dir));
        let title_prefix = mission_ctx
            .map(|(_, m)| m.title.as_str())
            .unwrap_or(&default_repo_name);
        let release_title = format!("{title_prefix} {tag}");
        let noreply = resolve_github_noreply_email();

        let tag_out = TokioCommand::new("git")
            .args([
                "-c",
                "user.name=Chump Studio",
                "-c",
                &format!("user.email={noreply}"),
                "tag",
                "-a",
                &tag,
                "-m",
                &release_title,
            ])
            .current_dir(repo_dir)
            .env("PATH", &path_env)
            .output()
            .await
            .map_err(|e| {
                api_err(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    format!("git tag failed: {e}"),
                )
            })?;
        if !tag_out.status.success() {
            let stderr = String::from_utf8_lossy(&tag_out.stderr).trim().to_string();
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                format!("Failed to create tag `{tag}`: {stderr}"),
            ));
        }

        let _ = push_with_gh007_auto_heal(
            repo_dir,
            &remote_name,
            &cur_branch,
            &cur_branch,
            false,
            &path_env,
        )
        .await;

        let push_tag = TokioCommand::new("git")
            .args(["push", &remote_name, &tag])
            .current_dir(repo_dir)
            .env("PATH", &path_env)
            .output()
            .await
            .map_err(|e| {
                api_err(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    format!("git push tag failed: {e}"),
                )
            })?;
        if !push_tag.status.success() {
            let stderr = String::from_utf8_lossy(&push_tag.stderr).trim().to_string();
            return Err(api_err(
                StatusCode::UNPROCESSABLE_ENTITY,
                format!("Failed to push tag `{tag}`: {stderr}"),
            ));
        }

        let mut rel_url: Option<String> = None;
        if let Some(gh_bin) = find_real_gh_executable() {
            let mut gh_cmd = TokioCommand::new(gh_bin);
            gh_cmd.args([
                "release",
                "create",
                &tag,
                "--title",
                &release_title,
                "--generate-notes",
            ]);
            if let Some(ref slug) = owner_repo {
                gh_cmd.args(["--repo", slug]);
            }
            if let Ok(out) = gh_cmd
                .current_dir(repo_dir)
                .env("PATH", &path_env)
                .stdin(std::process::Stdio::null())
                .output()
                .await
            {
                let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
                if out.status.success() && stdout.starts_with("http") {
                    rel_url = stdout.lines().last().map(ToString::to_string);
                }
            }
        }
        let url = rel_url.unwrap_or_else(|| {
            owner_repo
                .as_ref()
                .map(|slug| format!("https://github.com/{slug}/releases/tag/{tag}"))
                .unwrap_or_else(|| format!("{remote_name}/tags/{tag}"))
        });
        return Ok((url, tag, owner_repo));
    }

    // Default (`pr`): push feature branch and open (or locate) a GitHub Pull Request.
    let head_short = current_repo_head_sha(repo_dir);
    let pr_branch = if let Some((_, m)) = mission_ctx {
        let short_id = m.id.trim_start_matches("msn-");
        format!("chump/wave-{}-{short_id}", m.wave_number.max(1))
    } else {
        let sfx = if head_short.is_empty() {
            "update"
        } else {
            &head_short[..head_short.len().min(7)]
        };
        format!("chump/publish-{sfx}")
    };

    push_with_gh007_auto_heal(
        repo_dir,
        &remote_name,
        &cur_branch,
        &format!("HEAD:refs/heads/{pr_branch}"),
        true,
        &path_env,
    )
    .await?;

    let (pr_title, pr_body) = if let Some((pm, m)) = mission_ctx {
        let step_bullets: String = m
            .steps
            .iter()
            .filter(|s| pm.current_state(&s.id) == Some(ObjectiveState::Completed))
            .map(|s| {
                let sha = s.commit_sha.as_deref().unwrap_or("done");
                format!("- **{}** (`{sha}`)", s.title)
            })
            .collect::<Vec<_>>()
            .join("\n");
        (
            m.title.clone(),
            format!(
                "## {} (Wave {})\n\n{}\n\n### Shipped Milestones\n{}\n",
                m.title,
                m.wave_number.max(1),
                m.summary,
                if step_bullets.is_empty() {
                    "- Completed wave verification".to_string()
                } else {
                    step_bullets
                }
            ),
        )
    } else {
        (
            format!("{default_repo_name}: Studio updates"),
            format!("Published from Chump Studio (`{pr_branch}`).\n"),
        )
    };

    let mut pr_url_opt: Option<String> = None;
    if let Some(gh_bin) = find_real_gh_executable() {
        let mut gh_cmd = TokioCommand::new(&gh_bin);
        gh_cmd.args([
            "pr", "create", "--head", &pr_branch, "--title", &pr_title, "--body", &pr_body,
        ]);
        if let Some(ref slug) = owner_repo {
            gh_cmd.args(["--repo", slug]);
        }
        if let Ok(out) = gh_cmd
            .current_dir(repo_dir)
            .env("PATH", &path_env)
            .stdin(std::process::Stdio::null())
            .output()
            .await
        {
            let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if out.status.success() && stdout.starts_with("http") {
                pr_url_opt = stdout.lines().last().map(ToString::to_string);
            } else {
                // If an open PR for this branch already exists, fetch its URL cleanly.
                let mut view_cmd = TokioCommand::new(&gh_bin);
                view_cmd.args(["pr", "view", &pr_branch, "--json", "url", "-q", ".url"]);
                if let Some(ref slug) = owner_repo {
                    view_cmd.args(["--repo", slug]);
                }
                if let Ok(vout) = view_cmd
                    .current_dir(repo_dir)
                    .env("PATH", &path_env)
                    .stdin(std::process::Stdio::null())
                    .output()
                    .await
                {
                    let vurl = String::from_utf8_lossy(&vout.stdout).trim().to_string();
                    if vout.status.success() && vurl.starts_with("http") {
                        pr_url_opt = Some(vurl);
                    }
                }
            }
        }
    }

    let url = pr_url_opt.unwrap_or_else(|| {
        owner_repo
            .as_ref()
            .map(|slug| format!("https://github.com/{slug}/compare/{pr_branch}?expand=1"))
            .unwrap_or_else(|| format!("{remote_name}/{pr_branch}"))
    });
    Ok((url, pr_branch, owner_repo))
}

fn record_publish_receipt_for_repo(
    root: &Path,
    repo_dir: &Path,
    shipped_url: &str,
    resolved_owner_repo: Option<&str>,
) {
    let norm = repo_dir.display().to_string();
    let norm_trimmed = norm.trim_end_matches('/');
    if let Ok(ids) = FileBackedMissionStore::new(root).list() {
        for mid in ids {
            if let Ok((pm, mut m)) = load_mission_pair(root, &mid) {
                if m.repo_path.trim_end_matches('/') == norm_trimmed {
                    m.shipped_remote_url = Some(shipped_url.to_string());
                    if let Some(slug) = resolved_owner_repo {
                        m.remote_owner_repo = Some(slug.to_string());
                    }
                    m.pushed_at = Some(now_iso());
                    m.updated_at = now_iso();
                    let _ = save_mission_pair(root, &pm, &m);
                }
            }
        }
    }
}

/// POST /api/missions/{id}/ship — publish/push/PR/release/create-GitHub-repo for a mission.
pub async fn handle_mission_ship(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
    Json(body): Json<ShipMissionRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    if !validate_mission_id(&id) {
        return Err(api_err(StatusCode::BAD_REQUEST, "invalid mission id"));
    }

    let root = missions_root_dir();
    let pair =
        load_mission_pair(&root, &id).map_err(|_| api_err(StatusCode::NOT_FOUND, "not found"))?;
    let repo_dir = PathBuf::from(&pair.1.repo_path);
    let mode = body.mode.trim().to_ascii_lowercase();

    let (shipped_url, target_branch, resolved_owner_repo) =
        execute_project_publish(&repo_dir, &mode, body.repo_name.as_deref(), Some(&pair)).await?;

    if !mode.starts_with("vercel") {
        record_publish_receipt_for_repo(
            &root,
            &repo_dir,
            &shipped_url,
            resolved_owner_repo.as_deref(),
        );
    }
    let (pm, meta) = load_mission_pair(&root, &id).unwrap_or(pair);

    Ok(Json(serde_json::json!({
        "ok": true,
        "mode": mode,
        "branch": target_branch,
        "url": shipped_url,
        "mission": format_mission_view(&pm, &meta),
    })))
}

/// POST /api/missions/publish — publish any Studio project (with or without an active mission ID).
pub async fn handle_project_publish(
    headers: HeaderMap,
    Json(body): Json<PublishProjectRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let Some(canon) = resolve_allowed_project_dir(&body.path) else {
        return Err(api_err(
            StatusCode::FORBIDDEN,
            "Project path outside ~/Projects",
        ));
    };

    let root = missions_root_dir();
    let mission_pair = body
        .mission_id
        .as_deref()
        .filter(|s| validate_mission_id(s))
        .and_then(|mid| load_mission_pair(&root, mid).ok());
    let mode = body.mode.trim().to_ascii_lowercase();

    let (shipped_url, target_branch, resolved_owner_repo) = execute_project_publish(
        &canon,
        &mode,
        body.repo_name.as_deref(),
        mission_pair.as_ref(),
    )
    .await?;

    if !mode.starts_with("vercel") {
        record_publish_receipt_for_repo(
            &root,
            &canon,
            &shipped_url,
            resolved_owner_repo.as_deref(),
        );
    }

    Ok(Json(serde_json::json!({
        "ok": true,
        "mode": mode,
        "branch": target_branch,
        "url": shipped_url,
        "git_sync": inspect_git_sync_status(&canon),
    })))
}

/// GET /api/missions/export-zip?path=... — download a clean git-archive `.zip` bundle of the project.
pub async fn handle_export_zip(
    headers: HeaderMap,
    axum::extract::Query(q): axum::extract::Query<ProjectInfoQuery>,
) -> axum::response::Response {
    use axum::http::header;
    use axum::response::IntoResponse;

    if !check_auth(&headers) {
        return (StatusCode::UNAUTHORIZED, "unauthorized").into_response();
    }
    let Some(canon) = resolve_allowed_project_dir(&q.path) else {
        return (StatusCode::FORBIDDEN, "Project outside ~/Projects").into_response();
    };
    let repo_name = canon
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("project")
        .to_string();

    let canon_bg = canon.clone();
    let name_bg = repo_name.clone();
    let zip_res =
        tokio::task::spawn_blocking(move || build_git_archive_zip_bytes(&canon_bg, &name_bg)).await;

    match zip_res {
        Ok(Ok(bytes)) => {
            let safe_file: String = repo_name
                .chars()
                .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
                .take(64)
                .collect();
            let dl_name = if safe_file.is_empty() {
                "project.zip".to_string()
            } else {
                format!("{safe_file}.zip")
            };
            let disposition = format!("attachment; filename=\"{dl_name}\"");
            let mut resp = (StatusCode::OK, bytes).into_response();
            let h = resp.headers_mut();
            h.insert(
                header::CONTENT_TYPE,
                header::HeaderValue::from_static("application/zip"),
            );
            if let Ok(cd) = header::HeaderValue::from_str(&disposition) {
                h.insert(header::CONTENT_DISPOSITION, cd);
            }
            resp
        }
        Ok(Err(err)) => (StatusCode::UNPROCESSABLE_ENTITY, err).into_response(),
        Err(err) => (StatusCode::INTERNAL_SERVER_ERROR, err.to_string()).into_response(),
    }
}

#[derive(Debug, Deserialize)]
pub struct PreviewDevRequest {
    pub path: String,
    #[serde(default = "default_start_action")]
    pub action: String,
}

fn default_start_action() -> String {
    "start".to_string()
}

/// POST /api/missions/preview-dev — start or stop a local dev server for a Node/Vite/React app.
pub async fn handle_preview_dev(
    headers: HeaderMap,
    Json(body): Json<PreviewDevRequest>,
) -> Result<Json<serde_json::Value>, ApiErr> {
    if !check_auth(&headers) {
        return Err(api_err(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !check_csrf_header(&headers) {
        return Err(api_err(StatusCode::FORBIDDEN, "missing CSRF token"));
    }
    let Some(canon) = resolve_allowed_project_dir(&body.path) else {
        return Err(api_err(StatusCode::FORBIDDEN, "Project outside ~/Projects"));
    };
    let key = canon.display().to_string();

    if body.action.eq_ignore_ascii_case("stop") {
        if let Ok(mut map) = dev_servers().lock() {
            if let Some(srv) = map.remove(&key) {
                stop_running_dev_server(srv);
            }
        }
        return Ok(Json(serde_json::json!({ "ok": true, "url": null })));
    }

    let canon_bg = canon.clone();
    let url_res = tokio::task::spawn_blocking(move || ensure_dev_server_running(&canon_bg))
        .await
        .map_err(|e| api_err(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;

    match url_res {
        Ok(Some(url)) => Ok(Json(serde_json::json!({ "ok": true, "url": url }))),
        Ok(None) => Err(api_err(
            StatusCode::UNPROCESSABLE_ENTITY,
            "No runnable web server script (`dev` or `start`) found in package.json",
        )),
        Err(err) => Err(api_err(StatusCode::INTERNAL_SERVER_ERROR, err)),
    }
}

/// GET /api/missions/blueprint/{id} — serve the ephemeral HTML5 Blueprint (wireframe or system spec) inside Studio iframe.
pub async fn handle_mission_blueprint(
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
) -> axum::response::Response {
    use axum::http::header;
    use axum::response::IntoResponse;

    if !check_auth(&headers) {
        return (StatusCode::UNAUTHORIZED, "unauthorized").into_response();
    }
    if !validate_mission_id(&id) {
        return (StatusCode::BAD_REQUEST, "invalid mission id").into_response();
    }
    let bp_path = blueprint_path_for(&missions_root_dir(), &id);
    let Ok(bytes) = fs::read(&bp_path) else {
        return (StatusCode::NOT_FOUND, "blueprint not found").into_response();
    };
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, "text/html; charset=utf-8".to_string()),
            (header::CACHE_CONTROL, "no-store".to_string()),
        ],
        bytes,
    )
        .into_response()
}

/// GET /api/missions/preview-static/{repo}/*rest — serve static HTML/CSS/JS preview safely inside Studio iframe.
pub async fn handle_preview_static(
    AxumPath((repo, rest)): AxumPath<(String, String)>,
) -> axum::response::Response {
    use axum::http::header;
    use axum::response::IntoResponse;

    if repo.contains("..") || rest.contains("..") || rest.contains('\0') {
        return (StatusCode::BAD_REQUEST, "invalid preview path").into_response();
    }
    let Some(canon_repo) = resolve_allowed_project_dir(&repo) else {
        return (StatusCode::NOT_FOUND, "project not found").into_response();
    };
    let Some((web_root, default_entry)) = detect_static_web_root(&canon_repo) else {
        return (StatusCode::NOT_FOUND, "no static web entrypoint").into_response();
    };

    let rel = rest.trim_start_matches('/');
    let target = if rel.is_empty() {
        web_root.join(&default_entry)
    } else {
        let direct = web_root.join(rel);
        if direct.is_dir() {
            direct.join("index.html")
        } else {
            direct
        }
    };

    let Ok(canon_file) = target.canonicalize() else {
        return (StatusCode::NOT_FOUND, "asset not found").into_response();
    };
    let Ok(canon_root) = web_root.canonicalize() else {
        return (StatusCode::NOT_FOUND, "web root invalid").into_response();
    };
    if !canon_file.starts_with(&canon_root) || !canon_file.is_file() {
        return (StatusCode::FORBIDDEN, "outside web root").into_response();
    }

    let Ok(bytes) = fs::read(&canon_file) else {
        return (StatusCode::INTERNAL_SERVER_ERROR, "read failed").into_response();
    };
    let mime = mime_guess::from_path(&canon_file).first_or_octet_stream();
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, mime.as_ref().to_string()),
            (header::CACHE_CONTROL, "no-store".to_string()),
        ],
        bytes,
    )
        .into_response()
}

// ── Unit Tests (PRODUCT-378) ─────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_harness_argv_has_no_bypass_flags() {
        for k in [HarnessKind::Claude, HarnessKind::Agy, HarnessKind::Codex] {
            let a = harness_argv(k, "hi", false).join(" ");
            for bad in [
                "--dangerously-skip-permissions",
                "--yolo",
                "--dangerously-bypass-approvals-and-sandbox",
                "disableAllHooks",
            ] {
                assert!(!a.contains(bad), "{a} contains {bad}");
            }
        }
    }

    #[test]
    fn unsafe_harness_argv_has_bypass_flags() {
        let c = harness_argv(HarnessKind::Claude, "hi", true).join(" ");
        assert!(c.contains("--dangerously-skip-permissions") && c.contains("disableAllHooks"));
        let agy_safe = harness_argv(HarnessKind::Agy, "hi", false);
        assert!(agy_safe.windows(2).any(|w| w == ["--mode", "auto"]));
        assert!(!agy_safe.contains(&"--dangerously-skip-permissions".to_string()));
        let agy_unsafe = harness_argv(HarnessKind::Agy, "hi", true);
        assert!(agy_unsafe.windows(2).any(|w| w == ["--mode", "auto"]));
        assert!(agy_unsafe.contains(&"--dangerously-skip-permissions".to_string()));
        assert!(!agy_unsafe.contains(&"--yolo".to_string()));
        assert!(harness_argv(HarnessKind::Codex, "hi", true)
            .join(" ")
            .contains("--dangerously-bypass-approvals-and-sandbox"));
    }

    #[test]
    #[serial_test::serial]
    fn unsafe_env_enables_and_emits_ambient_event() {
        let tmp = std::env::temp_dir().join(format!("chump-1709-{}", std::process::id()));
        let _ = fs::create_dir_all(&tmp);
        let env = crate::test_env::EnvGuard::new(&[
            ("CHUMP_REPO", Some(tmp.as_os_str())),
            ("CHUMP_STUDIO_UNSAFE_AUTONOMY", Some("1".as_ref())),
        ]);
        assert!(studio_unsafe_autonomy_enabled());
        emit_studio_unsafe_autonomy("m1", "claude");
        drop(env);
        assert!(!studio_unsafe_autonomy_enabled());
        let body = fs::read_to_string(tmp.join(".chump-locks/ambient.jsonl")).unwrap();
        assert!(body.contains("\"kind\":\"studio_unsafe_autonomy\""));
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn extract_json_object_handles_markdown_fences_and_prose() {
        let raw =
            "Here is the plan:\n```json\n{\"mission_title\":\"Demo\",\"steps\":[]}\n```\nDone!";
        let extracted = extract_json_object(raw).expect("invariant: json object exists");
        assert_eq!(extracted, "{\"mission_title\":\"Demo\",\"steps\":[]}");
    }

    #[test]
    fn validate_new_repo_slug_rejects_traversal_and_spaces() {
        assert!(validate_new_repo_slug("dream-app_2").is_ok());
        assert!(validate_new_repo_slug("").is_err());
        assert!(validate_new_repo_slug("../escape").is_err());
        assert!(validate_new_repo_slug("-leading-dash").is_err());
        assert!(validate_new_repo_slug("has space").is_err());
    }

    #[test]
    fn derive_slug_from_vision_picks_clean_unique_folder() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let slug = derive_slug_from_vision(
            "Build a clean habit tracker app with daily streaks",
            tmp.path(),
        );
        assert_eq!(slug, "habit-tracker-daily");
        std::fs::create_dir_all(tmp.path().join("habit-tracker-daily"))
            .expect("invariant: create existing dir");
        let slug2 = derive_slug_from_vision(
            "Build a clean habit tracker app with daily streaks",
            tmp.path(),
        );
        assert_eq!(slug2, "habit-tracker-daily-2");
    }

    #[test]
    fn infer_artifact_kind_distinguishes_ui_apps_from_systems_repos() {
        assert_eq!(
            infer_artifact_kind("new", "Build a habit tracker app with streaks", false),
            "ui_wireframe"
        );
        assert_eq!(
            infer_artifact_kind("new", "Write a fast Rust CLI parser library", false),
            "system_spec"
        );
        assert_eq!(infer_artifact_kind("existing", "", false), "system_spec");
        assert_eq!(
            infer_artifact_kind("existing", "Add a search web dashboard", false),
            "ui_wireframe"
        );
    }

    #[test]
    fn extract_html_document_strips_markdown_fences() {
        let raw = "Sure!\n```html\n<!DOCTYPE html><html><head><title>Test Blueprint</title></head><body><h1>Blueprint</h1><p>Interactive prototype layout</p></body></html>\n```";
        let doc = extract_html_document(raw).expect("invariant: valid html extracted");
        assert!(doc.starts_with("<!DOCTYPE html>"));
        assert!(doc.ends_with("</html>"));
    }

    #[test]
    fn greenfield_repo_init_and_mission_persistence_roundtrip() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let store_root = tmp.path().join("missions");
        let new_repo = tmp.path().join("greenfield-dream");

        let plan = build_fallback_plan(
            "greenfield-dream",
            "Build a fast note CLI",
            "new",
            None,
            "system_spec",
        );
        assert!(plan.steps.len() >= 4);
        assert_eq!(plan.steps[0].phase_role, "steel_thread");
        assert_eq!(plan.steps[0].parallel_group, 0);
        assert!(plan.steps.iter().skip(1).any(|s| s.parallel_group == 1));

        let bp_html = build_fallback_blueprint_html(
            &plan.title,
            &plan.summary,
            &plan.artifact_kind,
            &plan.contract_notes,
            &plan.steps,
        );
        assert!(bp_html.contains("Architecture &amp; Verification Blueprint"));
        save_blueprint_html(&store_root, "msn-test01", &bp_html)
            .expect("invariant: save blueprint html");
        assert!(blueprint_path_for(&store_root, "msn-test01").is_file());

        let meta = MissionMeta {
            id: "msn-test01".to_string(),
            title: "Greenfield Note CLI".to_string(),
            vision: "Build a fast note CLI".to_string(),
            summary: plan.summary,
            repo_mode: "new".to_string(),
            repo_path: new_repo.display().to_string(),
            repo_name: "greenfield-dream".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "draft".to_string(),
            created_at: "2026-11-28T00:00:00Z".to_string(),
            updated_at: "2026-11-28T00:00:00Z".to_string(),
            l1_passed: 0,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: plan.artifact_kind,
            has_blueprint: true,
            prototype_generating: false,
            blueprint_updated_at: Some("2026-11-28T00:00:00Z".to_string()),
            contract_notes: plan.contract_notes,
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: plan.steps,
        };

        ensure_greenfield_repo_initialized(&new_repo, &meta)
            .expect("invariant: greenfield git init succeeds");
        assert!(new_repo.join(".git").exists());
        assert!(new_repo.join("README.md").exists());
        assert!(!new_repo.join("sketch.html").exists());

        let mut pm = build_persistent_mission_from_meta(&meta);
        save_mission_pair(&store_root, &pm, &meta).expect("invariant: save pair");

        // Verify FileBackedMissionStore::list() only sees msn-test01 (not meta/ or blueprints/ subdirs).
        let ids = FileBackedMissionStore::new(&store_root)
            .list()
            .expect("invariant: list");
        assert_eq!(ids, vec!["msn-test01".to_string()]);

        pm.checkpoint(
            "step-01",
            ObjectiveState::InProgress,
            "2026-11-28T00:01:00Z",
        )
        .expect("invariant: pending -> in_progress");
        pm.checkpoint("step-01", ObjectiveState::Completed, "2026-11-28T00:02:00Z")
            .expect("invariant: in_progress -> completed");
        save_mission_pair(&store_root, &pm, &meta).expect("invariant: save updated pair");

        let (loaded_pm, loaded_meta) =
            load_mission_pair(&store_root, "msn-test01").expect("invariant: load pair");
        let view = format_mission_view(&loaded_pm, &loaded_meta);
        assert_eq!(view["completed_steps"], 1);
        assert_eq!(view["has_blueprint"], true);
        assert!(view["blueprint_url"]
            .as_str()
            .unwrap_or("")
            .starts_with("/api/missions/blueprint/msn-test01"));
        assert!(view["progress_pct"].as_u64().unwrap_or(0) > 0);
    }

    #[test]
    fn derive_slug_prefers_quoted_product_name_and_skips_clipped_fragments() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let prd = "he Real-Time \"Vibe & Crowd\" Radar: A Comprehensive Blueprint for Living Local Intelligence\n\n1. Executive Summary";
        assert_eq!(derive_slug_from_vision(prd, tmp.path()), "vibe-crowd-radar");
    }

    #[test]
    fn detect_runnable_web_command_handles_express_start_vite_dev_and_cli_ignore() {
        let express_dir = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::write(
            express_dir.path().join("package.json"),
            r#"{"name":"vibe-radar","scripts":{"start":"node server.js"},"dependencies":{"express":"^5.0.0"}}"#,
        )
        .expect("invariant: write express package.json");
        assert_eq!(
            detect_runnable_web_command(express_dir.path()),
            Some(RunnableWebCommand {
                script: "start".to_string(),
                pass_vite_flags: false,
                is_hmr_dev: false,
            })
        );

        let vite_dir = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::write(
            vite_dir.path().join("package.json"),
            r#"{"name":"ui-app","scripts":{"dev":"vite","start":"node dist/index.js"}}"#,
        )
        .expect("invariant: write vite package.json");
        assert_eq!(
            detect_runnable_web_command(vite_dir.path()),
            Some(RunnableWebCommand {
                script: "dev".to_string(),
                pass_vite_flags: true,
                is_hmr_dev: true,
            })
        );

        let cli_dir = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::write(
            cli_dir.path().join("package.json"),
            r#"{"name":"pure-cli","scripts":{"start":"node bin/cli.js"}}"#,
        )
        .expect("invariant: write cli package.json");
        assert_eq!(detect_runnable_web_command(cli_dir.path()), None);
    }

    #[test]
    fn condense_vision_for_blueprint_caps_large_prd_while_preserving_headings() {
        let mut huge = String::from("# Vibe & Crowd Radar\nCore vision paragraph.\n");
        for i in 1..=200 {
            huge.push_str(&format!(
                "Paragraph {i}: Detailed background prose explaining market context and history at length.\n"
            ));
        }
        huge.push_str(
            "\n## 4. Core Features\n- Three-tap anonymous check-in\n- Passive decibel sampling\n",
        );
        assert!(huge.chars().count() > 12_000);
        let condensed = condense_vision_for_blueprint(&huge);
        assert!(condensed.chars().count() <= 4_400);
        assert!(condensed.contains("## 4. Core Features"));
        assert!(condensed.contains("Three-tap anonymous check-in"));
    }

    #[test]
    fn flagship_prototype_gate_and_fallback_isolation_protect_ui_quality() {
        let fallback = build_fallback_blueprint_html(
            "Vibe Radar",
            "Live crowd check-ins",
            "ui_wireframe",
            &["GET /api/venue/1".to_string()],
            &[],
        );
        assert!(fallback.contains("data-chump-fallback=\"1\""));
        assert!(!fallback.contains("Sample item 1"));
        assert!(!is_flagship_prototype_html(&fallback, "ui_wireframe"));

        let rich_proto = format!(
            "<!DOCTYPE html><html><head><style>:root {{--bg:#0b0d11;--accent:#22c55e;}} {}</style></head>\
             <body><svg viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"8\"/></svg><main id=\"app\"></main>\
             <script>const venues=[1,2,3];</script></body></html>",
            "/* rich design tokens */ ".repeat(170)
        );
        assert!(is_flagship_prototype_html(&rich_proto, "ui_wireframe"));

        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let meta = MissionMeta {
            id: "msn-proto01".to_string(),
            title: "Vibe Radar".to_string(),
            vision: "Live venue crowd radar".to_string(),
            summary: "Summary".to_string(),
            repo_mode: "new".to_string(),
            repo_path: "/tmp/vibe".to_string(),
            repo_name: "vibe".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "draft".to_string(),
            created_at: "2026-11-29T00:00:00Z".to_string(),
            updated_at: "2026-11-29T00:00:00Z".to_string(),
            l1_passed: 0,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: "ui_wireframe".to_string(),
            has_blueprint: true,
            prototype_generating: false,
            blueprint_updated_at: None,
            contract_notes: vec!["GET /api/venue/1".to_string()],
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: Vec::new(),
        };

        save_blueprint_html(tmp.path(), "msn-proto01", &fallback)
            .expect("invariant: save fallback");
        let fb_excerpt = format_blueprint_contract_from_dir(tmp.path(), "msn-proto01", &meta);
        assert!(!fb_excerpt.contains("Product Specification Ready"));

        save_blueprint_html(tmp.path(), "msn-proto01", &rich_proto)
            .expect("invariant: save rich prototype");
        let rich_excerpt = format_blueprint_contract_from_dir(tmp.path(), "msn-proto01", &meta);
        assert!(rich_excerpt.contains("--bg:#0b0d11"));
        assert!(rich_excerpt.contains("<svg"));
    }

    #[test]
    fn next_release_semver_tag_and_git_archive_zip_work_cleanly() {
        assert_eq!(next_release_semver_tag(&[]), "v0.1.0");
        assert_eq!(
            next_release_semver_tag(&[
                "v0.1.0".to_string(),
                "v0.2.3".to_string(),
                "0.2.1".to_string()
            ]),
            "v0.2.4"
        );

        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("demo-app");
        let meta = MissionMeta {
            id: "msn-zip01".to_string(),
            title: "Demo App".to_string(),
            vision: "Vision".to_string(),
            summary: "Summary".to_string(),
            repo_mode: "new".to_string(),
            repo_path: repo.display().to_string(),
            repo_name: "demo-app".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "completed".to_string(),
            created_at: "2026-11-30T00:00:00Z".to_string(),
            updated_at: "2026-11-30T00:00:00Z".to_string(),
            l1_passed: 5,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: "ui_wireframe".to_string(),
            has_blueprint: false,
            prototype_generating: false,
            blueprint_updated_at: None,
            contract_notes: Vec::new(),
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: Vec::new(),
        };
        ensure_greenfield_repo_initialized(&repo, &meta).expect("invariant: git init");
        // Write an untracked `.env` secret and verify `git archive` never includes it!
        std::fs::write(repo.join(".env"), "SECRET_TOKEN=never_leak\n")
            .expect("invariant: write .env");

        let zip_bytes =
            build_git_archive_zip_bytes(&repo, "demo-app").expect("invariant: zip archive");
        assert_eq!(&zip_bytes[..4], b"PK\x03\x04");
        let raw_ascii = String::from_utf8_lossy(&zip_bytes);
        assert!(raw_ascii.contains("demo-app/README.md"));
        assert!(!raw_ascii.contains("SECRET_TOKEN"));
        assert!(!raw_ascii.contains(".env\x55\x54"));
    }

    #[test]
    fn l3_design_critic_step_appended_after_parallel_bricks_for_ui_waves_only() {
        let mut ui_steps = vec![
            MissionStepMeta {
                id: "step-01".to_string(),
                sequence: 1,
                enabled: true,
                title: "Ship steel thread".to_string(),
                layer: "L1".to_string(),
                effort: "m".to_string(),
                phase_role: "steel_thread".to_string(),
                specialist_role: "Lead Architect".to_string(),
                parallel_group: 0,
                description: "Core vertical slice".to_string(),
                done_criterion: "Smoke test passes.".to_string(),
                decision_question: None,
                decision_options: Vec::new(),
                decision_answer: None,
                gap_id: None,
                commit_sha: None,
                pr_url: None,
                diff_stat: None,
                harness_used: None,
                repair_attempts: 0,
                error: None,
                started_at: None,
                completed_at: None,
                log_tail: Vec::new(),
            },
            MissionStepMeta {
                id: "step-02".to_string(),
                sequence: 2,
                enabled: true,
                title: "Add live check-in filters".to_string(),
                layer: "L2".to_string(),
                effort: "m".to_string(),
                phase_role: "brick".to_string(),
                specialist_role: "Staff Full-Stack Engineer".to_string(),
                parallel_group: 1,
                description: "Filter controls".to_string(),
                done_criterion: "Filter tests pass.".to_string(),
                decision_question: None,
                decision_options: Vec::new(),
                decision_answer: None,
                gap_id: None,
                commit_sha: None,
                pr_url: None,
                diff_stat: None,
                harness_used: None,
                repair_attempts: 0,
                error: None,
                started_at: None,
                completed_at: None,
                log_tail: Vec::new(),
            },
        ];

        ensure_l3_design_critic_step(&mut ui_steps, "vibe-radar", "ui_wireframe");
        assert_eq!(ui_steps.len(), 3);
        let last = ui_steps.last().expect("invariant: critic step");
        assert_eq!(last.phase_role, "design_critic");
        assert_eq!(last.layer, "L3");
        assert_eq!(last.parallel_group, 2);
        assert!(last.done_criterion.contains(".chump-design-review.json"));

        // Idempotent when called a second time!
        ensure_l3_design_critic_step(&mut ui_steps, "vibe-radar", "ui_wireframe");
        assert_eq!(ui_steps.len(), 3);

        // Systems / CLI specs (`system_spec`) do NOT get a UI design critic appended.
        let mut sys_steps = ui_steps[..2].to_vec();
        ensure_l3_design_critic_step(&mut sys_steps, "rust-cli", "system_spec");
        assert_eq!(sys_steps.len(), 2);
    }

    #[test]
    fn git_info_exclude_and_live_deploy_url_roundtrip_keep_working_tree_clean() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("cloud-demo");
        let meta = MissionMeta {
            id: "msn-cloud1".to_string(),
            title: "Cloud Demo".to_string(),
            vision: "Vision".to_string(),
            summary: "Summary".to_string(),
            repo_mode: "new".to_string(),
            repo_path: repo.display().to_string(),
            repo_name: "cloud-demo".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "completed".to_string(),
            created_at: "2026-11-30T00:00:00Z".to_string(),
            updated_at: "2026-11-30T00:00:00Z".to_string(),
            l1_passed: 5,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: "ui_wireframe".to_string(),
            has_blueprint: false,
            prototype_generating: false,
            blueprint_updated_at: None,
            contract_notes: Vec::new(),
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: Vec::new(),
        };
        ensure_greenfield_repo_initialized(&repo, &meta).expect("invariant: git init");
        ensure_git_info_exclude(&repo, &[".vercel", ".vercel/", ".chump-live-url"]);
        std::fs::write(
            repo.join(".chump-live-url"),
            "https://cloud-demo-preview.vercel.app\n",
        )
        .expect("invariant: write live url");
        std::fs::create_dir_all(repo.join(".vercel")).expect("invariant: .vercel dir");
        std::fs::write(repo.join(".vercel/project.json"), "{}").expect("invariant: project.json");

        assert_eq!(
            read_saved_live_deploy_url(&repo).as_deref(),
            Some("https://cloud-demo-preview.vercel.app")
        );

        let st = std::process::Command::new("git")
            .args(["status", "--porcelain"])
            .current_dir(&repo)
            .output()
            .expect("invariant: git status");
        assert_eq!(String::from_utf8_lossy(&st.stdout).trim(), "");
    }

    #[test]
    fn gh007_private_email_rewrite_converts_local_commits_to_noreply() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("gh007-demo");
        let meta = MissionMeta {
            id: "msn-gh007".to_string(),
            title: "GH007 Demo".to_string(),
            vision: "Vision".to_string(),
            summary: "Summary".to_string(),
            repo_mode: "new".to_string(),
            repo_path: repo.display().to_string(),
            repo_name: "gh007-demo".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "completed".to_string(),
            created_at: "2026-11-30T00:00:00Z".to_string(),
            updated_at: "2026-11-30T00:00:00Z".to_string(),
            l1_passed: 5,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: "ui_wireframe".to_string(),
            has_blueprint: false,
            prototype_generating: false,
            blueprint_updated_at: None,
            contract_notes: Vec::new(),
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: Vec::new(),
        };
        ensure_greenfield_repo_initialized(&repo, &meta).expect("invariant: git init");

        // Simulate a worktree agent overriding -c user.email with a private personal address.
        std::fs::write(repo.join("app.js"), "console.log('ok');\n").expect("invariant: write");
        let _ = std::process::Command::new("git")
            .args(["add", "app.js"])
            .current_dir(&repo)
            .output();
        let c_out = std::process::Command::new("git")
            .args([
                "-c",
                "user.name=Private Dev",
                "-c",
                "user.email=private.personal@example.com",
                "commit",
                "-m",
                "feat: add app",
            ])
            .current_dir(&repo)
            .output()
            .expect("invariant: commit");
        assert!(c_out.status.success());

        rewrite_unpushed_commits_to_noreply(
            &repo,
            "origin",
            "main",
            "12345+demo@users.noreply.github.com",
        )
        .expect("invariant: rewrite commits");

        let log_out = std::process::Command::new("git")
            .args(["log", "--format=%ae|%ce"])
            .current_dir(&repo)
            .output()
            .expect("invariant: git log");
        let log_txt = String::from_utf8_lossy(&log_out.stdout);
        assert!(!log_txt.contains("private.personal@example.com"));
        assert!(log_txt.contains("@users.noreply.github.com"));

        // Verify refs/original/* backup refs were cleaned up.
        let orig_refs = std::process::Command::new("git")
            .args(["for-each-ref", "refs/original/"])
            .current_dir(&repo)
            .output()
            .expect("invariant: refs/original");
        assert_eq!(String::from_utf8_lossy(&orig_refs.stdout).trim(), "");
    }

    #[test]
    fn resolve_harness_ladder_supports_auto_preferred_and_offline_privacy() {
        // Auto mode cascades through all installed CLIs and ends on Cascade.
        assert_eq!(
            resolve_harness_ladder("auto", true, true, false, true),
            vec![
                HarnessKind::Claude,
                HarnessKind::Agy,
                HarnessKind::OpenCode,
                HarnessKind::Cascade,
            ]
        );
        // Preferred harness goes first while preserving installed failover partners.
        assert_eq!(
            resolve_harness_ladder("opencode", true, true, true, true),
            vec![
                HarnessKind::OpenCode,
                HarnessKind::Claude,
                HarnessKind::Agy,
                HarnessKind::Codex,
                HarnessKind::Cascade,
            ]
        );
        // Explicit offline/local privacy mode NEVER fails over to cloud harnesses.
        assert_eq!(
            resolve_harness_ladder("ollama", true, true, true, true),
            vec![HarnessKind::Ollama]
        );
    }

    #[test]
    fn ensure_qa_security_audit_step_places_before_design_critic_and_is_idempotent() {
        let mut steps = vec![
            MissionStepMeta {
                id: "step-01".to_string(),
                sequence: 1,
                enabled: true,
                title: "Ship steel thread".to_string(),
                layer: "L1".to_string(),
                effort: "m".to_string(),
                phase_role: "steel_thread".to_string(),
                specialist_role: "Lead Architect".to_string(),
                parallel_group: 0,
                description: "Core vertical slice".to_string(),
                done_criterion: "Smoke test passes.".to_string(),
                decision_question: None,
                decision_options: Vec::new(),
                decision_answer: None,
                gap_id: None,
                commit_sha: None,
                pr_url: None,
                diff_stat: None,
                harness_used: None,
                repair_attempts: 0,
                error: None,
                started_at: None,
                completed_at: None,
                log_tail: Vec::new(),
            },
            MissionStepMeta {
                id: "step-02".to_string(),
                sequence: 2,
                enabled: true,
                title: "Build dashboard".to_string(),
                layer: "L2".to_string(),
                effort: "m".to_string(),
                phase_role: "brick".to_string(),
                specialist_role: "Staff Full-Stack Engineer".to_string(),
                parallel_group: 1,
                description: "Interactive charts".to_string(),
                done_criterion: "Charts render.".to_string(),
                decision_question: None,
                decision_options: Vec::new(),
                decision_answer: None,
                gap_id: None,
                commit_sha: None,
                pr_url: None,
                diff_stat: None,
                harness_used: None,
                repair_attempts: 0,
                error: None,
                started_at: None,
                completed_at: None,
                log_tail: Vec::new(),
            },
        ];

        ensure_qa_security_audit_step(&mut steps, "ceo-app");
        ensure_l3_design_critic_step(&mut steps, "ceo-app", "ui_wireframe");
        assert_eq!(steps.len(), 4);
        assert_eq!(steps[2].phase_role, "qa_security");
        assert_eq!(steps[2].specialist_role, "QA & Security Auditor");
        assert!(steps[2].done_criterion.contains(".chump-qa-report.json"));
        assert_eq!(steps[3].phase_role, "design_critic");
        assert!(steps[3].parallel_group > steps[2].parallel_group);

        // Idempotent when called again even with design critic already present.
        ensure_qa_security_audit_step(&mut steps, "ceo-app");
        ensure_l3_design_critic_step(&mut steps, "ceo-app", "ui_wireframe");
        assert_eq!(steps.len(), 4);
        assert_eq!(steps[2].phase_role, "qa_security");
        assert_eq!(steps[3].phase_role, "design_critic");
    }

    #[test]
    fn scan_worktree_for_secrets_blocks_leaked_tokens_and_passes_clean_code() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::write(tmp.path().join("app.js"), "export const ok = true;\n")
            .expect("invariant: write clean file");
        assert!(scan_worktree_for_secrets(tmp.path()).is_ok());

        let fake_token = ["ghp", "_", "9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f"].concat();
        std::fs::write(
            tmp.path().join("config.js"),
            format!("const TOKEN = '{fake_token}';\n"),
        )
        .expect("invariant: write leaked file");
        let err = scan_worktree_for_secrets(tmp.path()).expect_err("must block leaked token");
        assert!(err.contains("Security gate blocked merge"));
        assert!(err.contains("config.js"));
    }

    #[test]
    fn publish_defaults_to_private_unless_public_mode() {
        assert_eq!(github_visibility_flag("github_private"), "--private");
        assert_eq!(github_visibility_flag(""), "--private");
        assert_eq!(github_visibility_flag("push"), "--private");
        assert_eq!(github_visibility_flag("github_public"), "--public");
        assert_eq!(
            vercel_deploy_args("vercel_preview"),
            vec!["deploy", "--yes"]
        );
        assert!(vercel_deploy_args("vercel_prod").contains(&"--prod"));
    }

    #[test]
    fn public_publish_with_planted_stripe_key_is_refused() {
        assert!(publish_mode_needs_secret_scan("github_public"));
        assert!(publish_mode_needs_secret_scan("vercel_preview"));
        assert!(publish_mode_needs_secret_scan("vercel_prod"));
        assert!(!publish_mode_needs_secret_scan("github_private"));
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let sk = ["sk", "_live_", "4eC39HqLyjWDarjtT1zdp7dc"].concat();
        std::fs::write(tmp.path().join("pay.js"), format!("const K = '{sk}';\n"))
            .expect("invariant: write");
        let err = scan_worktree_for_secrets(tmp.path()).expect_err("must refuse sk_live_");
        assert!(err.contains("Stripe live secret key"), "{err}");
        assert!(err.contains("pay.js"));

        let tmp_rk = tempfile::tempdir().expect("invariant: tempdir");
        let rk = ["rk", "_live_", "9aB72KmPqRstUvWxYz012345"].concat();
        std::fs::write(
            tmp_rk.path().join("restricted.js"),
            format!("const R = '{rk}';\n"),
        )
        .expect("invariant: write");
        let err_rk = scan_worktree_for_secrets(tmp_rk.path()).expect_err("must refuse rk_live_");
        assert!(err_rk.contains("Stripe live restricted key"), "{err_rk}");
    }

    #[tokio::test]
    async fn execute_project_publish_refuses_secret_for_public_and_vercel_modes() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::create_dir(tmp.path().join(".git")).expect("invariant: .git dir");
        let sk = ["sk", "_live_", "4eC39HqLyjWDarjtT1zdp7dc"].concat();
        std::fs::write(tmp.path().join("pay.js"), format!("const K = '{sk}';\n"))
            .expect("invariant: write");

        for mode in ["github_public", "vercel_preview", "vercel_prod"] {
            let (status, body) = execute_project_publish(tmp.path(), mode, None, None)
                .await
                .expect_err(&format!("mode={mode} must refuse planted secret"));
            assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY, "mode={mode}");
            let msg = body.0["error"].as_str().unwrap_or("");
            assert!(
                msg.contains("Publish refused:") && msg.contains("Stripe live secret key"),
                "mode={mode} unexpected error: {msg}"
            );
        }
    }

    #[test]
    fn vercel_preview_keeps_preview_url_and_never_uses_prod_alias() {
        let preview_raw = "https://proj-abc123.vercel.app".to_string();
        let prod_alias = Some("https://proj.vercel.app".to_string());
        assert_eq!(
            pick_deploy_url("vercel_preview", prod_alias.clone(), preview_raw.clone()),
            preview_raw
        );
        assert_eq!(
            pick_deploy_url("vercel_prod", prod_alias, preview_raw.clone()),
            "https://proj.vercel.app"
        );
        assert_eq!(
            pick_deploy_url("vercel_prod", None, preview_raw.clone()),
            preview_raw
        );
    }

    #[test]
    fn vercel_probe_401_reports_not_verified() {
        let e = classify_deploy_probe(401).expect_err("401 must not verify");
        assert!(e.contains("NOT verified"));
        assert!(classify_deploy_probe(403).is_err());
        assert!(classify_deploy_probe(404).is_err());
        assert!(classify_deploy_probe(500).is_err());
        assert!(classify_deploy_probe(0).is_err());
        assert!(classify_deploy_probe(200).is_ok());
    }

    #[test]
    fn check_worktree_js_syntax_blocks_broken_js_and_passes_valid_js() {
        if find_executable(&["node"]).is_none() {
            return;
        }
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::write(
            tmp.path().join("valid.js"),
            "const sum = (a, b) => a + b;\n",
        )
        .expect("invariant: write valid js");
        assert!(check_worktree_js_syntax(tmp.path()).is_ok());

        std::fs::write(tmp.path().join("broken.js"), "const oops = {{{;\n")
            .expect("invariant: write broken js");
        let err = check_worktree_js_syntax(tmp.path()).expect_err("must catch syntax error");
        assert!(err.contains("broken.js"));
    }

    #[test]
    fn read_project_file_safe_blocks_traversal_and_git_internals_and_reads_text() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("demo");
        std::fs::create_dir_all(repo.join("src")).expect("invariant: src dir");
        std::fs::create_dir_all(repo.join(".git")).expect("invariant: .git dir");
        std::fs::write(repo.join("src/index.js"), "console.log('hi');\n")
            .expect("invariant: write index.js");
        std::fs::write(repo.join(".git/config"), "[core]\n").expect("invariant: write git config");
        std::fs::write(repo.join("logo.bin"), [0u8, 1, 2, 3]).expect("invariant: write bin");
        std::fs::write(tmp.path().join("outside.txt"), "secret\n")
            .expect("invariant: write outside");

        let ok = read_project_file_safe(&repo, "src/index.js").expect("read valid file");
        assert_eq!(ok["language"], "javascript");
        assert_eq!(ok["binary"], false);
        assert_eq!(ok["content"], "console.log('hi');\n");

        let bin = read_project_file_safe(&repo, "logo.bin").expect("detect binary");
        assert_eq!(bin["binary"], true);
        assert!(bin["content"].is_null());

        assert!(read_project_file_safe(&repo, "../outside.txt").is_err());
        assert!(read_project_file_safe(&repo, "/etc/passwd").is_err());
        assert!(read_project_file_safe(&repo, ".git/config").is_err());
    }

    #[test]
    fn rollback_project_to_sha_restores_exact_tree_with_backup_ref_and_preserves_history() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("undo-demo");
        let meta = MissionMeta {
            id: "msn-undo1".to_string(),
            title: "Undo Demo".to_string(),
            vision: "Vision".to_string(),
            summary: "Summary".to_string(),
            repo_mode: "new".to_string(),
            repo_path: repo.display().to_string(),
            repo_name: "undo-demo".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "completed".to_string(),
            created_at: "2026-12-01T00:00:00Z".to_string(),
            updated_at: "2026-12-01T00:00:00Z".to_string(),
            l1_passed: 5,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: "ui_wireframe".to_string(),
            has_blueprint: false,
            prototype_generating: false,
            blueprint_updated_at: None,
            contract_notes: Vec::new(),
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: Vec::new(),
        };
        ensure_greenfield_repo_initialized(&repo, &meta).expect("invariant: git init");

        // Commit 1: v1 app
        std::fs::write(repo.join("index.html"), "<h1>Version 1</h1>\n")
            .expect("invariant: write v1");
        stage_and_commit_if_dirty(&repo, "L1", "ship v1").expect("invariant: commit v1");
        let sha_v1 = current_repo_head_sha(&repo);

        // Commit 2: v2 app + extra file
        std::fs::write(repo.join("index.html"), "<h1>Version 2 Broken</h1>\n")
            .expect("invariant: write v2");
        std::fs::write(repo.join("extra.js"), "console.log('added in v2');\n")
            .expect("invariant: write extra.js");
        stage_and_commit_if_dirty(&repo, "L2", "ship v2").expect("invariant: commit v2");
        let sha_v2 = current_repo_head_sha(&repo);
        assert_ne!(sha_v1, sha_v2);

        // Inspect commit diff of v2 before rolling back
        let diff_v2 = read_project_commit_diff(&repo, &sha_v2).expect("read v2 diff");
        assert_eq!(diff_v2["ok"], true);
        assert!(diff_v2["diff"]
            .as_str()
            .unwrap_or("")
            .contains("Version 2 Broken"));

        // Safe non-destructive rollback to v1
        let rb = rollback_project_to_sha(&repo, &sha_v1).expect("rollback to v1");
        assert_eq!(rb["ok"], true);
        assert_eq!(rb["already_at_checkpoint"], false);
        let undo_ref = rb["undo_ref"].as_str().unwrap_or("");
        assert!(undo_ref.starts_with("refs/chump-undo/"));

        // Working tree matches v1 exactly (extra.js removed, index.html restored).
        assert_eq!(
            std::fs::read_to_string(repo.join("index.html")).expect("read index"),
            "<h1>Version 1</h1>\n"
        );
        assert!(!repo.join("extra.js").exists());

        // Backup ref points to v2 so even rollback is undoable.
        let ref_out = std::process::Command::new("git")
            .args(["rev-parse", "--short=10", undo_ref])
            .current_dir(&repo)
            .output()
            .expect("invariant: verify undo ref");
        assert!(ref_out.status.success());
        assert_eq!(String::from_utf8_lossy(&ref_out.stdout).trim(), sha_v2);

        // Rolling back to v1 a second time is an idempotent no-op.
        let rb2 = rollback_project_to_sha(&repo, &sha_v1).expect("idempotent rollback");
        assert_eq!(rb2["already_at_checkpoint"], true);
    }

    #[test]
    fn format_mission_view_emits_team_roster_ship_brief_and_decision_options() {
        let mut meta = MissionMeta {
            id: "msn-team1".to_string(),
            title: "CEO Demo".to_string(),
            vision: "Build a CRM".to_string(),
            summary: "CRM plan".to_string(),
            repo_mode: "new".to_string(),
            repo_path: "/tmp/ceo-crm".to_string(),
            repo_name: "ceo-crm".to_string(),
            remote_owner_repo: None,
            runner: "auto".to_string(),
            status: "completed".to_string(),
            created_at: "2026-12-01T00:00:00Z".to_string(),
            updated_at: "2026-12-01T00:05:00Z".to_string(),
            l1_passed: 5,
            l1_total: 5,
            wave_number: 1,
            max_waves: 1,
            artifact_kind: "ui_wireframe".to_string(),
            has_blueprint: false,
            prototype_generating: false,
            blueprint_updated_at: None,
            contract_notes: Vec::new(),
            thread: Vec::new(),
            shipped_remote_url: None,
            pushed_at: None,
            active_step_id: None,
            steps: vec![
                MissionStepMeta {
                    id: "step-01".to_string(),
                    sequence: 1,
                    enabled: true,
                    title: "Ship vertical slice".to_string(),
                    layer: "L1".to_string(),
                    effort: "m".to_string(),
                    phase_role: "steel_thread".to_string(),
                    specialist_role: "Lead Architect".to_string(),
                    parallel_group: 0,
                    description: "Core app".to_string(),
                    done_criterion: "Passes".to_string(),
                    decision_question: Some("Auth mode?".to_string()),
                    decision_options: vec!["Magic Link".to_string(), "Local Only".to_string()],
                    decision_answer: None,
                    gap_id: None,
                    commit_sha: Some("abc1234".to_string()),
                    pr_url: None,
                    diff_stat: Some("3 files changed".to_string()),
                    harness_used: Some("Claude Ultra".to_string()),
                    repair_attempts: 1,
                    error: None,
                    started_at: None,
                    completed_at: Some("2026-12-01T00:02:00Z".to_string()),
                    log_tail: Vec::new(),
                },
                MissionStepMeta {
                    id: "step-02".to_string(),
                    sequence: 2,
                    enabled: true,
                    title: "QA & Security Audit".to_string(),
                    layer: "L2".to_string(),
                    effort: "s".to_string(),
                    phase_role: "qa_security".to_string(),
                    specialist_role: "QA & Security Auditor".to_string(),
                    parallel_group: 2,
                    description: "Audit".to_string(),
                    done_criterion: "Passes".to_string(),
                    decision_question: None,
                    decision_options: Vec::new(),
                    decision_answer: None,
                    gap_id: None,
                    commit_sha: Some("def5678".to_string()),
                    pr_url: None,
                    diff_stat: Some("2 files changed".to_string()),
                    harness_used: Some("Gemini (agy)".to_string()),
                    repair_attempts: 0,
                    error: None,
                    started_at: None,
                    completed_at: Some("2026-12-01T00:04:00Z".to_string()),
                    log_tail: Vec::new(),
                },
            ],
        };
        let mut pm = build_persistent_mission_from_meta(&meta);
        pm.checkpoint(
            "step-01",
            ObjectiveState::InProgress,
            "2026-12-01T00:01:00Z",
        )
        .expect("step-01 in_progress");
        pm.checkpoint("step-01", ObjectiveState::Completed, "2026-12-01T00:02:00Z")
            .expect("step-01 completed");
        pm.checkpoint(
            "step-02",
            ObjectiveState::InProgress,
            "2026-12-01T00:03:00Z",
        )
        .expect("step-02 in_progress");
        pm.checkpoint("step-02", ObjectiveState::Completed, "2026-12-01T00:04:00Z")
            .expect("step-02 completed");

        let view = format_mission_view(&pm, &meta);
        assert_eq!(view["ship_brief"]["qa_audited"], true);
        assert_eq!(view["ship_brief"]["self_healed_count"], 1);
        assert_eq!(view["ship_brief"]["ready_to_publish"], true);
        assert_eq!(view["ship_brief"]["commits_count"], 2);
        assert_eq!(view["pending_decision"]["options"][0], "Magic Link");
        assert!(view["team_roster"].as_array().is_some_and(|a| a.len() == 2));

        // Ensure clearing decision removes pending_decision cleanly
        meta.steps[0].decision_answer = Some("Magic Link".to_string());
        let view2 = format_mission_view(&pm, &meta);
        assert!(view2["pending_decision"].is_null());
    }

    #[test]
    fn dev_server_runtime_error_detector_flags_node_and_vite_crashes() {
        let logs = Arc::new(Mutex::new(Vec::new()));
        let last_err = Arc::new(Mutex::new(None));
        push_dev_server_log_line(
            &logs,
            &last_err,
            "",
            "Listening on http://127.0.0.1:18510".to_string(),
        );
        assert!(last_err.lock().expect("lock").is_none());

        push_dev_server_log_line(
            &logs,
            &last_err,
            "[stderr] ",
            "ReferenceError: venueStore is not defined".to_string(),
        );
        let captured = last_err.lock().expect("lock").clone();
        assert_eq!(
            captured.as_deref(),
            Some("ReferenceError: venueStore is not defined")
        );
        assert_eq!(logs.lock().expect("lock").len(), 2);
    }

    #[test]
    fn secrets_manager_validates_keys_masks_values_gitignores_env_and_roundtrips() {
        assert_eq!(
            validate_env_key("STRIPE_SECRET_KEY").expect("valid key"),
            "STRIPE_SECRET_KEY"
        );
        assert!(validate_env_key("lowercase_bad").is_err());
        assert!(validate_env_key("BAD KEY;rm -rf /").is_err());
        assert!(validate_env_key("").is_err());

        assert_eq!(mask_secret_value(""), "");
        assert_eq!(mask_secret_value("short"), "••••••");
        assert_eq!(mask_secret_value("demo_secret_987654"), "dem••••7654");

        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("sec-demo");
        std::fs::create_dir_all(repo.join(".git/info")).expect("invariant: .git/info");
        std::fs::write(repo.join(".env.example"), "API_TOKEN=\nDB_URL=\n")
            .expect("invariant: write .env.example");

        let before = list_project_secrets(&repo);
        assert_eq!(before["configured_count"], 0);
        assert_eq!(before["missing_required_count"], 2);

        let after = upsert_project_secret(&repo, "API_TOKEN", Some("my_demo_val_12345"), false)
            .expect("upsert secret");
        assert_eq!(after["configured_count"], 1);
        assert_eq!(after["missing_required_count"], 1);
        let serialized = after.to_string();
        assert!(!serialized.contains("my_demo_val_12345"));
        assert!(serialized.contains("my_••••2345"));

        // .env is gitignored and .env.example never receives plaintext values.
        let gi = std::fs::read_to_string(repo.join(".gitignore")).expect("read .gitignore");
        assert!(gi.contains(".env"));
        let ex = std::fs::read_to_string(repo.join(".env.example")).expect("read .env.example");
        assert!(!ex.contains("my_demo_val_12345"));

        // New key added cleanly to .env.example as empty placeholder.
        let after2 = upsert_project_secret(&repo, "EXTRA_FLAG", Some("enabled_value_99"), false)
            .expect("upsert new key");
        assert_eq!(after2["configured_count"], 2);
        let ex2 = std::fs::read_to_string(repo.join(".env.example")).expect("read .env.example");
        assert!(ex2.contains("EXTRA_FLAG="));
        assert!(!ex2.contains("enabled_value_99"));

        // Delete removes cleanly.
        let after_del = upsert_project_secret(&repo, "API_TOKEN", None, true).expect("delete");
        assert_eq!(after_del["configured_count"], 1);
    }

    #[test]
    fn compute_duration_secs_and_dom_qa_analyzer_work_accurately() {
        assert_eq!(
            compute_duration_secs(Some("2026-12-01T00:00:00Z"), Some("2026-12-01T00:02:15Z")),
            Some(135)
        );
        assert_eq!(
            compute_duration_secs(Some("2026-12-01T00:05:00Z"), Some("2026-12-01T00:01:00Z")),
            None
        );

        let clean_html = "<!doctype html><html><head><title>App</title></head><body><h1>Live</h1><button>Go</button><input /></body></html>";
        let clean_dom = inspect_dom_for_qa(clean_html);
        assert_eq!(clean_dom["body_non_empty"], true);
        assert_eq!(clean_dom["has_title"], true);
        assert_eq!(clean_dom["interactive_controls"], 2);
        assert_eq!(
            clean_dom["error_signals"]
                .as_array()
                .map(|a| a.len())
                .unwrap_or(99),
            0
        );

        let crash_html = "<html><body><pre>Cannot GET /</pre><div>ReferenceError: x is not defined</div></body></html>";
        let crash_dom = inspect_dom_for_qa(crash_html);
        assert!(
            crash_dom["error_signals"]
                .as_array()
                .map(|a| a.len())
                .unwrap_or(0)
                >= 2
        );
    }

    #[test]
    fn detect_holler_widget_wired_identifies_holler_integration() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        std::fs::write(tmp.path().join("index.html"), "<h1>Plain App</h1>")
            .expect("invariant: write html");
        assert!(!detect_holler_widget_wired(tmp.path()));

        std::fs::write(
            tmp.path().join("app.js"),
            "import { initFeedbackWidget } from './holler.js';\n",
        )
        .expect("invariant: write js");
        assert!(detect_holler_widget_wired(tmp.path()));
    }

    #[tokio::test]
    async fn run_browser_qa_on_url_verifies_loopback_app_and_writes_report() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("qa-demo");
        std::fs::create_dir_all(repo.join(".git/info")).expect("invariant: .git/info");

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("invariant: bind");
        let port = listener.local_addr().expect("local_addr").port();
        let (tx, rx) = tokio::sync::oneshot::channel::<()>();
        let app = axum::Router::new().route(
            "/",
            axum::routing::get(|| async {
                axum::response::Html(
                    "<!doctype html><html><head><title>CEO Demo</title></head>\
                     <body><h1>Hello Vibe CEO</h1><button>Ship It</button><a href='#'>Docs</a></body></html>",
                )
            }),
        );
        let srv = tokio::spawn(async move {
            let _ = axum::serve(listener, app)
                .with_graceful_shutdown(async {
                    let _ = rx.await;
                })
                .await;
        });

        let qa = run_browser_qa_on_url(&repo, &format!("http://127.0.0.1:{port}/")).await;
        let _ = tx.send(());
        let _ = srv.await;

        assert_eq!(qa["passed"], true);
        assert_eq!(qa["http_status"], 200);
        assert!(repo.join(".chump-qa-report.json").is_file());
        let excl = std::fs::read_to_string(repo.join(".git/info/exclude")).expect("read exclude");
        assert!(excl.contains(".chump-artifacts"));
    }

    #[test]
    fn is_project_question_intent_separates_read_only_questions_from_build_requests() {
        assert!(is_project_question_intent(
            "how does auth work in this repo?"
        ));
        assert!(is_project_question_intent("what stack does this use"));
        assert!(is_project_question_intent("explain the architecture"));
        assert!(is_project_question_intent("why is the preview failing?"));
        assert!(is_project_question_intent("where are the routes defined?"));

        assert!(!is_project_question_intent("build a habit tracker app"));
        assert!(!is_project_question_intent("add dark mode toggle?"));
        assert!(!is_project_question_intent("can you fix the login crash?"));
        assert!(!is_project_question_intent(
            "refactor server.js to use express"
        ));
        assert!(!is_project_question_intent(""));
    }

    #[test]
    fn gather_project_qa_context_finds_keyword_matched_files_without_leaking_secrets() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("qa-ctx-demo");
        std::fs::create_dir_all(repo.join("src")).expect("invariant: src dir");
        std::fs::write(
            repo.join("src/billing.js"),
            "export function calculateInvoice(items) { return items.length * 10; }\n",
        )
        .expect("invariant: write billing.js");
        std::fs::write(
            repo.join(".env"),
            "STRIPE_SECRET_KEY=super_secret_never_leak_999\n",
        )
        .expect("invariant: write .env");

        let (ctx, cited) = gather_project_qa_context(&repo, "how does calculateInvoice work?");
        assert!(cited.iter().any(|f| f == "src/billing.js"));
        assert!(ctx.contains("calculateInvoice"));
        assert!(ctx.contains("STRIPE_SECRET_KEY (set)"));
        assert!(!ctx.contains("super_secret_never_leak_999"));
    }

    #[test]
    fn collect_project_file_tree_bfs_and_subproject_inventory_cover_monorepos() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("mega-monorepo");
        // Put 40 nested files inside an uppercase-A giant directory to simulate ComfyUI/ starving DFS.
        let giant = repo.join("AlphaGiant/deep/nested");
        std::fs::create_dir_all(&giant).expect("invariant: giant dir");
        for i in 0..40 {
            std::fs::write(giant.join(format!("file_{i:02}.py")), "x = 1\n")
                .expect("invariant: write giant file");
        }
        std::fs::write(
            repo.join("README.md"),
            "# Mega Suite\nAll 80 creative tools.\n",
        )
        .expect("invariant: write root readme");
        std::fs::create_dir_all(repo.join("zebra-app")).expect("invariant: zebra dir");
        std::fs::write(
            repo.join("zebra-app/package.json"),
            r#"{"name":"zebra-app","description":"Fast vector studio"}"#,
        )
        .expect("invariant: write zebra pkg");

        // Even with a tight 30-file cap, BFS MUST discover root README.md AND zebra-app/package.json!
        let tree = collect_project_file_tree(&repo, 30);
        assert!(tree.iter().any(|f| f == "README.md"));
        assert!(tree.iter().any(|f| f == "zebra-app/package.json"));

        let (ctx, cited) = gather_project_qa_context(&repo, "list all products in this repo");
        assert_eq!(
            cited
                .iter()
                .filter(|f| f.eq_ignore_ascii_case("README.md"))
                .count(),
            1
        );
        assert!(ctx.contains("zebra-app/"));
        assert!(ctx.contains("Fast vector studio"));
        assert!(ctx.contains("AlphaGiant/"));
    }
}

#[cfg(test)]
mod credible_1706_secret_file_deny_tests {
    use super::{is_secret_bearing_path, read_project_file_safe};

    #[test]
    fn secret_bearing_names_are_recognised_in_any_directory() {
        for p in [
            ".env",
            ".env.local",
            ".ENV.production",
            "sub/dir/.env",
            "prod.env",
            "certs/server.pem",
            "certs/server.key",
            "store.p12",
            ".ssh/id_rsa",
            ".ssh/id_ed25519.pub",
            ".netrc",
            ".npmrc",
            ".git-credentials",
            "config/credentials.json",
            "gcp/service-account.json",
            ".chump/oauth-token.json",
            "k8s/app-secrets.yaml",
            "deploy/secret.toml",
        ] {
            assert!(is_secret_bearing_path(p), "{p} must be denied");
        }
        for p in [
            "src/index.js",
            "README.md",
            "env.example.md",
            "src/environment.ts",
            "docs/secrets-policy.md",
            "package.json",
            "Cargo.toml",
            "keyboard.rs",
        ] {
            assert!(!is_secret_bearing_path(p), "{p} must be served");
        }
    }

    #[test]
    fn read_project_file_safe_refuses_dotenv_and_key_files_with_403() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("demo");
        std::fs::create_dir_all(repo.join("sub")).expect("invariant: sub dir");
        std::fs::write(repo.join(".env"), "SECRET=1\n").expect("invariant: write dotenv");
        std::fs::write(repo.join(".env.local"), "SECRET=2\n")
            .expect("invariant: write dotenv.local");
        std::fs::write(repo.join("sub/.env"), "SECRET=3\n").expect("invariant: write sub dotenv");
        std::fs::write(repo.join("sub/server.pem"), "-----BEGIN\n").expect("invariant: write pem");
        std::fs::write(repo.join("sub/ok.txt"), "fine\n").expect("invariant: write ok");

        for f in [
            ".env",
            ".env.local",
            "sub/.env",
            "./sub/.env",
            "sub/server.pem",
        ] {
            let err = read_project_file_safe(&repo, f).expect_err("secret file must be refused");
            assert_eq!(err.0, axum::http::StatusCode::FORBIDDEN, "{f}");
        }
        let ok = read_project_file_safe(&repo, "sub/ok.txt").expect("plain file still served");
        assert_eq!(ok["content"], "fine\n");
    }

    #[test]
    fn read_project_file_safe_refuses_symlinks_to_secret_files() {
        let tmp = tempfile::tempdir().expect("invariant: tempdir");
        let repo = tmp.path().join("demo");
        std::fs::create_dir_all(&repo).expect("invariant: create repo");
        std::fs::write(repo.join(".env"), "SECRET=1\n").expect("invariant: write dotenv");
        std::fs::write(repo.join("config.pem"), "-----BEGIN\n").expect("invariant: write pem");

        #[cfg(unix)]
        {
            use std::os::unix::fs as unix_fs;
            unix_fs::symlink(".env", repo.join("notes.txt"))
                .expect("invariant: create symlink to dotenv");
            unix_fs::symlink("config.pem", repo.join("app.txt"))
                .expect("invariant: create symlink to pem");

            let err = read_project_file_safe(&repo, "notes.txt")
                .expect_err("symlink to secret must be refused");
            assert_eq!(err.0, axum::http::StatusCode::FORBIDDEN);

            let err = read_project_file_safe(&repo, "app.txt")
                .expect_err("symlink to secret must be refused");
            assert_eq!(err.0, axum::http::StatusCode::FORBIDDEN);
        }
    }
}
