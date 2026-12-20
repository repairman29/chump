//! Bat-phone mission intake (EFFECTIVE-513).
//!
//! `POST /api/mission` — an authenticated external task/mission intake. The
//! operator (or any authorized caller) posts a mission; the server turns it
//! into a *decomposed* gap — born with acceptance criteria + slices via the
//! free-tier `chump gap decompose` path — and hands the fleet a new job
//! WITHOUT halting anything. This is the second dispatch source alongside
//! `next_best_action`: the normal worker/orchestrator queue picks up the
//! reserved slices on its own cadence.
//!
//! ## Flow
//!
//! 1. `chump gap reserve` — mints a fresh gap id (fast).
//! 2. `chump gap set` — attaches description + seed AC (fast).
//! 3. `chump gap decompose --apply` — spawned DETACHED. The decomposer runs
//!    an LLM (free-tier local/openrouter) for ~1–2 min, so it must never block
//!    the HTTP response or the async runtime. The child is intentionally not
//!    awaited; on Unix, dropping the handle does not kill it, so it runs to
//!    completion and files the slices, which the fleet then drains normally.
//!
//! ## Security
//!
//! An open mission-injection endpoint is dangerous, so the route is
//! **fail-closed**: it requires a bearer token from `CHUMP_BATPHONE_TOKEN`. If
//! that env var is unset/empty the route refuses every request. The token
//! comparison is constant-time.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde::{Deserialize, Serialize};

/// Env var holding the shared bearer token. Fail-closed when unset/empty.
pub const BATPHONE_TOKEN_ENV: &str = "CHUMP_BATPHONE_TOKEN";
/// Optional override for the chump binary path.
pub const CHUMP_BIN_ENV: &str = "CHUMP_BIN";

/// Default gap domain for operator missions when the body omits `domain`.
const DEFAULT_DOMAIN: &str = "MISSION";
/// Default priority when the body omits `priority`.
const DEFAULT_PRIORITY: &str = "P1";
/// Default effort. `l` guarantees `chump gap decompose` actually slices
/// (effort=s is a decomposer no-op), so the gap is born sliced.
const DEFAULT_EFFORT: &str = "l";

/// Launch-log path, relative to `repo_root` (EFFECTIVE-1519).
const LAUNCH_LOG_RELATIVE_PATH: &str = "logs/launch.log";
/// Retention window for `logs/launch.log` entries (EFFECTIVE-1519).
const LAUNCH_LOG_RETENTION_DAYS: i64 = 90;

/// One structured launch-stage log entry, JSON-serialized one-per-line to
/// `logs/launch.log` (EFFECTIVE-1519).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LaunchLogEntry {
    pub platform: String,
    pub timestamp: String,
    pub user_id: String,
    pub stage: String,
}

/// Inbound mission payload for `POST /api/mission`.
#[derive(Debug, Deserialize)]
pub struct MissionRequest {
    /// Short human-readable title (required).
    pub title: String,
    /// The mission intent / what to do. Alias of `description`.
    #[serde(default)]
    pub intent: Option<String>,
    /// Longer description (used if `intent` is absent).
    #[serde(default)]
    pub description: Option<String>,
    /// Priority `P0`..`P3` (default `P1`).
    #[serde(default)]
    pub priority: Option<String>,
    /// The desired outcome; seeds acceptance criteria when `acceptance_criteria`
    /// is not supplied.
    #[serde(default)]
    pub outcome: Option<String>,
    /// Gap domain / id prefix (default `MISSION`).
    #[serde(default)]
    pub domain: Option<String>,
    /// Effort `s|m|l|xl` (default `l`).
    #[serde(default)]
    pub effort: Option<String>,
    /// Explicit `a|b|c` acceptance criteria; overrides `outcome`.
    #[serde(default)]
    pub acceptance_criteria: Option<String>,
    /// Launch platform this mission targets (default `"chump"`). Recorded in
    /// `logs/launch.log` (EFFECTIVE-1519).
    #[serde(default)]
    pub platform: Option<String>,
    /// Caller's user id, for the launch-log audit trail (EFFECTIVE-1519).
    #[serde(default)]
    pub user_id: Option<String>,
    /// Optional evidence text for CREDIBLE-107 P0/P1 intake.
    #[serde(default)]
    pub evidence: Option<String>,
    /// Override open-PR duplicate refusal when explicitly requested.
    #[serde(default)]
    pub force: Option<bool>,
}

