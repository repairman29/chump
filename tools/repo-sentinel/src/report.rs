//! Text, Markdown and JSON output.
use crate::gitignore_audit::HardenResult;
use crate::scanner::{PortfolioRepoSummary, PortfolioReport, RepoScanReport};
use serde::Serialize;

pub fn render_json<T: Serialize>(report: &T) -> String {
    serde_json::to_string_pretty(report).expect("reports contain only strings and numbers")
}

/// File names come from the repository being scanned: do not let them drive the terminal.
fn safe(s: &str) -> String {
    s.chars()
        .flat_map(|c| {
            if c.is_control() {
                c.escape_default().collect::<Vec<_>>()
            } else {
                vec![c]
            }
        })
        .collect()
}

fn lines(report: &RepoScanReport) -> impl Iterator<Item = (&'static str, String)> + '_ {
    report.findings.iter().map(|f| {
        let at = f.line.map(|n| format!(":{n}")).unwrap_or_default();
        let token = f.redacted_match.as_ref();
        let token = token.map(|t| format!(" ({t})")).unwrap_or_default();
        let text = format!("{}{at}  {}{token}  [{}]", f.file, f.summary, f.rule_id);
        (f.severity.label(), safe(&text))
    })
}

fn totals(r: &RepoScanReport) -> String {
    format!(
        "{}: {} files scanned, {} binary not searched, {} findings. {}",
        safe(&r.repo_name),
        r.files_scanned,
        r.binary_files,
        r.counts.total(),
        if r.passed_gate { "PASS" } else { "FAIL" }
    )
}

pub fn render_scan_summary(report: &RepoScanReport) -> String {
    let mut out: String = lines(report)
        .map(|(sev, text)| format!("{sev:<8}  {text}\n"))
        .collect();
    out.push_str(&totals(report));
    out
}

pub fn render_scan_markdown(report: &RepoScanReport) -> String {
    let mut out = format!("# repo-sentinel: {}\n\n", safe(&report.repo_name));
    for (sev, text) in lines(report) {
        out.push_str(&format!("- **{sev}** `{}`\n", text.replace('`', "'")));
    }
    out.push_str(&format!("\n{}\n", totals(report)));
    out
}

fn status(r: &PortfolioRepoSummary) -> String {
    match &r.error {
        Some(e) => format!("ERROR {}", safe(e)),
        None if r.passed_gate => "PASS".to_string(),
        None => format!(
            "FAIL {} critical, {} high",
            r.counts.critical, r.counts.high
        ),
    }
}

fn portfolio_totals(r: &PortfolioReport) -> String {
    let mut out = format!(
        "{} repositories scanned: {} clean, {} at risk, {} findings.",
        r.repos_scanned,
        r.clean_repos,
        r.at_risk_repos,
        r.totals.total()
    );
    if r.repos_not_scanned > 0 {
        out.push_str(&format!(
            " {} NOT scanned (raise --max-repos).",
            r.repos_not_scanned
        ));
    }
    out
}

pub fn render_portfolio_summary(report: &PortfolioReport) -> String {
    let mut out = String::new();
    for r in &report.repos {
        out.push_str(&format!("{}  {}\n", safe(&r.repo_name), status(r)));
    }
    out + &portfolio_totals(report)
}

pub fn render_portfolio_markdown(report: &PortfolioReport) -> String {
    let mut out = String::from("# repo-sentinel portfolio\n\n| Repository | Result |\n|---|---|\n");
    for r in &report.repos {
        let row = format!("| {} | {} |\n", safe(&r.repo_name), status(r));
        out.push_str(&row);
    }
    out + &format!("\n{}\n", portfolio_totals(report))
}

pub fn render_harden_summary(r: &HardenResult) -> String {
    let patterns = r.missing_patterns.join(", ");
    let mut out = match (r.missing_patterns.is_empty(), r.applied) {
        (true, _) => ".gitignore already covers the recommended patterns.".to_string(),
        (_, true) => format!("Added to .gitignore: {patterns}"),
        _ => format!("Missing from .gitignore: {patterns}\nNothing changed. Use --apply to add."),
    };
    if r.hook_installed {
        out.push_str("\nInstalled the pre-commit hook.");
    }
    out
}
