//! RESILIENT-1902: `chump registry restore --from <path|ref>` — rebuild a
//! canonical gap-store `state.db` from a RESILIENT-1902 registry snapshot
//! (`scripts/ops/registry-snapshot.sh`'s `state-<date>.db.gz`, either a local
//! file or a `refs/stash/registry/<date>` ref on `origin`), so a dead hub can
//! be reseeded with nothing but git + sqlite3.
//!
//! `--from refs/stash/registry/<date>` fetches that ref from `origin` into a
//! throwaway ref, reads the single `state-<date>.db.gz` blob out of its tree
//! via `git show`, and restores from that. `--from <path>` restores directly
//! from a local `.gz` or raw `.db` file.
//!
//! Registered through the INFRA-1748 self-registration interface
//! (`commands::registry::CommandEntry`) under the name `registry`, so
//! `src/main.rs` carries no dispatch arm for it.

use crate::commands::registry::{CommandEntry, CommandOutcome};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Command;

inventory::submit! { CommandEntry::new("registry", run_cli) }

fn repo_root() -> PathBuf {
    if let Ok(r) = std::env::var("CHUMP_REPO_ROOT") {
        return PathBuf::from(r);
    }
    let mut dir = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    loop {
        if dir.join(".git").exists() {
            return dir;
        }
        if !dir.pop() {
            return PathBuf::from(".");
        }
    }
}

/// Resolve `--from <path|ref>` into bytes of a (possibly gzipped) sqlite file.
/// `source` starting with `refs/stash/` is fetched from `origin`; anything
/// else is read as a local filesystem path.
fn resolve_snapshot_bytes(root: &Path, source: &str) -> anyhow::Result<Vec<u8>> {
    if source.starts_with("refs/stash/") {
        let fetch = Command::new("git")
            .current_dir(root)
            .args([
                "fetch",
                "origin",
                &format!("{source}:refs/registry-restore-fetch"),
                "--quiet",
            ])
            .status()?;
        if !fetch.success() {
            anyhow::bail!("git fetch of {source} from origin failed");
        }
        let ls = Command::new("git")
            .current_dir(root)
            .args([
                "ls-tree",
                "-r",
                "--name-only",
                "refs/registry-restore-fetch",
            ])
            .output()?;
        let names = String::from_utf8_lossy(&ls.stdout);
        let blob_path = names
            .lines()
            .next()
            .ok_or_else(|| anyhow::anyhow!("{source} has no files in its tree"))?
            .to_string();
        let show = Command::new("git")
            .current_dir(root)
            .args(["show", &format!("refs/registry-restore-fetch:{blob_path}")])
            .output()?;
        let _ = Command::new("git")
            .current_dir(root)
            .args(["update-ref", "-d", "refs/registry-restore-fetch"])
            .status();
        if !show.status.success() {
            anyhow::bail!("git show {source}:{blob_path} failed");
        }
        Ok(show.stdout)
    } else {
        let mut f = std::fs::File::open(source)
            .map_err(|e| anyhow::anyhow!("cannot open snapshot {source}: {e}"))?;
        let mut buf = Vec::new();
        f.read_to_end(&mut buf)?;
        Ok(buf)
    }
}

fn maybe_gunzip(bytes: Vec<u8>) -> anyhow::Result<Vec<u8>> {
    use std::io::Write as _;
    // gzip magic: 0x1f 0x8b
    if bytes.len() >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b {
        let mut child = Command::new("gunzip")
            .arg("-c")
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .spawn()?;
        child.stdin.take().expect("piped stdin").write_all(&bytes)?;
        let out = child.wait_with_output()?;
        if !out.status.success() {
            anyhow::bail!("gunzip failed: {}", String::from_utf8_lossy(&out.stderr));
        }
        Ok(out.stdout)
    } else {
        Ok(bytes)
    }
}

