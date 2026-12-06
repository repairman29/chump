//! PRODUCT-141: `chump assess <repo>` — check-then-generate roadmap assessment.
//!
//! 1. Look for an existing plan doc first (filesystem scan, optionally
//!    augmented by `almanac search`) — never propose generating one blindly.
//! 2. Parse whatever format it is in (weekly-outcome ROADMAP.md, status-tagged
//!    ticket table, phased prose with "Done when") into one common
//!    done / in-progress / not-started model.
//! 3. No plan at all -> offer `chump roadmap-from-vision` (never auto-run).
//! 4. A % is reported ONLY against a real stated goal; otherwise it is refused
//!    explicitly (no health-score substitute).
//! 5. Several stale competing plan docs -> flagged as an abandoned-plan pile;
//!    no doc is picked as canonical.

use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Done,
    InProgress,
    NotStarted,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Format {
    WeeklyOutcome,
    TicketTable,
    PhasedProse,
    Unknown,
}

impl Format {
    pub fn label(self) -> &'static str {
        match self {
            Format::WeeklyOutcome => "weekly-outcome",
            Format::TicketTable => "ticket-table",
            Format::PhasedProse => "phased-prose",
            Format::Unknown => "unknown",
        }
    }
}

#[derive(Debug, Clone)]
pub struct Item {
    pub title: String,
    pub status: Status,
}

