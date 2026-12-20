//! Task queue tool: create, list, update, complete. Gives Chump continuity across heartbeat rounds.

use crate::task_contract;
use crate::task_db;
use anyhow::{anyhow, Result};
use async_trait::async_trait;
use axonerai::tool::Tool;
use serde_json::{json, Value};

pub struct TaskTool;

#[async_trait]
impl Tool for TaskTool {
    fn name(&self) -> String {
        "task".to_string()
    }

    fn description(&self) -> String {
        "Persistent task queue. Actions: create (title, repo?, issue_number?, assignee?, notes?, depends_on?) -> id; list (status?, assignee?) -> tasks; list_unblocked -> tasks with all deps satisfied; update (id, status, notes?) -> ok; complete (id, notes?) -> ok; add_dependency (id, depends_on_id) -> ok; remove_dependency (id, depends_on_id) -> ok; leases (list active leases); reap_leases (clear expired leases, optionally requeue stale in_progress). assignee: chump | mabel | jeff | any (for routing). Heartbeat rounds should list_unblocked first.".to_string()
    }

    fn input_schema(&self) -> Value {
        json!({
            "type": "object",
            "properties": {
                "action": { "type": "string", "description": "create | list | list_unblocked | update | complete | add_dependency | remove_dependency" },
                "id": { "type": "number", "description": "Task id (for update/complete/add_dependency/remove_dependency)" },
                "title": { "type": "string", "description": "Task title (for create)" },
                "repo": { "type": "string", "description": "Repo owner/name (for create)" },
                "issue_number": { "type": "number", "description": "GitHub issue number (for create)" },
                "priority": { "type": "number", "description": "Priority 0-10, higher = more urgent (for create/update)" },
                "assignee": { "type": "string", "description": "chump | mabel | jeff | any (for create; for list filter by assignee)" },
                "status": { "type": "string", "description": "open | in_progress | blocked | done | abandoned (for update)" },
                "notes": { "type": "string", "description": "Notes or description (for create/update/complete)" },
                "depends_on": { "type": "array", "items": { "type": "number" }, "description": "Task IDs this task depends on (for create)" },
                "depends_on_id": { "type": "number", "description": "Target dependency task ID (for add_dependency/remove_dependency)" },
                "requeue_stale": { "type": "boolean", "description": "For reap_leases: if true, tasks stuck in_progress with expired lease are set back to open." }
            },
            "required": ["action"]
        })
    }

    async fn execute(&self, input: Value) -> Result<String> {
        if let Err(e) = crate::limits::check_tool_input_len(&input) {
            return Err(anyhow!("{}", e));
        }
        if !task_db::task_available() {
            return Err(anyhow!("Task DB not available (sessions dir?)"));
        }
        let action = input
            .get("action")
            .and_then(|v| v.as_str())
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "list".to_string());

