//! ZERO-WASTE-161: external look-back reconcile.
//!
//! An open `external_repo:<owner>/<repo>` gap whose ID is already named in a MERGED PR
//! (title/body/branch) or recent commit of the target repo is settled work — INFRA-154's
//! auto-close only watches chump's own PR titles. This module finds those hits so the
//! hourly drain can fold them `already_satisfied` (with PR# + date receipt) and
//! `chump improve --gap` can refuse to spend an agent run on them.
//!
//! FAIL-OPEN: any `gh` error → no hit → the gap is dispatched as before.

use std::process::Command;

/// Evidence that a target repo already landed a gap.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LookbackHit {
    /// Merged PR number, when the hit came from a PR (None for a bare commit).
    pub pr: Option<u64>,
    /// Date (YYYY-MM-DD) the PR merged / commit landed.
    pub date: String,
    /// Where the ID was found: `pr-title`, `pr-body`, `pr-branch`, `commit`.
    pub via: String,
}

impl LookbackHit {
    pub fn receipt(&self, owner_repo: &str, gap_id: &str) -> String {
        match self.pr {
            Some(n) => format!(
                "external look-back (ZERO-WASTE-161): {gap_id} named in {} of MERGED PR {owner_repo}#{n} on {}",
                self.via, self.date
            ),
            None => format!(
                "external look-back (ZERO-WASTE-161): {gap_id} named in a {} on {owner_repo} dated {}",
                self.via, self.date
            ),
        }
    }
}

/// True if `text` contains `gap_id` as a whole token (so `PRODUCT-36` never matches
/// `PRODUCT-366`). Case-insensitive.
pub fn mentions_gap_id(text: &str, gap_id: &str) -> bool {
    if gap_id.is_empty() {
        return false;
    }
    let t = text.to_ascii_uppercase();
    let g = gap_id.to_ascii_uppercase();
    let is_id_char = |c: char| c.is_ascii_alphanumeric() || c == '-';
    let mut start = 0;
    while let Some(off) = t[start..].find(&g) {
        let s = start + off;
        let e = s + g.len();
        let before_ok = t[..s].chars().next_back().is_none_or(|c| !is_id_char(c));
        let after_ok = t[e..].chars().next().is_none_or(|c| !is_id_char(c));
        if before_ok && after_ok {
            return true;
        }
        start = e;
    }
    false
}

/// Pure: scan `gh pr list --state merged --json number,title,body,headRefName,mergedAt`
/// output for the gap ID. Returns the first (most recent) hit.
pub fn find_hit_in_merged_prs(json: &str, gap_id: &str) -> Option<LookbackHit> {
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    for pr in v.as_array()? {
        let field = |k: &str| pr.get(k).and_then(|x| x.as_str()).unwrap_or("");
        let via = if mentions_gap_id(field("title"), gap_id) {
            "pr-title"
        } else if mentions_gap_id(field("headRefName"), gap_id) {
            "pr-branch"
        } else if mentions_gap_id(field("body"), gap_id) {
            "pr-body"
        } else {
            continue;
        };
        let date: String = field("mergedAt").chars().take(10).collect();
        return Some(LookbackHit {
            pr: pr.get("number").and_then(|n| n.as_u64()),
            date,
            via: via.to_string(),
        });
    }
    None
}

/// Pure: scan `gh api repos/O/R/commits` JSON for the gap ID in a commit message.
pub fn find_hit_in_commits(json: &str, gap_id: &str) -> Option<LookbackHit> {
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    for c in v.as_array()? {
        let msg = c
            .pointer("/commit/message")
            .and_then(|m| m.as_str())
            .unwrap_or("");
        if mentions_gap_id(msg, gap_id) {
            let date: String = c
                .pointer("/commit/committer/date")
                .and_then(|d| d.as_str())
                .unwrap_or("")
                .chars()
                .take(10)
                .collect();
            return Some(LookbackHit {
                pr: None,
                date,
                via: "commit".to_string(),
            });
        }
    }
    None
}

fn gh_bin() -> String {
    std::env::var("CHUMP_IMPROVE_GH_BIN").unwrap_or_else(|_| "gh".to_string())
}