#[derive(Debug, Clone)]
pub struct ParsedPlan {
    pub format: Format,
    pub items: Vec<Item>,
    /// True only when the doc states a real goal (outcome / done-when / tracked tickets).
    pub goal_stated: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Percent {
    Value {
        done: usize,
        in_progress: usize,
        total: usize,
        pct: f64,
    },
    Refused(String),
}

fn classify(text: &str) -> Status {
    let t = text.to_lowercase();
    // Order matters: "not met"/"not started" must not match "met"/"started".
    if t.contains("not met")
        || t.contains("not started")
        || t.contains("todo")
        || t.contains("open")
    {
        return Status::NotStarted;
    }
    if t.contains("partial")
        || t.contains("in progress")
        || t.contains("in-progress")
        || t.contains("in-flight")
        || t.contains("in_flight")
        || t.contains("active")
        || t.contains("wip")
        || t.contains("🏗")
        || t.contains("🟡")
        || t.contains("[~]")
    {
        return Status::InProgress;
    }
    if t.contains("shipped")
        || t.contains("done")
        || t.contains("merged")
        || t.contains("complete")
        || t.contains("✅")
        || t.contains("[x]")
        || t.contains(" met")
        || t.trim() == "met"
    {
        return Status::Done;
    }
    Status::NotStarted
}

fn parse_weekly(text: &str) -> Option<ParsedPlan> {
    let mut items = Vec::new();
    let mut outcome = false;
    let mut in_week = false;
    for line in text.lines() {
        if line.starts_with("## ") {
            in_week = line.to_lowercase().starts_with("## week ");
            if in_week {
                let title = line.trim_start_matches('#').trim().to_string();
                items.push(Item {
                    status: classify(&title),
                    title,
                });
            }
        } else if in_week && line.contains("**Outcome.**") {
            outcome = true;
        }
    }
    if items.is_empty() {
        return None;
    }
    Some(ParsedPlan {
        format: Format::WeeklyOutcome,
        items,
        goal_stated: outcome,
    })
}

fn cells(line: &str) -> Vec<String> {
    line.trim()
        .trim_matches('|')
        .split('|')
        .map(|c| c.trim().to_string())
        .collect()
}

fn parse_table(text: &str) -> Option<ParsedPlan> {
    let mut items = Vec::new();
    let mut status_col: Option<usize> = None;
    for line in text.lines() {
        if !line.trim_start().starts_with('|') {
            status_col = None;
            continue;
        }
        let c = cells(line);
        if c.iter()
            .all(|x| x.chars().all(|ch| matches!(ch, '-' | ':' | ' ')))
        {
            continue; // separator
        }
        if status_col.is_none() {
            status_col = c.iter().position(|h| h.to_lowercase().contains("status"));
            continue; // header row (tables without a Status column are ignored)
        }
        if let Some(i) = status_col {
            if let Some(s) = c.get(i) {
                let title = c.first().cloned().unwrap_or_default();
                if !title.is_empty() {
                    items.push(Item {
                        title,
                        status: classify(s),
                    });
                }
            }
        }
    }
    if items.len() < 2 {
        return None;
    }
    Some(ParsedPlan {
        format: Format::TicketTable,
        items,
        goal_stated: true,
    })
}

fn parse_phased(text: &str) -> Option<ParsedPlan> {
    let mut items: Vec<Item> = Vec::new();
    let mut cur: Option<(String, Status, bool)> = None; // title, status, has_done_when
    let flush = |cur: &mut Option<(String, Status, bool)>, items: &mut Vec<Item>| {
        if let Some((t, s, dw)) = cur.take() {
            if dw {
                items.push(Item {
                    title: t,
                    status: s,
                });
            }
        }
    };
    for line in text.lines() {
        if line.starts_with('#') {
            flush(&mut cur, &mut items);
            let title = line.trim_start_matches('#').trim().to_string();
            let st = if title.contains('✅') {
                Status::Done
            } else {
                Status::NotStarted
            };
            cur = Some((title, st, false));
        } else if let Some((_, st, dw)) = cur.as_mut() {
            let l = line.to_lowercase();
            if l.contains("done when") {
                *dw = true;
            }
            if let Some(rest) = l.split("verdict").nth(1) {
                if *dw || rest.contains("met") {
                    let w = rest.trim_start_matches(|c: char| !c.is_alphanumeric());
                    *st = if w.starts_with("met") {
                        Status::Done
                    } else {
                        classify(w)
                    };
                }
            }
        }
    }
    flush(&mut cur, &mut items);
    if items.is_empty() {
        return None;
    }
    Some(ParsedPlan {
        format: Format::PhasedProse,
        items,
        goal_stated: true,
    })
}

pub fn parse_plan(text: &str) -> ParsedPlan {
    parse_weekly(text)
        .or_else(|| parse_phased(text))
        .or_else(|| parse_table(text))
        .unwrap_or(ParsedPlan {
            format: Format::Unknown,
            items: vec![],
            goal_stated: false,
        })
}

pub fn compute_percent(p: &ParsedPlan) -> Percent {
    if !p.goal_stated {
        return Percent::Refused(
            "no real stated goal in the plan doc (no Outcome / Done-when / status-tracked items)"
                .into(),
        );
    }
    if p.items.is_empty() {
        return Percent::Refused("plan doc has no parseable items".into());
    }
    let total = p.items.len();
    let done = p.items.iter().filter(|i| i.status == Status::Done).count();
    let in_progress = p
        .items
        .iter()
        .filter(|i| i.status == Status::InProgress)
        .count();
    Percent::Value {
        done,
        in_progress,
        total,
        pct: done as f64 * 100.0 / total as f64,
    }
}

#[derive(Debug, Clone)]
pub struct Candidate {
    pub path: PathBuf,
    pub age_days: u64,
    pub canonical_name: bool,
}

const STALE_DAYS: u64 = 30;

fn is_plan_name(name: &str) -> bool {
    let u = name.to_uppercase();
    u.ends_with(".MD")
        && ["ROADMAP", "PLAN", "MILESTONE", "BUILD_DOC", "BUILD-DOC"]
            .iter()
            .any(|k| u.contains(k))
}

fn age_days(root: &Path, path: &Path) -> u64 {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let git_ts = Command::new("git")
        .arg("-C")
        .arg(root)
        .args(["log", "-1", "--format=%ct", "--"])
        .arg(path)
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .and_then(|s| s.trim().parse::<u64>().ok());
    let ts = git_ts.or_else(|| {
        std::fs::metadata(path)
            .and_then(|m| m.modified())
            .ok()
            .and_then(|m| m.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs())
    });
    ts.map(|t| now.saturating_sub(t) / 86400).unwrap_or(0)
}

fn walk(dir: &Path, depth: usize, out: &mut Vec<PathBuf>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    for e in rd.flatten() {
        let p = e.path();
        let name = e.file_name().to_string_lossy().to_string();
        if p.is_dir() {
            if depth > 0
                && !matches!(
                    name.as_str(),
                    ".git" | "target" | "node_modules" | ".claude" | ".chump-locks"
                )
            {
                walk(&p, depth - 1, out);
            }
        } else if is_plan_name(&name) {
            out.push(p);
        }
    }
}

/// Filesystem discovery, optionally augmented with `almanac search` hits.
pub fn discover(root: &Path, almanac_slug: Option<&str>) -> Vec<Candidate> {
    let mut paths = Vec::new();
    walk(root, 3, &mut paths);
    if let Some(slug) = almanac_slug {
        if let Ok(o) = Command::new("almanac")
            .args([
                "search",
                "roadmap plan milestones done when",
                slug,
                "--json",
                "--limit",
                "20",
            ])
            .output()
        {
            if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&o.stdout) {
                collect_paths(&v, &mut |rel| {
                    let p = root.join(rel);
                    if is_plan_name(rel.rsplit('/').next().unwrap_or(rel)) && p.is_file() {
                        paths.push(p);
                    }
                });
            }
        }
    }
    paths.sort();
    paths.dedup();
    paths
        .into_iter()
        .map(|p| {
            let n = p
                .file_name()
                .map(|n| n.to_string_lossy().to_uppercase())
                .unwrap_or_default();
            Candidate {
                age_days: age_days(root, &p),
                canonical_name: n == "ROADMAP.MD",
                path: p,
            }
        })
        .collect()
}

