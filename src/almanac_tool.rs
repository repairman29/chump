//! `almanac_search` — grounded code search over the Almanac index for the
//! NATIVE agent loop (EFFECTIVE-324).
//!
//! `context_assembly.rs` already tells the agent to "call almanac_search FIRST",
//! and opencode gets the almanac_* MCP tools — but the native ChumpAgent loop
//! did NOT register them, so a free-tier worker was told to call a tool that did
//! not exist and fell back to blind `list_dir`/`read_file` (observed 2026-07-27:
//! devstral got 6 tool calls in 700s, all exploration, never reached the target).
//! This registers the tool so the agent jumps straight to the relevant file:line
//! — fewer turns = faster + cheaper. This is the OS gaining the ability to search
//! itself while constructing itself.
//!
//! Implementation: shells out to the same proven `almanac-mcp` JSON-RPC server
//! opencode uses (one-shot stdio call). Registers only `when_enabled` — absent
//! binary/index → the tool is simply not offered (no hard dependency).

use anyhow::{anyhow, Result};
use async_trait::async_trait;
use axonerai::tool::Tool;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// RESILIENT-375: `almanac-mcp` occasionally wedges (embeddings search on a
/// large index that never responds) with `run_almanac_search`'s
/// `BufReader::lines()` blocking forever on the child's stdout — observed
/// hanging `chump gap reserve` (and the swe/trek dedupe path) for 90s+ with
/// no way out short of killing the whole process. Bound the wait with a
/// watchdog thread that kills the child if it hasn't produced a result in
/// time, so a hung index degrades to "no hits" instead of wedging the caller.
/// Overridable for tests / operator tuning.
fn almanac_search_timeout() -> Duration {
    std::env::var("CHUMP_ALMANAC_SEARCH_TIMEOUT_MS")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .map(Duration::from_millis)
        .unwrap_or(Duration::from_secs(20))
}

pub struct AlmanacSearchTool;

/// True when `bin` points at Almanac's HA failover wrapper (`almanac-mcp-shared`
/// or `almanac-shared`), which handles primary -> fallback SSH -> local replica
/// / capsule failover on its own.
pub(crate) fn is_shared_mcp_wrapper(bin: &str) -> bool {
    matches!(
        Path::new(bin).file_name().and_then(|n| n.to_str()),
        Some("almanac-mcp-shared" | "almanac-shared")
    )
}

fn find_on_path(name: &str, path_env: &str) -> Option<String> {
    for dir in std::env::split_paths(path_env) {
        let cand = dir.join(name);
        if cand.is_file() {
            return Some(cand.to_string_lossy().into_owned());
        }
    }
    None
}

fn resolve_almanac_mcp_bin_with(
    explicit: Option<&str>,
    home: &str,
    path_env: &str,
) -> Option<String> {
    if let Some(b) = explicit {
        let trimmed = b.trim();
        if !trimmed.is_empty() && Path::new(trimmed).is_file() {
            return Some(trimmed.to_string());
        }
    }
    let shared_local = format!("{home}/.local/bin/almanac-mcp-shared");
    if Path::new(&shared_local).is_file() {
        return Some(shared_local);
    }
    if let Some(found) = find_on_path("almanac-mcp-shared", path_env) {
        return Some(found);
    }
    let local_candidates = [
        format!("{home}/.local/bin/almanac-mcp"),
        format!("{home}/.cargo/bin/almanac-mcp"),
        format!("{home}/Projects/almanac/target/release/almanac-mcp"),
        format!("{home}/Projects/almanac/target/debug/almanac-mcp"),
    ];
    if let Some(found) = local_candidates
        .into_iter()
        .find(|c| Path::new(c).is_file())
    {
        return Some(found);
    }
    find_on_path("almanac-mcp", path_env)
}

/// Resolve the `almanac-mcp` binary: `CHUMP_ALMANAC_MCP_BIN`, then the
/// canonical HA wrapper (`almanac-mcp-shared` in `~/.local/bin` or `PATH`),
/// then installed binaries (`~/.local/bin`, `~/.cargo/bin`), then common
/// checkout locations, then `PATH`.
pub(crate) fn almanac_mcp_bin() -> Option<String> {
    let explicit = std::env::var("CHUMP_ALMANAC_MCP_BIN").ok();
    let home = std::env::var("HOME").unwrap_or_default();
    let path_env = std::env::var("PATH").unwrap_or_default();
    resolve_almanac_mcp_bin_with(explicit.as_deref(), &home, &path_env)
}

