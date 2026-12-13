//! INFRA-1819: `chump ast-shape <repo-path>` — operator-facing wrapper around
//! `chump_ast_crawler::crawl_repo` for ad-hoc repo introspection.
//!
//! Exit codes: 0 success, 2 path missing / bad usage, 3 crawl failure.

use crate::commands::registry::{CommandEntry, CommandOutcome};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

inventory::submit! { CommandEntry::new("ast-shape", run_cli) }

const USAGE: &str = "usage: chump ast-shape <repo-path> [--json] [--include-vendor]

Per-language symbol + file rollup of a repo via the tree-sitter crawler.
  --json             emit the full crawl JSON instead of the table
  --include-vendor   also crawl target/ node_modules/ vendor/ dist/ build/ (never .git)
Exit: 0 ok, 2 path missing, 3 crawl failure.";

/// Walk `root` without the vendor-dir filter (still skips `.git`).
fn walk_all(dir: &Path, out: &mut Vec<PathBuf>) -> std::io::Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let path = entry.path();
        let ft = entry.file_type()?;
        if ft.is_dir() {
            if entry.file_name() != ".git" {
                walk_all(&path, out)?;
            }
        } else if ft.is_file()
            && entry
                .metadata()
                .map(|m| m.len() <= 1024 * 1024)
                .unwrap_or(true)
        {
            out.push(path);
        }
    }
    Ok(())
}

pub fn run_cli(args: &[String]) -> CommandOutcome {
    let rest: Vec<&str> = args.iter().skip(2).map(String::as_str).collect();
    if rest.iter().any(|a| matches!(*a, "--help" | "-h" | "help")) {
        println!("{USAGE}");
        return Ok(());
    }
    let json = rest.contains(&"--json");
    let vendor = rest.contains(&"--include-vendor");
    let Some(path) = rest.iter().find(|a| !a.starts_with("--")) else {
        eprintln!("{USAGE}");
        std::process::exit(2);
    };
    let root = PathBuf::from(path);
    if !root.is_dir() {
        eprintln!("chump ast-shape: not a directory: {}", root.display());
        std::process::exit(2);
    }
    let shape = if vendor {
        let mut paths = Vec::new();
        walk_all(&root, &mut paths)
            .map_err(anyhow::Error::from)
            .and_then(|_| chump_ast_crawler::crawl_paths(&root, &paths))
    } else {
        chump_ast_crawler::crawl_repo(&root)
    };
    let shape = match shape {
        Ok(s) => s,
        Err(e) => {
            eprintln!("chump ast-shape: crawl failed: {e:#}");
            std::process::exit(3);
        }
    };
    if json {
        match serde_json::to_string(&shape) {
            Ok(s) => println!("{s}"),
            Err(e) => {
                eprintln!("chump ast-shape: serde error: {e:#}");
                std::process::exit(3);
            }
        }
        return Ok(());
    }
    // language -> (files, symbols, kind -> count)
    let mut rows: BTreeMap<&str, (usize, usize, BTreeMap<&str, usize>)> = BTreeMap::new();
    for f in shape.files.iter().filter(|f| f.supported) {
        let row = rows.entry(f.language.as_str()).or_default();
        row.0 += 1;
        row.1 += f.top_level_symbols.len();
        for s in &f.top_level_symbols {
            *row.2.entry(s.kind.as_str()).or_default() += 1;
        }
    }
    println!(
        "{:<12} {:>6} {:>8}  top kinds",
        "language", "files", "symbols"
    );
    for (lang, (files, syms, kinds)) in &rows {
        let mut k: Vec<_> = kinds.iter().collect();
        k.sort_by(|a, b| b.1.cmp(a.1).then(a.0.cmp(b.0)));
        let top: Vec<String> = k.iter().take(3).map(|(n, c)| format!("{n}({c})")).collect();
        println!("{lang:<12} {files:>6} {syms:>8}  {}", top.join(", "));
    }
    println!(
        "total: {} files, {} symbols, {} skipped (unsupported)",
        shape.total_files, shape.total_symbols, shape.skipped_files
    );
    Ok(())
}
