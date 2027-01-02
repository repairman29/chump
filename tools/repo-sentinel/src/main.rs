use repo_sentinel::{harden_repo, report, scan_portfolio, scan_repo, Severity};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const HELP: &str = "\
Find secrets and credential files in git repositories before they are pushed.

Usage:
  repo-sentinel scan [PATH] [--staged] [--fail-on LEVEL] [--json | --markdown]
  repo-sentinel portfolio DIR [--max-repos N] [--fail-on LEVEL] [--json | --markdown]
  repo-sentinel harden [PATH] [--apply [--install-hook]] [--json]

  scan        Check tracked and untracked files, or with --staged only what a commit would add
  portfolio   Scan every git repository directly inside DIR
  harden      Report .gitignore gaps. Changes files only with --apply

LEVEL is low, medium, high (default) or critical.
Exit codes: 0 passed, 1 findings at or above LEVEL, 2 could not run the check.";

#[derive(Default)]
struct Args {
    path: Option<PathBuf>,
    flags: Vec<String>,
    fail_on: Option<Severity>,
    max_repos: Option<usize>,
}

impl Args {
    fn parse(raw: &[String], allowed: &[&str]) -> Result<Self, String> {
        let mut a = Args::default();
        let mut it = raw.iter();
        while let Some(arg) = it.next() {
            if !arg.starts_with('-') {
                if a.path.replace(arg.into()).is_some() {
                    return Err(format!("Unexpected argument: {arg}"));
                }
                continue;
            }
            if !allowed.contains(&arg.as_str()) {
                return Err(format!("Unknown option: {arg}"));
            }
            let mut value = || it.next().ok_or(format!("Missing value for {arg}"));
            match arg.as_str() {
                "--path" => a.path = Some(value()?.into()),
                "--fail-on" => {
                    let v = value()?;
                    a.fail_on = Some(Severity::parse(v).ok_or(format!("Invalid level: {v}"))?);
                }
                "--max-repos" => {
                    let v = value()?;
                    a.max_repos = Some(v.parse().map_err(|_| format!("Invalid number: {v}"))?);
                }
                _ => a.flags.push(arg.clone()),
            }
        }
        if a.has("--json") && a.has("--markdown") {
            return Err("Choose one of --json and --markdown".to_string());
        }
        Ok(a)
    }

    fn has(&self, flag: &str) -> bool {
        self.flags.iter().any(|f| f == flag)
    }

    fn path(&self) -> &Path {
        self.path.as_deref().unwrap_or(Path::new("."))
    }
}

/// Returns the text to print and whether the gate passed.
fn run(args: &[String]) -> Result<(String, bool), String> {
    let (cmd, rest) = args.split_first().ok_or(HELP)?;
    if rest.iter().any(|a| a == "--help" || a == "-h") {
        return Ok((HELP.to_string(), true));
    }
    match cmd.as_str() {
        "help" | "--help" | "-h" => Ok((HELP.to_string(), true)),
        "version" | "--version" | "-V" => {
            Ok((format!("repo-sentinel {}", env!("CARGO_PKG_VERSION")), true))
        }
        "scan" => {
            let allowed = ["--path", "--staged", "--fail-on", "--json", "--markdown"];
            let a = Args::parse(rest, &allowed)?;
            let fail_on = a.fail_on.unwrap_or(Severity::High);
            let r = scan_repo(a.path(), a.has("--staged"), fail_on)?;
            let text = if a.has("--json") {
                report::render_json(&r)
            } else if a.has("--markdown") {
                report::render_scan_markdown(&r)
            } else {
                report::render_scan_summary(&r)
            };
            Ok((text, r.passed_gate))
        }
        "portfolio" => {
            let a = Args::parse(rest, &["--max-repos", "--fail-on", "--json", "--markdown"])?;
            let dir = a.path.as_deref().ok_or("portfolio needs a directory")?;
            let fail_on = a.fail_on.unwrap_or(Severity::High);
            let r = scan_portfolio(dir, a.max_repos.unwrap_or(usize::MAX), fail_on)?;
            let text = if a.has("--json") {
                report::render_json(&r)
            } else if a.has("--markdown") {
                report::render_portfolio_markdown(&r)
            } else {
                report::render_portfolio_summary(&r)
            };
            Ok((text, r.at_risk_repos == 0))
        }
        "harden" => {
            let allowed = ["--path", "--dry-run", "--apply", "--install-hook", "--json"];
            let a = Args::parse(rest, &allowed)?;
            let apply = a.has("--apply");
            if apply && a.has("--dry-run") {
                return Err("Choose one of --dry-run and --apply".to_string());
            }
            if a.has("--install-hook") && !apply {
                return Err("--install-hook needs --apply".to_string());
            }
            let r = harden_repo(a.path(), apply, a.has("--install-hook"))?;
            let text = if a.has("--json") {
                report::render_json(&r)
            } else {
                report::render_harden_summary(&r)
            };
            Ok((text, true))
        }
        other => Err(format!("Unknown command: {other}\n\n{HELP}")),
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args_os()
        .skip(1)
        .map(|a| a.to_string_lossy().into_owned())
        .collect();
    match run(&args) {
        Ok((text, passed)) => {
            println!("{text}");
            ExitCode::from(u8::from(!passed))
        }
        Err(e) => {
            eprintln!("{e}");
            ExitCode::from(2)
        }
    }
}