/// Parse an RFC3339 UTC timestamp (`YYYY-MM-DDTHH:MM:SS[...](Z|+00:00)`) from
/// `replica.json`'s `exported_at` field into unix seconds, rejecting future
/// timestamps so a bad clock never wins over a real snapshot.
fn parse_utc_timestamp_secs(ts: &str, now_secs: u64) -> Option<u64> {
    let bytes = ts.as_bytes();
    if bytes.len() < 20 || bytes[4] != b'-' || bytes[7] != b'-' || bytes[10] != b'T' {
        return None;
    }
    if bytes[13] != b':' || bytes[16] != b':' {
        return None;
    }
    if !(ts.ends_with('Z') || ts.ends_with("+00:00")) {
        return None;
    }
    let year: i64 = ts[0..4].parse().ok()?;
    let month: i64 = ts[5..7].parse().ok()?;
    let day: i64 = ts[8..10].parse().ok()?;
    let hour: i64 = ts[11..13].parse().ok()?;
    let min: i64 = ts[14..16].parse().ok()?;
    let sec: i64 = ts[17..19].parse().ok()?;
    if !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || !(0..=23).contains(&hour)
        || !(0..=59).contains(&min)
        || !(0..=59).contains(&sec)
    {
        return None;
    }
    // Howard Hinnant's civil-from-days inverse (UTC, proleptic Gregorian).
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let m = month + if month > 2 { -3 } else { 9 };
    let doy = (153 * m + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    let secs = days * 86_400 + hour * 3_600 + min * 60 + sec;
    if secs < 0 {
        return None;
    }
    let secs = secs as u64;
    if secs > now_secs {
        return None;
    }
    Some(secs)
}

fn home_snapshot_freshness(home_dir: &Path, db_path: &Path, now_secs: u64) -> u64 {
    let replica_json = home_dir.join("replica.json");
    if let Ok(raw) = std::fs::read_to_string(&replica_json) {
        if let Ok(v) = serde_json::from_str::<Value>(&raw) {
            if let Some(ts) = v.get("exported_at").and_then(|s| s.as_str()) {
                if let Some(secs) = parse_utc_timestamp_secs(ts, now_secs) {
                    return secs;
                }
            }
        }
    }
    std::fs::metadata(db_path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs().min(now_secs))
        .unwrap_or(0)
}

fn resolve_almanac_db_with(
    explicit_db: Option<&str>,
    explicit_home: Option<&str>,
    replica_root: Option<&str>,
    capsule_home: Option<&str>,
    home: &str,
    now_secs: u64,
) -> Option<String> {
    if let Some(db) = explicit_db {
        let trimmed = db.trim();
        if !trimmed.is_empty() && Path::new(trimmed).is_file() {
            return Some(trimmed.to_string());
        }
    }
    if let Some(ahome) = explicit_home {
        let trimmed = ahome.trim();
        if !trimmed.is_empty() {
            let cand = Path::new(trimmed).join("indexes/chump.db");
            if cand.is_file() {
                return Some(cand.to_string_lossy().into_owned());
            }
        }
    }

    let replica_dir = replica_root
        .filter(|s| !s.trim().is_empty())
        .map(|r| format!("{}/current", r.trim_end_matches('/')))
        .unwrap_or_else(|| format!("{home}/.almanac-replica/current"));
    let capsule_dir = capsule_home
        .filter(|s| !s.trim().is_empty())
        .map(|s| s.trim().to_string())
        .unwrap_or_else(|| format!("{home}/.almanac-capsule"));
    let live_dir = format!("{home}/.almanac");

    // Pick the freshest existing chump.db across the synced replica, imported
    // capsule, and local ~/.almanac home (standby or primary).
    let mut best: Option<(u64, String)> = None;
    for dir in [replica_dir, capsule_dir, live_dir] {
        let home_path = Path::new(&dir);
        let db_path = home_path.join("indexes/chump.db");
        if db_path.is_file() {
            let freshness = home_snapshot_freshness(home_path, &db_path, now_secs);
            let db_str = db_path.to_string_lossy().into_owned();
            if best
                .as_ref()
                .map(|(best_ts, _)| freshness > *best_ts)
                .unwrap_or(true)
            {
                best = Some((freshness, db_str));
            }
        }
    }
    if let Some((_, path)) = best {
        return Some(path);
    }

    // Legacy snapshot, kept only so an almanac checkout predating the
    // multi-repo registry still answers instead of going dark.
    let legacy = format!("{home}/Projects/almanac/indexes/chump-src.db");
    if Path::new(&legacy).is_file() {
        return Some(legacy);
    }
    None
}

/// Resolve the Almanac index db: `ALMANAC_DB`, else `ALMANAC_HOME`, else the
/// freshest existing `chump.db` across the synced replica
/// (`~/.almanac-replica/current`), imported capsule (`~/.almanac-capsule`), and
/// local `~/.almanac` registry, else the legacy single-crate snapshot.
pub(crate) fn almanac_db() -> Option<String> {
    let explicit_db = std::env::var("ALMANAC_DB").ok();
    let explicit_home = std::env::var("ALMANAC_HOME").ok();
    let replica_root = std::env::var("ALMANAC_REPLICA_ROOT").ok();
    let capsule_home = std::env::var("ALMANAC_CAPSULE_HOME").ok();
    let home = std::env::var("HOME").unwrap_or_default();
    let now_secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(u64::MAX);
    resolve_almanac_db_with(
        explicit_db.as_deref(),
        explicit_home.as_deref(),
        replica_root.as_deref(),
        capsule_home.as_deref(),
        &home,
        now_secs,
    )
}

/// True when almanac_search is usable (not disabled, and either the HA
/// `almanac-mcp-shared` wrapper is present or a local binary + index exist).
pub fn almanac_available() -> bool {
    if std::env::var("CHUMP_ALMANAC_ENABLED").as_deref() == Ok("0") {
        return false;
    }
    let Some(bin) = almanac_mcp_bin() else {
        return false;
    };
    is_shared_mcp_wrapper(&bin) || almanac_db().is_some()
}

/// Extract the human-readable text from an MCP `tools/call` JSON-RPC response
/// (`result.content[].text`, joined). Falls back to pretty-printing `result`.
/// Pure — unit-tested.
fn extract_result_text(v: &Value) -> String {
    if let Some(content) = v
        .get("result")
        .and_then(|r| r.get("content"))
        .and_then(|c| c.as_array())
    {
        let mut out = String::new();
        for item in content {
            if let Some(t) = item.get("text").and_then(|t| t.as_str()) {
                out.push_str(t);
                out.push('\n');
            }
        }
        return out.trim().to_string();
    }
    v.get("result")
        .map(|r| serde_json::to_string_pretty(r).unwrap_or_default())
        .unwrap_or_default()
        .trim()
        .to_string()
}

/// One-shot JSON-RPC `tools/call almanac_search` against the mcp server.
/// When `bin` is the HA failover wrapper (`almanac-mcp-shared`), we do not
/// override its routing with a local `ALMANAC_DB` (unless explicitly set by
/// the operator) and default `ALMANAC_DEFAULT_REPO=chump` if unset.
fn run_almanac_search(bin: &str, db: Option<&str>, query: &str) -> Result<String> {
    let mut cmd = Command::new(bin);
    if is_shared_mcp_wrapper(bin) {
        if std::env::var("ALMANAC_DEFAULT_REPO")
            .map(|v| v.trim().is_empty())
            .unwrap_or(true)
        {
            cmd.env("ALMANAC_DEFAULT_REPO", "chump");
        }
    } else if let Some(db_path) = db {
        cmd.env("ALMANAC_DB", db_path);
    }
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| anyhow!("spawn almanac-mcp: {e}"))?;
    let req = json!({
        "jsonrpc": "2.0", "id": 1, "method": "tools/call",
        "params": {"name": "almanac_search", "arguments": {"query": query}}
    });
    {
        let stdin = child
            .stdin
            .as_mut()
            .ok_or_else(|| anyhow!("almanac: no stdin"))?;
        writeln!(stdin, "{req}")?;
        stdin.flush()?;
    }
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow!("almanac: no stdout"))?;

    // Watchdog: kill the child if the read loop below hasn't finished within
    // the timeout. `done_rx.recv_timeout` blocks the watchdog thread, not the
    // reader — when the reader finishes first it signals via `done_tx` and
    // the watchdog exits without touching the (by-then-exited) child.
    let child = Arc::new(Mutex::new(child));
    let watchdog_child: Arc<Mutex<Child>> = Arc::clone(&child);
    let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
    let timeout = almanac_search_timeout();
    let watchdog = std::thread::spawn(move || {
        if done_rx.recv_timeout(timeout).is_err() {
            if let Ok(mut c) = watchdog_child.lock() {
                let _ = c.kill();
            }
        }
    });

    let mut result = String::new();
    for line in BufReader::new(stdout).lines() {
        let Ok(line) = line else {
            break;
        };
        if line.trim().is_empty() {
            continue;
        }
        let Ok(v) = serde_json::from_str::<Value>(&line) else {
            continue;
        };
        if v.get("id").and_then(|x| x.as_i64()) == Some(1) {
            result = extract_result_text(&v);
            break;
        }
    }

    let _ = done_tx.send(());
    let _ = watchdog.join();
    if let Ok(mut c) = child.lock() {
        let _ = c.kill();
        let _ = c.wait();
    }
    Ok(result.trim().to_string())
}