/// Result of a successful intake, serialized back to the caller.
#[derive(Debug, Serialize)]
pub struct MissionOutcome {
    pub gap_id: String,
    pub domain: String,
    pub priority: String,
    pub status: String,
    pub decompose: String,
    pub detail: String,
}

/// Read the configured token. `None` when unset or empty (fail-closed).
pub fn configured_token() -> Option<String> {
    match std::env::var(BATPHONE_TOKEN_ENV) {
        Ok(t) if !t.trim().is_empty() => Some(t),
        _ => None,
    }
}

/// Constant-time string comparison to avoid leaking the token via timing.
/// Length is not treated as secret.
pub fn constant_time_eq(a: &str, b: &str) -> bool {
    let a = a.as_bytes();
    let b = b.as_bytes();
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Resolve the chump binary: `CHUMP_BIN` env wins unconditionally; otherwise
/// pick the newest existing candidate among `repo_root/target/release/chump`,
/// a sibling `chump` next to this server executable, and the first `chump` on
/// `PATH`, falling back to bare `chump` when none exist on disk.
///
/// INFRA-9811: comparing mtime prevents a stale `repo_root/target/release/chump`
/// (from before `ZERO-WASTE-134` / `INFRA-2170`) from shadowing a freshly
/// refreshed `chump` installed by `node-refresh-chump.sh` on `PATH` or next to
/// `chump-fleet-server`.
///
/// `pub(crate)` (INFRA-3689): reused by `gap_write` so `POST /api/gap` shells
/// out the same way `POST /api/mission` does, rather than re-deriving it.
pub(crate) fn resolve_chump_bin(repo_root: &Path) -> PathBuf {
    if let Ok(p) = std::env::var(CHUMP_BIN_ENV) {
        if !p.trim().is_empty() {
            return PathBuf::from(p);
        }
    }
    let bin_name = format!("chump{}", std::env::consts::EXE_SUFFIX);
    let mut candidates = Vec::with_capacity(3);
    candidates.push(repo_root.join("target").join("release").join(&bin_name));
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            candidates.push(dir.join(&bin_name));
        }
    }
    if let Some(path_var) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_var) {
            let candidate = dir.join(&bin_name);
            if std::fs::metadata(&candidate).is_ok_and(|m| m.is_file()) {
                candidates.push(candidate);
                break;
            }
        }
    }
    resolve_chump_bin_from_candidates(&candidates)
}

/// Pure candidate selector for [`resolve_chump_bin`]: among existing files in
/// `candidates`, returns the one with the newest modification time (preserving
/// candidate order on equal mtimes), or `"chump"` if none exist on disk.
pub(crate) fn resolve_chump_bin_from_candidates(candidates: &[PathBuf]) -> PathBuf {
    let mut best: Option<(&PathBuf, std::time::SystemTime)> = None;
    for candidate in candidates {
        let Ok(meta) = std::fs::metadata(candidate) else {
            continue;
        };
        if !meta.is_file() {
            continue;
        }
        let mtime = meta.modified().unwrap_or(std::time::UNIX_EPOCH);
        if best
            .as_ref()
            .is_none_or(|(_, best_mtime)| mtime > *best_mtime)
        {
            best = Some((candidate, mtime));
        }
    }
    best.map(|(p, _)| p.clone())
        .unwrap_or_else(|| PathBuf::from("chump"))
}

/// True when `s` looks like a gap id, e.g. `MISSION-42` / `INFRA-3860`, or a
/// decompose letter-suffix sub-gap id, e.g. `INFRA-760-A` (INFRA-760-A: the
/// original digits-only check rejected every sub-gap `chump gap decompose`
/// produces, blocking `chump gap set`/`chump gap ship` on them via the
/// fleet-server write path).
///
/// `pub(crate)` (INFRA-3689): reused by `gap_write`.
pub(crate) fn is_gap_id(s: &str) -> bool {
    let Some((prefix, rest)) = s.split_once('-') else {
        return false;
    };
    if prefix.is_empty() || !prefix.chars().all(|c| c.is_ascii_uppercase()) || rest.is_empty() {
        return false;
    }
    let num = match rest.rsplit_once('-') {
        Some((digits, suffix))
            if !suffix.is_empty() && suffix.chars().all(|c| c.is_ascii_uppercase()) =>
        {
            digits
        }
        _ => rest,
    };
    !num.is_empty() && num.chars().all(|c| c.is_ascii_digit())
}