fn gh_stdout(gh: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(gh).args(args).output().ok()?;
    if !out.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Look back through the target repo's merged PRs (then recent commits) for `gap_id`.
/// FAIL-OPEN: gh failure → `None`.
pub fn lookback(owner_repo: &str, gap_id: &str) -> Option<LookbackHit> {
    lookback_with(&gh_bin(), owner_repo, gap_id)
}

/// Same as [`lookback`] with an explicit `gh` binary (test seam).
pub fn lookback_with(gh: &str, owner_repo: &str, gap_id: &str) -> Option<LookbackHit> {
    let prs = gh_stdout(
        gh,
        &[
            "pr",
            "list",
            "--repo",
            owner_repo,
            "--state",
            "merged",
            "--limit",
            "200",
            "--json",
            "number,title,body,headRefName,mergedAt",
        ],
    );
    if let Some(h) = prs.and_then(|j| find_hit_in_merged_prs(&j, gap_id)) {
        return Some(h);
    }
    let commits = gh_stdout(
        gh,
        &["api", &format!("repos/{owner_repo}/commits?per_page=100")],
    )?;
    find_hit_in_commits(&commits, gap_id)
}

fn chump_bin() -> String {
    std::env::var("CHUMP_BIN")
        .ok()
        .or_else(|| {
            std::env::current_exe()
                .ok()
                .map(|p| p.to_string_lossy().into_owned())
        })
        .unwrap_or_else(|| "chump".to_string())
}

/// Fold a gap `already_satisfied` with the receipt as evidence. Never silent.
pub fn fold_gap(gap_id: &str, receipt: &str) -> bool {
    Command::new(chump_bin())
        .args([
            "gap",
            "set",
            gap_id,
            "--status",
            "already_satisfied",
            "--evidence",
            receipt,
        ])
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

/// `chump gap reconcile-external [--apply]` — scan every open external_repo gap.
pub fn run_reconcile(apply: bool) -> i32 {
    let repo_root = crate::repo_path::repo_root();
    let store = match chump_gap_store::GapStore::open(&repo_root) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("[reconcile-external] cannot open gap store: {e}");
            return 1;
        }
    };
    let rows = store.list(Some("open")).unwrap_or_default();
    let (mut scanned, mut folded) = (0, 0);
    for row in rows {
        let Some(repo) = crate::dispatch::external_repo_target_from_skills(&row.skills_required)
            .or_else(|| crate::dispatch::external_repo_target_from_skills(&row.notes))
        else {
            continue;
        };
        scanned += 1;
        if let Some(hit) = lookback(&repo, &row.id) {
            let receipt = hit.receipt(&repo, &row.id);
            if apply {
                let ok = fold_gap(&row.id, &receipt);
                println!("[reconcile-external] {} FOLDED={ok} — {receipt}", row.id);
                if ok {
                    folded += 1;
                }
            } else {
                println!("[reconcile-external] {} WOULD FOLD — {receipt}", row.id);
            }
        }
    }
    println!("[reconcile-external] scanned={scanned} folded={folded} apply={apply}");
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_match_is_whole_id() {
        assert!(mentions_gap_id("Closes PRODUCT-9999", "PRODUCT-9999"));
        assert!(mentions_gap_id("fix(product-9999): x", "PRODUCT-9999"));
        assert!(!mentions_gap_id("PRODUCT-99990", "PRODUCT-9999"));
        assert!(!mentions_gap_id("XPRODUCT-9999", "PRODUCT-9999"));
        assert!(!mentions_gap_id("", "PRODUCT-9999"));
    }

    #[test]
    fn merged_pr_hit_carries_pr_and_date() {
        let j = r#"[{"number":7,"title":"unrelated","body":"","headRefName":"x","mergedAt":"2026-12-01T10:00:00Z"},
                    {"number":12,"title":"Closes PRODUCT-9999","body":"","headRefName":"y","mergedAt":"2026-12-05T10:00:00Z"}]"#;
        let h = find_hit_in_merged_prs(j, "PRODUCT-9999").unwrap();
        assert_eq!(h.pr, Some(12));
        assert_eq!(h.date, "2026-12-05");
        assert!(h.receipt("o/r", "PRODUCT-9999").contains("o/r#12"));
    }

    #[test]
    fn no_hit_is_dispatched_as_before() {
        let j = r#"[{"number":7,"title":"PRODUCT-1","body":"b","headRefName":"x","mergedAt":"2026-12-01T10:00:00Z"}]"#;
        assert!(find_hit_in_merged_prs(j, "PRODUCT-9999").is_none());
        assert!(find_hit_in_merged_prs("not json", "PRODUCT-9999").is_none());
    }

    #[test]
    fn commit_hit() {
        let j = r#"[{"commit":{"message":"PRODUCT-9999: do it","committer":{"date":"2026-12-04T01:00:00Z"}}}]"#;
        let h = find_hit_in_commits(j, "PRODUCT-9999").unwrap();
        assert_eq!(h.pr, None);
        assert_eq!(h.date, "2026-12-04");
    }

    /// AC3: stub gh returning a merged PR titled 'Closes PRODUCT-9999' → hit; other id → none.
    #[test]
    fn stub_gh_end_to_end() {
        use std::os::unix::fs::PermissionsExt;
        let d = tempfile::tempdir().unwrap();
        let p = d.path().join("gh");
        std::fs::write(
            &p,
            "#!/bin/sh\ncase \"$*\" in *'pr list'*) echo '[{\"number\":5,\"title\":\"Closes PRODUCT-9999\",\"body\":\"\",\"headRefName\":\"b\",\"mergedAt\":\"2026-12-02T00:00:00Z\"}]';; *) echo '[]';; esac\n",
        )
        .unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
        let gh = p.to_str().unwrap();
        let hit = lookback_with(gh, "o/r", "PRODUCT-9999");
        let miss = lookback_with(gh, "o/r", "PRODUCT-1234");
        assert_eq!(hit.unwrap().pr, Some(5));
        assert!(miss.is_none());
    }
}
