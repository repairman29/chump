//! `chump registry restore --from <path[.gz]|refs/stash/registry/<date>> [--to <path>] [--json]`
//! (RESILIENT-1902) — rebuild a hub's canonical gap store from a daily
//! off-node snapshot. Snapshots are produced by
//! `scripts/ops/registry-snapshot.sh`, which pushes a gzip of the dated
//! `sqlite3 .backup` (see RESILIENT-2282's `scripts/ops/store-backup.sh`) to
//! `refs/stash/registry/<date>` on `origin` (no CI; see
//! docs/process/STASHED_WORK.md for the ref convention).

use std::path::{Path, PathBuf};
use std::process::Command;

pub fn run(args: &[String]) -> i32 {
    match args.first().map(String::as_str) {
        Some("restore") => run_restore(&args[1..]),
        Some("--help") | Some("-h") | Some("help") | None => {
            print_help();
            0
        }
        Some(other) => {
            eprintln!("chump registry: unknown subcommand '{other}' (expected 'restore')");
            print_help();
            2
        }
    }
}

fn print_help() {
    println!("Usage:");
    println!(
        "  chump registry restore --from <path-to-db[.gz]|refs/stash/registry/<date>> [--to <path>] [--json]"
    );
}

fn default_to(repo_root: &Path) -> PathBuf {
    if let Ok(v) = std::env::var("CHUMP_STATE_DB") {
        let v = v.trim();
        if !v.is_empty() {
            return PathBuf::from(v);
        }
    }
    repo_root.join(".chump").join("state.db")
}

fn run_restore(args: &[String]) -> i32 {
    let mut from: Option<String> = None;
    let mut to: Option<PathBuf> = None;
    let mut json = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--from" => {
                from = args.get(i + 1).cloned();
                i += 2;
            }
            "--to" => {
                to = args.get(i + 1).map(PathBuf::from);
                i += 2;
            }
            "--json" => {
                json = true;
                i += 1;
            }
            other => {
                eprintln!("chump registry restore: unknown flag '{other}'");
                return 2;
            }
        }
    }
    let Some(from) = from else {
        eprintln!("chump registry restore: --from is required");
        return 2;
    };

    let repo_root = crate::repo_path::repo_root();
    let to = to.unwrap_or_else(|| default_to(&repo_root));

    let staged = match stage_source(&from, &repo_root) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("chump registry restore: {e}");
            return 1;
        }
    };

    let integrity = Command::new("sqlite3")
        .arg(&staged)
        .arg("PRAGMA integrity_check;")
        .output();
    let ok = matches!(&integrity, Ok(o) if o.status.success()
        && String::from_utf8_lossy(&o.stdout).trim() == "ok");
    if !ok {
        eprintln!("chump registry restore: integrity_check failed on restored db ({from})");
        let _ = std::fs::remove_file(&staged);
        return 1;
    }
    let count: i64 = Command::new("sqlite3")
        .arg(&staged)
        .arg("SELECT COUNT(*) FROM gaps;")
        .output()
        .ok()
        .and_then(|o| String::from_utf8_lossy(&o.stdout).trim().parse().ok())
        .unwrap_or(0);

    if let Some(parent) = to.parent() {
        if std::fs::create_dir_all(parent).is_err() {
            eprintln!(
                "chump registry restore: could not create {}",
                parent.display()
            );
            let _ = std::fs::remove_file(&staged);
            return 1;
        }
    }
    if std::fs::copy(&staged, &to).is_err() {
        eprintln!(
            "chump registry restore: could not write to {}",
            to.display()
        );
        let _ = std::fs::remove_file(&staged);
        return 1;
    }
    let _ = std::fs::remove_file(&staged);

    if json {
        println!(
            "{}",
            serde_json::json!({"from": from, "to": to.display().to_string(), "gaps": count})
        );
    } else {
        println!(
            "chump registry restore: restored {count} gaps from {from} to {}",
            to.display()
        );
    }
    0
}

/// Stage `from` (a local `.db`/`.db.gz` path, or a `refs/stash/registry/<date>`
/// ref on origin) as a plain, readable sqlite file under a fresh tmp path.
/// Caller owns cleanup of the returned path.
fn stage_source(from: &str, repo_root: &Path) -> Result<PathBuf, String> {
    let tmp = std::env::temp_dir().join(format!(
        "chump-registry-restore-{}-{}.db",
        std::process::id(),
        from.replace(['/', '.'], "_")
    ));
    let _ = std::fs::remove_file(&tmp);

    if let Some(date) = from.strip_prefix("refs/stash/registry/") {
        if date.is_empty() {
            return Err(format!("malformed ref '{from}'"));
        }
        let status = Command::new("git")
            .current_dir(repo_root)
            .args(["fetch", "origin", &format!("{from}:{from}")])
            .status()
            .map_err(|e| format!("git fetch failed to launch: {e}"))?;
        if !status.success() {
            return Err(format!("git fetch of {from} from origin failed"));
        }
        let out = Command::new("git")
            .current_dir(repo_root)
            .args(["show", &format!("{from}:state.db.gz")])
            .output()
            .map_err(|e| format!("git show failed to launch: {e}"))?;
        if !out.status.success() {
            return Err(format!("git show {from}:state.db.gz failed"));
        }
        let gz_path = tmp.with_extension("db.gz");
        std::fs::write(&gz_path, &out.stdout)
            .map_err(|e| format!("could not stage fetched blob: {e}"))?;
        gunzip_to(&gz_path, &tmp)?;
        let _ = std::fs::remove_file(&gz_path);
        return Ok(tmp);
    }

    let src = PathBuf::from(from);
    if !src.exists() {
        return Err(format!("source {} does not exist", src.display()));
    }
    if src.extension().map(|e| e == "gz").unwrap_or(false) {
        gunzip_to(&src, &tmp)?;
    } else {
        std::fs::copy(&src, &tmp).map_err(|e| format!("could not copy {}: {e}", src.display()))?;
    }
    Ok(tmp)
}

fn gunzip_to(gz_path: &Path, dest: &Path) -> Result<(), String> {
    let out = Command::new("gunzip")
        .arg("-c")
        .arg(gz_path)
        .output()
        .map_err(|e| format!("gunzip failed to launch: {e}"))?;
    if !out.status.success() {
        return Err(format!("gunzip of {} failed", gz_path.display()));
    }
    std::fs::write(dest, &out.stdout).map_err(|e| format!("could not write unpacked db: {e}"))
}