fn gaps_count(db_path: &Path) -> anyhow::Result<i64> {
    let out = Command::new("sqlite3")
        .arg(db_path)
        .arg("SELECT COUNT(*) FROM gaps;")
        .output()?;
    if !out.status.success() {
        anyhow::bail!(
            "sqlite3 gaps count failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }
    String::from_utf8_lossy(&out.stdout)
        .trim()
        .parse::<i64>()
        .map_err(|e| anyhow::anyhow!("unparseable gaps count: {e}"))
}

fn integrity_ok(db_path: &Path) -> anyhow::Result<bool> {
    let out = Command::new("sqlite3")
        .arg(db_path)
        .arg("PRAGMA integrity_check;")
        .output()?;
    Ok(out.status.success() && String::from_utf8_lossy(&out.stdout).trim() == "ok")
}

/// Core restore logic, separated from CLI arg-parsing + ambient emission so
/// unit tests can drive it directly against a throwaway git/sqlite fixture.
pub fn restore(root: &Path, from: &str, into: &Path) -> anyhow::Result<i64> {
    let raw = resolve_snapshot_bytes(root, from)?;
    let db_bytes = maybe_gunzip(raw)?;

    if let Some(parent) = into.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let tmp = into.with_extension("restore-tmp");
    std::fs::write(&tmp, &db_bytes)?;

    if !integrity_ok(&tmp)? {
        let _ = std::fs::remove_file(&tmp);
        anyhow::bail!("restored snapshot from {from} fails PRAGMA integrity_check");
    }
    let count = gaps_count(&tmp)?;

    std::fs::rename(&tmp, into)?;
    Ok(count)
}

fn run_cli(args: &[String]) -> CommandOutcome {
    // args[0]="chump" args[1]="registry" args[2]="restore" ...
    if args.get(2).map(String::as_str) != Some("restore") {
        anyhow::bail!(
            "usage: chump registry restore --from <path|refs/stash/registry/DATE> [--into <db-path>]"
        );
    }

    let mut from: Option<String> = None;
    let mut into: Option<PathBuf> = None;
    let mut i = 3;
    while i < args.len() {
        match args[i].as_str() {
            "--from" => {
                from = args.get(i + 1).cloned();
                i += 2;
            }
            "--into" => {
                into = args.get(i + 1).map(PathBuf::from);
                i += 2;
            }
            other => anyhow::bail!("unknown flag: {other}"),
        }
    }
    let from =
        from.ok_or_else(|| anyhow::anyhow!("--from <path|refs/stash/registry/DATE> is required"))?;
    let root = repo_root();
    let into = into.unwrap_or_else(|| {
        std::env::var("CHUMP_STATE_DB")
            .map(PathBuf::from)
            .unwrap_or_else(|_| root.join(".chump/state.db"))
    });

    let count = restore(&root, &from, &into)?;
    println!(
        "registry restore: rebuilt {} from {} — gaps={}",
        into.display(),
        from,
        count
    );
    // scanner-anchor: "kind":"registry_restore_ok"
    let _ = crate::ambient_emit::emit(&crate::ambient_emit::EmitArgs {
        kind: "registry_restore_ok".to_string(),
        source: Some("chump-registry-restore".to_string()),
        fields: vec![
            ("from".to_string(), from.clone()),
            ("into".to_string(), into.display().to_string()),
            ("gaps".to_string(), count.to_string()),
        ],
        ..Default::default()
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn sh(dir: &Path, cmd: &str) {
        let status = Command::new("bash")
            .arg("-c")
            .arg(cmd)
            .current_dir(dir)
            .status()
            .unwrap();
        assert!(status.success(), "command failed: {cmd}");
    }

    fn make_source_db(path: &Path, rows: usize) {
        let create = format!(
            "sqlite3 {} \"CREATE TABLE gaps(id TEXT PRIMARY KEY, status TEXT); \
             WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<{rows}) \
             INSERT INTO gaps SELECT 'G-'||i,'open' FROM c;\"",
            path.display()
        );
        sh(path.parent().unwrap(), &create);
    }

    #[test]
    fn restore_from_local_raw_db_matches_row_count() {
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("state-src.db");
        make_source_db(&src, 37);

        let into = tmp.path().join("restored/state.db");
        let count = restore(tmp.path(), src.to_str().unwrap(), &into).unwrap();
        assert_eq!(count, 37);
        assert_eq!(gaps_count(&into).unwrap(), 37);
    }

    #[test]
    fn restore_from_local_gz_matches_row_count() {
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("state-src.db");
        make_source_db(&src, 12);
        sh(
            tmp.path(),
            &format!("gzip -c {} > state-src.db.gz", src.display()),
        );
        let gz = tmp.path().join("state-src.db.gz");

        let into = tmp.path().join("restored/state.db");
        let count = restore(tmp.path(), gz.to_str().unwrap(), &into).unwrap();
        assert_eq!(count, 12);
    }

    #[test]
    fn restore_refuses_corrupt_snapshot() {
        let tmp = tempfile::tempdir().unwrap();
        let bad = tmp.path().join("bad.db");
        std::fs::write(&bad, b"not a sqlite file").unwrap();

        let into = tmp.path().join("restored/state.db");
        let err = restore(tmp.path(), bad.to_str().unwrap(), &into).unwrap_err();
        assert!(err.to_string().contains("integrity_check"));
        assert!(!into.exists());
    }

    #[test]
    fn restore_from_git_ref_matches_row_count() {
        let tmp = tempfile::tempdir().unwrap();
        let remote = tmp.path().join("remote.git");
        sh(
            tmp.path(),
            &format!("git init --bare -q {}", remote.display()),
        );

        let work = tmp.path().join("work");
        std::fs::create_dir_all(&work).unwrap();
        sh(&work, "git init -q");
        sh(
            &work,
            &format!("git remote add origin {}", remote.display()),
        );

        let src = work.join("state-src.db");
        make_source_db(&src, 5);
        sh(&work, "gzip -c state-src.db > state-20261209.db.gz");

        // Build an orphan commit containing just the gz blob, push to refs/stash/registry/<date>.
        sh(
            &work,
            "BLOB=$(git hash-object -w state-20261209.db.gz) && \
             IDX=$(mktemp) && \
             GIT_INDEX_FILE=$IDX git read-tree --empty && \
             GIT_INDEX_FILE=$IDX git update-index --add --cacheinfo 100644,$BLOB,state-20261209.db.gz && \
             TREE=$(GIT_INDEX_FILE=$IDX git write-tree) && \
             COMMIT=$(git commit-tree $TREE -m snap) && \
             git push origin $COMMIT:refs/stash/registry/20261209 -q",
        );

        let into = work.join("restored/state.db");
        let count = restore(&work, "refs/stash/registry/20261209", &into).unwrap();
        assert_eq!(count, 5);
    }
}
