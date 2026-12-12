//! ZERO-WASTE-191: pre-warmed fixed-slot worktree pool.
//!
//! Replaces unbounded cold `git worktree add` + per-worktree `target/` sprawl
//! with a fixed number of slots under one pool root:
//!
//! ```text
//! <root>/target            shared build dir (single copy)
//! <root>/slot-0 .. slot-N  git worktrees; each has `target -> <root>/target`
//! <root>/slot-K.lease      atomic lease file (create_new), holds owner + pid
//! ```
//!
//! Config (`config.toml`):
//! ```toml
//! [worktree_pool]
//! root = "/mnt/print1/work/chump-pool"
//! max_slots = 3
//! ```
//!
//! * Lease is atomic (`O_EXCL` create); a lease whose pid is dead is reclaimed
//!   (crash recovery).
//! * Acquire resets the slot to `base` on a named branch (never detached),
//!   cleans untracked files (keeping `target`), and re-ensures the symlink.
//! * Release parks the slot on `pool/slot-N` so no detached HEADs are left.

use anyhow::{anyhow, bail, Context, Result};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

pub const DEFAULT_MAX_SLOTS: usize = 3;

#[derive(Debug, Clone)]
pub struct PoolConfig {
    pub root: PathBuf,
    pub max_slots: usize,
}

impl PoolConfig {
    /// Parse the `[worktree_pool]` table of a config.toml string
    /// (minimal `key = value` reader; no TOML dependency needed).
    pub fn from_toml(s: &str) -> Result<Self> {
        let (mut in_sec, mut root, mut max_slots) = (false, None, DEFAULT_MAX_SLOTS);
        let mut found = false;
        for line in s.lines() {
            let l = line.split('#').next().unwrap_or("").trim();
            if l.starts_with('[') {
                in_sec = l == "[worktree_pool]";
                found |= in_sec;
            } else if in_sec {
                if let Some((k, v)) = l.split_once('=') {
                    let v = v.trim().trim_matches('"');
                    match k.trim() {
                        "root" => root = Some(PathBuf::from(v)),
                        "max_slots" => max_slots = v.parse::<usize>().context("max_slots")?.max(1),
                        _ => {}
                    }
                }
            }
        }
        if !found {
            bail!("missing [worktree_pool] section");
        }
        let root = root.ok_or_else(|| anyhow!("[worktree_pool].root required"))?;
        Ok(Self { root, max_slots })
    }

    pub fn from_file(p: &Path) -> Result<Self> {
        Self::from_toml(&fs::read_to_string(p).with_context(|| p.display().to_string())?)
    }
}

/// A leased slot. Dropping it without `release` leaves the lease for crash
/// recovery (pid liveness) rather than silently resetting work.
#[derive(Debug)]
pub struct Slot {
    pub index: usize,
    pub path: PathBuf,
    lease: PathBuf,
}

pub struct WorktreePool {
    cfg: PoolConfig,
    repo: PathBuf,
}