        match action.as_str() {
            "create" => {
                let title = input
                    .get("title")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| anyhow!("create requires title"))?
                    .trim();
                if title.is_empty() {
                    return Err(anyhow!("title is empty"));
                }
                let repo = input
                    .get("repo")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let issue_number = input.get("issue_number").and_then(|v| v.as_i64());
                let priority = input
                    .get("priority")
                    .and_then(|v| v.as_i64())
                    .map(|p| p.clamp(0, 10));
                let assignee = input
                    .get("assignee")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let raw_notes = input
                    .get("notes")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let notes = Some(task_contract::ensure_contract(raw_notes, title, repo));
                let depends_on: Option<Vec<i64>> = input
                    .get("depends_on")
                    .and_then(|v| v.as_array())
                    .map(|arr| arr.iter().filter_map(|v| v.as_i64()).collect());
                let id = task_db::task_create_with_deps(
                    title,
                    repo,
                    issue_number,
                    priority,
                    assignee,
                    notes.as_deref(),
                    depends_on.as_deref(),
                )?;
                let dep_note = match &depends_on {
                    Some(ids) if !ids.is_empty() => format!(" (depends on: {:?})", ids),
                    _ => String::new(),
                };
                Ok(format!("Created task {} (id {}){}", title, id, dep_note))
            }
            "list" => {
                let assignee = input
                    .get("assignee")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let status = input
                    .get("status")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let rows = match (assignee, status) {
                    (Some(a), None) => task_db::task_list_for_assignee(a)?,
                    (Some(a), Some(st)) => task_db::task_list(Some(st))?
                        .into_iter()
                        .filter(|r| {
                            r.assignee
                                .as_deref()
                                .unwrap_or("chump")
                                .eq_ignore_ascii_case(a)
                        })
                        .collect(),
                    (None, st) => task_db::task_list(st)?,
                };
                if rows.is_empty() {
                    return Ok("No tasks.".to_string());
                }
                let lines: Vec<String> = rows
                    .into_iter()
                    .map(|r| format_task_line(&r))
                    .collect();
                Ok(lines.join("\n"))
            }
            "update" => {
                let id = input
                    .get("id")
                    .and_then(|v| v.as_i64())
                    .ok_or_else(|| anyhow!("update requires id"))?;
                let status = input
                    .get("status")
                    .and_then(|v| v.as_str())
                    .ok_or_else(|| anyhow!("update requires status"))?
                    .trim();
                if !["open", "in_progress", "blocked", "done", "abandoned"].contains(&status) {
                    return Err(anyhow!(
                        "status must be open, in_progress, blocked, done, or abandoned"
                    ));
                }
                let notes = input
                    .get("notes")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let ok = task_db::task_update_status(id, status, notes)?;
                if let Some(pri) = input
                    .get("priority")
                    .and_then(|v| v.as_i64())
                    .map(|p| p.clamp(0, 10))
                {
                    let _ = task_db::task_update_priority(id, pri);
                }
                if ok {
                    Ok(format!("Updated task {} to {}.", id, status))
                } else {
                    Err(anyhow!("Task id {} not found.", id))
                }
            }
            "complete" => {
                let id = input
                    .get("id")
                    .and_then(|v| v.as_i64())
                    .ok_or_else(|| anyhow!("complete requires id"))?;
                let notes = input
                    .get("notes")
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty());
                let ok = task_db::task_complete(id, notes)?;
                if ok {
                    Ok(format!("Task {} completed.", id))
                } else {
                    Err(anyhow!("Task id {} not found.", id))
                }
            }
            "leases" => {
                let rows = task_db::task_leases_list()?;
                if rows.is_empty() {
                    return Ok("No active task leases.".to_string());
                }
                let lines: Vec<String> = rows
                    .into_iter()
                    .map(|l| {
                        format!(
                            "task_id={} owner={} expires_at={}",
                            l.task_id, l.owner, l.expires_at_secs
                        )
                    })
                    .collect();
                Ok(lines.join("\n"))
            }
            "reap_leases" => {
                let requeue_stale = input
                    .get("requeue_stale")
                    .and_then(|v| v.as_bool())
                    .unwrap_or(true);
                let cleared = task_db::task_reap_expired_leases()?;
                let requeued = if requeue_stale {
                    let stuck_secs = input
                        .get("stuck_secs")
                        .and_then(|v| v.as_u64())
                        .unwrap_or(1800);
                    task_db::task_requeue_stuck_in_progress(stuck_secs)?
                } else {
                    0
                };
                Ok(format!(
                    "Reaped expired leases: cleared={} requeued={}.",
                    cleared, requeued
                ))
            }
            "list_unblocked" => {
                let rows = task_db::task_list_unblocked()?;
                if rows.is_empty() {
                    return Ok("No unblocked tasks.".to_string());
                }
                let lines: Vec<String> = rows.into_iter().map(|r| format_task_line(&r)).collect();
                Ok(format!("Unblocked tasks (ready to work on):\n{}", lines.join("\n")))
            }
            "add_dependency" => {
                let id = input
                    .get("id")
                    .and_then(|v| v.as_i64())
                    .ok_or_else(|| anyhow!("add_dependency requires id"))?;
                let dep_id = input
                    .get("depends_on_id")
                    .and_then(|v| v.as_i64())
                    .ok_or_else(|| anyhow!("add_dependency requires depends_on_id"))?;
                task_db::task_add_dependency(id, dep_id)?;
                Ok(format!("Task {} now depends on task {}.", id, dep_id))
            }
            "remove_dependency" => {
                let id = input
                    .get("id")
                    .and_then(|v| v.as_i64())
                    .ok_or_else(|| anyhow!("remove_dependency requires id"))?;
                let dep_id = input
                    .get("depends_on_id")
                    .and_then(|v| v.as_i64())
                    .ok_or_else(|| anyhow!("remove_dependency requires depends_on_id"))?;
                let removed = task_db::task_remove_dependency(id, dep_id)?;
                if removed {
                    Ok(format!("Removed dependency: task {} no longer depends on {}.", id, dep_id))
                } else {
                    Ok(format!("Task {} did not depend on {}.", id, dep_id))
                }
            }
            _ => Err(anyhow!(
                "action must be create, list, list_unblocked, update, complete, add_dependency, remove_dependency, leases, or reap_leases"
            )),
        }
    }
}