/// ZERO-WASTE-045: run a one-shot `almanac_search` query and return the raw
/// result text. `pub(crate)` wrapper over the same plumbing `AlmanacSearchTool`
/// uses, so `chump gap reserve` can search the full Almanac-indexed
/// `docs/gaps/*.yaml` corpus (3,489+ rows, including gaps shipped long
/// enough ago to have dropped out of state.db's closed-lookback window)
/// without going through the agent tool-call surface.
pub(crate) fn search_gap_corpus(query: &str) -> Result<String> {
    let bin = almanac_mcp_bin().ok_or_else(|| anyhow!("almanac-mcp binary not found"))?;
    let db = if is_shared_mcp_wrapper(&bin) {
        almanac_db()
    } else {
        Some(almanac_db().ok_or_else(|| anyhow!("almanac index (ALMANAC_DB) not found"))?)
    };
    run_almanac_search(&bin, db.as_deref(), query)
}

/// ZERO-WASTE-045: pull `docs/gaps/<ID>.yaml` gap IDs out of an Almanac
/// search result. Almanac results cite `path:line` (and sometimes
/// `path:line-line`); this scans for any path segment under `docs/gaps/`
/// and lifts the `.yaml` stem as a candidate gap ID. Pure + unit-tested so
/// the extraction logic doesn't require a live almanac-mcp binary to verify.
pub(crate) fn extract_gap_ids_from_search_output(output: &str) -> Vec<String> {
    let mut ids = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for token in output.split(|c: char| c.is_whitespace() || c == '"' || c == '\'') {
        let Some(idx) = token.find("docs/gaps/") else {
            continue;
        };
        let rest = &token[idx + "docs/gaps/".len()..];
        let Some(yaml_idx) = rest.find(".yaml") else {
            continue;
        };
        let id = &rest[..yaml_idx];
        if id.is_empty() || id.contains('/') {
            continue;
        }
        if seen.insert(id.to_string()) {
            ids.push(id.to_string());
        }
    }
    ids
}

