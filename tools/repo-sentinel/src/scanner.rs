//! Walks a repository (or its staged diff) and applies the patterns.
//! Rule of thumb: anything that stops a file from being checked is reported, never skipped quietly.
use crate::gitignore_audit::audit_gitignore;
use crate::patterns::{classify_leak_filename, LineScanner, SecretHit, Severity};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::ffi::OsString;
use std::fs;
use std::io::{BufRead, BufReader, ErrorKind};
use std::path::Path;
use std::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Finding {
    pub severity: Severity,
    pub category: String,
    pub rule_id: String,
    pub file: String,
    pub line: Option<usize>,
    pub summary: String,
    pub redacted_match: Option<String>,
    pub remediation: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SeverityCounts {
    pub critical: usize,
    pub high: usize,
    pub medium: usize,
    pub low: usize,
}

impl SeverityCounts {
    pub fn record(&mut self, s: Severity) {
        match s {
            Severity::Critical => self.critical += 1,
            Severity::High => self.high += 1,
            Severity::Medium => self.medium += 1,
            Severity::Low => self.low += 1,
        }
    }

    pub fn total(&self) -> usize {
        self.critical + self.high + self.medium + self.low
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RepoScanReport {
    pub repo_name: String,
    pub repo_path: String,
    pub is_git_repo: bool,
    pub staged_only: bool,
    pub files_scanned: usize,
    /// Files whose contents were not searched because they are binary.
    pub binary_files: usize,
    pub counts: SeverityCounts,
    pub findings: Vec<Finding>,
    pub passed_gate: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PortfolioRepoSummary {
    pub repo_name: String,
    pub repo_path: String,
    pub passed_gate: bool,
    /// Set when the repository could not be scanned; it then counts as at risk.
    pub error: Option<String>,
    pub counts: SeverityCounts,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PortfolioReport {
    pub root_dir: String,
    pub repos_scanned: usize,
    /// Repositories left out because of `--max-repos`.
    pub repos_not_scanned: usize,
    pub clean_repos: usize,
    pub at_risk_repos: usize,
    pub totals: SeverityCounts,
    pub repos: Vec<PortfolioRepoSummary>,
}

/// Run git in `path`; a non-zero exit is an error, so a broken repository can never look clean.
pub(crate) fn git(path: &Path, args: &[&str]) -> Result<Vec<u8>, String> {
    run_git(path, args, false)
}

fn run_git(path: &Path, args: &[&str], keep_env: bool) -> Result<Vec<u8>, String> {
    let mut cmd = Command::new("git");
    cmd.args(args).current_dir(path);
    if !keep_env {
        // Scan what is on this disk: never fetch a missing object from a partial clone's remote.
        // Git before 2.44 ignores this.
        cmd.env("GIT_NO_LAZY_FETCH", "1");
        // Set inside git hooks; they would point us at a different repository than `path`.
        for var in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX"] {
            cmd.env_remove(var);
        }
    }
    let out = cmd.output().map_err(|e| format!("cannot run git: {e}"))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        return Err(format!("git {} failed: {}", args[0], err.trim()));
    }
    Ok(out.stdout)
}

pub(crate) fn is_git_repo(path: &Path) -> Result<bool, String> {
    match git(path, &["rev-parse", "--is-inside-work-tree"]) {
        Ok(out) if out.starts_with(b"true") => Ok(true),
        // Its files are compressed objects, so scanning them as text would always look clean.
        Ok(_) => Err(format!(
            "{} is a bare repository or a .git directory; scan a checkout of it",
            path.display()
        )),
        // Corrupt or not trusted by git: refuse rather than scan it as a plain directory.
        Err(e) if path.join(".git").exists() => Err(e),
        Err(_) => Ok(false),
    }
}

/// Tracked names, each with the objects of its regular-file entries: several during a merge
/// conflict, none for a symlink or submodule.
type Index = HashMap<OsString, Vec<String>>;

/// Parses `git ls-files -s -z`: "<mode> <object> <stage>\t<name>".
fn index_entries(bytes: &[u8]) -> Index {
    let mut index = Index::new();
    for entry in bytes.split(|b| *b == 0) {
        let Some(tab) = entry.iter().position(|b| *b == b'\t') else {
            continue;
        };
        let objects = index.entry(os_name(&entry[tab + 1..])).or_default();
        let meta = String::from_utf8_lossy(&entry[..tab]);
        if let ("100", Some(object)) = (&meta[..3], meta.split(' ').nth(1)) {
            objects.push(object.to_string());
        }
    }
    index
}

/// Names stay as git gave them: one that is not UTF-8 must still open the right file.
fn split_nul(bytes: &[u8]) -> Vec<OsString> {
    bytes
        .split(|b| *b == 0)
        .filter(|s| !s.is_empty())
        .map(os_name)
        .collect()
}

#[cfg(unix)]
fn os_name(bytes: &[u8]) -> OsString {
    std::os::unix::ffi::OsStringExt::from_vec(bytes.to_vec())
}

#[cfg(not(unix))]
fn os_name(bytes: &[u8]) -> OsString {
    String::from_utf8_lossy(bytes).into_owned().into()
}

#[derive(Default)]
struct Findings {
    list: Vec<Finding>,
    counts: SeverityCounts,
}

impl Findings {
    #[allow(clippy::too_many_arguments)]
    fn add(
        &mut self,
        severity: Severity,
        category: &str,
        rule_id: &str,
        file: &str,
        line: Option<usize>,
        summary: String,
        redacted_match: Option<String>,
        remediation: &str,
    ) {
        self.counts.record(severity);
        self.list.push(Finding {
            severity,
            category: category.to_string(),
            rule_id: rule_id.to_string(),
            file: file.to_string(),
            line,
            summary,
            redacted_match,
            remediation: remediation.to_string(),
        });
    }

    fn secret(&mut self, file: &str, line: usize, hit: SecretHit) {
        self.add(
            hit.severity,
            "Secret",
            &hit.rule_id,
            file,
            Some(line),
            format!("Possible {} credential", hit.service),
            Some(hit.redacted),
            "Revoke it, then remove it. If it was ever committed it is still in git history",
        );
    }

    fn leaked_file(&mut self, file: &str, severity: Severity, remediation: &str) {
        if let Some((rule_id, desc)) = classify_leak_filename(file) {
            self.add(
                severity,
                "Leaked File",
                rule_id,
                file,
                None,
                desc.to_string(),
                None,
                remediation,
            );
        }
    }

    fn unreadable(&mut self, file: &str, err: std::io::Error) {
        self.add(
            Severity::High,
            "Unchecked",
            "unreadable-file",
            file,
            None,
            format!("Could not be checked: {err}"),
            None,
            "Make the file readable and scan again",
        );
    }
}

pub fn scan_repo(
    path: &Path,
    staged_only: bool,
    fail_on: Severity,
) -> Result<RepoScanReport, String> {
    if !path.is_dir() {
        return Err(format!("Not a directory: {}", path.display()));
    }
    let is_git = is_git_repo(path)?;
    let mut f = Findings::default();
    let (mut files_scanned, mut binary_files) = (0, 0);

    if staged_only {
        if !is_git {
            return Err("--staged needs a git repository".to_string());
        }
        files_scanned = scan_staged(path, &mut f)?;
    } else {
        let mut tracked = HashMap::new();
        let files = if is_git {
            tracked = index_entries(&git(path, &["ls-files", "-s", "-z"])?);
            let others = ["ls-files", "-z", "--others", "--exclude-standard"];
            let mut all: Vec<OsString> = tracked.keys().cloned().collect();
            all.extend(split_nul(&git(path, &others)?));
            all
        } else {
            let mut all = Vec::new();
            walk(path, path, &mut all, &mut f);
            all
        };
        for name in &files {
            let rel = &*name.to_string_lossy();
            let objects = tracked.get(name);
            let (severity, fix) = if objects.is_some() {
                (
                    Severity::Critical,
                    "Untrack it with `git rm --cached` and add it to .gitignore",
                )
            } else {
                (Severity::High, "Add it to .gitignore")
            };
            f.leaked_file(rel, severity, fix);
            let mut content = scan_file(&path.join(name), rel, &mut f);
            // Deleted or replaced but not committed, or outside a sparse checkout: the file is
            // still in the index, and that copy is what git would push.
            let gone = match &content {
                Ok(c) => matches!(c, Content::NotAFile),
                Err(e) => matches!(e.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory),
            };
            if let (true, Some(objects)) = (gone, objects) {
                content = scan_objects(path, objects, rel, &mut f);
            }
            match content {
                Ok(Content::Text) => files_scanned += 1,
                Ok(Content::Binary) => binary_files += 1,
                Ok(Content::NotAFile) => {}
                // An untracked file that went away during the scan.
                Err(e) if e.kind() == ErrorKind::NotFound => {}
                Err(e) => f.unreadable(rel, e),
            }
        }
        if is_git {
            hygiene(path, &tracked, &mut f)?;
        }
    }

    let Findings { mut list, counts } = f;
    list.sort_by(|a, b| {
        (b.severity.cmp(&a.severity)).then_with(|| (&a.file, a.line).cmp(&(&b.file, b.line)))
    });
    Ok(RepoScanReport {
        repo_name: fs::canonicalize(path)
            .ok()
            .and_then(|p| Some(p.file_name()?.to_string_lossy().into_owned()))
            .unwrap_or_else(|| path.to_string_lossy().into_owned()),
        repo_path: path.to_string_lossy().into_owned(),
        is_git_repo: is_git,
        staged_only,
        files_scanned,
        binary_files,
        counts,
        passed_gate: list.iter().all(|f| f.severity < fail_on),
        findings: list,
    })
}

/// Checks what the commit would add. Deleting a leaked file must not be blocked.
fn scan_staged(path: &Path, f: &mut Findings) -> Result<usize, String> {
    let common = [
        "--cached",
        "--diff-filter=d",
        "--no-renames",
        "--no-relative",
    ];
    let names = [&["diff", "--name-only", "-z"][..], &common].concat();
    let files = split_nul(&run_git(path, &names, true)?);
    for file in &files {
        f.leaked_file(
            &file.to_string_lossy(),
            Severity::Critical,
            "Unstage it with `git restore --staged`",
        );
    }
    // Every flag here cancels a user setting or attribute that would hide or reshape added lines.
    let args = [
        &["-c", "core.quotePath=false", "diff"][..],
        &common,
        &[
            // Context, because a changed key body needs the unchanged header above it.
            "-U8",
            "--inter-hunk-context=0",
            "--text",
            "--no-color",
            "--no-ext-diff",
            "--no-textconv",
            "--src-prefix=a/",
            "--dst-prefix=b/",
        ],
    ]
    .concat();
    let diff = run_git(path, &args, true)?;

    let (mut file, mut number) = (String::new(), 0);
    let (mut old_left, mut new_left) = (0usize, 0usize);
    let mut scanner = LineScanner::default();
    for raw in diff.split(|b| *b == b'\n') {
        let line = String::from_utf8_lossy(raw);
        // Inside a hunk the counts, not the text, say what a line is: "+++ b/x" can be content.
        if new_left > 0 && line.starts_with('+') {
            for (at, hit) in scanner.feed(number, &line[1..]) {
                f.secret(&file, at, hit);
            }
            number += 1;
            new_left -= 1;
        } else if old_left > 0 && line.starts_with('-') {
            old_left -= 1;
        } else if old_left > 0 && new_left > 0 && !line.starts_with('\\') {
            // Context. diff.suppressBlankEmpty drops the leading space of an empty line.
            scanner.skip(number, line.strip_prefix(' ').unwrap_or(&line));
            number += 1;
            old_left -= 1;
            new_left -= 1;
        } else if let Some(name) = line.strip_prefix("+++ ") {
            let name = name.trim_end_matches('\t').trim_matches('"');
            file = name.strip_prefix("b/").unwrap_or(name).to_string();
        } else if let Some((old, new)) = hunk_ranges(&line) {
            old_left = old.1;
            (number, new_left) = new;
            scanner = LineScanner::default();
        }
    }
    Ok(files.len())
}

/// `@@ -12,3 +14 @@` -> ((12, 3), (14, 1))
fn hunk_ranges(line: &str) -> Option<((usize, usize), (usize, usize))> {
    let mut parts = line.strip_prefix("@@ ")?.split(' ');
    let mut range = |sign: char| {
        let r = parts.next()?.strip_prefix(sign)?;
        let (start, len) = r.split_once(',').unwrap_or((r, "1"));
        Some((start.parse().ok()?, len.parse().ok()?))
    };
    Some((range('-')?, range('+')?))
}

enum Content {
    Text,
    Binary,
    NotAFile,
}

fn scan_file(path: &Path, rel: &str, f: &mut Findings) -> std::io::Result<Content> {
    // symlink_metadata: a link's target is scanned where it lives, or is outside the repository.
    if !fs::symlink_metadata(path)?.is_file() {
        return Ok(Content::NotAFile);
    }
    scan_content(BufReader::new(fs::File::open(path)?), rel, f)
}

/// Scans the staged copies of a tracked file that is not on disk.
fn scan_objects(
    path: &Path,
    objects: &[String],
    rel: &str,
    f: &mut Findings,
) -> std::io::Result<Content> {
    let mut content = Content::NotAFile;
    for object in objects {
        let blob = git(path, &["cat-file", "blob", object]).map_err(std::io::Error::other)?;
        content = scan_content(BufReader::new(&blob[..]), rel, f)?;
    }
    Ok(content)
}

fn scan_content(mut reader: impl BufRead, rel: &str, f: &mut Findings) -> std::io::Result<Content> {
    if reader.fill_buf()?.contains(&0) {
        return Ok(Content::Binary);
    }
    let (mut raw, mut number) = (Vec::new(), 0);
    let mut scanner = LineScanner::default();
    while reader.read_until(b'\n', &mut raw)? > 0 {
        number += 1;
        for (at, hit) in scanner.feed(number, String::from_utf8_lossy(&raw).trim_end()) {
            f.secret(rel, at, hit);
        }
        raw.clear();
    }
    Ok(Content::Text)
}

/// For directories that are not git repositories. Does not follow symlinks.
fn walk(root: &Path, dir: &Path, out: &mut Vec<OsString>, f: &mut Findings) {
    let rel = |p: &Path| {
        p.strip_prefix(root)
            .unwrap_or(p)
            .to_string_lossy()
            .into_owned()
    };
    let entries = match fs::read_dir(dir) {
        Ok(e) => e,
        Err(e) => return f.unreadable(&rel(dir), e),
    };
    for entry in entries {
        match entry.and_then(|e| Ok((e.path(), e.file_type()?))) {
            Ok((path, kind)) if kind.is_dir() => {
                let skip = [".git", "node_modules", ".venv", "venv", "target"];
                if !skip.iter().any(|s| path.ends_with(s)) {
                    walk(root, &path, out, f);
                }
            }
            Ok((path, _)) => out.push(path.strip_prefix(root).unwrap_or(&path).into()),
            Err(e) => f.unreadable(&rel(dir), e),
        }
    }
}

fn hygiene(path: &Path, tracked: &Index, f: &mut Findings) -> Result<(), String> {
    let missing = audit_gitignore(path)?;
    if !missing.is_empty() {
        f.add(
            Severity::Medium,
            "Gitignore",
            "gitignore-blindspot",
            ".gitignore",
            None,
            format!("Does not ignore: {}", missing.join(", ")),
            None,
            "Run `repo-sentinel harden --apply`",
        );
    }
    for dir in ["node_modules", ".venv", "venv", "target"] {
        let n = tracked
            .keys()
            .filter(|t| Path::new(t).starts_with(dir) && Path::new(t) != Path::new(dir))
            .count();
        if n > 0 {
            f.add(
                Severity::Medium,
                "Bloat",
                "tracked-bloat",
                dir,
                None,
                format!("{n} generated or vendored files are tracked"),
                None,
                "Untrack the directory and add it to .gitignore",
            );
        }
    }
    let has_license = fs::read_dir(path)
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .any(|e| {
            let name = e.file_name().to_string_lossy().to_uppercase();
            ["LICENSE", "LICENCE", "COPYING", "UNLICENSE"]
                .iter()
                .any(|p| name.starts_with(p))
        });
    if !has_license {
        f.add(
            Severity::Low,
            "License",
            "missing-license",
            ".",
            None,
            "No license file".to_string(),
            None,
            "Add a LICENSE file",
        );
    }
    Ok(())
}

pub fn scan_portfolio(
    root_dir: &Path,
    max_repos: usize,
    fail_on: Severity,
) -> Result<PortfolioReport, String> {
    let mut paths = Vec::new();
    for entry in fs::read_dir(root_dir).map_err(|e| format!("{}: {e}", root_dir.display()))? {
        let path = entry.map_err(|e| e.to_string())?.path();
        if path.is_dir() && path.join(".git").exists() {
            paths.push(path);
        }
    }
    paths.sort();
    let repos_not_scanned = paths.len().saturating_sub(max_repos);
    paths.truncate(max_repos);

    let mut totals = SeverityCounts::default();
    let mut repos = Vec::new();
    for path in paths {
        // One broken repository must not hide the results for the rest.
        let (passed_gate, error, counts) = match scan_repo(&path, false, fail_on) {
            Ok(r) => (r.passed_gate, None, r.counts),
            Err(e) => (false, Some(e), SeverityCounts::default()),
        };
        totals.critical += counts.critical;
        totals.high += counts.high;
        totals.medium += counts.medium;
        totals.low += counts.low;
        repos.push(PortfolioRepoSummary {
            repo_name: path
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned(),
            repo_path: path.to_string_lossy().into_owned(),
            passed_gate,
            error,
            counts,
        });
    }
    let clean_repos = repos.iter().filter(|r| r.passed_gate).count();
    Ok(PortfolioReport {
        root_dir: root_dir.to_string_lossy().into_owned(),
        repos_scanned: repos.len(),
        repos_not_scanned,
        clean_repos,
        at_risk_repos: repos.len() - clean_repos,
        totals,
        repos,
    })
}
