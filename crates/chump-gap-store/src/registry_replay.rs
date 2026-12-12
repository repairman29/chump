//! CREDIBLE-1700: replay the 2026-10-19..29 registry delta lost with
//! cuphead onto the CJ hub.
//!
//! Two independent inputs, both JSON, both ingestible from a fixture file in
//! tests OR a real export in production:
//!   (a) an approvals artifact — `chump gap decompose`/scout proposals the
//!       operator approved before cuphead went away, each tagged with its
//!       product outcome;
//!   (b) a PR-title scan — every PR updated since the loss window whose
//!       title starts with `<ID>:`, used to resurrect/verify gap ids the
//!       artifact never saw (anything that only ever existed as a title).
//!
//! Neither path re-mints an id that was only ever minted on a laptop node
//! after the loss (`MAC_LOCAL_QUARANTINE`) — those are reported, not
//! replayed, so the hub's counter stays authoritative.

use crate::{GapFieldUpdate, GapStore};
use anyhow::Result;
use serde::{Deserialize, Serialize};

/// IDs known to have been minted on a Mac-local node after the cuphead loss,
/// never pushed through the hub's counter. Replaying them risks re-colliding
/// with whatever the hub mints next for the same numeric slot, so both
/// replay paths skip them outright and only report them as quarantined —
/// the PR body is where the operator sees the list and decides by hand.
pub const MAC_LOCAL_QUARANTINE: &[&str] = &[
    "RESILIENT-1688",
    "EFFECTIVE-1933",
    "EFFECTIVE-1934",
    "EFFECTIVE-1935",
];

/// The 10 product outcomes re-created when none of this existed on the hub.
pub const FROOGLE_SPINE_OUTCOME: &str = "FROOGLE";
pub const DEFAULT_OUTCOME_IDS: &[&str] = &[
    "FROOGLE",
    "UPSHIFT",
    "UPSHIFT-CLI",
    "OLIVE",
    "HELIX",
    "JEFFADKINS-DEV",
    "WHEREWITHAL",
    "POSSE",
    "HOLLER",
    "ALMANAC",
];

/// Gap ids that must exist at P1 under FROOGLE regardless of whether the
/// approvals artifact happens to mention them (operator memory, not derived
/// from any fixture).
pub const FROOGLE_P1_GAPS: &[(&str, &str, &str)] = &[
    (
        "DOC-165",
        "DOC",
        "DOC: replay-era FROOGLE spine doc recovered from the 2026-10-19..29 registry delta",
    ),
    (
        "EFFECTIVE-1936",
        "EFFECTIVE",
        "EFFECTIVE: replay-era FROOGLE spine build recovered from the 2026-10-19..29 registry delta",
    ),
];

/// One outcome row to seed before filing approvals under it.
#[derive(Debug, Clone, Deserialize)]
pub struct OutcomeSeed {
    pub id: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub priority: Option<String>,
    #[serde(default)]
    pub definition_of_done: Option<String>,
}

/// One approved scout proposal from the lost approvals artifact.
#[derive(Debug, Clone, Deserialize)]
pub struct ApprovedProposal {
    /// Scout's own id for the proposal (artifact-local bookkeeping only —
    /// NEVER reused as the gap id; the hub mints a fresh one via `reserve`
    /// so it can never collide with a cuphead-minted number).
    #[serde(default)]
    pub id: Option<String>,
    pub title: String,
    pub outcome: String,
    #[serde(default)]
    pub domain: Option<String>,
    #[serde(default)]
    pub acceptance_criteria: Vec<String>,
    #[serde(default)]
    pub external_repo: Option<String>,
}

/// The approvals export: outcomes to seed + proposals approved under them.
#[derive(Debug, Clone, Deserialize, Default)]
pub struct ApprovalsArtifact {
    #[serde(default)]
    pub outcomes: Vec<OutcomeSeed>,
    #[serde(default)]
    pub approved: Vec<ApprovedProposal>,
}

