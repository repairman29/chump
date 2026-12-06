//! CREDIBLE-1700: replay the 2026-10-19..29 registry delta lost with cuphead.
//!
//! Two inputs, both optional, both idempotent:
//!   * approvals artifact (JSON): product outcomes + approved scout proposals,
//!     each filed as an open P2 gap under its outcome (original AC +
//!     `external_repo:` tag preserved);
//!   * PR list (`gh pr list --json number,title,state` shape): every
//!     `<ID>:`-titled PR gets its gap id created if missing (merged=done,
//!     open=in_progress), and `gap_counters` is bumped past the highest id
//!     seen so new mints can never collide with cuphead-minted ids.
//!
//! Every created row carries `notes=replayed-from:<source>`. Mac-local mints
//! are never read here (quarantined by construction: only the two inputs).

use super::GapStore;
use anyhow::Result;
use rusqlite::params;
use serde_json::Value;
use std::collections::BTreeMap;

/// The ten product outcomes lost with cuphead.
pub const PRODUCT_OUTCOMES: &[&str] = &[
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

/// Gaps pinned P1 under FROOGLE per operator memory.
pub const FROOGLE_P1_PINS: &[&str] = &["DOC-165", "EFFECTIVE-1936"];

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct ReplayReport {
    pub outcomes_created: usize,
    pub proposals_created: usize,
    pub proposals_skipped: usize,
    pub pr_gaps_created: usize,
    pub pr_gaps_status_fixed: usize,
    pub p1_pinned: usize,
    pub counters_bumped: usize,
}

impl ReplayReport {
    /// Rows written with `notes=replayed-from:*`.
    pub fn replayed_rows(&self) -> usize {
        self.proposals_created + self.pr_gaps_created
    }
}

/// Parse `<DOMAIN>-<NUM>` at the start of a PR title, tolerating a
/// conventional-commit wrapper such as `fix(INFRA-12): ...`.
pub fn gap_id_from_title(title: &str) -> Option<(String, i64)> {
    let t = title.trim();
    let cand = match (t.find('('), t.find("):")) {
        (Some(a), Some(b)) if a < b && !t[..a].contains(' ') => &t[a + 1..b],
        _ => t,
    };
    let end = cand
        .find(|c: char| !(c.is_ascii_uppercase() || c.is_ascii_digit() || c == '-'))
        .unwrap_or(cand.len());
    let tok = &cand[..end];
    let (dom, num) = tok.rsplit_once('-')?;
    if dom.is_empty() || !dom.chars().next()?.is_ascii_uppercase() {
        return None;
    }
    let n: i64 = num.parse().ok()?;
    Some((dom.to_string(), n))
}

fn strip_id_prefix(title: &str, id: &str) -> String {
    let t = title.trim();
    if let Some(pos) = t.find(id) {
        let rest = t[pos + id.len()..].trim_start_matches(')').trim_start();
        let rest = rest.strip_prefix(':').unwrap_or(rest).trim();
        if !rest.is_empty() {
            return rest.to_string();
        }
    }
    t.to_string()
}

fn ac_text(v: Option<&Value>) -> String {
    match v {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(a)) => a
            .iter()
            .enumerate()
            .map(|(i, x)| format!("{}. {}", i + 1, x.as_str().unwrap_or("")))
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    }
}

fn str_of<'a>(v: &'a Value, keys: &[&str]) -> &'a str {
    keys.iter()
        .find_map(|k| v.get(*k).and_then(Value::as_str))
        .unwrap_or("")
}

impl GapStore {
    fn replay_bump_counter(&self, dom: &str, n: i64, rep: &mut ReplayReport) -> Result<()> {
        let cur: Option<i64> = self
            .conn
            .query_row(
                "SELECT next_num FROM gap_counters WHERE domain=?1",
                params![dom],
                |r| r.get(0),
            )
            .ok();
        if cur.is_none_or(|c| c < n + 1) {
            self.conn.execute(
                "INSERT INTO gap_counters(domain,next_num) VALUES(?1,?2)
                 ON CONFLICT(domain) DO UPDATE SET next_num=MAX(next_num,excluded.next_num)",
                params![dom, n + 1],
            )?;
            rep.counters_bumped += 1;
        }
        Ok(())
    }

