//! Find secrets and credential files in git repositories before they are pushed.
pub mod gitignore_audit;
pub mod patterns;
pub mod report;
pub mod scanner;

pub use crate::gitignore_audit::{harden_repo, HardenResult};
pub use crate::patterns::{classify_leak_filename, scan_line_for_secrets, Severity};
pub use crate::scanner::{
    scan_portfolio, scan_repo, Finding, PortfolioRepoSummary, PortfolioReport, RepoScanReport,
    SeverityCounts,
};