/// Extract the last gap-id line from `chump gap reserve` stdout.
///
/// `pub(crate)` (INFRA-3689): reused by `gap_write`.
pub(crate) fn parse_gap_id(stdout: &str) -> Option<String> {
    stdout
        .lines()
        .map(str::trim)
        .rfind(|l| is_gap_id(l))
        .map(str::to_string)
}

/// Keep a domain to uppercase alphanumerics (id prefixes only). Command args
/// are passed directly (no shell), so this is field-hygiene, not injection
/// defense.
///
/// `pub(crate)` (INFRA-3689): reused by `gap_write`.
pub(crate) fn sanitize_domain(s: &str) -> String {
    let cleaned: String = s
        .trim()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect();
    if cleaned.is_empty() {
        DEFAULT_DOMAIN.to_string()
    } else {
        cleaned.to_uppercase()
    }
}

/// `pub(crate)` (INFRA-3689): reused by `gap_write`.
pub(crate) fn sanitize_priority(p: Option<&str>) -> String {
    match p.map(|s| s.trim().to_uppercase()) {
        Some(s) if matches!(s.as_str(), "P0" | "P1" | "P2" | "P3") => s,
        _ => DEFAULT_PRIORITY.to_string(),
    }
}

/// `pub(crate)` (INFRA-3689): reused by `gap_write`.
pub(crate) fn sanitize_effort(e: Option<&str>) -> String {
    match e.map(|s| s.trim().to_lowercase()) {
        Some(s) if matches!(s.as_str(), "s" | "m" | "l" | "xl") => s,
        _ => DEFAULT_EFFORT.to_string(),
    }
}

/// Registered Chump outcomes accepted by the MISSION-045 anti-bloat gate.
pub const VALID_CHUMP_OUTCOMES: &[&str] = &["FLEET-BUS", "MOP-BUCKET", "NODE-SHIPS", "PHASE-R"];

/// Normalize/map a mission `outcome` string into one of the registered Chump
/// outcome IDs (`FLEET-BUS`, `MOP-BUCKET`, `NODE-SHIPS`, `PHASE-R`), falling
/// back to `NODE-SHIPS` for free-text or missing outcomes.
pub fn resolve_mission_outcome_id(raw: Option<&str>) -> String {
    let Some(trimmed) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return "NODE-SHIPS".to_string();
    };
    let upper = trimmed.to_ascii_uppercase();
    if VALID_CHUMP_OUTCOMES.contains(&upper.as_str()) {
        return upper;
    }
    match upper.as_str() {
        "CHUMP-FACTORY-SHIPPING" | "OFFICE-AND-HOME-DEVICES" => "NODE-SHIPS".to_string(),
        "SECURITY-HARDENING" | "PRODUCT-AND-REVENUE-SHIPPING" => "PHASE-R".to_string(),
        _ => "NODE-SHIPS".to_string(),
    }
}