    /// Replay the lost registry delta. `approvals` is the exported artifact
    /// (`{"outcomes":[..],"proposals":[..]}` or a bare proposals array);
    /// `prs` is a `gh pr list --json number,title,state` array.
    pub fn replay_registry(
        &self,
        approvals: Option<&Value>,
        prs: Option<&Value>,
        source: &str,
    ) -> Result<ReplayReport> {
        let mut rep = ReplayReport::default();
        let now = super::unix_now();
        let note = format!("replayed-from:{source}");
        let today = super::unix_to_iso_full(now);
        let today = today.get(..10).unwrap_or("").to_string();

        // (c) outcomes — the ten product outcomes, titles overridable by artifact.
        let mut titles: BTreeMap<String, String> = PRODUCT_OUTCOMES
            .iter()
            .map(|o| (o.to_string(), o.to_string()))
            .collect();
        if let Some(arr) = approvals
            .and_then(|a| a.get("outcomes"))
            .and_then(Value::as_array)
        {
            for o in arr {
                let id = str_of(o, &["id"]);
                if !id.is_empty() {
                    titles.insert(id.to_string(), str_of(o, &["title"]).to_string());
                }
            }
        }
        for (id, title) in &titles {
            let t = if title.is_empty() { id } else { title };
            let n = self.conn.execute(
                "INSERT OR IGNORE INTO outcomes(id,title,priority,status,created_at)
                 VALUES(?1,?2,'P2','open',?3)",
                params![id, t, now],
            )?;
            rep.outcomes_created += n;
        }

        // (a) approved proposals → open P2 gaps under their outcome.
        let proposals: Vec<&Value> = match approvals {
            Some(Value::Array(a)) => a.iter().collect(),
            Some(v) => v
                .get("proposals")
                .and_then(Value::as_array)
                .map(|a| a.iter().collect())
                .unwrap_or_default(),
            None => vec![],
        };
        for p in proposals {
            let title = str_of(p, &["title"]).trim();
            let outcome = str_of(p, &["outcome", "outcome_id"]).trim();
            if title.is_empty() {
                rep.proposals_skipped += 1;
                continue;
            }
            let explicit = str_of(p, &["id", "gap_id"]);
            let (dom, num) = match gap_id_from_title(&format!("{explicit}:")) {
                Some(x) if !explicit.is_empty() => x,
                _ => {
                    let dom = {
                        let d = str_of(p, &["domain"]);
                        if d.is_empty() { "SCOUT" } else { d }.to_uppercase()
                    };
                    let max: i64 = self
                        .conn
                        .query_row(
                            "SELECT next_num FROM gap_counters WHERE domain=?1",
                            params![dom],
                            |r| r.get(0),
                        )
                        .unwrap_or(1);
                    (dom, max)
                }
            };
            let dup: i64 = self.conn.query_row(
                "SELECT COUNT(*) FROM gaps WHERE (title=?1 AND COALESCE(outcome_id,'')=?2) OR id=?3",
                params![title, outcome, format!("{dom}-{num}")],
                |r| r.get(0),
            )?;
            if dup > 0 {
                rep.proposals_skipped += 1;
                continue;
            }
            let id = format!("{dom}-{num}");
            let spine = p.get("spine").and_then(Value::as_bool).unwrap_or(false);
            let prio = if spine { "P1" } else { "P2" };
            let skills = match str_of(p, &["external_repo"]) {
                "" => String::new(),
                r => format!("external_repo:{r}"),
            };
            let effort = match str_of(p, &["effort"]) {
                "" => "m",
                e => e,
            };
            self.conn.execute(
                "INSERT INTO gaps(id,domain,title,description,priority,effort,status,
                    acceptance_criteria,notes,created_at,opened_date,skills_required,outcome_id)
                 VALUES(?1,?2,?3,?4,?5,?6,'open',?7,?8,?9,?10,?11,?12)",
                params![
                    id,
                    dom,
                    title,
                    str_of(p, &["description", "rationale"]),
                    prio,
                    effort,
                    ac_text(p.get("acceptance_criteria").or_else(|| p.get("ac"))),
                    note,
                    now,
                    today,
                    skills,
                    if outcome.is_empty() {
                        None
                    } else {
                        Some(outcome)
                    },
                ],
            )?;
            rep.proposals_created += 1;
            self.replay_bump_counter(&dom, num, &mut rep)?;
        }

