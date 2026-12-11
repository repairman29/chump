//! CREDIBLE-1700: replay a lost registry delta (approved-proposal artifact +
//! PR-title history) onto the hub gap registry.
//!
//! Two independent inputs, each idempotent to re-run:
//!   - an "approvals artifact" export: outcomes + approved scout proposals
//!     filed as open gaps under those outcomes.
//!   - a PR-title replay: for every PR title that starts with a gap ID,
//!     create the gap (status derived from PR state) if the hub doesn't
//!     already have it, and bump `gap_counters` past the highest ID seen so
//!     new mints never collide with IDs the lost window already used.

use crate::GapStore;
use anyhow::Result;
use rusqlite::params;
use serde::{Deserialize, Serialize};

/// One outcome row to (idempotently) re-create on the hub.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ApprovalsOutcome {
    pub id: String,
    pub title: String,
    #[serde(default = "default_outcome_priority")]
    pub priority: String,
    #[serde(default)]
    pub definition_of_done: String,
}

fn default_outcome_priority() -> String {
    "P1".to_string()
}

/// One approved scout proposal, filed as an open gap under `outcome_id`.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ApprovalsProposal {
    #[serde(default = "default_proposal_domain")]
    pub domain: String,
    pub title: String,
    pub outcome_id: String,
    #[serde(default)]
    pub acceptance_criteria: Vec<String>,
    #[serde(default)]
    pub external_repo: Option<String>,
    #[serde(default = "default_proposal_priority")]
    pub priority: String,
}

fn default_proposal_domain() -> String {
    "INFRA".to_string()
}

fn default_proposal_priority() -> String {
    "P2".to_string()
}

/// Top-level shape of the approvals export artifact.
#[derive(Debug, Clone, Deserialize, Serialize, Default)]
pub struct ApprovalsArtifact {
    pub source: String,
    #[serde(default)]
    pub outcomes: Vec<ApprovalsOutcome>,
    #[serde(default)]
    pub proposals: Vec<ApprovalsProposal>,
}

/// Outcome of replaying an [`ApprovalsArtifact`] onto the hub.
#[derive(Debug, Clone, Default, Serialize)]
pub struct ApprovalsImportSummary {
    pub outcomes_created: usize,
    pub proposals_imported: usize,
    pub replayed_ids: Vec<String>,
}

/// One row from a PR-title history export.
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct PrTitleEntry {
    pub number: i64,
    pub title: String,
    /// "merged" | "open" | "closed" (anything else maps to "open").
    pub state: String,
}

/// Top-level shape of the PR-title replay artifact.
#[derive(Debug, Clone, Deserialize, Serialize, Default)]
pub struct PrListArtifact {
    pub source: String,
    #[serde(default)]
    pub prs: Vec<PrTitleEntry>,
    /// Gap IDs to force a specific priority for (e.g. DOC-165, EFFECTIVE-1936
    /// — spine work the hub must carry at P1 regardless of the PR-derived
    /// default).
    #[serde(default)]
    pub priority_overrides: std::collections::BTreeMap<String, String>,
    /// Gap IDs to attach to a specific outcome on creation.
    #[serde(default)]
    pub outcome_overrides: std::collections::BTreeMap<String, String>,
    /// Extra IDs to quarantine (union'd with [`MAC_LOCAL_MINT_QUARANTINE`]).
    #[serde(default)]
    pub quarantine_ids: Vec<String>,
}

/// Known Mac-local mints from the lost window that must NOT be imported —
/// they were minted on a laptop outside the hub's counter space and are
/// listed in the replay PR body as quarantined rather than silently dropped.
pub const MAC_LOCAL_MINT_QUARANTINE: &[&str] = &[
    "RESILIENT-1688",
    "EFFECTIVE-1933",
    "EFFECTIVE-1934",
    "EFFECTIVE-1935",
];

/// Outcome of replaying a [`PrListArtifact`] onto the hub.
#[derive(Debug, Clone, Default, Serialize)]
pub struct PrReplaySummary {
    pub created: Vec<String>,
    pub already_present: Vec<String>,
    pub quarantined: Vec<String>,
    pub unparseable: Vec<i64>,
    /// (domain, bumped_to) for every counter touched.
    pub counters_bumped: Vec<(String, i64)>,
}