/// Reserve a gap from the mission, attach description + AC, and spawn a
/// detached decompose. Blocking (shells out to `chump`); call from
/// `spawn_blocking`.
pub fn create_mission_gap(repo_root: &Path, req: MissionRequest) -> anyhow::Result<MissionOutcome> {
    let title = req.title.trim().to_string();
    if title.is_empty() {
        anyhow::bail!("title is required");
    }
    if req.force != Some(true) {
        if let Some(dup) =
            crate::gap_write::check_duplicate_open_pr_with_prs(repo_root, &title, None, None)?
        {
            return Err(crate::gap_write::DuplicateOpenPrError(dup).into());
        }
    }
    let chump = resolve_chump_bin(repo_root);
    let domain = sanitize_domain(req.domain.as_deref().unwrap_or(DEFAULT_DOMAIN));
    let priority = sanitize_priority(req.priority.as_deref());
    let effort = sanitize_effort(req.effort.as_deref());
    let outcome_id = resolve_mission_outcome_id(req.outcome.as_deref());

    // 1. Reserve — mints the gap id. Forward `--outcome <id>` (MISSION-045)
    //    and `--evidence` / `--no-evidence-required` (CREDIBLE-106/107) on the
    //    initial reserve call so P0/P1 MISSION gaps do not fail the gates.
    let mut reserve_args: Vec<String> = vec![
        "gap".into(),
        "reserve".into(),
        "--domain".into(),
        domain.clone(),
        "--title".into(),
        title.clone(),
        "--priority".into(),
        priority.clone(),
        "--effort".into(),
        effort.clone(),
        "--outcome".into(),
        outcome_id.clone(),
    ];
    reserve_args.extend(crate::gap_write::evidence_gate_args(
        req.evidence.as_deref(),
    ));
    if req.force == Some(true) {
        reserve_args.push("--force-duplicate".into());
    }
    let reserve_args_ref: Vec<&str> = reserve_args.iter().map(String::as_str).collect();
    let reserve = Command::new(&chump)
        .current_dir(repo_root)
        .args(&reserve_args_ref)
        .output()
        .map_err(|e| anyhow::anyhow!("failed to spawn `chump gap reserve`: {e}"))?;
    if !reserve.status.success() {
        anyhow::bail!(
            "`chump gap reserve` failed: {}",
            String::from_utf8_lossy(&reserve.stderr).trim()
        );
    }
    let stdout = String::from_utf8_lossy(&reserve.stdout);
    let gap_id = parse_gap_id(&stdout).ok_or_else(|| {
        anyhow::anyhow!(
            "could not parse gap id from reserve output: {}",
            stdout.trim()
        )
    })?;

    // 2. Set description + outcome + seed AC (preserving free-text `req.outcome`
    //    when `acceptance_criteria` is absent). Best-effort: the gap already
    //    exists, so a set failure is logged, not fatal.
    let description = req
        .intent
        .as_deref()
        .or(req.description.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(&title)
        .to_string();
    let ac = req
        .acceptance_criteria
        .as_deref()
        .or(req.outcome.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);

    let mut set_args: Vec<String> = vec![
        "gap".into(),
        "set".into(),
        gap_id.clone(),
        "--description".into(),
        description,
        "--outcome".into(),
        outcome_id,
    ];
    if let Some(ac) = ac.as_ref() {
        set_args.push("--acceptance-criteria".into());
        set_args.push(ac.clone());
    }
    match Command::new(&chump)
        .current_dir(repo_root)
        .args(&set_args)
        .output()
    {
        Ok(o) if !o.status.success() => {
            tracing::warn!(
                gap = %gap_id,
                "`chump gap set` failed: {}",
                String::from_utf8_lossy(&o.stderr).trim()
            );
        }
        Err(e) => tracing::warn!(gap = %gap_id, "failed to spawn `chump gap set`: {e}"),
        _ => {}
    }

    // 3. Launch-stage audit log (EFFECTIVE-1519). This call is the "draft"
    //    stage: a mission gap is born here before approve/send/publish
    //    stages exist downstream. Best-effort: a log-write failure must
    //    never fail the mission intake itself.
    if let Err(e) = log_launch_stage(
        repo_root,
        &LaunchLogEntry {
            platform: req.platform.clone().unwrap_or_else(|| "chump".to_string()),
            timestamp: chrono::Utc::now().to_rfc3339(),
            user_id: req.user_id.clone().unwrap_or_else(|| "unknown".to_string()),
            stage: "draft".to_string(),
        },
    ) {
        tracing::warn!(gap = %gap_id, "failed to write launch log entry: {e}");
    }

    // 3b. Spawn `chump gap decompose --apply` DETACHED — never awaited.
    let decompose = spawn_decompose(&chump, repo_root, &gap_id)
        .map(|_| "spawned".to_string())
        .unwrap_or_else(|e| format!("spawn_failed: {e}"));

    Ok(MissionOutcome {
        gap_id,
        domain,
        priority,
        status: "reserved".into(),
        decompose,
        detail:
            "gap reserved; decompose-at-file spawned in background; fleet queue picks up the slices"
                .into(),
    })
}

/// Append `entry` as one JSON line to `logs/launch.log`, pruning entries
/// older than `LAUNCH_LOG_RETENTION_DAYS` first (EFFECTIVE-1519). The prune
/// runs on every write rather than on a separate schedule — there is no
/// daemon wired up for this slice yet, so "daily" is approximated by
/// pruning at every mission-create call, which is frequent enough in
/// practice to keep the log under the retention window.
pub fn log_launch_stage(repo_root: &Path, entry: &LaunchLogEntry) -> anyhow::Result<()> {
    let log_path = repo_root.join(LAUNCH_LOG_RELATIVE_PATH);
    prune_launch_log(&log_path, LAUNCH_LOG_RETENTION_DAYS)?;
    if let Some(dir) = log_path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let line = serde_json::to_string(entry)?;
    let mut f = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&log_path)?;
    use std::io::Write;
    writeln!(f, "{line}")?;
    Ok(())
}