fn format_task_line(r: &task_db::TaskRow) -> String {
    let repo = r.repo.as_deref().unwrap_or("—");
    let issue = r
        .issue_number
        .map(|n| n.to_string())
        .unwrap_or_else(|| "—".to_string());
    let assignee_str = r.assignee.as_deref().unwrap_or("chump");
    let deps = match &r.depends_on {
        Some(d) => format!(" | deps={}", d),
        None => String::new(),
    };
    format!(
        "id={} | pri={} | assignee={} | {} | repo={} issue={} | {}{}  | notes={}",
        r.id,
        r.priority,
        assignee_str,
        r.title,
        repo,
        issue,
        r.status,
        deps,
        r.notes.as_deref().unwrap_or("")
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn list_with_assignee_and_status_validates_and_filters_status() {
        let tmp = tempfile::tempdir().expect("tempdir");
        let _guard = task_db::TestTaskDbGuard::new(tmp.path().join("chump_tasks_test.db"));
        let tool = TaskTool;

        let bad = tool
            .execute(json!({"action": "list", "assignee": "jeff", "status": "pending"}))
            .await;
        assert!(
            bad.is_err(),
            "invalid status must be rejected even when assignee is provided"
        );
        let err_msg = bad.unwrap_err().to_string();
        assert!(err_msg.contains("unknown status filter"), "got: {err_msg}");

        // Seed tasks across two assignees and two statuses to kill both the
        // "drop assignee filter in (Some, Some)" mutant and the "ignore status" mutant.
        let jeff_open =
            task_db::task_create("Jeff open task", None, None, Some(2), Some("jeff"), None)
                .expect("create jeff open");
        let jeff_done =
            task_db::task_create("Jeff done task", None, None, Some(1), Some("jeff"), None)
                .expect("create jeff done");
        task_db::task_update_status(jeff_done, "done", Some("finished")).expect("mark jeff done");
        let _other_open = task_db::task_create(
            "Sprocket open task",
            None,
            None,
            Some(3),
            Some("sprocket"),
            None,
        )
        .expect("create sprocket open");
        assert!(jeff_open > 0);

        let open_for_jeff = tool
            .execute(json!({"action": "list", "assignee": "JEFF", "status": "open"}))
            .await
            .expect("valid (assignee, status) list must succeed");
        assert!(
            open_for_jeff.contains("Jeff open task"),
            "expected Jeff's open task in output: {open_for_jeff}"
        );
        assert!(
            !open_for_jeff.contains("Sprocket open task"),
            "other assignee's task must be filtered out in (Some, Some): {open_for_jeff}"
        );
        assert!(
            !open_for_jeff.contains("Jeff done task"),
            "done task must be filtered out when status=open: {open_for_jeff}"
        );

        let done_for_jeff = tool
            .execute(json!({"action": "list", "assignee": "jeff", "status": "done"}))
            .await
            .expect("status=done list for jeff must succeed");
        assert!(
            done_for_jeff.contains("Jeff done task"),
            "expected Jeff's done task in output: {done_for_jeff}"
        );
        assert!(
            !done_for_jeff.contains("Jeff open task")
                && !done_for_jeff.contains("Sprocket open task"),
            "unexpected rows in done_for_jeff: {done_for_jeff}"
        );
    }
}