fn collect_paths(v: &serde_json::Value, f: &mut dyn FnMut(&str)) {
    match v {
        serde_json::Value::Object(m) => {
            for (k, x) in m {
                if matches!(k.as_str(), "path" | "file" | "file_path") {
                    if let Some(s) = x.as_str() {
                        f(s);
                    }
                }
                collect_paths(x, f);
            }
        }
        serde_json::Value::Array(a) => a.iter().for_each(|x| collect_paths(x, f)),
        _ => {}
    }
}

#[derive(Debug)]
pub enum Verdict {
    NoPlan,
    AbandonedPile(Vec<Candidate>),
    Assessed {
        chosen: Candidate,
        plan: ParsedPlan,
        percent: Percent,
        others: Vec<Candidate>,
    },
}

pub fn assess(root: &Path, almanac_slug: Option<&str>) -> Verdict {
    let cands = discover(root, almanac_slug);
    if cands.is_empty() {
        return Verdict::NoPlan;
    }
    let stale = cands.iter().filter(|c| c.age_days > STALE_DAYS).count();
    let fresh_canonical = cands
        .iter()
        .any(|c| c.canonical_name && c.age_days <= STALE_DAYS);
    if cands.len() >= 3 && stale >= 3 && !fresh_canonical {
        return Verdict::AbandonedPile(cands);
    }
    // Pick: fresh canonical ROADMAP.md, else the only fresh doc; ambiguity => pile-style refusal.
    let fresh: Vec<&Candidate> = cands.iter().filter(|c| c.age_days <= STALE_DAYS).collect();
    let chosen = cands
        .iter()
        .find(|c| c.canonical_name && c.age_days <= STALE_DAYS)
        .or_else(|| {
            if fresh.len() == 1 {
                Some(fresh[0])
            } else {
                None
            }
        })
        .or_else(|| {
            if cands.len() == 1 {
                cands.first()
            } else {
                None
            }
        });
    let Some(chosen) = chosen.cloned() else {
        return Verdict::AbandonedPile(cands);
    };
    let text = std::fs::read_to_string(&chosen.path).unwrap_or_default();
    let plan = parse_plan(&text);
    let percent = compute_percent(&plan);
    let others = cands
        .into_iter()
        .filter(|c| c.path != chosen.path)
        .collect();
    Verdict::Assessed {
        chosen,
        plan,
        percent,
        others,
    }
}

fn render(root: &Path, v: &Verdict) -> String {
    let rel = |p: &Path| p.strip_prefix(root).unwrap_or(p).display().to_string();
    match v {
        Verdict::NoPlan => "NO PLAN DOC FOUND — no goal to measure against, so no % is reported.\n\
             Offer: generate one with `chump roadmap-from-vision --vision \"<intent>\" --domain <D>` \
             (nothing was generated automatically).\n"
            .to_string(),
        Verdict::AbandonedPile(c) => {
            let mut s = format!(
                "ABANDONED-PLAN PILE: {} competing plan docs, none canonical and fresh. \
                 Refusing to pick one or compute a %.\n",
                c.len()
            );
            for x in c {
                s += &format!("  - {} ({}d old)\n", rel(&x.path), x.age_days);
            }
            s + "Resolve: designate one canonical roadmap (touch it / archive the rest), then re-run.\n"
        }
        Verdict::Assessed { chosen, plan, percent, others } => {
            let mut s = format!("Plan: {} (format: {}, {} items)\n", rel(&chosen.path), plan.format.label(), plan.items.len());
            for i in &plan.items {
                let m = match i.status {
                    Status::Done => "[done]       ",
                    Status::InProgress => "[in-progress]",
                    Status::NotStarted => "[not-started]",
                };
                s += &format!("  {m} {}\n", i.title);
            }
            match percent {
                Percent::Value { done, in_progress, total, pct } => {
                    s += &format!("Progress to stated goal: {pct:.0}% ({done}/{total} done, {in_progress} in progress)\n");
                }
                Percent::Refused(why) => s += &format!("NO % REPORTED: {why}\n"),
            }
            if !others.is_empty() {
                s += "Other plan docs found (not assessed):\n";
                for o in others {
                    s += &format!("  - {} ({}d old)\n", rel(&o.path), o.age_days);
                }
            }
            s
        }
    }
}