/// One row from a PR-title scan (`gh pr list --state all --search
/// "updated:>=<since>" --json number,title,state,updatedAt` in production;
/// a fixture file in tests).
#[derive(Debug, Clone, Deserialize)]
pub struct PrTitleEntry {
    pub number: i64,
    pub title: String,
    /// "MERGED" | "OPEN" | "CLOSED" (case-insensitive).
    pub state: String,
    /// ISO-8601 date/time the PR was last updated; compared lexically
    /// against `since` (both are `YYYY-MM-DD...` so lexical order is date
    /// order).
    pub updated_at: String,
}

/// Counts reported back to the caller — each replay prints these so the
/// shipping PR body can carry a receipt of what landed (AC5).
#[derive(Debug, Clone, Default, Serialize)]
pub struct ReplaySummary {
    pub outcomes_created: usize,
    pub approvals_imported: usize,
    pub approvals_skipped_quarantined: usize,
    pub pr_titles_scanned: usize,
    pub pr_gaps_created: usize,
    pub pr_gaps_already_present: usize,
    pub pr_titles_skipped_quarantined: usize,
    pub counters_bumped: Vec<(String, i64)>,
    pub froogle_spine_fixed: Vec<String>,
}

impl ReplaySummary {
    fn merge(&mut self, other: ReplaySummary) {
        self.outcomes_created += other.outcomes_created;
        self.approvals_imported += other.approvals_imported;
        self.approvals_skipped_quarantined += other.approvals_skipped_quarantined;
        self.pr_titles_scanned += other.pr_titles_scanned;
        self.pr_gaps_created += other.pr_gaps_created;
        self.pr_gaps_already_present += other.pr_gaps_already_present;
        self.pr_titles_skipped_quarantined += other.pr_titles_skipped_quarantined;
        self.counters_bumped.extend(other.counters_bumped);
        self.froogle_spine_fixed.extend(other.froogle_spine_fixed);
    }
}

/// Leading `<DOMAIN>-<NUM>` token of a PR title, e.g. `"INFRA-1055: fix
/// foo"` -> `Some(("INFRA", 1055, "INFRA-1055"))`. Matches the convention
/// every `chump gap reserve`-minted title carries.
fn parse_leading_gap_id(title: &str) -> Option<(String, i64, String)> {
    let title = title.trim();
    let colon = title.find(':')?;
    let token = title[..colon].trim();
    let dash = token.rfind('-')?;
    let domain = &token[..dash];
    let num_str = &token[dash + 1..];
    if domain.is_empty() || !domain.chars().all(|c| c.is_ascii_uppercase() || c == '_') {
        return None;
    }
    let num: i64 = num_str.parse().ok()?;
    Some((domain.to_string(), num, token.to_string()))
}

/// `merged=done, open=in_flight` per the gap's own replay spec; anything
/// else (closed-not-merged) lands as `wontfix` rather than resurrecting a
/// gap for a PR nobody landed.
fn map_pr_state_to_status(state: &str) -> &'static str {
    match state.to_ascii_uppercase().as_str() {
        "MERGED" => "done",
        "OPEN" => "in_flight",
        _ => "wontfix",
    }
}

impl GapStore {
    /// Part (c) + (d): recreate the 10 product outcomes, file each approved
    /// scout proposal as an open P2 gap under its outcome (original AC +
    /// `external_repo:*` tag preserved), and guarantee DOC-165 /
    /// EFFECTIVE-1936 exist at P1 under FROOGLE regardless of what the
    /// artifact itself contains.
    pub fn replay_approvals_artifact(
        &self,
        artifact: &ApprovalsArtifact,
        source: &str,
    ) -> Result<ReplaySummary> {
        let mut summary = ReplaySummary::default();

        for seed in &artifact.outcomes {
            self.create_outcome(
                &seed.id,
                seed.title.as_deref().unwrap_or(&seed.id),
                seed.priority.as_deref().unwrap_or("P2"),
                seed.definition_of_done.as_deref().unwrap_or(""),
            )?;
            summary.outcomes_created += 1;
        }
        // The 10 product outcomes are a fixed invariant of the replay, not
        // something the artifact is trusted to fully enumerate — ensure
        // every one exists even if the artifact's own `outcomes` list is
        // partial or absent.
        for id in DEFAULT_OUTCOME_IDS {
            if self.get_outcome(id)?.is_none() {
                self.create_outcome(id, id, "P2", "")?;
                summary.outcomes_created += 1;
            }
        }

        for proposal in &artifact.approved {
            if let Some(ref pid) = proposal.id {
                if MAC_LOCAL_QUARANTINE.contains(&pid.as_str()) {
                    summary.approvals_skipped_quarantined += 1;
                    continue;
                }
            }
            let domain = proposal
                .domain
                .clone()
                .unwrap_or_else(|| "INFRA".to_string());
            let new_id = self.reserve(&domain, &proposal.title, "P2", "s")?;
            let ac_json = if proposal.acceptance_criteria.is_empty() {
                None
            } else {
                Some(serde_json::to_string(&proposal.acceptance_criteria)?)
            };
            let skills_required = proposal
                .external_repo
                .as_ref()
                .map(|repo| format!("external_repo:{repo}"));
            self.set_fields(
                &new_id,
                GapFieldUpdate {
                    outcome_id: Some(proposal.outcome.clone()),
                    acceptance_criteria: ac_json,
                    notes: Some(format!("replayed-from:{source}")),
                    skills_required,
                    ..Default::default()
                },
            )?;
            summary.approvals_imported += 1;
        }

        summary.merge(self.ensure_froogle_priority_gaps(source)?);
        Ok(summary)
    }