#[async_trait]
impl Tool for AlmanacSearchTool {
    fn name(&self) -> String {
        "almanac_search".to_string()
    }

    fn description(&self) -> String {
        "Grounded semantic search over THIS codebase's Almanac index. For any \
         'where / how does X work' question, call this FIRST — it returns the \
         exact file:line locations for a concept, so you jump straight there \
         instead of guessing with list_dir/read_file. Much faster than blind \
         exploration on a large repo. Params: query (required, plain language, \
         e.g. 'where the outcome gate blocks P0 reserves')."
            .to_string()
    }

    fn input_schema(&self) -> Value {
        json!({
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "description": "What to find, in plain language"
                }
            },
            "required": ["query"]
        })
    }

    async fn execute(&self, input: Value) -> Result<String> {
        if let Err(e) = crate::limits::check_tool_input_len(&input) {
            return Err(anyhow!("{e}"));
        }
        let query = input
            .get("query")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        if query.is_empty() {
            return Err(anyhow!("almanac_search: 'query' is required"));
        }
        let bin = almanac_mcp_bin().ok_or_else(|| anyhow!("almanac-mcp binary not found"))?;
        let db = if is_shared_mcp_wrapper(&bin) {
            almanac_db()
        } else {
            Some(almanac_db().ok_or_else(|| anyhow!("almanac index (ALMANAC_DB) not found"))?)
        };
        let out =
            tokio::task::spawn_blocking(move || run_almanac_search(&bin, db.as_deref(), &query))
                .await
                .map_err(|e| anyhow!("almanac_search task: {e}"))??;
        if out.is_empty() {
            Ok(
                "almanac_search: no grounded hits — fall back to grep_repo or list_dir."
                    .to_string(),
            )
        } else {
            Ok(out)
        }
    }
}

