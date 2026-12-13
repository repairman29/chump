//! INFRA-2018: `chump ack-rca DATE-STAMP [--note STR]` — record that this
//! session has read a mandatory session-start doc (e.g. the 2026-05-24
//! collision RCA). Writes `.chump-locks/acks/<SESSION_ID>_<DATE>.json`.
//! The SessionStart hook (`scripts/coord/ambient-context-inject.sh`) reads the
//! same directory and stops nagging once the ack exists.

use std::path::PathBuf;

fn locks_dir() -> PathBuf {
    if let Ok(d) = std::env::var("CHUMP_LOCKS_DIR") {
        return PathBuf::from(d);
    }
    if let Ok(r) = std::env::var("CHUMP_REPO_ROOT") {
        return PathBuf::from(r).join(".chump-locks");
    }
    let mut dir = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    loop {
        if dir.join(".chump-locks").is_dir() {
            return dir.join(".chump-locks");
        }
        if !dir.pop() {
            break;
        }
    }
    PathBuf::from(".chump-locks")
}

fn session_id(locks: &std::path::Path) -> String {
    for k in ["CHUMP_SESSION_ID", "CLAUDE_SESSION_ID"] {
        if let Ok(v) = std::env::var(k) {
            if !v.trim().is_empty() {
                return v.trim().to_string();
            }
        }
    }
    if let Ok(v) = std::fs::read_to_string(locks.join(".wt-session-id")) {
        if !v.trim().is_empty() {
            return v.trim().to_string();
        }
    }
    "unknown-session".to_string()
}

fn valid_date(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 10
        && b.iter().enumerate().all(|(i, c)| {
            if i == 4 || i == 7 {
                *c == b'-'
            } else {
                c.is_ascii_digit()
            }
        })
}

/// Sanitize a session id for use in a filename.
fn safe(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '.' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

pub fn run(args: &[String]) -> i32 {
    let mut date: Option<String> = None;
    let mut note = String::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--note" => {
                i += 1;
                note = args.get(i).cloned().unwrap_or_default();
            }
            a if date.is_none() && !a.starts_with("--") => date = Some(a.to_string()),
            other => {
                eprintln!("chump ack-rca: unexpected argument '{other}'");
                return 2;
            }
        }
        i += 1;
    }
    let Some(date) = date.filter(|d| valid_date(d)) else {
        eprintln!("usage: chump ack-rca YYYY-MM-DD [--note STR]");
        return 2;
    };
    let locks = locks_dir();
    let sid = session_id(&locks);
    let dir = locks.join("acks");
    if let Err(e) = std::fs::create_dir_all(&dir) {
        eprintln!("chump ack-rca: cannot create {}: {e}", dir.display());
        return 1;
    }
    let mut aliases = Vec::new();
    for k in ["CHUMP_ROLE", "CHUMP_ROLE_ALIASES"] {
        if let Ok(v) = std::env::var(k) {
            aliases.extend(
                v.split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty()),
            );
        }
    }
    let rec = serde_json::json!({
        "ts": chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
        "session_id": sid,
        "date": date,
        "role_aliases": aliases,
        "note": note,
    });
    let path = dir.join(format!("{}_{}.json", safe(&sid), date));
    match std::fs::write(
        &path,
        serde_json::to_string_pretty(&rec).unwrap_or_default(),
    ) {
        Ok(()) => {
            println!("acked {date} for session {sid} -> {}", path.display());
            0
        }
        Err(e) => {
            eprintln!("chump ack-rca: write {} failed: {e}", path.display());
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn date_validation() {
        assert!(valid_date("2026-05-24"));
        assert!(!valid_date("2026-5-24"));
        assert!(!valid_date("abcd-ef-gh"));
    }
    #[test]
    fn safe_names() {
        assert_eq!(safe("a/b c"), "a_b_c");
    }
}
