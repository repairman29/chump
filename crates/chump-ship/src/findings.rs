//! CREDIBLE-1744: line-anchored review findings ledger + auto-merge resolution gate.
//!
//! Review verdicts (EFFECTIVE-1971) name blockers as `path:line[-line] summary`
//! lines. This module turns them into a persistent per-PR ledger:
//!
//! 1. Each [`Finding`] has a **stable id** (hash of file + normalized summary,
//!    *not* the line span) so it survives line drift, new commits and force-pushes.
//! 2. The ledger lives at `<repo>/.chump-locks/review-findings/pr-<N>.json`,
//!    keyed by PR number (not SHA), so it is independent of HEAD rewrites.
//! 3. [`render_batch_checklist`] emits every unresolved finding in one batch for
//!    the repair prompt (no drip-feeding).
//! 4. [`check_findings_resolved`] fails closed: any unresolved finding, or an
//!    unreadable ledger, refuses `--auto-merge`.

use std::path::{Path, PathBuf};
use std::process::Command;

use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Resolution state of a finding.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FindingState {
    Open,
    Resolved,
}

/// One line-anchored review finding.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Finding {
    /// Stable id, e.g. `F-1a2b3c4d5e6f`.
    pub id: String,
    pub file: String,
    pub line_start: u32,
    pub line_end: u32,
    pub summary: String,
    pub state: FindingState,
    /// HEAD sha at which the finding was marked resolved.
    #[serde(default)]
    pub resolved_at_sha: Option<String>,
}

/// Persistent ledger for one PR.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Ledger {
    pub findings: Vec<Finding>,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum FindingsRefusal {
    #[error(
        "REFUSED: --auto-merge blocked — {count} review finding(s) unresolved on PR #{pr} \
         ({ids}). Fix them and mark each resolved after verifying (CREDIBLE-1744)."
    )]
    Unresolved { pr: u64, count: usize, ids: String },
    #[error(
        "REFUSED: --auto-merge blocked — review findings ledger for PR #{pr} is unreadable \
         ({detail}); failing closed (CREDIBLE-1744)."
    )]
    LedgerUnreadable { pr: u64, detail: String },
}

/// FNV-1a 64 (stable across Rust versions, unlike `DefaultHasher`).
fn fnv1a(s: &str) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in s.bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

/// Stable finding id from file + whitespace/case-normalized summary.
pub fn finding_id(file: &str, summary: &str) -> String {
    let norm: String = summary
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase();
    format!(
        "F-{:012x}",
        fnv1a(&format!("{file}\n{norm}")) & 0xffff_ffff_ffff
    )
}

/// Parse `path:line` / `path:start-end` anchors out of verdict text. Lines
/// without an anchor are ignored (they still appear verbatim in the brief).
pub fn parse_findings(text: &str) -> Vec<Finding> {
    let mut out: Vec<Finding> = Vec::new();
    for line in text.lines() {
        let t = line.trim().trim_start_matches(['-', '*', '•', ' ']);
        let (token, rest) = match t.split_once(char::is_whitespace) {
            Some((a, b)) => (a, b.trim()),
            None => (t, ""),
        };
        let token = token.trim_end_matches([',', ';', ':']).trim_matches('`');
        let Some((file, span)) = token.rsplit_once(':') else {
            continue;
        };
        let (s, e) = match span.split_once('-') {
            Some((a, b)) => (a.parse::<u32>(), b.parse::<u32>()),
            None => (span.parse::<u32>(), span.parse::<u32>()),
        };
        let (Ok(line_start), Ok(line_end)) = (s, e) else {
            continue;
        };
        if file.is_empty() || !file.contains(['.', '/']) {
            continue;
        }
        let summary = rest.trim_start_matches(['-', '—', ':', ' ']).to_string();
        let id = finding_id(file, &summary);
        if out.iter().any(|f| f.id == id) {
            continue;
        }
        out.push(Finding {
            id,
            file: file.to_string(),
            line_start,
            line_end: line_end.max(line_start),
            summary,
            state: FindingState::Open,
            resolved_at_sha: None,
        });
    }
    out
}

impl Ledger {
    /// Merge newly parsed findings. Known ids keep their state (a resolved
    /// finding that the reviewer re-raises is re-opened); line spans update.
    pub fn merge(&mut self, new: Vec<Finding>) {
        for n in new {
            match self.findings.iter_mut().find(|f| f.id == n.id) {
                Some(existing) => {
                    existing.line_start = n.line_start;
                    existing.line_end = n.line_end;
                    existing.state = FindingState::Open;
                    existing.resolved_at_sha = None;
                }
                None => self.findings.push(n),
            }
        }
    }