    /// Part (b): replay PR titles since `since` (an ISO date, inclusive) —
    /// mint any referenced gap id that's missing on the hub (status derived
    /// from the PR's own state), and bump `gap_counters` past the highest
    /// numeric id seen per domain so a fresh `reserve` can never re-issue a
    /// cuphead-minted id.
    pub fn replay_pr_titles(
        &self,
        entries: &[PrTitleEntry],
        since: &str,
        source: &str,
    ) -> Result<ReplaySummary> {
        // "in_flight" (open PR, not yet merged) isn't one of the registry's
        // legacy statuses — register it so fleet tooling that reads
        // `gap_status_registry` recognizes it rather than treating it as an
        // unknown/typo'd status.
        self.conn.execute(
            "INSERT OR IGNORE INTO gap_status_registry (status, added_by, note)
             VALUES ('in_flight', 'CREDIBLE-1700',
               'PR open and referencing this gap id in its title — registry-replay convention')",
            [],
        )?;

        let mut summary = ReplaySummary::default();
        let mut max_per_domain: std::collections::HashMap<String, i64> =
            std::collections::HashMap::new();

        for entry in entries {
            if entry.updated_at.as_str() < since {
                continue;
            }
            let Some((domain, num, id)) = parse_leading_gap_id(&entry.title) else {
                continue;
            };
            summary.pr_titles_scanned += 1;

            if MAC_LOCAL_QUARANTINE.contains(&id.as_str()) {
                summary.pr_titles_skipped_quarantined += 1;
                continue;
            }

            let slot = max_per_domain.entry(domain.clone()).or_insert(0);
            if num > *slot {
                *slot = num;
            }

            if self.get(&id)?.is_some() {
                summary.pr_gaps_already_present += 1;
                continue;
            }

            let status = map_pr_state_to_status(&entry.state);
            let now = crate::unix_now();
            let notes = format!("replayed-from:{source}");
            let source_doc = format!("pr#{}", entry.number);
            if status == "done" {
                self.conn.execute(
                    "INSERT OR IGNORE INTO gaps(id,domain,title,description,priority,effort,status,
                        acceptance_criteria,depends_on,notes,source_doc,created_at,
                        closed_at,closed_date,closed_pr)
                     VALUES(?1,?2,?3,'','P2','m',?4,'','',?5,?6,?7,?8,?9,?10)",
                    rusqlite::params![
                        id,
                        domain,
                        entry.title,
                        status,
                        notes,
                        source_doc,
                        now,
                        now,
                        crate::unix_to_iso_date(now),
                        entry.number,
                    ],
                )?;
            } else {
                self.conn.execute(
                    "INSERT OR IGNORE INTO gaps(id,domain,title,description,priority,effort,status,
                        acceptance_criteria,depends_on,notes,source_doc,created_at)
                     VALUES(?1,?2,?3,'','P2','m',?4,'','',?5,?6,?7)",
                    rusqlite::params![id, domain, entry.title, status, notes, source_doc, now],
                )?;
            }
            summary.pr_gaps_created += 1;
        }

        for (domain, max_num) in max_per_domain {
            self.conn.execute(
                "INSERT INTO gap_counters(domain, next_num) VALUES(?1, ?2)
                 ON CONFLICT(domain) DO UPDATE SET next_num = MAX(next_num, excluded.next_num)",
                rusqlite::params![domain, max_num + 1],
            )?;
            summary.counters_bumped.push((domain, max_num + 1));
        }

        Ok(summary)
    }

    /// Part (d) in isolation: guarantee DOC-165 and EFFECTIVE-1936 exist at
    /// P1 under FROOGLE. Idempotent — safe to call every replay run.
    pub fn ensure_froogle_priority_gaps(&self, source: &str) -> Result<ReplaySummary> {
        let mut summary = ReplaySummary::default();
        if self.get_outcome(FROOGLE_SPINE_OUTCOME)?.is_none() {
            self.create_outcome(FROOGLE_SPINE_OUTCOME, FROOGLE_SPINE_OUTCOME, "P1", "")?;
            summary.outcomes_created += 1;
        }
        for (id, domain, title) in FROOGLE_P1_GAPS {
            let now = crate::unix_now();
            self.conn.execute(
                "INSERT OR IGNORE INTO gaps(id,domain,title,description,priority,effort,status,
                    acceptance_criteria,depends_on,notes,source_doc,created_at,outcome_id)
                 VALUES(?1,?2,?3,'','P1','m','open','','',?4,'',?5,?6)",
                rusqlite::params![
                    id,
                    domain,
                    title,
                    format!("replayed-from:{source}"),
                    now,
                    FROOGLE_SPINE_OUTCOME,
                ],
            )?;
            // INSERT OR IGNORE is a no-op if the id already existed (e.g.
            // the approvals artifact itself filed it) — force priority +
            // outcome regardless, per AC4 ("at P1 under FROOGLE").
            self.set_fields(
                id,
                GapFieldUpdate {
                    priority: Some("P1".to_string()),
                    outcome_id: Some(FROOGLE_SPINE_OUTCOME.to_string()),
                    ..Default::default()
                },
            )?;
            summary.froogle_spine_fixed.push(id.to_string());
        }
        Ok(summary)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn test_store() -> (GapStore, tempfile::TempDir) {
        let dir = tempdir().unwrap();
        let store = GapStore::open(dir.path()).unwrap();
        (store, dir)
    }

    const FIXTURE_APPROVALS: &str = r#"{
        "outcomes": [
            {"id": "FROOGLE", "title": "Froogle", "priority": "P1"},
            {"id": "ALMANAC", "title": "Almanac", "priority": "P2"}
        ],
        "approved": [
            {
                "id": "scout-001",
                "title": "FLEET: scouted thing one",
                "outcome": "FROOGLE",
                "domain": "INFRA",
                "acceptance_criteria": ["does the thing"],
                "external_repo": "repairman29/beast-mode"
            },
            {
                "id": "RESILIENT-1688",
                "title": "FLEET: mac-local mint, must be quarantined",
                "outcome": "ALMANAC",
                "domain": "RESILIENT"
            }
        ]
    }"#;

    const FIXTURE_PR_LIST: &str = r#"[
        {"number": 100, "title": "INFRA-9001: ship the thing", "state": "MERGED", "updated_at": "2026-10-20T00:00:00Z"},
        {"number": 101, "title": "INFRA-9005: wip thing", "state": "OPEN", "updated_at": "2026-10-25T00:00:00Z"},
        {"number": 102, "title": "EFFECTIVE-1933: mac-local mint", "state": "MERGED", "updated_at": "2026-10-21T00:00:00Z"},
        {"number": 103, "title": "too old to count", "state": "OPEN", "updated_at": "2026-09-01T00:00:00Z"},
        {"number": 104, "title": "INFRA-8000: before the window", "state": "MERGED", "updated_at": "2026-09-30T00:00:00Z"}
    ]"#;

    #[test]
    fn replay_approvals_creates_outcomes_and_scout_gaps() {
        let (store, _dir) = test_store();
        let artifact: ApprovalsArtifact = serde_json::from_str(FIXTURE_APPROVALS).unwrap();
        let summary = store
            .replay_approvals_artifact(&artifact, "fixture-approvals.json")
            .unwrap();

        // AC3: all 10 product outcomes exist.
        for id in DEFAULT_OUTCOME_IDS {
            assert!(
                store.get_outcome(id).unwrap().is_some(),
                "missing outcome {id}"
            );
        }
        // Approved, non-quarantined proposal became an open P2 gap under FROOGLE.
        assert_eq!(summary.approvals_imported, 1);
        assert_eq!(summary.approvals_skipped_quarantined, 1);
        let all = store.list(None).unwrap();
        let scouted = all
            .iter()
            .find(|g| g.title == "FLEET: scouted thing one")
            .expect("scouted gap must exist");
        assert_eq!(scouted.status, "open");
        assert_eq!(scouted.priority, "P2");
        assert_eq!(scouted.outcome_id.as_deref(), Some("FROOGLE"));
        assert_eq!(scouted.notes, "replayed-from:fixture-approvals.json");
        assert_eq!(
            scouted.skills_required,
            "external_repo:repairman29/beast-mode"
        );
        // The quarantined id was never minted as a gap.
        assert!(store.get("RESILIENT-1688").unwrap().is_none());

        // AC4: DOC-165 / EFFECTIVE-1936 exist at P1 under FROOGLE.
        for id in ["DOC-165", "EFFECTIVE-1936"] {
            let g = store
                .get(id)
                .unwrap()
                .unwrap_or_else(|| panic!("{id} missing"));
            assert_eq!(g.priority, "P1");
            assert_eq!(g.outcome_id.as_deref(), Some("FROOGLE"));
        }
    }

    #[test]
    fn replay_pr_titles_creates_missing_ids_and_bumps_counters() {
        let (store, _dir) = test_store();
        let entries: Vec<PrTitleEntry> = serde_json::from_str(FIXTURE_PR_LIST).unwrap();
        let summary = store
            .replay_pr_titles(&entries, "2026-10-19", "fixture-pr-list.json")
            .unwrap();

        // AC1: merged -> done, open -> in_flight; mac-local mint skipped;
        // pre-window PR never even scanned.
        let merged = store
            .get("INFRA-9001")
            .unwrap()
            .expect("INFRA-9001 missing");
        assert_eq!(merged.status, "done");
        assert_eq!(merged.closed_pr, Some(100));
        assert_eq!(merged.notes, "replayed-from:fixture-pr-list.json");

        let opened = store
            .get("INFRA-9005")
            .unwrap()
            .expect("INFRA-9005 missing");
        assert_eq!(opened.status, "in_flight");

        assert!(store.get("EFFECTIVE-1933").unwrap().is_none());
        assert!(store.get("INFRA-8000").unwrap().is_none());

        assert_eq!(summary.pr_gaps_created, 2);
        assert_eq!(summary.pr_titles_skipped_quarantined, 1);

        // AC2: gap_counters for INFRA sits above 9005 (the highest id seen),
        // so the next reserve can never collide with a replayed id.
        let next_num: i64 = store
            .conn_for_test()
            .query_row(
                "SELECT next_num FROM gap_counters WHERE domain='INFRA'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            next_num > 9005,
            "counter must sit above highest seen id, got {next_num}"
        );

        let reserved = store
            .reserve("INFRA", "next one please", "P2", "s")
            .unwrap();
        assert!(
            reserved.as_str() > "INFRA-9005",
            "newly reserved id {reserved} must sort above the highest replayed id"
        );
    }

    #[test]
    fn replay_pr_titles_is_idempotent() {
        let (store, _dir) = test_store();
        let entries: Vec<PrTitleEntry> = serde_json::from_str(FIXTURE_PR_LIST).unwrap();
        store
            .replay_pr_titles(&entries, "2026-10-19", "fixture-pr-list.json")
            .unwrap();
        let second = store
            .replay_pr_titles(&entries, "2026-10-19", "fixture-pr-list.json")
            .unwrap();
        assert_eq!(second.pr_gaps_created, 0);
        assert_eq!(second.pr_gaps_already_present, 2);
    }
}