/// Extract a leading `<DOMAIN>-<NUM>[letter-suffix]` gap ID from a PR title,
/// e.g. "CREDIBLE-1700: replay the ..." -> Some(("CREDIBLE", "CREDIBLE-1700", 1700)).
fn extract_gap_id(title: &str) -> Option<(String, String, i64)> {
    let title = title.trim();
    let mut chars = title.char_indices();
    let mut dash_at = None;
    for (i, c) in chars.by_ref() {
        if c == '-' {
            dash_at = Some(i);
            break;
        }
        if !(c.is_ascii_uppercase() || c == '_') {
            return None;
        }
    }
    let dash_at = dash_at?;
    let domain = &title[..dash_at];
    if domain.is_empty() {
        return None;
    }
    let rest = &title[dash_at + 1..];
    let digits_end = rest
        .find(|c: char| !c.is_ascii_digit())
        .unwrap_or(rest.len());
    if digits_end == 0 {
        return None;
    }
    let num: i64 = rest[..digits_end].parse().ok()?;
    // Allow an optional single letter-suffix (decompose sub-gap convention)
    // immediately after the digits, then require a boundary (':' or space).
    let mut end = digits_end;
    let after_digits = &rest[digits_end..];
    let suffix_len = if after_digits
        .chars()
        .next()
        .is_some_and(|c| c.is_ascii_uppercase())
    {
        1
    } else {
        0
    };
    end += suffix_len;
    let boundary = &rest[end..];
    if !(boundary.starts_with(':') || boundary.starts_with(' ') || boundary.is_empty()) {
        return None;
    }
    let full_id = format!("{domain}-{}", &rest[..end]);
    Some((domain.to_string(), full_id, num))
}

fn map_pr_state_to_status(state: &str) -> &'static str {
    match state {
        "merged" => "done",
        "open" => "in_flight",
        _ => "open",
    }
}

impl GapStore {
    /// Replay an approvals export artifact: re-create the outcomes, then
    /// file every proposal as an open gap under its outcome. Idempotent —
    /// outcomes use `INSERT OR IGNORE`-style upsert and proposals carry
    /// `notes=replayed-from:<source>`, but re-running with the same
    /// artifact will file duplicate proposal gaps (no stable natural key
    /// across runs), so callers should run this once per artifact.
    pub fn import_approvals_artifact(
        &self,
        artifact: &ApprovalsArtifact,
    ) -> Result<ApprovalsImportSummary> {
        let mut summary = ApprovalsImportSummary::default();

        for outcome in &artifact.outcomes {
            let existed = self.get_outcome(&outcome.id)?.is_some();
            self.create_outcome(
                &outcome.id,
                &outcome.title,
                &outcome.priority,
                &outcome.definition_of_done,
            )?;
            if !existed {
                summary.outcomes_created += 1;
            }
        }

        for proposal in &artifact.proposals {
            let ac = serde_json::to_string(&proposal.acceptance_criteria)?;
            let mut skills_required = String::new();
            if let Some(repo) = &proposal.external_repo {
                skills_required = format!("external_repo:{repo}");
            }
            let notes = format!("replayed-from:{}", artifact.source);
            let id = self.reserve(&proposal.domain, &proposal.title, &proposal.priority, "m")?;
            self.conn.execute(
                "UPDATE gaps SET acceptance_criteria=?1, outcome_id=?2, skills_required=?3, notes=?4
                 WHERE id=?5",
                params![ac, proposal.outcome_id, skills_required, notes, id],
            )?;
            summary.proposals_imported += 1;
            summary.replayed_ids.push(id);
        }

        Ok(summary)
    }