/// `chump assess <repo-path> [--almanac <slug>] [--file <plan.md>]`
pub fn run(args: &[String]) -> i32 {
    let pos: Vec<&String> = args
        .iter()
        .skip(1)
        .filter(|a| !a.starts_with("--"))
        .collect();
    let flag = |n: &str| args.windows(2).find(|w| w[0] == n).map(|w| w[1].clone());
    let root = PathBuf::from(pos.first().map(|s| s.as_str()).unwrap_or("."));
    if args.iter().any(|a| a == "--help") || !root.is_dir() {
        eprintln!("Usage: chump assess <repo-path> [--almanac <slug>]");
        return if root.is_dir() { 0 } else { 2 };
    }
    let slug = flag("--almanac");
    let v = assess(&root, slug.as_deref());
    print!("{}", render(&root, &v));
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    fn real(name: &str) -> String {
        std::fs::read_to_string(
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("docs")
                .join(name),
        )
        .unwrap()
    }

    #[test]
    fn weekly_format() {
        let t = "## Week 1 — A ✅ SHIPPED\n\n**Outcome.** x\n\n## Week 2 — B 🏗️ ACTIVE\n\n**Outcome.** y\n\n## Week 3 — C\n\n**Outcome.** z\n";
        let p = parse_plan(t);
        assert_eq!(p.format, Format::WeeklyOutcome);
        let s: Vec<_> = p.items.iter().map(|i| i.status).collect();
        assert_eq!(
            s,
            vec![Status::Done, Status::InProgress, Status::NotStarted]
        );
        assert!(matches!(
            compute_percent(&p),
            Percent::Value {
                done: 1,
                total: 3,
                ..
            }
        ));
    }

    #[test]
    fn ticket_table_format() {
        let t = "| ID | Title | Status |\n|---|---|---|\n| EX-1 | a | [x] done |\n| EX-2 | b | in progress |\n| EX-3 | c | open |\n";
        let p = parse_plan(t);
        assert_eq!(p.format, Format::TicketTable);
        assert_eq!(p.items.len(), 3);
        assert_eq!(p.items[0].status, Status::Done);
        assert_eq!(p.items[1].status, Status::InProgress);
        assert_eq!(p.items[2].status, Status::NotStarted);
    }

    #[test]
    fn phased_format_not_met_is_not_done() {
        let t = "### Phase 1\n**Done when:** x\n**Verdict: NOT MET.** r\n### Phase 2\n**Done when:** y\n**Verdict: MET.**\n### Phase 3\n**Done when:** z\n**Verdict: PARTIAL.**\n";
        let p = parse_plan(t);
        assert_eq!(p.format, Format::PhasedProse);
        let s: Vec<_> = p.items.iter().map(|i| i.status).collect();
        assert_eq!(
            s,
            vec![Status::NotStarted, Status::Done, Status::InProgress]
        );
    }

    #[test]
    fn refuses_percent_without_goal() {
        let p = parse_plan("# Notes\nrandom text\n");
        assert_eq!(p.format, Format::Unknown);
        assert!(matches!(compute_percent(&p), Percent::Refused(_)));
    }

    #[test]
    fn real_chump_docs_three_formats() {
        assert_eq!(
            parse_plan(&real("ROADMAP.md")).format,
            Format::WeeklyOutcome
        );
        let seq = parse_plan(&real("ROADMAP_OPUS_SEQUENCING.md"));
        assert_eq!(seq.format, Format::TicketTable);
        assert!(seq.items.iter().any(|i| i.status == Status::Done));
        let ph = parse_plan(&real("CHUMPOS_OPERATIONAL_PLAN.md"));
        assert_eq!(ph.format, Format::PhasedProse);
        assert!(ph.items.iter().any(|i| i.status == Status::NotStarted));
    }

    #[test]
    fn no_plan_and_pile() {
        let d = std::env::temp_dir().join(format!("assess-nop-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        assert!(matches!(assess(&d, None), Verdict::NoPlan));
        std::fs::remove_dir_all(&d).ok();
    }
}
