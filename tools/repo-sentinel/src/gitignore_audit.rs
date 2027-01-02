//! `.gitignore` blind spots, and the opt-in fixes for them.
use crate::scanner::{git, is_git_repo};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

const HOOK: &str =
    "#!/bin/sh\n# installed by repo-sentinel\nexec repo-sentinel scan --staged --fail-on high\n";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HardenResult {
    pub repo_path: String,
    pub missing_patterns: Vec<String>,
    pub applied: bool,
    pub hook_installed: bool,
}

fn read_gitignore(repo_path: &Path) -> Result<String, String> {
    match fs::read(repo_path.join(".gitignore")) {
        Ok(b) => Ok(String::from_utf8_lossy(&b).into_owned()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(e) => Err(format!(".gitignore: {e}")),
    }
}

pub fn audit_gitignore(repo_path: &Path) -> Result<Vec<String>, String> {
    let content = read_gitignore(repo_path)?;
    let have: HashSet<&str> = content.lines().map(str::trim).collect();
    let mut missing = Vec::new();
    if !(have.contains(".env*") || have.contains(".env") && have.contains(".env.*")) {
        missing.push(".env*".to_string());
    }
    for p in ["*service*account*.json", "*.bak", "*.backup", "*.pem"] {
        if !have.contains(p) {
            missing.push(p.to_string());
        }
    }
    Ok(missing)
}

/// Where the hook goes, or why it must not be written. Never replaces someone else's hook.
fn hook_target(repo_path: &Path) -> Result<PathBuf, String> {
    let by_hand = "add `repo-sentinel scan --staged --fail-on high` to it by hand";
    if !is_git_repo(repo_path)? {
        return Err("--install-hook needs a git repository".to_string());
    }
    // `git config` exits 1 when the key is unset.
    if let Ok(dir) = git(repo_path, &["config", "core.hooksPath"]) {
        let dir = String::from_utf8_lossy(&dir).trim().to_string();
        return Err(format!(
            "core.hooksPath is set to {dir}, which other repositories may share; {by_hand}"
        ));
    }
    let out = git(repo_path, &["rev-parse", "--git-path", "hooks/pre-commit"])?;
    let hook = repo_path.join(String::from_utf8_lossy(&out).trim_end());
    match fs::symlink_metadata(&hook) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(hook),
        Err(e) => Err(format!("{}: {e}", hook.display())),
        Ok(_) if fs::read(&hook).is_ok_and(|b| b == HOOK.as_bytes()) => Ok(hook),
        Ok(_) => Err(format!(
            "{} already exists and was left alone; {by_hand}",
            hook.display()
        )),
    }
}

/// Without `apply` this only reports. Every refusal happens before the first write.
pub fn harden_repo(
    repo_path: &Path,
    apply: bool,
    install_hook: bool,
) -> Result<HardenResult, String> {
    if !repo_path.is_dir() {
        return Err(format!("Not a directory: {}", repo_path.display()));
    }
    let missing_patterns = audit_gitignore(repo_path)?;
    let hook = (apply && install_hook)
        .then(|| hook_target(repo_path))
        .transpose()?;

    let applied = apply && !missing_patterns.is_empty();
    if applied {
        // Append, so the existing bytes are never rewritten.
        let existing = read_gitignore(repo_path)?;
        let mut add = String::new();
        if !existing.is_empty() && !existing.ends_with('\n') {
            add.push('\n');
        }
        add.push_str("# added by repo-sentinel\n");
        for p in &missing_patterns {
            add.push_str(p);
            add.push('\n');
        }
        if missing_patterns.iter().any(|p| p == ".env*") {
            add.push_str("!.env.example\n");
        }
        use std::io::Write;
        fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(repo_path.join(".gitignore"))
            .and_then(|mut f| f.write_all(add.as_bytes()))
            .map_err(|e| format!(".gitignore: {e}"))?;
    }

    let hook_installed = hook.is_some();
    if let Some(path) = hook {
        write_hook(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    }
    Ok(HardenResult {
        repo_path: repo_path.to_string_lossy().into_owned(),
        missing_patterns,
        applied,
        hook_installed,
    })
}

fn write_hook(path: &Path) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    fs::write(path, HOOK)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o755))?;
    }
    Ok(())
}