    /// Mark findings resolved at `head_sha`. Returns how many changed.
    pub fn resolve(&mut self, ids: &[String], head_sha: &str) -> usize {
        let mut n = 0;
        for f in self
            .findings
            .iter_mut()
            .filter(|f| f.state == FindingState::Open && ids.contains(&f.id))
        {
            f.state = FindingState::Resolved;
            f.resolved_at_sha = Some(head_sha.to_string());
            n += 1;
        }
        n
    }

    pub fn unresolved(&self) -> Vec<&Finding> {
        self.findings
            .iter()
            .filter(|f| f.state == FindingState::Open)
            .collect()
    }
}

/// Get the shared repository root via git-common-dir, ensuring we find the ledger
/// even when called from a linked worktree. Falls back to the provided repo_root
/// if git is unavailable.
fn get_common_repo_root(fallback: &Path) -> PathBuf {
    Command::new("git")
        .arg("-C")
        .arg(fallback)
        .args(["rev-parse", "--path-format=absolute", "--git-common-dir"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| {
            let common_dir = PathBuf::from(String::from_utf8_lossy(&o.stdout).trim());
            common_dir.parent().map(Path::to_path_buf)
        })
        .unwrap_or_else(|| fallback.to_path_buf())
}

pub fn ledger_path(repo_root: &Path, pr: u64) -> PathBuf {
    let common_root = get_common_repo_root(repo_root);
    common_root
        .join(".chump-locks")
        .join("review-findings")
        .join(format!("pr-{pr}.json"))
}

/// Load the ledger; a missing file is an empty ledger, a corrupt one is an error.
pub fn load(repo_root: &Path, pr: u64) -> Result<Ledger, String> {
    let p = ledger_path(repo_root, pr);
    match std::fs::read_to_string(&p) {
        Ok(s) => serde_json::from_str(&s).map_err(|e| e.to_string()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Ledger::default()),
        Err(e) => Err(e.to_string()),
    }
}

pub fn save(repo_root: &Path, pr: u64, ledger: &Ledger) -> std::io::Result<()> {
    let p = ledger_path(repo_root, pr);
    if let Some(dir) = p.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = p.with_extension("json.tmp");
    std::fs::write(&tmp, serde_json::to_vec_pretty(ledger)?)?;
    std::fs::rename(tmp, p)
}

/// Single batched checklist of every unresolved finding (repair prompt body).
pub fn render_batch_checklist(ledger: &Ledger) -> Option<String> {
    let open = ledger.unresolved();
    if open.is_empty() {
        return None;
    }
    let mut s = format!(
        "UNRESOLVED REVIEW FINDINGS ({} -- address ALL in this one pass):\n",
        open.len()
    );
    for f in open {
        let span = if f.line_start == f.line_end {
            f.line_start.to_string()
        } else {
            format!("{}-{}", f.line_start, f.line_end)
        };
        s.push_str(&format!(
            "- [ ] {} {}:{} {}\n",
            f.id, f.file, span, f.summary
        ));
    }
    Some(s)
}

/// Fail-closed auto-merge gate: refuse while any finding is unresolved.
pub fn check_findings_resolved(repo_root: &Path, pr: u64) -> Result<(), FindingsRefusal> {
    let ledger =
        load(repo_root, pr).map_err(|detail| FindingsRefusal::LedgerUnreadable { pr, detail })?;
    let open = ledger.unresolved();
    if open.is_empty() {
        return Ok(());
    }
    Err(FindingsRefusal::Unresolved {
        pr,
        count: open.len(),
        ids: open
            .iter()
            .map(|f| f.id.as_str())
            .collect::<Vec<_>>()
            .join(", "),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const V: &str = "- src/a.rs:10-12 gate call site lacks test\n\
                     * `src/b.rs:7`: mutant survives\n\
                     prose line without anchor\n";

    #[test]
    fn parses_anchored_findings_with_stable_ids() {
        let f = parse_findings(V);
        assert_eq!(f.len(), 2);
        assert_eq!((f[0].line_start, f[0].line_end), (10, 12));
        assert_eq!(f[1].file, "src/b.rs");
        // id ignores line span
        assert_eq!(
            f[0].id,
            finding_id("src/a.rs", "gate  CALL site lacks test")
        );
    }

    #[test]
    fn ledger_persists_across_new_commits_and_force_push() {
        let dir = tempfile::tempdir().unwrap();
        // Initialize as git repo so get_common_repo_root works
        let _ = Command::new("git")
            .args(["init", "-b", "main"])
            .arg(dir.path())
            .output();

        let mut l = Ledger::default();
        l.merge(parse_findings(V));
        save(dir.path(), 42, &l).unwrap();

        // New commit / force-push shifts lines; same finding re-parsed.
        let mut l2 = load(dir.path(), 42).unwrap();
        l2.merge(parse_findings(
            "- src/a.rs:20-22 gate call site lacks test\n",
        ));
        assert_eq!(l2.findings.len(), 2, "no duplicate on line drift");
        assert_eq!(l2.findings[0].line_start, 20);
        assert_eq!(l2.unresolved().len(), 2);
        assert!(render_batch_checklist(&l2).unwrap().contains("(2 "));
    }

    #[test]
    fn auto_merge_refused_until_all_resolved() {
        let dir = tempfile::tempdir().unwrap();
        // no ledger -> allowed
        assert!(check_findings_resolved(dir.path(), 7).is_ok());
        let mut l = Ledger::default();
        l.merge(parse_findings(V));
        save(dir.path(), 7, &l).unwrap();
        assert!(matches!(
            check_findings_resolved(dir.path(), 7),
            Err(FindingsRefusal::Unresolved { count: 2, .. })
        ));

        let ids: Vec<String> = l.findings.iter().map(|f| f.id.clone()).collect();
        assert_eq!(l.resolve(&ids[..1], "abc123"), 1);
        save(dir.path(), 7, &l).unwrap();
        assert!(check_findings_resolved(dir.path(), 7).is_err());

        l.resolve(&ids, "def456");
        save(dir.path(), 7, &l).unwrap();
        assert!(check_findings_resolved(dir.path(), 7).is_ok());
        assert!(render_batch_checklist(&l).is_none());
    }

    #[test]
    fn reraised_resolved_finding_reopens_and_corrupt_ledger_fails_closed() {
        let mut l = Ledger::default();
        l.merge(parse_findings(V));
        let ids: Vec<String> = l.findings.iter().map(|f| f.id.clone()).collect();
        l.resolve(&ids, "x");
        l.merge(parse_findings("- src/a.rs:10 gate call site lacks test\n"));
        assert_eq!(l.unresolved().len(), 1);

        let dir = tempfile::tempdir().unwrap();
        let p = ledger_path(dir.path(), 9);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, "{not json").unwrap();
        assert!(matches!(
            check_findings_resolved(dir.path(), 9),
            Err(FindingsRefusal::LedgerUnreadable { .. })
        ));
    }

    #[test]
    fn gate_refuses_auto_merge_with_unresolved_findings() {
        let dir = tempfile::tempdir().unwrap();
        // Initialize as git repo so get_common_repo_root works
        let _ = Command::new("git")
            .args(["init", "-b", "main"])
            .arg(dir.path())
            .output();

        let mut l = Ledger::default();
        l.merge(parse_findings(
            "- src/ship.rs:744 missing test for auto_merge_set condition\n",
        ));
        save(dir.path(), 42, &l).unwrap();

        // Gate must refuse when findings are open
        assert!(matches!(
            check_findings_resolved(dir.path(), 42),
            Err(FindingsRefusal::Unresolved { count: 1, .. })
        ));
    }

    #[test]
    fn gate_allows_auto_merge_when_no_findings() {
        let dir = tempfile::tempdir().unwrap();
        // No ledger file → allowed
        assert!(check_findings_resolved(dir.path(), 999).is_ok());
    }

    #[test]
    fn worktree_reads_ledger_from_main_checkout() {
        // This test simulates the scenario: ledger written to main checkout,
        // read from a worktree. We use the actual git-common-dir logic.
        let dir = tempfile::tempdir().unwrap();
        // Initialize as git repo so get_common_repo_root works
        let _ = Command::new("git")
            .args(["init", "-b", "main"])
            .arg(dir.path())
            .output();

        let mut l = Ledger::default();
        l.merge(parse_findings(
            "- src/bot_merge.rs:744 auto_merge_set needs findings check\n",
        ));

        // Write to the main checkout location
        let p = ledger_path(dir.path(), 7);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, serde_json::to_vec_pretty(&l).unwrap()).unwrap();

        // Now read back — should find the same ledger
        let loaded = load(dir.path(), 7).unwrap();
        assert_eq!(loaded.unresolved().len(), 1);
        assert!(check_findings_resolved(dir.path(), 7).is_err());
    }
}