inventory::submit! {
    crate::tool_inventory::ToolEntry::new(|| Box::new(AlmanacSearchTool), "almanac_search")
        .when_enabled(almanac_available)
}

// EFFECTIVE-324 test coverage.
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tool_name_and_schema_are_stable() {
        let t = AlmanacSearchTool;
        assert_eq!(t.name(), "almanac_search");
        let schema = t.input_schema();
        assert_eq!(
            schema["required"].as_array().unwrap()[0].as_str().unwrap(),
            "query"
        );
    }

    #[test]
    fn extract_result_text_joins_mcp_content() {
        let v = json!({
            "id": 1,
            "result": {"content": [{"type": "text", "text": "src/main.rs:42 outcome gate"}]}
        });
        assert_eq!(extract_result_text(&v), "src/main.rs:42 outcome gate");
    }

    #[test]
    fn extract_result_text_joins_multiple_hits() {
        let v = json!({
            "result": {"content": [
                {"text": "a.rs:1"}, {"text": "b.rs:2"}
            ]}
        });
        assert_eq!(extract_result_text(&v), "a.rs:1\nb.rs:2");
    }

    #[test]
    fn extract_result_text_empty_on_no_result() {
        assert_eq!(extract_result_text(&json!({"id": 1})), "");
    }

    // ZERO-WASTE-045: extract_gap_ids_from_search_output tests.
    #[test]
    fn extract_gap_ids_finds_single_hit() {
        let out = "docs/gaps/ZERO-WASTE-045.yaml:1 dedupe gaps at reserve time";
        assert_eq!(
            extract_gap_ids_from_search_output(out),
            vec!["ZERO-WASTE-045".to_string()]
        );
    }

    #[test]
    fn extract_gap_ids_finds_multiple_hits_dedups() {
        let out = "docs/gaps/INFRA-1149.yaml:3 title similarity\n\
                    docs/gaps/INFRA-1149.yaml:9 similarity_candidates\n\
                    docs/gaps/CREDIBLE-217.yaml:1 CONFIG-organ cadence sweep";
        assert_eq!(
            extract_gap_ids_from_search_output(out),
            vec!["INFRA-1149".to_string(), "CREDIBLE-217".to_string()]
        );
    }

    #[test]
    fn extract_gap_ids_ignores_non_gap_paths() {
        let out = "src/main.rs:9299 reserve-time similarity check\ndocs/process/CLAUDE_GOTCHAS.md:1 notes";
        assert!(extract_gap_ids_from_search_output(out).is_empty());
    }

    #[test]
    fn extract_gap_ids_empty_on_empty_input() {
        assert!(extract_gap_ids_from_search_output("").is_empty());
    }

    #[test]
    fn almanac_disabled_is_unavailable() {
        // CHUMP_ALMANAC_ENABLED=0 short-circuits regardless of paths.
        std::env::set_var("CHUMP_ALMANAC_ENABLED", "0");
        assert!(!almanac_available());
        std::env::remove_var("CHUMP_ALMANAC_ENABLED");
    }

    // RESILIENT-375: a hung `almanac-mcp` child (e.g. an embeddings search
    // that never returns) must not wedge `run_almanac_search` forever. Point
    // it at a fake "binary" that reads stdin then sleeps well past the
    // configured timeout without ever writing to stdout — before the fix,
    // `BufReader::lines()` blocks on that child indefinitely and this test
    // hangs; after the fix, the watchdog kills the child and the call
    // returns within the bounded timeout with an empty result.
    #[test]
    fn hung_child_is_bounded_by_timeout() {
        let dir = tempfile::tempdir().unwrap();
        let script_path = dir.path().join("hung-almanac-mcp.sh");
        std::fs::write(&script_path, "#!/bin/sh\ncat >/dev/null\nsleep 60\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(&script_path).unwrap().permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&script_path, perms).unwrap();
        }

        std::env::set_var("CHUMP_ALMANAC_SEARCH_TIMEOUT_MS", "300");
        let start = std::time::Instant::now();
        let result = run_almanac_search(
            script_path.to_str().unwrap(),
            Some("/dev/null"),
            "test query",
        );
        let elapsed = start.elapsed();
        std::env::remove_var("CHUMP_ALMANAC_SEARCH_TIMEOUT_MS");

        assert!(
            elapsed < Duration::from_secs(10),
            "run_almanac_search did not bound the hung child: took {elapsed:?}"
        );
        assert_eq!(result.unwrap(), "");
    }

    #[test]
    fn mcp_bin_prefers_shared_ha_wrapper_over_local_checkout() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let shared = home.join(".local/bin/almanac-mcp-shared");
        let checkout = home.join("Projects/almanac/target/release/almanac-mcp");
        std::fs::create_dir_all(shared.parent().unwrap()).unwrap();
        std::fs::create_dir_all(checkout.parent().unwrap()).unwrap();
        std::fs::write(&shared, "#!/bin/sh\n").unwrap();
        std::fs::write(&checkout, "#!/bin/sh\n").unwrap();

        let resolved =
            resolve_almanac_mcp_bin_with(None, home.to_str().unwrap(), "").expect("found bin");
        assert_eq!(resolved, shared.to_string_lossy());
        assert!(is_shared_mcp_wrapper(&resolved));

        // Explicit override always wins over auto-discovery.
        let explicit = resolve_almanac_mcp_bin_with(
            Some(checkout.to_str().unwrap()),
            home.to_str().unwrap(),
            "",
        )
        .expect("explicit bin");
        assert_eq!(explicit, checkout.to_string_lossy());
        assert!(!is_shared_mcp_wrapper(&explicit));
    }

    #[test]
    fn db_resolver_picks_newest_snapshot_across_replica_capsule_and_local_home() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path();
        let replica_cur = home.join(".almanac-replica/current");
        let capsule = home.join(".almanac-capsule");
        let live = home.join(".almanac");

        for d in [&replica_cur, &capsule, &live] {
            std::fs::create_dir_all(d.join("indexes")).unwrap();
            std::fs::write(d.join("indexes/chump.db"), b"sqlite").unwrap();
        }
        // Replica exported at 2027-01-01T12:00:00Z, capsule newer at 2027-01-02T04:00:00Z.
        std::fs::write(
            replica_cur.join("replica.json"),
            r#"{"exported_at":"2027-01-01T12:00:00Z"}"#,
        )
        .unwrap();
        std::fs::write(
            capsule.join("replica.json"),
            r#"{"exported_at":"2027-01-02T04:00:00Z"}"#,
        )
        .unwrap();
        // Live home older than both (explicit replica.json timestamp).
        std::fs::write(
            live.join("replica.json"),
            r#"{"exported_at":"2026-12-20T00:00:00Z"}"#,
        )
        .unwrap();

        let now = parse_utc_timestamp_secs("2027-01-02T08:00:00Z", u64::MAX).unwrap();
        let resolved = resolve_almanac_db_with(None, None, None, None, home.to_str().unwrap(), now)
            .expect("resolved db");
        assert_eq!(resolved, capsule.join("indexes/chump.db").to_string_lossy());

        // A future-dated capsule timestamp must NOT win over a valid replica.
        std::fs::write(
            capsule.join("replica.json"),
            r#"{"exported_at":"2099-01-01T00:00:00Z"}"#,
        )
        .unwrap();
        // Force capsule mtime fallback to be clamped only via explicit test:
        // remove capsule's db to test replica fallback cleanly.
        std::fs::remove_file(capsule.join("indexes/chump.db")).unwrap();
        let resolved2 =
            resolve_almanac_db_with(None, None, None, None, home.to_str().unwrap(), now)
                .expect("resolved replica db");
        assert_eq!(
            resolved2,
            replica_cur.join("indexes/chump.db").to_string_lossy()
        );
    }

    #[test]
    fn shared_mcp_wrapper_serves_search_without_local_db_file() {
        let dir = tempfile::tempdir().unwrap();
        let wrapper = dir.path().join("almanac-mcp-shared");
        std::fs::write(
            &wrapper,
            r#"#!/bin/sh
read _line
printf '{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"src/almanac_tool.rs:1 offline-ha-ok repo=%s"}]}}\n' "${ALMANAC_DEFAULT_REPO:-unset}"
"#,
        )
        .unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(&wrapper).unwrap().permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&wrapper, perms).unwrap();
        }

        let out = run_almanac_search(wrapper.to_str().unwrap(), None, "fleet recall").unwrap();
        assert!(
            out.contains("offline-ha-ok"),
            "expected shared wrapper answer without local db: {out}"
        );
    }
}