    /// Replay a PR-title history export: for every PR whose title starts
    /// with a gap ID, create that gap on the hub if it's missing (status
    /// derived from PR state) and bump `gap_counters` for its domain past
    /// the highest numeric ID seen, so future mints never collide with IDs
    /// the lost window already used. Quarantined (Mac-local-mint) IDs are
    /// skipped entirely — never created, never counted toward the bump.
    pub fn replay_pr_titles(&self, artifact: &PrListArtifact) -> Result<PrReplaySummary> {
        let mut summary = PrReplaySummary::default();
        let mut quarantine: std::collections::BTreeSet<String> = MAC_LOCAL_MINT_QUARANTINE
            .iter()
            .map(|s| s.to_string())
            .collect();
        quarantine.extend(artifact.quarantine_ids.iter().cloned());

        let mut domain_max: std::collections::BTreeMap<String, i64> =
            std::collections::BTreeMap::new();

        for pr in &artifact.prs {
            let Some((domain, full_id, num)) = extract_gap_id(&pr.title) else {
                summary.unparseable.push(pr.number);
                continue;
            };
            if quarantine.contains(&full_id) {
                summary.quarantined.push(full_id);
                continue;
            }

            let entry = domain_max.entry(domain.clone()).or_insert(0);
            if num > *entry {
                *entry = num;
            }

            let exists: bool = self.conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM gaps WHERE id=?1)",
                params![full_id],
                |r| r.get(0),
            )?;
            if exists {
                summary.already_present.push(full_id);
                continue;
            }

            let status = map_pr_state_to_status(&pr.state);
            let priority = artifact
                .priority_overrides
                .get(&full_id)
                .cloned()
                .unwrap_or_else(|| "P2".to_string());
            let outcome_id = artifact.outcome_overrides.get(&full_id).cloned();
            let notes = format!("replayed-from:{}", artifact.source);
            let now = crate::unix_now_pub();