/// Remove entries older than `max_age_days` from the launch log at
/// `log_path`. Lines that fail to parse (or lack a valid `timestamp`) are
/// kept as-is rather than silently dropped. No-op if the file doesn't exist
/// yet (EFFECTIVE-1519).
pub fn prune_launch_log(log_path: &Path, max_age_days: i64) -> anyhow::Result<()> {
    if !log_path.exists() {
        return Ok(());
    }
    let raw = std::fs::read_to_string(log_path)?;
    let cutoff = chrono::Utc::now() - chrono::Duration::days(max_age_days);
    let kept: Vec<&str> = raw
        .lines()
        .filter(|line| {
            let Ok(entry) = serde_json::from_str::<LaunchLogEntry>(line) else {
                return true;
            };
            match chrono::DateTime::parse_from_rfc3339(&entry.timestamp) {
                Ok(ts) => ts.with_timezone(&chrono::Utc) >= cutoff,
                Err(_) => true,
            }
        })
        .collect();
    let mut out = kept.join("\n");
    if !kept.is_empty() {
        out.push('\n');
    }
    std::fs::write(log_path, out)?;
    Ok(())
}

/// Return every `logs/launch.log` line whose `stage` matches `stage`
/// (EFFECTIVE-1519). Used by the `--query-logs <stage>` CLI flag.
pub fn handle_log_query(repo_root: &Path, stage: &str) -> anyhow::Result<Vec<String>> {
    let log_path = repo_root.join(LAUNCH_LOG_RELATIVE_PATH);
    if !log_path.exists() {
        return Ok(Vec::new());
    }
    let raw = std::fs::read_to_string(&log_path)?;
    Ok(raw
        .lines()
        .filter(|line| {
            serde_json::from_str::<LaunchLogEntry>(line)
                .map(|entry| entry.stage == stage)
                .unwrap_or(false)
        })
        .map(str::to_string)
        .collect())
}

/// Spawn a detached `chump gap decompose <id> --apply`, logging to
/// `.chump/batphone-decompose.log`. The child is dropped (not awaited); on Unix
/// this does not kill it.
///
/// The decompose is routed through the sovereign free-tier PROVIDER SELECTOR
/// (`scripts/dispatch/lib/decompose-provider.sh::pick_decompose_provider`,
/// shipped in #4314; already used by gap-drain.sh + worker.sh). Without it the
/// spawned `chump` would inherit the fleet-server process env, auto-select the
/// local `llama3.2:3b`, and emit schema-invalid JSON -> parse error -> zero
/// slices (EFFECTIVE-513). We therefore spawn a LOGIN SHELL that first sources
/// the selector and calls `pick_decompose_provider` (which exports
/// OPENAI_API_BASE/KEY/MODEL to a capable free-tier model — gemini-3.6-flash /
/// groq, never the 3B), then execs the decompose. All paths + the gap id are
/// passed as positional args (\$1..\$3) so nothing is interpolated into the
/// shell string. Still fully DETACHED — the HTTP handler never waits on it.
fn spawn_decompose(chump: &Path, repo_root: &Path, gap_id: &str) -> anyhow::Result<()> {
    let log_path = repo_root.join(".chump").join("batphone-decompose.log");
    if let Some(dir) = log_path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let (out, err) = match std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&log_path)
    {
        Ok(f) => match f.try_clone() {
            Ok(f2) => (Stdio::from(f), Stdio::from(f2)),
            Err(_) => (Stdio::null(), Stdio::null()),
        },
        Err(_) => (Stdio::null(), Stdio::null()),
    };
    let provider_sh = repo_root
        .join("scripts")
        .join("dispatch")
        .join("lib")
        .join("decompose-provider.sh");
    // Login shell: source the selector (defines + runs pick_decompose_provider,
    // which self-sources providers.env and exports OPENAI_*), then exec the
    // decompose so it inherits the capable free-tier route. Positional args:
    //   \$0 label  \$1 selector path  \$2 chump bin  \$3 gap id
    let wrapper = r#"