        // (b) PR-title replay.
        if let Some(arr) = prs.and_then(Value::as_array) {
            for pr in arr {
                let title = str_of(pr, &["title"]);
                let Some((dom, num)) = gap_id_from_title(title) else {
                    continue;
                };
                let id = format!("{dom}-{num}");
                let state = str_of(pr, &["state"]).to_uppercase();
                let merged = state == "MERGED" || pr.get("mergedAt").is_some_and(|m| !m.is_null());
                let number = pr.get("number").and_then(Value::as_i64);
                self.replay_bump_counter(&dom, num, &mut rep)?;
                let existing: Option<String> = self
                    .conn
                    .query_row("SELECT status FROM gaps WHERE id=?1", params![id], |r| {
                        r.get(0)
                    })
                    .ok();
                match existing {
                    None => {
                        if !merged && state != "OPEN" {
                            continue; // closed-unmerged: nothing to claim
                        }
                        let status = if merged { "done" } else { "in_progress" };
                        self.conn.execute(
                            "INSERT INTO gaps(id,domain,title,priority,effort,status,notes,
                                created_at,opened_date,closed_at,closed_pr)
                             VALUES(?1,?2,?3,'P2','m',?4,?5,?6,?7,?8,?9)",
                            params![
                                id,
                                dom,
                                strip_id_prefix(title, &id),
                                status,
                                note,
                                now,
                                today,
                                if merged { Some(now) } else { None },
                                if merged { number } else { None },
                            ],
                        )?;
                        rep.pr_gaps_created += 1;
                    }
                    Some(st) if merged && matches!(st.as_str(), "open" | "in_progress") => {
                        self.conn.execute(
                            "UPDATE gaps SET status='done', closed_at=?2, closed_pr=?3,
                                closed_date=?4 WHERE id=?1",
                            params![id, now, number, today],
                        )?;
                        rep.pr_gaps_status_fixed += 1;
                    }
                    Some(_) => {}
                }
            }
        }

        // (d) FROOGLE P1 pins.
        for id in FROOGLE_P1_PINS {
            let n = self.conn.execute(
                "UPDATE gaps SET priority='P1', outcome_id='FROOGLE'
                 WHERE id=?1 AND (priority!='P1' OR COALESCE(outcome_id,'')!='FROOGLE')",
                params![id],
            )?;
            rep.p1_pinned += n;
        }
        Ok(rep)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use tempfile::TempDir;

    fn store() -> (GapStore, TempDir) {
        let d = TempDir::new().unwrap();
        (GapStore::open(d.path()).unwrap(), d)
    }

    #[test]
    fn parses_ids() {
        assert_eq!(
            gap_id_from_title("INFRA-8828: x"),
            Some(("INFRA".into(), 8828))
        );
        assert_eq!(
            gap_id_from_title("docs(META-087): Oracle"),
            Some(("META".into(), 87))
        );
        assert_eq!(gap_id_from_title("fix the thing"), None);
    }

    #[test]
    fn replay_fixture() {
        let (s, _d) = store();
        // The test store may resolve to a shared scratch DB: ids unique per run.
        let u = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .subsec_nanos() as i64
            + 1_000_000;
        let (a, b) = (format!("ZZSCOUT-{u}"), format!("ZZSCOUT-{}", u + 1));
        let (c, d) = (format!("ZZRES-{u}"), format!("ZZINFRA-{u}"));
        let approvals = json!({"proposals":[
            {"id":a,"title":"zz scout a","outcome":"OLIVE","acceptance_criteria":["x","y"],
             "external_repo":"o/r"},
            {"id":b,"title":"zz scout b","outcome":"HELIX","spine":false}
        ]});
        let prs = json!([
            {"number":10,"title":format!("{c}: foo"),"state":"MERGED"},
            {"number":11,"title":format!("{d}: bar"),"state":"OPEN"},
            {"number":12,"title":"DOC-165: zz pin","state":"OPEN"},
            {"number":13,"title":"no id here","state":"OPEN"}
        ]);
        let r = s
            .replay_registry(Some(&approvals), Some(&prs), "t")
            .unwrap();
        let have: i64 = s
            .conn
            .query_row(
                "SELECT COUNT(*) FROM outcomes WHERE id IN
                 ('FROOGLE','UPSHIFT','UPSHIFT-CLI','OLIVE','HELIX','JEFFADKINS-DEV',
                  'WHEREWITHAL','POSSE','HOLLER','ALMANAC')",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(have, 10);
        assert_eq!(r.proposals_created, 2, "{r:?}");
        // DOC-165 may already exist in a canonical store the temp open syncs from.
        assert!(r.pr_gaps_created >= 2);
        let q = |sql: &str| -> String {
            s.conn
                .query_row(sql, [], |r| r.get::<_, String>(0))
                .unwrap_or_else(|e| panic!("{sql}: {e}"))
        };
        assert_eq!(
            q(&format!("SELECT status FROM gaps WHERE id='{c}'")),
            "done"
        );
        assert_eq!(
            q(&format!("SELECT status FROM gaps WHERE id='{d}'")),
            "in_progress"
        );
        assert_eq!(q("SELECT priority FROM gaps WHERE id='DOC-165'"), "P1");
        assert_eq!(
            q("SELECT outcome_id FROM gaps WHERE id='DOC-165'"),
            "FROOGLE"
        );
        assert_eq!(
            q(&format!("SELECT priority FROM gaps WHERE id='{a}'")),
            "P2"
        );
        assert_eq!(
            q(&format!("SELECT skills_required FROM gaps WHERE id='{a}'")),
            "external_repo:o/r"
        );
        assert_eq!(
            q(&format!("SELECT notes FROM gaps WHERE id='{b}'")),
            "replayed-from:t"
        );
        assert_eq!(
            q("SELECT CAST(next_num AS TEXT) FROM gap_counters WHERE domain='ZZRES'"),
            (u + 1).to_string()
        );
        // idempotent
        let r2 = s
            .replay_registry(Some(&approvals), Some(&prs), "t")
            .unwrap();
        assert_eq!(r2.replayed_rows(), 0);
        assert_eq!(r2.outcomes_created, 0);
    }
}