fn git(dir: &Path, args: &[&str]) -> Result<String> {
    let out = Command::new("git").current_dir(dir).args(args).output()?;
    if !out.status.success() {
        bail!(
            "git {} failed: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

fn pid_alive(pid: u32) -> bool {
    if Path::new("/proc/self").exists() {
        return Path::new(&format!("/proc/{pid}")).exists();
    }
    Command::new("kill")
        .args(["-0", &pid.to_string()])
        .output()
        .map(|o| o.status.success())
        .unwrap_or(true)
}

impl WorktreePool {
    pub fn new(cfg: PoolConfig, repo: &Path) -> Self {
        Self {
            cfg,
            repo: repo.to_path_buf(),
        }
    }

    fn slot_path(&self, i: usize) -> PathBuf {
        self.cfg.root.join(format!("slot-{i}"))
    }
    fn lease_path(&self, i: usize) -> PathBuf {
        self.cfg.root.join(format!("slot-{i}.lease"))
    }
    pub fn shared_target(&self) -> PathBuf {
        self.cfg.root.join("target")
    }

    /// Try to take the lease atomically; reclaim if the holder died.
    fn try_lease(&self, i: usize, pid: u32) -> Result<Option<PathBuf>> {
        let lease = self.lease_path(i);
        for _ in 0..2 {
            match fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&lease)
            {
                Ok(mut f) => {
                    use std::io::Write;
                    write!(f, "{pid}")?;
                    return Ok(Some(lease));
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                    let holder = fs::read_to_string(&lease)
                        .ok()
                        .and_then(|s| s.trim().parse::<u32>().ok());
                    match holder {
                        Some(p) if pid_alive(p) => return Ok(None),
                        // dead or unparseable (half-written) holder: reclaim
                        Some(_) => {
                            let _ = fs::remove_file(&lease);
                        }
                        None => return Ok(None),
                    }
                }
                Err(e) => return Err(e.into()),
            }
        }
        Ok(None)
    }

    /// Acquire a warm slot reset to `base` (e.g. `origin/main`) on `branch`.
    /// Returns `Ok(None)` when every slot is leased (cap enforced — no new
    /// worktrees/target dirs are ever created beyond `max_slots`).
    pub fn acquire(&self, branch: &str, base: &str) -> Result<Option<Slot>> {
        fs::create_dir_all(&self.cfg.root)?;
        fs::create_dir_all(self.shared_target())?;
        let pid = std::process::id();
        for i in 0..self.cfg.max_slots {
            let Some(lease) = self.try_lease(i, pid)? else {
                continue;
            };
            let path = self.slot_path(i);
            if let Err(e) = self.prepare(i, &path, branch, base) {
                let _ = fs::remove_file(&lease);
                return Err(e);
            }
            return Ok(Some(Slot {
                index: i,
                path,
                lease,
            }));
        }
        Ok(None)
    }

    fn prepare(&self, i: usize, path: &Path, branch: &str, base: &str) -> Result<()> {
        if !path.join(".git").exists() {
            let park = format!("pool/slot-{i}");
            git(
                &self.repo,
                &[
                    "worktree",
                    "add",
                    "-f",
                    "-B",
                    &park,
                    &path.to_string_lossy(),
                    base,
                ],
            )?;
        }
        git(path, &["reset", "--hard", "--quiet"])?;
        git(path, &["checkout", "--quiet", "-B", branch, base])?;
        git(path, &["reset", "--hard", "--quiet", base])?;
        git(path, &["clean", "-fdxq", "-e", "target"])?;
        self.link_target(path)
    }

    fn link_target(&self, path: &Path) -> Result<()> {
        let link = path.join("target");
        let want = self.shared_target();
        if let Ok(cur) = fs::read_link(&link) {
            if cur == want {
                return Ok(());
            }
            fs::remove_file(&link)?;
        } else if link.exists() {
            fs::remove_dir_all(&link)?;
        }
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&want, &link)?;
            Ok(())
        }
        #[cfg(not(unix))]
        {
            bail!("worktree pool requires unix symlinks")
        }
    }

    /// Release: reset, park on `pool/slot-N` (no detached HEAD), drop the
    /// work branch, free the lease.
    pub fn release(&self, slot: Slot) -> Result<()> {
        let branch = git(&slot.path, &["rev-parse", "--abbrev-ref", "HEAD"]).unwrap_or_default();
        let park = format!("pool/slot-{}", slot.index);
        git(&slot.path, &["reset", "--hard", "--quiet"])?;
        git(&slot.path, &["clean", "-fdxq", "-e", "target"])?;
        git(&slot.path, &["checkout", "--quiet", "-B", &park, "HEAD"])?;
        if !branch.is_empty() && branch != "HEAD" && branch != park {
            let _ = git(&self.repo, &["branch", "-D", &branch]);
        }
        fs::remove_file(&slot.lease).ok();
        Ok(())
    }

    /// Number of currently-live leases (for tests / status).
    pub fn leased(&self) -> usize {
        (0..self.cfg.max_slots)
            .filter(|i| {
                fs::read_to_string(self.lease_path(*i))
                    .ok()
                    .and_then(|s| s.trim().parse::<u32>().ok())
                    .map(pid_alive)
                    .unwrap_or(false)
            })
            .count()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(unix)]
    use std::time::Instant;

    #[cfg(unix)]
    fn setup() -> (tempfile::TempDir, PathBuf, WorktreePool) {
        let td = tempfile::tempdir().unwrap();
        let repo = td.path().join("repo");
        fs::create_dir_all(&repo).unwrap();
        git(&repo, &["init", "-q", "-b", "main"]).unwrap();
        git(&repo, &["config", "user.email", "t@t"]).unwrap();
        git(&repo, &["config", "user.name", "t"]).unwrap();
        fs::write(repo.join("a.txt"), "a").unwrap();
        git(&repo, &["add", "."]).unwrap();
        git(&repo, &["commit", "-qm", "init"]).unwrap();
        let cfg = PoolConfig::from_toml(&format!(
            "[worktree_pool]\nroot = \"{}\"\nmax_slots = 2\n",
            td.path().join("pool").display()
        ))
        .unwrap();
        let pool = WorktreePool::new(cfg, &repo);
        (td, repo, pool)
    }

    #[test]
    fn config_defaults() {
        let c = PoolConfig::from_toml("[worktree_pool]\nroot=\"/x\"").unwrap();
        assert_eq!(c.max_slots, DEFAULT_MAX_SLOTS);
        assert!(PoolConfig::from_toml("").is_err());
    }

    #[cfg(unix)]
    #[test]
    fn acquire_reset_cap_release_no_detached() {
        let (_td, repo, pool) = setup();
        let s0 = pool.acquire("work/a", "main").unwrap().unwrap();
        fs::write(s0.path.join("junk"), "x").unwrap();
        let s1 = pool.acquire("work/b", "main").unwrap().unwrap();
        assert!(pool.acquire("work/c", "main").unwrap().is_none(), "cap");
        assert_eq!(pool.leased(), 2);
        assert_eq!(
            fs::read_link(s0.path.join("target")).unwrap(),
            pool.shared_target()
        );
        let p0 = s0.path.clone();
        pool.release(s0).unwrap();
        // re-acquire is fast, clean, and re-links target
        let t = Instant::now();
        let s0 = pool.acquire("work/d", "main").unwrap().unwrap();
        assert!(t.elapsed().as_secs() < 2);
        assert_eq!(s0.path, p0);
        assert!(!s0.path.join("junk").exists());
        pool.release(s0).unwrap();
        pool.release(s1).unwrap();
        assert_eq!(pool.leased(), 0);
        for i in 0..2 {
            let h = git(&pool.slot_path(i), &["rev-parse", "--abbrev-ref", "HEAD"]).unwrap();
            assert_eq!(h, format!("pool/slot-{i}"));
        }
        let br = git(&repo, &["branch", "--list", "work/*"]).unwrap();
        assert!(br.is_empty(), "leftover branches: {br}");
    }

    #[cfg(unix)]
    #[test]
    fn crash_recovery_reclaims_dead_lease() {
        let (_td, _repo, pool) = setup();
        fs::create_dir_all(&pool.cfg.root).unwrap();
        // pid far above pid_max => dead
        fs::write(pool.lease_path(0), "4194999").unwrap();
        let s = pool.acquire("work/x", "main").unwrap().unwrap();
        assert_eq!(s.index, 0);
        pool.release(s).unwrap();
    }
}