if [ -f "$1" ]; then
  # shellcheck disable=SC1090
  . "$1" 2>&1 && pick_decompose_provider || echo "[batphone] provider selection failed; proceeding with inherited env" >&2
else
  echo "[batphone] decompose-provider.sh not found at $1; proceeding with inherited env" >&2
fi
echo "[batphone] decompose route: OPENAI_API_BASE=${OPENAI_API_BASE:-<unset>} OPENAI_MODEL=${OPENAI_MODEL:-<unset>}" >&2
exec "$2" gap decompose "$3" --apply
"#;
    Command::new("bash")
        .current_dir(repo_root)
        .arg("-lc")
        .arg(wrapper)
        .arg("chump-batphone-decompose")
        .arg(&provider_sh)
        .arg(chump)
        .arg(gap_id)
        .stdin(Stdio::null())
        .stdout(out)
        .stderr(err)
        .spawn()
        .map(|_child| ())
        .map_err(|e| anyhow::anyhow!("failed to spawn decompose login-shell: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn constant_time_eq_matches_and_mismatches() {
        assert!(constant_time_eq("s3cret", "s3cret"));
        assert!(!constant_time_eq("s3cret", "s3crat"));
        assert!(!constant_time_eq("s3cret", "s3cre"));
        assert!(!constant_time_eq("", "x"));
        assert!(constant_time_eq("", ""));
    }

    #[test]
    fn parse_gap_id_takes_last_id_line() {
        let out = "checking registry health... ok\nreserving ID... done MISSION-42\nMISSION-42\n";
        assert_eq!(parse_gap_id(out).as_deref(), Some("MISSION-42"));
        assert_eq!(parse_gap_id("no id here\n"), None);
        assert_eq!(parse_gap_id("INFRA-3860\n").as_deref(), Some("INFRA-3860"));
    }

    #[test]
    fn is_gap_id_rules() {
        assert!(is_gap_id("MISSION-42"));
        assert!(is_gap_id("INFRA-3860"));
        assert!(!is_gap_id("mission-42"));
        assert!(!is_gap_id("MISSION-"));
        assert!(!is_gap_id("-42"));
        assert!(!is_gap_id("MISSION42"));
        assert!(!is_gap_id("MISSION-4a2"));
        // INFRA-760-A: decompose letter-suffix sub-gap ids must be accepted.
        assert!(is_gap_id("INFRA-760-A"));
        assert!(is_gap_id("INFRA-760-B"));
        assert!(!is_gap_id("INFRA-760-1"));
        assert!(!is_gap_id("INFRA-760-a"));
        // Pin the empty-suffix and empty-number guards (mutation-survivors).
        assert!(!is_gap_id("INFRA-760-"));
        assert!(!is_gap_id("INFRA--A"));
        // Multi-letter uppercase suffixes are accepted.
        assert!(is_gap_id("INFRA-760-AB"));
    }

    #[test]
    fn sanitizers_clamp_to_valid_values() {
        assert_eq!(sanitize_domain("mission"), "MISSION");
        assert_eq!(sanitize_domain("  in-fra! "), "INFRA");
        assert_eq!(sanitize_domain(""), "MISSION");
        assert_eq!(sanitize_priority(Some("p0")), "P0");
        assert_eq!(sanitize_priority(Some("garbage")), "P1");
        assert_eq!(sanitize_priority(None), "P1");
        assert_eq!(sanitize_effort(Some("XL")), "xl");
        assert_eq!(sanitize_effort(Some("huge")), "l");
        assert_eq!(sanitize_effort(None), "l");
    }

    fn temp_log_path(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!(
            "chump-test-launch-log-{}-{}",
            std::process::id(),
            name
        ))
    }

    #[test]
    fn handle_log_query_filters_by_stage() {
        let repo_root = temp_log_path("query");
        std::fs::create_dir_all(repo_root.join("logs")).unwrap();
        let log_path = repo_root.join(LAUNCH_LOG_RELATIVE_PATH);
        std::fs::write(
            &log_path,
            concat!(
                r#"{"platform":"x","timestamp":"2026-01-01T00:00:00+00:00","user_id":"a","stage":"draft"}"#,
                "\n",
                r#"{"platform":"x","timestamp":"2026-01-01T00:00:00+00:00","user_id":"a","stage":"publish"}"#,
                "\n",
            ),
        )
        .unwrap();

        let draft = handle_log_query(&repo_root, "draft").unwrap();
        assert_eq!(draft.len(), 1);
        assert!(draft[0].contains("\"stage\":\"draft\""));

        let publish = handle_log_query(&repo_root, "publish").unwrap();
        assert_eq!(publish.len(), 1);
        assert!(publish[0].contains("\"stage\":\"publish\""));

        assert!(handle_log_query(&repo_root, "approve").unwrap().is_empty());

        let _ = std::fs::remove_dir_all(&repo_root);
    }

    #[test]
    fn handle_log_query_returns_empty_when_log_missing() {
        let repo_root = temp_log_path("missing");
        assert!(handle_log_query(&repo_root, "draft").unwrap().is_empty());
    }

    #[test]
    fn prune_launch_log_drops_entries_older_than_retention_window() {
        let repo_root = temp_log_path("prune");
        std::fs::create_dir_all(repo_root.join("logs")).unwrap();
        let log_path = repo_root.join(LAUNCH_LOG_RELATIVE_PATH);
        let old_ts = (chrono::Utc::now() - chrono::Duration::days(120)).to_rfc3339();
        let fresh_ts = chrono::Utc::now().to_rfc3339();
        std::fs::write(
            &log_path,
            format!(
                "{}\n{}\n",
                serde_json::to_string(&LaunchLogEntry {
                    platform: "x".into(),
                    timestamp: old_ts,
                    user_id: "a".into(),
                    stage: "draft".into(),
                })
                .unwrap(),
                serde_json::to_string(&LaunchLogEntry {
                    platform: "x".into(),
                    timestamp: fresh_ts,
                    user_id: "a".into(),
                    stage: "draft".into(),
                })
                .unwrap(),
            ),
        )
        .unwrap();

        prune_launch_log(&log_path, LAUNCH_LOG_RETENTION_DAYS).unwrap();

        let remaining = std::fs::read_to_string(&log_path).unwrap();
        assert_eq!(remaining.lines().count(), 1, "stale entry should be pruned");

        let _ = std::fs::remove_dir_all(&repo_root);
    }

    #[test]
    fn resolve_mission_outcome_id_maps_known_and_falls_back_for_free_text() {
        assert_eq!(resolve_mission_outcome_id(Some("fleet-bus")), "FLEET-BUS");
        assert_eq!(resolve_mission_outcome_id(Some("MOP-BUCKET")), "MOP-BUCKET");
        assert_eq!(resolve_mission_outcome_id(Some("NODE-SHIPS")), "NODE-SHIPS");
        assert_eq!(resolve_mission_outcome_id(Some("PHASE-R")), "PHASE-R");
        assert_eq!(
            resolve_mission_outcome_id(Some("CHUMP-FACTORY-SHIPPING")),
            "NODE-SHIPS"
        );
        assert_eq!(
            resolve_mission_outcome_id(Some("SECURITY-HARDENING")),
            "PHASE-R"
        );
        assert_eq!(
            resolve_mission_outcome_id(Some("Ship cockpit live PR counts")),
            "NODE-SHIPS"
        );
        assert_eq!(resolve_mission_outcome_id(None), "NODE-SHIPS");
    }

    #[test]
    fn resolve_chump_bin_prefers_newer_candidate_over_stale_target_release() {
        let dir = tempfile::tempdir().unwrap();
        let stale = dir.path().join("stale-chump");
        let fresh = dir.path().join("fresh-chump");

        let stale_file = std::fs::File::create(&stale).unwrap();
        let fresh_file = std::fs::File::create(&fresh).unwrap();
        let now = std::time::SystemTime::now();
        let older = now - std::time::Duration::from_secs(3600);
        stale_file.set_modified(older).unwrap();
        fresh_file.set_modified(now).unwrap();

        let chosen = resolve_chump_bin_from_candidates(&[stale.clone(), fresh.clone()]);
        assert_eq!(
            chosen, fresh,
            "newer candidate must win over stale target/release binary"
        );

        let missing = dir.path().join("does-not-exist");
        assert_eq!(
            resolve_chump_bin_from_candidates(&[missing]),
            PathBuf::from("chump")
        );
    }
}