            self.conn.execute(
                "INSERT OR IGNORE INTO gaps(id,domain,title,priority,effort,status,notes,
                    outcome_id,created_at)
                 VALUES(?1,?2,?3,?4,'m',?5,?6,?7,?8)",
                params![full_id, domain, pr.title, priority, status, notes, outcome_id, now],
            )?;
            summary.created.push(full_id);
        }

        for (domain, max_num) in domain_max {
            let bump_to = max_num + 1;
            self.conn.execute(
                "INSERT INTO gap_counters(domain, next_num) VALUES(?1, ?2)
                 ON CONFLICT(domain) DO UPDATE SET next_num = MAX(next_num, excluded.next_num)",
                params![domain, bump_to],
            )?;
            let actual: i64 = self.conn.query_row(
                "SELECT next_num FROM gap_counters WHERE domain=?1",
                params![domain],
                |r| r.get(0),
            )?;
            summary.counters_bumped.push((domain.to_string(), actual));
        }

        Ok(summary)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    fn test_store() -> (GapStore, TempDir) {
        let dir = TempDir::new().unwrap();
        let store = GapStore::open(dir.path()).unwrap();
        (store, dir)
    }

    #[test]
    fn extract_gap_id_parses_colon_titles() {
        assert_eq!(
            extract_gap_id("CREDIBLE-1700: replay the delta"),
            Some(("CREDIBLE".to_string(), "CREDIBLE-1700".to_string(), 1700))
        );
    }

    #[test]
    fn extract_gap_id_parses_letter_suffix() {
        assert_eq!(
            extract_gap_id("INFRA-760A fix the gap id check"),
            Some(("INFRA".to_string(), "INFRA-760A".to_string(), 760))
        );
    }

    #[test]
    fn extract_gap_id_rejects_non_id_titles() {
        assert_eq!(extract_gap_id("fix the build"), None);
        assert_eq!(extract_gap_id("Bump dependency versions"), None);
    }

    #[test]
    fn import_approvals_artifact_creates_outcomes_and_proposals() {
        let (store, _dir) = test_store();
        let artifact = ApprovalsArtifact {
            source: "cuphead-approvals-export-2026-10-29".to_string(),
            outcomes: vec![ApprovalsOutcome {
                id: "FROOGLE".to_string(),
                title: "Froogle outcome".to_string(),
                priority: "P1".to_string(),
                definition_of_done: "spine builds".to_string(),
            }],
            proposals: vec![ApprovalsProposal {
                domain: "INFRA".to_string(),
                title: "scout proposal one".to_string(),
                outcome_id: "FROOGLE".to_string(),
                acceptance_criteria: vec!["does the thing".to_string()],
                external_repo: Some("owner/repo".to_string()),
                priority: "P2".to_string(),
            }],
        };

        let summary = store.import_approvals_artifact(&artifact).unwrap();
        assert_eq!(summary.outcomes_created, 1);
        assert_eq!(summary.proposals_imported, 1);
        assert_eq!(summary.replayed_ids.len(), 1);

        let outcome = store.get_outcome("FROOGLE").unwrap().unwrap();
        assert_eq!(outcome.priority, "P1");

        let gap = store.get(&summary.replayed_ids[0]).unwrap().unwrap();
        assert_eq!(gap.status, "open");
        assert_eq!(gap.priority, "P2");
        assert_eq!(gap.outcome_id, Some("FROOGLE".to_string()));
        assert!(gap
            .notes
            .contains("replayed-from:cuphead-approvals-export-2026-10-29"));
        assert!(gap.skills_required.contains("external_repo:owner/repo"));

        // Re-importing the same outcome is idempotent.
        let summary2 = store.import_approvals_artifact(&artifact).unwrap();
        assert_eq!(summary2.outcomes_created, 0);
    }

    #[test]
    fn replay_pr_titles_creates_missing_gaps_with_mapped_status() {
        let (store, _dir) = test_store();
        let artifact = PrListArtifact {
            source: "pr-titles-2026-10-19..29".to_string(),
            prs: vec![
                PrTitleEntry {
                    number: 1,
                    title: "CREDIBLE-1600: merged work".to_string(),
                    state: "merged".to_string(),
                },
                PrTitleEntry {
                    number: 2,
                    title: "CREDIBLE-1601: still open".to_string(),
                    state: "open".to_string(),
                },
                PrTitleEntry {
                    number: 3,
                    title: "DOC-165: spine doc".to_string(),
                    state: "open".to_string(),
                },
                PrTitleEntry {
                    number: 4,
                    title: "not a gap id title".to_string(),
                    state: "open".to_string(),
                },
                PrTitleEntry {
                    number: 5,
                    title: "RESILIENT-1688: mac-local mint".to_string(),
                    state: "merged".to_string(),
                },
            ],
            priority_overrides: std::collections::BTreeMap::from([(
                "DOC-165".to_string(),
                "P1".to_string(),
            )]),
            outcome_overrides: std::collections::BTreeMap::from([(
                "DOC-165".to_string(),
                "FROOGLE".to_string(),
            )]),
            quarantine_ids: vec![],
        };
        store
            .create_outcome("FROOGLE", "Froogle", "P1", "spine")
            .unwrap();

        let summary = store.replay_pr_titles(&artifact).unwrap();

        assert_eq!(summary.created.len(), 3);
        assert!(summary.created.contains(&"CREDIBLE-1600".to_string()));
        assert!(summary.created.contains(&"CREDIBLE-1601".to_string()));
        assert!(summary.created.contains(&"DOC-165".to_string()));
        assert_eq!(summary.quarantined, vec!["RESILIENT-1688".to_string()]);
        assert_eq!(summary.unparseable, vec![4]);

        let merged = store.get("CREDIBLE-1600").unwrap().unwrap();
        assert_eq!(merged.status, "done");
        let open_pr = store.get("CREDIBLE-1601").unwrap().unwrap();
        assert_eq!(open_pr.status, "in_flight");
        let doc165 = store.get("DOC-165").unwrap().unwrap();
        assert_eq!(doc165.priority, "P1");
        assert_eq!(doc165.outcome_id, Some("FROOGLE".to_string()));
        assert!(store.get("RESILIENT-1688").unwrap().is_none());

        let credible_counter: i64 = store
            .conn
            .query_row(
                "SELECT next_num FROM gap_counters WHERE domain='CREDIBLE'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(credible_counter, 1602);
    }

    #[test]
    fn replay_pr_titles_leaves_existing_gaps_untouched() {
        let (store, _dir) = test_store();
        let id = store
            .reserve("CREDIBLE", "already here", "P2", "m")
            .unwrap();
        let artifact = PrListArtifact {
            source: "pr-titles-2026-10-19..29".to_string(),
            prs: vec![PrTitleEntry {
                number: 9,
                title: format!("{id}: already here, different title"),
                state: "merged".to_string(),
            }],
            priority_overrides: Default::default(),
            outcome_overrides: Default::default(),
            quarantine_ids: vec![],
        };

        let summary = store.replay_pr_titles(&artifact).unwrap();
        assert_eq!(summary.already_present, vec![id.clone()]);
        assert!(summary.created.is_empty());

        let gap = store.get(&id).unwrap().unwrap();
        assert_eq!(gap.status, "open");
    }
}
