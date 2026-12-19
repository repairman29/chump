//! `POST /api/gap` — authenticated canonical gap-write (INFRA-3689).
//!
//! Second bat-phone surface alongside `POST /api/mission` (EFFECTIVE-513):
//! where `/api/mission` is decompose-oriented intake, `/api/gap` is the raw
//! `chump gap reserve|set|ship` primitive, exposed over HTTP so a
//! non-canonical/stale client (the operator's Mac) can mutate canonical gap
//! state WITHOUT holding a writable local canonical replica. The CLI-side
//! caller lives in the root `chump` binary's gap-mutation path
//! (`src/gap_route.rs`): when `CHUMP_GAP_SERVER` is set and the local
//! checkout is verifiably behind `origin/main`, the CLI routes the mutation
//! here instead of writing `state.db` directly.
//!
//! ## Security
//!
//! Same fail-closed bearer auth as `/api/mission` — the route handler in
//! `routes.rs` reuses `mission::configured_token()` /
//! `mission::constant_time_eq()` verbatim; there is no separate auth path to
//! audit here.
//!
//! ## Ops
//!
//! - `reserve` — `chump gap reserve --domain D --title T [--priority P] [--effort E]`,
//!   then (INFRA-3686 fix) a follow-up `chump gap set <id> --outcome O
//!   --acceptance-criteria ... --priority ...` when any of those fields were
//!   supplied, so a P0/P1 mission with an outcome doesn't 500 on the
//!   MISSION-045 close gate later — the CREATE path now forwards
//!   `req.outcome` all the way through instead of silently dropping it.
//! - `set` — `chump gap set <gap_id> [--description ...] [--priority ...]
//!   [--outcome ...] [--acceptance-criteria ...] [--status ...]`. Requires
//!   `gap_id`.
//! - `ship` — `chump gap ship <gap_id>`. Requires `gap_id`.
//! - `link-pr` (INFRA-9617) — `chump gap link-pr <gap_id> <pr_number> --sha
//!   <head_sha> [--multi] [--move]`. Requires `gap_id`, `pr_number`,
//!   `head_sha`. Writes the typed `gap_prs` FK row a canonical `ship
//!   --closed-pr N` later validates — without this op, that row could only
//!   ever be written to a local state.db the server never reads.

use std::path::Path;
use std::process::Command;

use serde::{Deserialize, Serialize};

use crate::mission::{
    is_gap_id, parse_gap_id, resolve_chump_bin, sanitize_effort, sanitize_priority,
};

/// The ops `POST /api/gap` accepts. Anything else is a 400 at the
/// route handler, before this module ever runs.
///
/// INFRA-9617: `link-pr` writes a typed `gap_prs` FK row — without it, a
/// canonical-routed `ship --closed-pr N` can never satisfy CREDIBLE-1550's
/// gap_prs FK gate, because the only way to create that row never reaches
/// the server that validates it.
pub const ALLOWED_OPS: &[&str] = &["reserve", "set", "ship", "link-pr"];

pub fn is_valid_op(op: &str) -> bool {
    ALLOWED_OPS.contains(&op)
}

/// Inbound gap-mutation payload for `POST /api/gap`.
#[derive(Debug, Default, Deserialize)]
pub struct GapWriteRequest {
    pub op: String,
    #[serde(default)]
    pub domain: Option<String>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub gap_id: Option<String>,
    #[serde(default)]
    pub priority: Option<String>,
    #[serde(default)]
    pub outcome: Option<String>,
    #[serde(default)]
    pub effort: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub acceptance_criteria: Option<Vec<String>>,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub depends_on: Option<String>,
    #[serde(default)]
    pub notes: Option<String>,
    #[serde(default)]
    pub add_note: Option<String>,
    #[serde(default)]
    pub source_doc: Option<String>,
    #[serde(default)]
    pub opened_date: Option<String>,
    #[serde(default)]
    pub closed_date: Option<String>,
    #[serde(default)]
    pub closed_pr: Option<i64>,
    #[serde(default)]
    pub skills_required: Option<String>,
    #[serde(default)]
    pub preferred_backend: Option<String>,
    #[serde(default)]
    pub preferred_machine: Option<String>,
    #[serde(default)]
    pub estimated_minutes: Option<String>,
    #[serde(default)]
    pub required_model: Option<String>,
    /// RESILIENT-1030: `--evidence` text for the CREDIBLE-107 P0/P1
    /// RESILIENT/MISSION/CREDIBLE gate in `chump gap reserve`. Forwarded
    /// verbatim when non-empty; see `execute_gap_write`'s `reserve` arm for
    /// the exemption behavior when this is omitted.
    #[serde(default)]
    pub evidence: Option<String>,
    #[serde(default)]
    pub artifact_type: Option<String>,
    #[serde(default)]
    pub external_repo: Option<String>,
    #[serde(default)]
    pub force: Option<bool>,
    #[serde(default)]
    pub skip_obs_acs: Option<bool>,
    #[serde(default)]
    pub session: Option<String>,
    /// INFRA-9617: `link-pr` fields — see `GapMutationBody` in `src/gap_route.rs`.
    #[serde(default)]
    pub pr_number: Option<i64>,
    #[serde(default)]
    pub head_sha: Option<String>,
    #[serde(default)]
    pub multi: Option<bool>,
    #[serde(default)]
    pub move_link: Option<bool>,
    /// PRODUCT-323: every wire field not modelled above, kept only so an empty
    /// `op=set` can report which fields the caller actually sent.
    #[serde(flatten)]
    pub unrecognised: std::collections::BTreeMap<String, serde_json::Value>,
}

/// A caller error (bad/empty request) — surfaced as HTTP 400, not 500.
#[derive(Debug)]
pub struct InvalidRequest(pub String);

impl std::fmt::Display for InvalidRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for InvalidRequest {}

/// Open GitHub PR metadata used by strict open-PR deduplication on the server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OpenPrInfo {
    pub number: i64,
    pub title: String,
    #[serde(rename = "headRefName", default)]
    pub head_ref: String,
}

/// Details of an open PR that duplicates a proposed gap/mission reserve.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OpenPrDuplicateMatch {
    pub gap_id: String,
    pub pr_number: i64,
    pub pr_title: String,
    pub match_kind: String,
    pub score: f64,
}

/// Duplicate open-PR rejection — surfaced as HTTP 409 Conflict with `duplicate_of`.
#[derive(Debug)]
pub struct DuplicateOpenPrError(pub OpenPrDuplicateMatch);

impl std::fmt::Display for DuplicateOpenPrError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "duplicate of open PR #{} (gap {}): {:?} [match={}, score={:.2}]",
            self.0.pr_number, self.0.gap_id, self.0.pr_title, self.0.match_kind, self.0.score
        )
    }
}

impl std::error::Error for DuplicateOpenPrError {}

const OPEN_PR_DEDUP_THRESHOLD: f64 = 0.85;

const KNOWN_GAP_DOMAINS: &[&str] = &[
    "ZERO-WASTE",
    "ZERO_WASTE",
    "INFRA",
    "RESILIENT",
    "CREDIBLE",
    "EFFECTIVE",
    "MISSION",
    "DOC",
    "FLEET",
    "PRODUCT",
    "META",
    "EVAL",
    "SCALE",
    "CHUMP",
    "ZW",
];

fn extract_gap_ids(text: &str) -> Vec<String> {
    let bytes = text.as_bytes();
    let upper = text.to_ascii_uppercase();
    let ubytes = upper.as_bytes();
    let mut out = Vec::new();
    let mut i = 0usize;
    while i < ubytes.len() {
        let left_ok = i == 0 || !bytes[i - 1].is_ascii_alphanumeric();
        if left_ok {
            let mut matched = false;
            for &dom in KNOWN_GAP_DOMAINS {
                let dlen = dom.len();
                if ubytes[i..].starts_with(dom.as_bytes())
                    && i + dlen < ubytes.len()
                    && ubytes[i + dlen] == b'-'
                {
                    let mut j = i + dlen + 1;
                    let digit_start = j;
                    while j < ubytes.len() && ubytes[j].is_ascii_digit() {
                        j += 1;
                    }
                    let right_ok =
                        j > digit_start && (j == ubytes.len() || !bytes[j].is_ascii_alphanumeric());
                    let is_worker_fleet_slot = dom == "FLEET"
                        && i >= 1
                        && bytes[i - 1] == b'-'
                        && (j - digit_start <= 2)
                        && j < ubytes.len()
                        && ubytes[j] == b'-';
                    if right_ok && !is_worker_fleet_slot {
                        let norm_dom = if dom == "ZERO_WASTE" {
                            "ZERO-WASTE"
                        } else {
                            dom
                        };
                        let id = format!("{norm_dom}-{}", &upper[digit_start..j]);
                        if !out.contains(&id) {
                            out.push(id);
                        }
                        i = j;
                        matched = true;
                        break;
                    }
                }
            }
            if matched {
                continue;
            }
        }
        i += 1;
    }
    out
}

fn normalize_title_for_dedup(title: &str) -> String {
    let mut s = String::with_capacity(title.len());
    let chars: Vec<char> = title.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        let ch = chars[i];
        if ch == '[' || ch == '(' {
            let close = if ch == '[' { ']' } else { ')' };
            if let Some(rel_end) = chars[i + 1..].iter().position(|&c| c == close) {
                let inner: String = chars[i + 1..i + 1 + rel_end].iter().collect();
                let inner_low = inner.trim().to_ascii_lowercase();
                if inner_low.starts_with("gh#")
                    || inner_low.starts_with("gh #")
                    || !extract_gap_ids(&inner).is_empty()
                {
                    s.push(' ');
                    i += rel_end + 2;
                    continue;
                }
            }
        }
        s.push(ch);
        i += 1;
    }

    let mut cleaned = s;
    for gid in extract_gap_ids(&cleaned) {
        for variant in [gid.clone(), gid.replace('-', "_")] {
            let low_clean = cleaned.to_ascii_lowercase();
            let low_var = variant.to_ascii_lowercase();
            let mut rebuilt = String::with_capacity(cleaned.len());
            let mut pos = 0usize;
            while let Some(found) = low_clean[pos..].find(&low_var) {
                let abs = pos + found;
                let left_ok = abs == 0 || !cleaned.as_bytes()[abs - 1].is_ascii_alphanumeric();
                let end = abs + low_var.len();
                let right_ok =
                    end == cleaned.len() || !cleaned.as_bytes()[end].is_ascii_alphanumeric();
                rebuilt.push_str(&cleaned[pos..abs]);
                if left_ok && right_ok {
                    rebuilt.push(' ');
                } else {
                    rebuilt.push_str(&cleaned[abs..end]);
                }
                pos = end;
            }
            rebuilt.push_str(&cleaned[pos..]);
            cleaned = rebuilt;
        }
    }

    let mut tokens: Vec<String> = Vec::new();
    for raw in cleaned.split(|c: char| !c.is_alphanumeric() && c != '#') {
        let low = raw.to_ascii_lowercase();
        if low.is_empty() {
            continue;
        }
        if let Some(rest) = low.strip_prefix("gh#") {
            if !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit()) {
                continue;
            }
        }
        for sub in low.split('#').filter(|t| !t.is_empty()) {
            tokens.push(sub.to_string());
        }
    }
    tokens.join(" ")
}

fn normalized_title_jaccard(a: &str, b: &str) -> f64 {
    const STOPWORDS: &[&str] = &[
        "a",
        "an",
        "the",
        "to",
        "for",
        "in",
        "of",
        "on",
        "at",
        "with",
        "by",
        "and",
        "or",
        "is",
        "are",
        "be",
        "from",
        "into",
        "as",
        "via",
        "per",
        "when",
        "if",
        "so",
        "that",
        "this",
        "it",
        "effective",
        "credible",
        "resilient",
        "zero",
        "waste",
        "mission",
    ];
    let na = normalize_title_for_dedup(a);
    let nb = normalize_title_for_dedup(b);
    if na.is_empty() || nb.is_empty() {
        return 0.0;
    }
    if na == nb {
        return 1.0;
    }
    let tokenize = |norm: &str| -> std::collections::HashSet<String> {
        let filtered: std::collections::HashSet<String> = norm
            .split_whitespace()
            .filter(|t| t.len() > 1 && !STOPWORDS.contains(t))
            .map(str::to_string)
            .collect();
        if filtered.is_empty() {
            norm.split_whitespace().map(str::to_string).collect()
        } else {
            filtered
        }
    };
    let ta = tokenize(&na);
    let tb = tokenize(&nb);
    if ta.is_empty() || tb.is_empty() {
        return 0.0;
    }
    let intersection = ta.intersection(&tb).count();
    let union = ta.union(&tb).count();
    if union == 0 {
        0.0
    } else {
        intersection as f64 / union as f64
    }
}

fn has_non_local_git_remote(repo_root: &Path) -> bool {
    if !repo_root.join(".git").exists() {
        return false;
    }
    let Ok(out) = Command::new("git")
        .args(["remote", "get-url", "origin"])
        .current_dir(repo_root)
        .output()
    else {
        return false;
    };
    if !out.status.success() {
        return false;
    }
    let url = String::from_utf8_lossy(&out.stdout).trim().to_string();
    !url.is_empty() && !Path::new(&url).exists()
}

fn fetch_open_prs_for_dedup(repo_root: &Path, external_repo: Option<&str>) -> Vec<OpenPrInfo> {
    let mut cmd = Command::new("gh");
    cmd.current_dir(repo_root).args([
        "pr",
        "list",
        "--state",
        "open",
        "--limit",
        "200",
        "--json",
        "number,title,headRefName",
    ]);
    if let Some(repo) = external_repo.map(str::trim).filter(|s| !s.is_empty()) {
        cmd.args(["--repo", repo]);
    }
    let Ok(out) = cmd.output() else {
        return Vec::new();
    };
    if !out.status.success() {
        return Vec::new();
    }
    serde_json::from_slice(&out.stdout).unwrap_or_default()
}

/// Strict open-PR deduplication check for bat-phone `/api/gap` and `/api/mission`.
pub fn check_duplicate_open_pr_with_prs(
    repo_root: &Path,
    title: &str,
    external_repo: Option<&str>,
    open_prs: Option<&[OpenPrInfo]>,
) -> anyhow::Result<Option<OpenPrDuplicateMatch>> {
    let ext_repo_trimmed = external_repo.map(str::trim).filter(|s| !s.is_empty());
    let proposed_ids = extract_gap_ids(title);
    let mut pr_to_gap: std::collections::HashMap<i64, String> = std::collections::HashMap::new();

    let db_path = resolve_state_db_path(repo_root);
    if db_path.is_file() {
        if let Ok(conn) = rusqlite::Connection::open_with_flags(
            &db_path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
        ) {
            if let Ok(mut stmt) = conn.prepare(
                "SELECT gp.gap_id, COALESCE(g.title, ''), gp.pr_number, COALESCE(g.skills_required, '') \
                 FROM gap_prs gp \
                 LEFT JOIN gaps g ON g.id = gp.gap_id \
                 WHERE gp.state = 'open' \
                 ORDER BY gp.pr_number DESC",
            ) {
                if let Ok(rows) = stmt.query_map([], |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, i64>(2)?,
                        r.get::<_, String>(3)?,
                    ))
                }) {
                    for row in rows.flatten() {
                        let (gap_id, gap_title, pr_number, skills_required) = row;
                        pr_to_gap.entry(pr_number).or_insert_with(|| gap_id.clone());
                        let matches_scope = match ext_repo_trimmed {
                            Some(er) => skills_required.contains(&format!("external_repo:{er}")),
                            None => !skills_required.contains("external_repo:"),
                        };
                        if !matches_scope {
                            continue;
                        }
                        if proposed_ids
                            .iter()
                            .any(|pid| pid.eq_ignore_ascii_case(&gap_id))
                        {
                            return Ok(Some(OpenPrDuplicateMatch {
                                gap_id,
                                pr_number,
                                pr_title: gap_title,
                                match_kind: "exact_gap_id".to_string(),
                                score: 1.0,
                            }));
                        }
                        if !gap_title.trim().is_empty() {
                            let score = normalized_title_jaccard(title, &gap_title);
                            if score >= OPEN_PR_DEDUP_THRESHOLD {
                                return Ok(Some(OpenPrDuplicateMatch {
                                    gap_id,
                                    pr_number,
                                    pr_title: gap_title,
                                    match_kind: if score >= 0.999 {
                                        "local_gap_pr_exact".to_string()
                                    } else {
                                        "local_gap_pr".to_string()
                                    },
                                    score,
                                }));
                            }
                        }
                    }
                }
            }
        }
    }

    let prs: Vec<OpenPrInfo> = match open_prs {
        Some(list) => list.to_vec(),
        None => {
            if std::env::var("CHUMP_RESERVE_SCAN_OPEN_PRS").as_deref() != Ok("0")
                && (ext_repo_trimmed.is_some() || has_non_local_git_remote(repo_root))
            {
                fetch_open_prs_for_dedup(repo_root, ext_repo_trimmed)
            } else {
                Vec::new()
            }
        }
    };

    for pr in prs {
        let mut pr_ids = extract_gap_ids(&pr.title);
        for bid in extract_gap_ids(&pr.head_ref) {
            if !pr_ids.iter().any(|x| x.eq_ignore_ascii_case(&bid)) {
                pr_ids.push(bid);
            }
        }
        if let Some(mapped) = pr_to_gap.get(&pr.number) {
            if !pr_ids.iter().any(|x| x.eq_ignore_ascii_case(mapped)) {
                pr_ids.push(mapped.clone());
            }
        }
        let resolved_gap_id = pr_ids
            .first()
            .cloned()
            .unwrap_or_else(|| format!("PR#{}", pr.number));

        if proposed_ids
            .iter()
            .any(|pid| pr_ids.iter().any(|rid| rid.eq_ignore_ascii_case(pid)))
        {
            return Ok(Some(OpenPrDuplicateMatch {
                gap_id: resolved_gap_id,
                pr_number: pr.number,
                pr_title: pr.title,
                match_kind: "exact_gap_id".to_string(),
                score: 1.0,
            }));
        }

        let score = normalized_title_jaccard(title, &pr.title);
        if score >= OPEN_PR_DEDUP_THRESHOLD {
            return Ok(Some(OpenPrDuplicateMatch {
                gap_id: resolved_gap_id,
                pr_number: pr.number,
                pr_title: pr.title,
                match_kind: if score >= 0.999 {
                    "exact_title".to_string()
                } else {
                    "title_similarity".to_string()
                },
                score,
            }));
        }
    }

    Ok(None)
}

/// Message for an `op=set` that changed nothing: names the fields received so
/// the caller can see which one the server did not recognise.
fn empty_set_message(req: &GapWriteRequest) -> String {
    let mut received: Vec<&str> = req.unrecognised.keys().map(String::as_str).collect();
    received.insert(0, "op");
    if req.gap_id.is_some() {
        received.insert(1, "gap_id");
    }
    format!(
        "op=set requires at least one recognised field to update; received fields: [{}]; \
         unrecognised: [{}]",
        received.join(", "),
        req.unrecognised
            .keys()
            .map(String::as_str)
            .collect::<Vec<_>>()
            .join(", ")
    )
}

/// Result of a successful gap mutation, serialized back to the caller.
#[derive(Debug, Serialize)]
pub struct GapWriteOutcome {
    pub gap_id: String,
    pub op: String,
    pub status: String,
    pub detail: String,
}

/// INFRA-9685: a `gap ship` run by the server is a canonical-store write; the
/// server checkout's own branch freshness is irrelevant (and is often stale),
/// so the "N commits behind origin/main" gate must not block it.
pub(crate) fn is_gap_ship_invocation(args: &[&str]) -> bool {
    args.len() >= 2 && args[0] == "gap" && args[1] == "ship"
}

/// Build the `chump` child command. Split out of `run_chump` so the
/// INFRA-9685 stale-check bypass env is unit-testable without spawning.
pub(crate) fn build_chump_command(chump: &Path, repo_root: &Path, args: &[&str]) -> Command {
    let mut command = Command::new(chump);
    command.current_dir(repo_root).args(args);
    if is_gap_ship_invocation(args) {
        command.env("CHUMP_GAP_SHIP_SKIP_STALE_CHECK", "1");
    }
    command
}

fn run_chump(chump: &Path, repo_root: &Path, args: &[&str]) -> anyhow::Result<String> {
    let out = build_chump_command(chump, repo_root, args)
        .output()
        .map_err(|e| anyhow::anyhow!("failed to spawn `chump {}`: {e}", args.join(" ")))?;
    if !out.status.success() {
        anyhow::bail!(
            "`chump {}` failed: {}",
            args.join(" "),
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// RESILIENT-1030 / CREDIBLE-107: `chump gap reserve` refuses P0/P1
/// RESILIENT/MISSION/CREDIBLE gaps without `--evidence`. The bat-phone
/// bearer token already gates this whole route, so a caller who cleared
/// auth is treated the same as an operator dispatching from the CLI:
/// forward real evidence when given, otherwise pass
/// `--no-evidence-required` so an authed P0/P1 dispatch never 500s on the
/// evidence gate. Pure + unit-testable (no shell-out).
pub(crate) fn evidence_gate_args(evidence: Option<&str>) -> Vec<String> {
    match evidence.map(str::trim) {
        Some(ev) if !ev.is_empty() => vec!["--evidence".into(), ev.to_string()],
        _ => vec!["--no-evidence-required".into()],
    }
}

/// Translate the full `chump gap set` mutation surface into CLI flags. Keep
/// this alongside the wire schema so a canonical client cannot report success
/// while silently dropping fields it would have applied locally.
fn append_string_arg(args: &mut Vec<String>, flag: &str, value: &Option<String>) -> bool {
    if let Some(value) = value {
        args.push(flag.into());
        args.push(value.clone());
        true
    } else {
        false
    }
}

fn append_set_args(args: &mut Vec<String>, req: &GapWriteRequest) -> bool {
    let mut touched = append_string_arg(args, "--title", &req.title);
    touched |= append_string_arg(args, "--description", &req.description);
    if let Some(v) = &req.priority {
        args.push("--priority".into());
        args.push(sanitize_priority(Some(v)));
        touched = true;
    }
    if let Some(v) = &req.effort {
        args.push("--effort".into());
        args.push(sanitize_effort(Some(v)));
        touched = true;
    }
    touched |= append_string_arg(args, "--status", &req.status);
    touched |= append_string_arg(args, "--outcome", &req.outcome);
    if let Some(ac_list) = &req.acceptance_criteria {
        for ac in ac_list {
            args.push("--acceptance-criteria".into());
            args.push(ac.clone());
            touched = true;
        }
    }
    touched |= append_string_arg(args, "--depends-on", &req.depends_on);
    touched |= append_string_arg(args, "--notes", &req.notes);
    touched |= append_string_arg(args, "--add-note", &req.add_note);
    touched |= append_string_arg(args, "--source-doc", &req.source_doc);
    touched |= append_string_arg(args, "--opened-date", &req.opened_date);
    touched |= append_string_arg(args, "--closed-date", &req.closed_date);
    if let Some(v) = req.closed_pr {
        args.push("--closed-pr".into());
        args.push(v.to_string());
        touched = true;
    }
    touched |= append_string_arg(args, "--skills-required", &req.skills_required);
    touched |= append_string_arg(args, "--preferred-backend", &req.preferred_backend);
    touched |= append_string_arg(args, "--preferred-machine", &req.preferred_machine);
    touched |= append_string_arg(args, "--estimated-minutes", &req.estimated_minutes);
    touched |= append_string_arg(args, "--required-model", &req.required_model);
    touched |= append_string_arg(args, "--evidence", &req.evidence);
    touched |= append_string_arg(args, "--artifact-type", &req.artifact_type);
    touched
}

/// Execute a `reserve|set|ship` gap mutation canonically (blocking; call
/// from `spawn_blocking`), reusing the exact `Command::new(chump)
/// .current_dir(repo_root)...` pattern `mission::create_mission_gap` uses
/// for `POST /api/mission`.
/// Build CLI args appended to `chump gap ship <gap_id>` from a `GapWriteRequest` (INFRA-9616).
pub(crate) fn append_ship_args(ship_args: &mut Vec<String>, req: &GapWriteRequest) {
    if let Some(closed_pr) = req.closed_pr {
        ship_args.push("--closed-pr".into());
        ship_args.push(closed_pr.to_string());
    }
    if let Some(ref session) = req.session {
        ship_args.push("--session".into());
        ship_args.push(session.clone());
    }
    if let Some(ref external_repo) = req.external_repo {
        ship_args.push("--external-repo".into());
        ship_args.push(external_repo.clone());
    }
}

fn append_reserve_args(reserve_args: &mut Vec<String>, req: &GapWriteRequest) {
    if let Some(ref outcome) = req.outcome {
        let oid = outcome.trim();
        if !oid.is_empty() {
            reserve_args.push("--outcome".into());
            reserve_args.push(oid.to_string());
        }
    }
    if req.force == Some(true) {
        reserve_args.push("--force".into());
    }
    if req.skip_obs_acs == Some(true) {
        reserve_args.push("--skip-obs-acs".into());
    }
    if let Some(ref ac_list) = req.acceptance_criteria {
        let ac: Vec<&str> = ac_list
            .iter()
            .map(String::as_str)
            .filter(|item| !item.trim().is_empty())
            .collect();
        if !ac.is_empty() {
            reserve_args.push("--acceptance-criteria".into());
            reserve_args.push(ac.join("|"));
        }
    }
    if let Some(repo) = req
        .external_repo
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        reserve_args.push("--external-repo".into());
        reserve_args.push(repo.to_string());
        reserve_args.push("--mode-d".into());
    }
}

/// INFRA-9811: detect when a resolved `chump` binary predates INFRA-2170 and
/// rejects `--mode-d` with an "unknown flag" error.
pub(crate) fn is_unknown_mode_d_error(err_msg: &str) -> bool {
    let lower = err_msg.to_ascii_lowercase();
    lower.contains("unknown flag") && lower.contains("--mode-d")
}

/// INFRA-9811: remove `--mode-d` from a `gap reserve` arg vector for a single
/// backward-compatibility retry against a pre-INFRA-2170 `chump` binary.
pub(crate) fn strip_mode_d_flag(args: &[String]) -> Vec<String> {
    args.iter()
        .filter(|arg| arg.as_str() != "--mode-d")
        .cloned()
        .collect()
}

pub fn execute_gap_write(
    repo_root: &Path,
    req: GapWriteRequest,
) -> anyhow::Result<GapWriteOutcome> {
    let op = req.op.trim().to_lowercase();
    if !is_valid_op(&op) {
        anyhow::bail!("unsupported op {:?} (allowed: {:?})", req.op, ALLOWED_OPS);
    }
    let chump = resolve_chump_bin(repo_root);

    match op.as_str() {
        "reserve" => {
            let domain = req
                .domain
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow::anyhow!("op=reserve requires non-empty `domain`"))?;
            let title = req
                .title
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow::anyhow!("op=reserve requires non-empty `title`"))?;
            let priority = sanitize_priority(req.priority.as_deref());
            let effort = sanitize_effort(req.effort.as_deref());
            let domain_up = crate::mission::sanitize_domain(domain);

            if req.force != Some(true) {
                if let Some(dup) = check_duplicate_open_pr_with_prs(
                    repo_root,
                    title,
                    req.external_repo.as_deref(),
                    None,
                )? {
                    return Err(DuplicateOpenPrError(dup).into());
                }
            }

            let mut reserve_args: Vec<String> = vec![
                "gap".into(),
                "reserve".into(),
                "--domain".into(),
                domain_up,
                "--title".into(),
                title.to_string(),
                "--priority".into(),
                priority,
                "--effort".into(),
                effort,
            ];
            reserve_args.extend(evidence_gate_args(req.evidence.as_deref()));
            // RESILIENT-2319: forward `--outcome` on the initial `gap reserve`
            // call itself, not just the INFRA-3686 follow-up `gap set`. The
            // MISSION-045 outcome gate (gap_modes.rs) checks the reserve-time
            // `--outcome` flag before the gap even exists — a P0/P1 reserve
            // with an outcome but no `--outcome` on this first call 500s on
            // that gate, so the follow-up `set` (which would have applied it)
            // never runs.
            append_reserve_args(&mut reserve_args, &req);
            let reserve_args_ref: Vec<&str> = reserve_args.iter().map(String::as_str).collect();

            let stdout = match run_chump(&chump, repo_root, &reserve_args_ref) {
                Ok(out) => out,
                Err(err)
                    if reserve_args.iter().any(|a| a == "--mode-d")
                        && is_unknown_mode_d_error(&err.to_string()) =>
                {
                    // INFRA-9811: the resolved `chump` binary predates INFRA-2170
                    // and rejected `--mode-d` as an unknown flag. Retry once
                    // without `--mode-d` so canonical external-repo reserves
                    // succeed during rolling binary skew while current `chump`
                    // binaries still receive `--mode-d` first (preserving the
                    // INFRA-2170 picker safety guard).
                    tracing::warn!(
                        chump = %chump.display(),
                        "chump binary rejected --mode-d as unknown flag; retrying gap reserve without --mode-d"
                    );
                    let fallback_args = strip_mode_d_flag(&reserve_args);
                    let fallback_refs: Vec<&str> =
                        fallback_args.iter().map(String::as_str).collect();
                    run_chump(&chump, repo_root, &fallback_refs)?
                }
                Err(err) => return Err(err),
            };
            let gap_id = parse_gap_id(&stdout).ok_or_else(|| {
                anyhow::anyhow!(
                    "could not parse gap id from reserve output: {}",
                    stdout.trim()
                )
            })?;
            if !is_gap_id(&gap_id) {
                anyhow::bail!("reserve produced a malformed gap id: {gap_id:?}");
            }

            // INFRA-3686 fix: forward outcome/priority/AC/description via a
            // follow-up `gap set` so a P0/P1 mission with an outcome doesn't
            // silently drop it and 500 later on the MISSION-045 close gate.
            let mut set_args: Vec<String> = vec!["gap".into(), "set".into(), gap_id.clone()];
            let has_set_fields = append_set_args(&mut set_args, &req);
            if has_set_fields {
                let args_ref: Vec<&str> = set_args.iter().map(String::as_str).collect();
                run_chump(&chump, repo_root, &args_ref)?;
            }

            Ok(GapWriteOutcome {
                gap_id,
                op: "reserve".into(),
                status: "reserved".into(),
                detail: if has_set_fields {
                    "gap reserved; outcome/description/AC applied via follow-up gap set".into()
                } else {
                    "gap reserved".into()
                },
            })
        }
        "set" => {
            let gap_id = req
                .gap_id
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow::anyhow!("op=set requires non-empty `gap_id`"))?;
            if !is_gap_id(gap_id) {
                anyhow::bail!("op=set: {gap_id:?} does not look like a gap id");
            }
            let mut set_args: Vec<String> = vec!["gap".into(), "set".into(), gap_id.to_string()];
            let touched = append_set_args(&mut set_args, &req);
            if !touched {
                return Err(InvalidRequest(empty_set_message(&req)).into());
            }
            let args_ref: Vec<&str> = set_args.iter().map(String::as_str).collect();
            run_chump(&chump, repo_root, &args_ref)?;
            Ok(GapWriteOutcome {
                gap_id: gap_id.to_string(),
                op: "set".into(),
                status: "updated".into(),
                detail: "gap fields updated".into(),
            })
        }
        "ship" => {
            let gap_id = req
                .gap_id
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow::anyhow!("op=ship requires non-empty `gap_id`"))?;
            if !is_gap_id(gap_id) {
                anyhow::bail!("op=ship: {gap_id:?} does not look like a gap id");
            }
            let mut ship_args = vec!["gap".to_string(), "ship".to_string(), gap_id.to_string()];
            append_ship_args(&mut ship_args, &req);
            let ship_args_ref: Vec<&str> = ship_args.iter().map(String::as_str).collect();
            run_chump(&chump, repo_root, &ship_args_ref)?;
            Ok(GapWriteOutcome {
                gap_id: gap_id.to_string(),
                op: "ship".into(),
                status: "done".into(),
                detail: "gap shipped".into(),
            })
        }
        "link-pr" => {
            let gap_id = req
                .gap_id
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow::anyhow!("op=link-pr requires non-empty `gap_id`"))?;
            if !is_gap_id(gap_id) {
                anyhow::bail!("op=link-pr: {gap_id:?} does not look like a gap id");
            }
            let pr_number = req
                .pr_number
                .filter(|n| *n > 0)
                .ok_or_else(|| anyhow::anyhow!("op=link-pr requires a positive `pr_number`"))?;
            let head_sha = req
                .head_sha
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| anyhow::anyhow!("op=link-pr requires non-empty `head_sha`"))?;
            let mut link_args: Vec<String> = vec![
                "gap".into(),
                "link-pr".into(),
                gap_id.to_string(),
                pr_number.to_string(),
                "--sha".into(),
                head_sha.to_string(),
            ];
            if req.multi == Some(true) {
                link_args.push("--multi".into());
            }
            if req.move_link == Some(true) {
                link_args.push("--move".into());
            }
            let link_args_ref: Vec<&str> = link_args.iter().map(String::as_str).collect();
            run_chump(&chump, repo_root, &link_args_ref)?;
            Ok(GapWriteOutcome {
                gap_id: gap_id.to_string(),
                op: "link-pr".into(),
                status: "linked".into(),
                detail: format!("PR #{pr_number} ({head_sha})"),
            })
        }
        other => anyhow::bail!("unsupported op {other:?}"),
    }
}

/// Canonical priority rank used to order `/api/gaps` P0-first (INFRA-8179).
///
/// Maps both `P0..P4` and `critical/high/medium/low` onto `0..=4` so mixed
/// priority vocabularies sort deterministically with P0 / critical at the top.
pub fn priority_rank(p: &str) -> u8 {
    match p.trim().to_ascii_lowercase().as_str() {
        "p0" | "critical" => 0,
        "p1" | "high" => 1,
        "p2" | "medium" => 2,
        "p3" | "low" => 3,
        "p4" => 4,
        _ => 99,
    }
}

fn priority_matches(gap_priority: &str, filter_priority: &str) -> bool {
    let filter_trimmed = filter_priority.trim();
    if filter_trimmed.is_empty() || filter_trimmed.eq_ignore_ascii_case("all") {
        return true;
    }
    let gap_p = gap_priority.trim();
    let gap_rank = priority_rank(gap_p);
    filter_trimmed
        .split(',')
        .map(str::trim)
        .filter(|tok| !tok.is_empty())
        .any(|tok| {
            gap_p.eq_ignore_ascii_case(tok) || (gap_rank != 99 && gap_rank == priority_rank(tok))
        })
}

fn status_matches(gap_status: &str, filter_status: &str) -> bool {
    let filter_trimmed = filter_status.trim();
    if filter_trimmed.is_empty() || filter_trimmed.eq_ignore_ascii_case("all") {
        return true;
    }
    let gap_s = gap_status.trim();
    filter_trimmed
        .split(',')
        .map(str::trim)
        .filter(|tok| !tok.is_empty())
        .any(|tok| gap_s.eq_ignore_ascii_case(tok))
}

fn domain_matches(gap_domain: &str, filter_domain: &str) -> bool {
    let filter_trimmed = filter_domain.trim();
    if filter_trimmed.is_empty() || filter_trimmed.eq_ignore_ascii_case("all") {
        return true;
    }
    let gap_d = gap_domain.trim();
    filter_trimmed
        .split(',')
        .map(str::trim)
        .filter(|tok| !tok.is_empty())
        .any(|tok| gap_d.eq_ignore_ascii_case(tok))
}

/// Filter and stably sort a gap-list JSON value by priority (`priority_rank`:
/// `P0 < P1 < P2 < P3`, `critical < high < medium < low`), honoring optional
/// `status`, `priority`, and `domain` filters (INFRA-8179).
pub fn sort_and_filter_gaps_value(
    value: serde_json::Value,
    status: Option<&str>,
    priority: Option<&str>,
    domain: Option<&str>,
) -> serde_json::Value {
    let filter_and_sort = |items: Vec<serde_json::Value>| -> Vec<serde_json::Value> {
        let mut out: Vec<serde_json::Value> = items
            .into_iter()
            .filter(|item| {
                if let Some(s) = status {
                    let gs = item.get("status").and_then(|v| v.as_str()).unwrap_or("");
                    if !status_matches(gs, s) {
                        return false;
                    }
                }
                if let Some(p) = priority {
                    let gp = item.get("priority").and_then(|v| v.as_str()).unwrap_or("");
                    if !priority_matches(gp, p) {
                        return false;
                    }
                }
                if let Some(d) = domain {
                    let gd = item.get("domain").and_then(|v| v.as_str()).unwrap_or("");
                    if !domain_matches(gd, d) {
                        return false;
                    }
                }
                true
            })
            .collect();
        out.sort_by(|a, b| {
            let pa = a
                .get("priority")
                .and_then(|v| v.as_str())
                .map(priority_rank)
                .unwrap_or(99);
            let pb = b
                .get("priority")
                .and_then(|v| v.as_str())
                .map(priority_rank)
                .unwrap_or(99);
            pa.cmp(&pb)
        });
        out
    };

    match value {
        serde_json::Value::Array(items) => serde_json::Value::Array(filter_and_sort(items)),
        serde_json::Value::Object(mut map) => {
            if let Some(serde_json::Value::Array(items)) = map.remove("gaps") {
                let sorted = filter_and_sort(items);
                if map.contains_key("total") {
                    map.insert(
                        "total".to_string(),
                        serde_json::Value::from(sorted.len() as u64),
                    );
                }
                map.insert("gaps".to_string(), serde_json::Value::Array(sorted));
            }
            serde_json::Value::Object(map)
        }
        other => other,
    }
}

/// `GET /api/gaps` (RESILIENT-1030 / INFRA-8179): authed read of the gap queue
/// state, sorted by `priority_rank` (`P0 < P1 < P2 < P3`, `critical < high <
/// medium < low`) and filtered by optional `status`, `priority`, and `domain`
/// query parameters. Defaults to `status=open` when `status` is omitted.
pub fn list_gaps_filtered(
    repo_root: &Path,
    status: Option<&str>,
    priority: Option<&str>,
    domain: Option<&str>,
) -> anyhow::Result<serde_json::Value> {
    let chump = resolve_chump_bin(repo_root);
    let effective_status = status
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("open");

    let mut args: Vec<String> = vec!["gap".into(), "list".into()];
    if !effective_status.contains(',') && !effective_status.eq_ignore_ascii_case("all") {
        args.push("--status".into());
        args.push(effective_status.to_string());
    }
    if let Some(d) = domain
        .map(str::trim)
        .filter(|d| !d.is_empty() && !d.contains(','))
    {
        if !d.eq_ignore_ascii_case("all") {
            args.push("--domain".into());
            args.push(d.to_string());
        }
    }
    args.push("--json".into());

    let args_ref: Vec<&str> = args.iter().map(String::as_str).collect();
    let stdout = run_chump(&chump, repo_root, &args_ref)?;
    let parsed = parse_gap_list_json(&stdout)?;
    Ok(sort_and_filter_gaps_value(
        parsed,
        Some(effective_status),
        priority,
        domain,
    ))
}

/// `GET /api/gaps` (RESILIENT-1030): authed read of the open-gap queue
/// state, sorted P0-first per INFRA-8179.
pub fn list_open_gaps(repo_root: &Path) -> anyhow::Result<serde_json::Value> {
    list_gaps_filtered(repo_root, None, None, None)
}

/// Pure JSON-parse step, split out from `list_open_gaps` so it's
/// unit-testable without shelling out to a real `chump` binary.
fn parse_gap_list_json(stdout: &str) -> anyhow::Result<serde_json::Value> {
    serde_json::from_str(stdout)
        .map_err(|e| anyhow::anyhow!("could not parse `chump gap list --json` output: {e}"))
}

// ── store-over-API canonical SQLite read endpoints (RESILIENT-1700) ──────────

/// Canonical SQLite `gaps` column order for `GET /api/store/gaps` and
/// `GET /api/store/gaps/{id}` (RESILIENT-1700).
pub const CANONICAL_GAP_COLUMNS: &[&str] = &[
    "id",
    "title",
    "description",
    "domain",
    "priority",
    "status",
    "effort",
    "skills_required",
    "acceptance_criteria",
    "depends_on",
    "parent_id",
    "notes",
    "closed_pr",
    "closed_date",
    "created_at",
];

/// Canonical gap row serialized in the exact 15-column declaration order so
/// `GET /api/store/gaps?order=id` is byte-identical to
/// `sqlite3 -json state.db "SELECT id, title, description, domain, priority, status, effort, skills_required, acceptance_criteria, depends_on, parent_id, notes, closed_pr, closed_date, created_at FROM gaps ORDER BY id ASC"`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct CanonicalGapRow {
    pub id: serde_json::Value,
    pub title: serde_json::Value,
    pub description: serde_json::Value,
    pub domain: serde_json::Value,
    pub priority: serde_json::Value,
    pub status: serde_json::Value,
    pub effort: serde_json::Value,
    pub skills_required: serde_json::Value,
    pub acceptance_criteria: serde_json::Value,
    pub depends_on: serde_json::Value,
    pub parent_id: serde_json::Value,
    pub notes: serde_json::Value,
    pub closed_pr: serde_json::Value,
    pub closed_date: serde_json::Value,
    pub created_at: serde_json::Value,
}

fn sqlite_val_to_json(v: rusqlite::types::ValueRef<'_>) -> serde_json::Value {
    match v {
        rusqlite::types::ValueRef::Null => serde_json::Value::Null,
        rusqlite::types::ValueRef::Integer(i) => serde_json::Value::from(i),
        rusqlite::types::ValueRef::Real(f) => serde_json::Number::from_f64(f)
            .map(serde_json::Value::Number)
            .unwrap_or(serde_json::Value::Null),
        rusqlite::types::ValueRef::Text(t) => {
            serde_json::Value::String(String::from_utf8_lossy(t).into_owned())
        }
        rusqlite::types::ValueRef::Blob(b) => {
            serde_json::Value::String(String::from_utf8_lossy(b).into_owned())
        }
    }
}

fn row_to_canonical_gap(r: &rusqlite::Row<'_>) -> rusqlite::Result<CanonicalGapRow> {
    Ok(CanonicalGapRow {
        id: sqlite_val_to_json(r.get_ref(0)?),
        title: sqlite_val_to_json(r.get_ref(1)?),
        description: sqlite_val_to_json(r.get_ref(2)?),
        domain: sqlite_val_to_json(r.get_ref(3)?),
        priority: sqlite_val_to_json(r.get_ref(4)?),
        status: sqlite_val_to_json(r.get_ref(5)?),
        effort: sqlite_val_to_json(r.get_ref(6)?),
        skills_required: sqlite_val_to_json(r.get_ref(7)?),
        acceptance_criteria: sqlite_val_to_json(r.get_ref(8)?),
        depends_on: sqlite_val_to_json(r.get_ref(9)?),
        parent_id: sqlite_val_to_json(r.get_ref(10)?),
        notes: sqlite_val_to_json(r.get_ref(11)?),
        closed_pr: sqlite_val_to_json(r.get_ref(12)?),
        closed_date: sqlite_val_to_json(r.get_ref(13)?),
        created_at: sqlite_val_to_json(r.get_ref(14)?),
    })
}

/// Resolve the SQLite `state.db` path for store-over-API reads:
/// 1. `CHUMP_STATE_DB` when set and non-empty (via `chump_store_path`),
/// 2. `<repo_root>/.chump/state.db` or `<repo_root>/state.db` when present on disk,
/// 3. `chump_store_path::state_db_path(repo_root)`.
pub fn resolve_state_db_path(repo_root: &Path) -> std::path::PathBuf {
    if std::env::var(chump_store_path::STATE_DB_ENV)
        .ok()
        .map(|s| !s.trim().is_empty())
        .unwrap_or(false)
    {
        return chump_store_path::state_db_path(repo_root);
    }
    let dot_chump = repo_root.join(".chump").join("state.db");
    if dot_chump.is_file() {
        return dot_chump;
    }
    let direct = repo_root.join("state.db");
    if direct.is_file() {
        return direct;
    }
    chump_store_path::state_db_path(repo_root)
}

fn existing_gap_columns(
    conn: &rusqlite::Connection,
) -> anyhow::Result<std::collections::BTreeSet<String>> {
    let mut stmt = conn.prepare("PRAGMA table_info(gaps)")?;
    let cols = stmt
        .query_map([], |r| r.get::<_, String>(1))?
        .collect::<std::result::Result<std::collections::BTreeSet<String>, _>>()?;
    Ok(cols)
}

fn canonical_select_list(existing: &std::collections::BTreeSet<String>) -> String {
    CANONICAL_GAP_COLUMNS
        .iter()
        .map(|col| {
            if existing.contains(*col) {
                (*col).to_string()
            } else {
                format!("NULL AS {col}")
            }
        })
        .collect::<Vec<_>>()
        .join(", ")
}

/// Query canonical `gaps` rows from `state.db` (RESILIENT-1700), supporting
/// optional `?status=`, `?priority=`, `?domain=`, `?limit=`, and
/// `?order=id|priority` parameters.
pub fn query_store_gaps(
    repo_root: &Path,
    status: Option<&str>,
    priority: Option<&str>,
    domain: Option<&str>,
    limit: Option<usize>,
    order: Option<&str>,
) -> anyhow::Result<Vec<CanonicalGapRow>> {
    let db_path = resolve_state_db_path(repo_root);
    if !db_path.is_file() {
        return Ok(Vec::new());
    }
    let conn = rusqlite::Connection::open_with_flags(
        &db_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    let existing = existing_gap_columns(&conn)?;
    if existing.is_empty() {
        return Ok(Vec::new());
    }
    let select_cols = canonical_select_list(&existing);
    let sql = format!("SELECT {select_cols} FROM gaps ORDER BY id ASC");
    let mut stmt = conn.prepare(&sql)?;
    let iter = stmt.query_map([], row_to_canonical_gap)?;

    let mut rows: Vec<CanonicalGapRow> = Vec::new();
    for item in iter {
        let row = item?;
        if let Some(s) = status {
            let gs = row.status.as_str().unwrap_or("");
            if !status_matches(gs, s) {
                continue;
            }
        }
        if let Some(p) = priority {
            let gp = row.priority.as_str().unwrap_or("");
            if !priority_matches(gp, p) {
                continue;
            }
        }
        if let Some(d) = domain {
            let gd = row.domain.as_str().unwrap_or("");
            if !domain_matches(gd, d) {
                continue;
            }
        }
        rows.push(row);
    }

    if order
        .map(|o| o.trim().eq_ignore_ascii_case("priority"))
        .unwrap_or(false)
    {
        rows.sort_by(|a, b| {
            let pa = a.priority.as_str().map(priority_rank).unwrap_or(99);
            let pb = b.priority.as_str().map(priority_rank).unwrap_or(99);
            pa.cmp(&pb)
                .then_with(|| a.id.as_str().unwrap_or("").cmp(b.id.as_str().unwrap_or("")))
        });
    }

    if let Some(lim) = limit {
        rows.truncate(lim);
    }

    Ok(rows)
}

/// Format a slice of [`CanonicalGapRow`] into the exact `[{row},\n{row}]\n`
/// representation produced by `sqlite3 -json` (RESILIENT-1700).
pub fn format_sqlite_json_array(rows: &[CanonicalGapRow]) -> String {
    if rows.is_empty() {
        return "[]\n".to_string();
    }
    let items: Vec<String> = rows
        .iter()
        .filter_map(|r| serde_json::to_string(r).ok())
        .collect();
    format!("[{}]\n", items.join(",\n"))
}

/// Query a single canonical gap row by `id` from `state.db` (RESILIENT-1700).
pub fn query_store_gap_by_id(
    repo_root: &Path,
    gap_id: &str,
) -> anyhow::Result<Option<CanonicalGapRow>> {
    let db_path = resolve_state_db_path(repo_root);
    if !db_path.is_file() {
        return Ok(None);
    }
    let conn = rusqlite::Connection::open_with_flags(
        &db_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    let existing = existing_gap_columns(&conn)?;
    if existing.is_empty() {
        return Ok(None);
    }
    let select_cols = canonical_select_list(&existing);
    let sql = format!("SELECT {select_cols} FROM gaps WHERE id = ?1 LIMIT 1");
    let mut stmt = conn.prepare(&sql)?;
    let mut rows = stmt.query_map(rusqlite::params![gap_id], row_to_canonical_gap)?;
    match rows.next() {
        Some(Ok(row)) => Ok(Some(row)),
        Some(Err(e)) => Err(e.into()),
        None => Ok(None),
    }
}

// ── RESILIENT-2254: batphone picker + claim (hub binary) ────────────────────
//
// RESILIENT-1013 shipped `GET /api/gaps/next` + `POST /api/gap/claim/{id}`
// into `src/web_server.rs` (loopback-only `chump serve`), but the hub runs
// this binary on :7070. These are the same routes, reading/writing the
// canonical `state.db` leases table directly.

/// Default lease TTL for a remote claim (override: `CHUMP_GAP_CLAIM_TTL_SECS`).
pub const REMOTE_CLAIM_TTL_SECS: i64 = 7200;

fn unix_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn effort_rank(e: &str) -> u8 {
    match e.trim().to_ascii_lowercase().as_str() {
        "xs" => 0,
        "s" => 1,
        "m" => 2,
        "l" => 3,
        "xl" => 4,
        _ => 9,
    }
}

fn csv_filter(v: Option<&str>) -> Option<Vec<String>> {
    v.map(|s| {
        s.split(',')
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
            .collect::<Vec<_>>()
    })
    .filter(|v| !v.is_empty())
}

/// Pick the single highest-priority claimable gap (open, no live lease).
/// Returns `{"gap": {...}|null}` — the shape `worker.sh` parses.
pub fn pick_next_gap(
    repo_root: &Path,
    domain: Option<&str>,
    priority: Option<&str>,
    effort: Option<&str>,
) -> anyhow::Result<serde_json::Value> {
    let db_path = resolve_state_db_path(repo_root);
    if !db_path.is_file() {
        return Ok(serde_json::json!({ "gap": null }));
    }
    let conn = rusqlite::Connection::open_with_flags(
        &db_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    let now = unix_now();
    let has_gap_prs: bool = conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='gap_prs' LIMIT 1",
            [],
            |_| Ok(true),
        )
        .unwrap_or(false);
    let sql = if has_gap_prs {
        "SELECT id, title, domain, priority, effort, status, \
                COALESCE(acceptance_criteria,''), COALESCE(created_at,0) \
         FROM gaps \
         WHERE status='open' \
           AND id NOT IN (SELECT gap_id FROM leases WHERE expires_at > ?1) \
           AND id NOT IN (SELECT gap_id FROM gap_prs WHERE state = 'open')"
    } else {
        "SELECT id, title, domain, priority, effort, status, \
                COALESCE(acceptance_criteria,''), COALESCE(created_at,0) \
         FROM gaps \
         WHERE status='open' \
           AND id NOT IN (SELECT gap_id FROM leases WHERE expires_at > ?1)"
    };
    let mut stmt = conn.prepare(sql)?;
    let prios = csv_filter(priority);
    let efforts = csv_filter(effort);
    type Row = (String, String, String, String, String, String, String, i64);
    let mut rows: Vec<Row> = stmt
        .query_map(rusqlite::params![now], |r| -> rusqlite::Result<Row> {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
                r.get(7)?,
            ))
        })?
        .filter_map(|r| r.ok())
        .filter(|g| {
            domain
                .map(|d| d.trim().is_empty() || g.2.eq_ignore_ascii_case(d.trim()))
                .unwrap_or(true)
        })
        .filter(|g| {
            prios
                .as_ref()
                .map(|ps| ps.iter().any(|p| priority_matches(&g.3, p)))
                .unwrap_or(true)
        })
        .filter(|g| {
            efforts
                .as_ref()
                .map(|es| es.iter().any(|e| e.eq_ignore_ascii_case(g.4.trim())))
                .unwrap_or(true)
        })
        .collect();
    rows.sort_by(|a, b| {
        priority_rank(&a.3)
            .cmp(&priority_rank(&b.3))
            .then(effort_rank(&a.4).cmp(&effort_rank(&b.4)))
            .then(b.7.cmp(&a.7))
    });
    let next = rows.into_iter().next().map(|g| {
        let ac_count = serde_json::from_str::<Vec<serde_json::Value>>(&g.6)
            .map(|v| v.len())
            .unwrap_or(0);
        let title: String = g.1.chars().take(200).collect();
        serde_json::json!({
            "id": g.0,
            "title": title,
            "domain": g.2,
            "priority": g.3,
            "effort": g.4,
            "status": g.5,
            "acceptance_criteria_count": ac_count,
        })
    });
    Ok(serde_json::json!({ "gap": next }))
}

/// Atomically claim `gap_id` for `session_id` in the canonical `leases` table.
/// Returns the worker.sh-compatible JSON; `status` is `claimed`, `blocked`,
/// or `not_found`.
pub fn claim_gap(
    repo_root: &Path,
    gap_id: &str,
    session_id: &str,
    ttl_secs: i64,
) -> anyhow::Result<serde_json::Value> {
    let db_path = resolve_state_db_path(repo_root);
    if !db_path.is_file() {
        return Ok(serde_json::json!({"status": "not_found", "error": "gap store not found"}));
    }
    let mut conn = rusqlite::Connection::open(&db_path)?;
    conn.busy_timeout(std::time::Duration::from_secs(10))?;
    let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let status: Option<String> = tx
        .query_row(
            "SELECT status FROM gaps WHERE id=?1",
            rusqlite::params![gap_id],
            |r| r.get(0),
        )
        .ok();
    let Some(status) = status else {
        return Ok(serde_json::json!({
            "error": "Gap not found in registry", "status": "not_found"
        }));
    };
    if status != "open" {
        return Ok(serde_json::json!({
            "error": "Gap is already closed or done", "status": "blocked"
        }));
    }
    let now = unix_now();
    let other: Option<String> = tx
        .query_row(
            "SELECT session_id FROM leases WHERE gap_id=?1 AND expires_at>?2 AND session_id!=?3",
            rusqlite::params![gap_id, now, session_id],
            |r| r.get(0),
        )
        .ok();
    if let Some(o) = other {
        return Ok(serde_json::json!({
            "error": format!("Gap already claimed by session {o}"), "status": "blocked"
        }));
    }
    // CREDIBLE-160 single-session: one live lease per session.
    let held: Option<String> = tx
        .query_row(
            "SELECT gap_id FROM leases WHERE session_id=?1 AND expires_at>?2 AND gap_id!=?3",
            rusqlite::params![session_id, now, gap_id],
            |r| r.get(0),
        )
        .ok();
    if let Some(h) = held {
        return Ok(serde_json::json!({
            "error": format!("Session already holds a live lease on {h}"), "status": "blocked"
        }));
    }
    let wt = format!("/tmp/chump-{gap_id}");
    tx.execute(
        "INSERT INTO leases(session_id,gap_id,worktree,expires_at) VALUES(?1,?2,?3,?4) \
         ON CONFLICT(session_id) DO UPDATE SET gap_id=excluded.gap_id, \
             worktree=excluded.worktree, expires_at=excluded.expires_at",
        rusqlite::params![session_id, gap_id, wt, now + ttl_secs],
    )?;
    tx.commit()?;
    Ok(serde_json::json!({
        "gap_id": gap_id,
        "status": "claimed",
        "session_id": session_id,
        "worktree_path": wt,
        "expires_at": now + ttl_secs,
    }))
}

/// Read-only remote preflight against the canonical hub `state.db`
/// (RESILIENT-2285). Mirrors `GapStore::preflight` and `claim_gap`: returns
/// `not_found`, `done`, `claimed` (+ `session_id`), or `available`.
pub fn preflight_gap(repo_root: &Path, gap_id: &str) -> anyhow::Result<serde_json::Value> {
    use rusqlite::OptionalExtension;

    let db_path = resolve_state_db_path(repo_root);
    if !db_path.is_file() {
        return Ok(serde_json::json!({"result": "not_found"}));
    }
    let conn = rusqlite::Connection::open_with_flags(
        &db_path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    let status: Option<String> = conn
        .query_row(
            "SELECT status FROM gaps WHERE id=?1",
            rusqlite::params![gap_id],
            |r| r.get(0),
        )
        .optional()?;
    let Some(status) = status else {
        return Ok(serde_json::json!({"result": "not_found"}));
    };
    let norm = status.trim().to_ascii_lowercase();
    if matches!(
        norm.as_str(),
        "done" | "shipped" | "superseded" | "already_satisfied" | "closed"
    ) {
        return Ok(serde_json::json!({"result": "done"}));
    }
    if norm != "open" {
        return Ok(serde_json::json!({
            "result": "claimed",
            "session_id": format!("status:{norm}"),
        }));
    }
    let now = unix_now();
    let holder: Option<String> = conn
        .query_row(
            "SELECT session_id FROM leases WHERE gap_id=?1 AND expires_at>?2 LIMIT 1",
            rusqlite::params![gap_id, now],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(session_id) = holder {
        return Ok(serde_json::json!({"result": "claimed", "session_id": session_id}));
    }
    Ok(serde_json::json!({"result": "available"}))
}

/// Atomically mark `gap_id` closed (`already_satisfied`, `superseded`, or `closed`)
/// in the canonical hub `state.db`, appending an audit reason to `notes` and clearing any
/// active lease so already-shipped external-repo gaps never spin in `noop_dedup` loops.
///
/// **INFRA-402 / CREDIBLE-1496 guard:** `done` is NOT allowed here. The only way to mark
/// a gap done is through `chump gap ship --closed-pr N`, which enforces the receipt gate
/// that refuses gaps without a numeric closed_pr that resolves to a landing receipt.
/// This endpoint (`POST /api/gap/close`) is for muscle nodes to auto-close already-shipped
/// external-repo work, not for arbitrary done-marking.
pub fn close_gap(
    repo_root: &Path,
    gap_id: &str,
    status: &str,
    reason: &str,
    closed_pr: Option<i64>,
) -> anyhow::Result<serde_json::Value> {
    let norm = status.trim().to_ascii_lowercase();
    if !matches!(norm.as_str(), "already_satisfied" | "superseded" | "closed") {
        return Ok(serde_json::json!({
            "status": "invalid",
            "error": format!("unsupported close status: {status}")
        }));
    }
    let db_path = resolve_state_db_path(repo_root);
    if !db_path.is_file() {
        return Ok(serde_json::json!({"status": "not_found", "error": "gap store not found"}));
    }
    let mut conn = rusqlite::Connection::open(&db_path)?;
    conn.busy_timeout(std::time::Duration::from_secs(10))?;
    let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let existing: Option<(String, String)> = tx
        .query_row(
            "SELECT status, COALESCE(notes, '') FROM gaps WHERE id=?1",
            rusqlite::params![gap_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .ok();
    let Some((prev_status, prev_notes)) = existing else {
        return Ok(serde_json::json!({
            "status": "not_found",
            "error": "Gap not found in registry"
        }));
    };
    let prev_norm = prev_status.trim().to_ascii_lowercase();
    if prev_norm != "open" {
        return Ok(serde_json::json!({
            "gap_id": gap_id,
            "previous_status": prev_status,
            "status": "refused",
            "error": format!(
                "refusing to close non-open gap (status={prev_status}); done/terminal gaps cannot be overwritten via /api/gap/close (INFRA-456)"
            )
        }));
    }
    let clean_reason = reason.trim();
    let new_notes = if clean_reason.is_empty() {
        prev_notes
    } else if prev_notes.trim().is_empty() {
        clean_reason.to_string()
    } else if prev_notes.contains(clean_reason) {
        prev_notes
    } else {
        format!("{prev_notes}\n{clean_reason}")
    };
    let closed_date = chrono::Utc::now().format("%Y-%m-%d").to_string();
    tx.execute(
        "UPDATE gaps SET status=?1, notes=?2, closed_pr=COALESCE(?3, closed_pr), \
         closed_date=CASE WHEN COALESCE(closed_date,'')='' THEN ?4 ELSE closed_date END \
         WHERE id=?5",
        rusqlite::params![norm, new_notes, closed_pr, closed_date, gap_id],
    )?;
    let _ = tx.execute(
        "DELETE FROM leases WHERE gap_id=?1",
        rusqlite::params![gap_id],
    );
    tx.commit()?;
    Ok(serde_json::json!({
        "gap_id": gap_id,
        "previous_status": prev_status,
        "status": norm,
        "closed_pr": closed_pr,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    struct EnvGuard {
        key: &'static str,
        old_value: Option<String>,
    }

    impl EnvGuard {
        fn new(key: &'static str) -> Self {
            let old_value = std::env::var(key).ok();
            std::env::remove_var(key);
            EnvGuard { key, old_value }
        }
    }

    impl Drop for EnvGuard {
        fn drop(&mut self) {
            if let Some(value) = &self.old_value {
                std::env::set_var(self.key, value);
            } else {
                std::env::remove_var(self.key);
            }
        }
    }

    #[test]
    fn gap_ship_invocation_detected_infra_9685() {
        assert!(is_gap_ship_invocation(&["gap", "ship", "X-1"]));
        assert!(!is_gap_ship_invocation(&["gap", "set", "X-1"]));
        assert!(!is_gap_ship_invocation(&["gap"]));
        // Mutant: dropping the args[0]=="gap" check would match this.
        assert!(!is_gap_ship_invocation(&["foo", "ship", "X-1"]));
    }

    fn stale_skip_env(cmd: &Command) -> Option<Option<String>> {
        cmd.get_envs()
            .find(|(k, _)| *k == std::ffi::OsStr::new("CHUMP_GAP_SHIP_SKIP_STALE_CHECK"))
            .map(|(_, v)| v.map(|v| v.to_string_lossy().into_owned()))
    }

    #[test]
    fn build_chump_command_sets_stale_skip_env_only_for_gap_ship_infra_9685() {
        let chump = Path::new("/nonexistent/chump");
        let root = Path::new("/tmp");
        // The CLI checks for exactly "1"; any other value silently re-arms the gate.
        let ship = build_chump_command(chump, root, &["gap", "ship", "X-1", "--closed-pr", "7"]);
        assert_eq!(stale_skip_env(&ship), Some(Some("1".to_string())));
        let set = build_chump_command(chump, root, &["gap", "set", "X-1"]);
        assert_eq!(stale_skip_env(&set), None);
        let other = build_chump_command(chump, root, &["foo", "ship", "X-1"]);
        assert_eq!(stale_skip_env(&other), None);
    }

    #[test]
    fn append_ship_args_forwards_external_repo_and_omits_when_none() {
        let with_ext: GapWriteRequest = serde_json::from_str(
            r#"{"op":"ship","gap_id":"INFRA-9616","closed_pr":42,"session":"s1","external_repo":"repairman29/froogle"}"#,
        )
        .unwrap();
        let mut args = vec!["gap".into(), "ship".into(), "INFRA-9616".into()];
        append_ship_args(&mut args, &with_ext);
        assert_eq!(
            args,
            vec![
                "gap",
                "ship",
                "INFRA-9616",
                "--closed-pr",
                "42",
                "--session",
                "s1",
                "--external-repo",
                "repairman29/froogle",
            ]
        );

        let without_ext: GapWriteRequest =
            serde_json::from_str(r#"{"op":"ship","gap_id":"INFRA-9616"}"#).unwrap();
        let mut args_none = vec!["gap".into(), "ship".into(), "INFRA-9616".into()];
        append_ship_args(&mut args_none, &without_ext);
        assert_eq!(args_none, vec!["gap", "ship", "INFRA-9616"]);
    }

    #[test]
    fn append_reserve_args_includes_mode_d_when_external_repo_set() {
        let with_ext: GapWriteRequest = serde_json::from_str(
            r#"{"op":"reserve","domain":"INFRA","title":"test","external_repo":"repairman29/froogle"}"#,
        )
        .unwrap();
        let mut args = vec!["gap".into(), "reserve".into()];
        append_reserve_args(&mut args, &with_ext);
        assert!(
            args.contains(&"--external-repo".to_string()),
            "missing --external-repo"
        );
        assert!(
            args.contains(&"repairman29/froogle".to_string()),
            "missing repo value"
        );
        assert!(
            args.contains(&"--mode-d".to_string()),
            "missing --mode-d flag (INFRA-2170)"
        );
    }

    #[test]
    fn append_reserve_args_omits_mode_d_when_no_external_repo() {
        let no_ext: GapWriteRequest =
            serde_json::from_str(r#"{"op":"reserve","domain":"INFRA","title":"test"}"#).unwrap();
        let mut args = vec!["gap".into(), "reserve".into()];
        append_reserve_args(&mut args, &no_ext);
        assert!(
            !args.contains(&"--external-repo".to_string()),
            "should not have --external-repo"
        );
        assert!(
            !args.contains(&"--mode-d".to_string()),
            "should not have --mode-d without external_repo"
        );
    }

    #[test]
    fn append_reserve_args_omits_mode_d_for_blank_external_repo() {
        let blank_ext: GapWriteRequest = serde_json::from_str(
            r#"{"op":"reserve","domain":"INFRA","title":"test","external_repo":"   "}"#,
        )
        .unwrap();
        let mut args = vec!["gap".into(), "reserve".into()];
        append_reserve_args(&mut args, &blank_ext);
        assert!(
            !args.contains(&"--external-repo".to_string()),
            "blank external_repo should not emit --external-repo"
        );
        assert!(
            !args.contains(&"--mode-d".to_string()),
            "blank external_repo should not emit --mode-d"
        );
    }

    #[test]
    fn unknown_mode_d_error_detection_and_strip_helper() {
        assert!(is_unknown_mode_d_error(
            r#"`chump gap reserve --external-repo a/b --mode-d` failed: chump gap reserve: unknown flag "--mode-d""#
        ));
        assert!(is_unknown_mode_d_error("unknown flag --mode-d"));
        assert!(!is_unknown_mode_d_error(
            r#"chump gap reserve: unknown flag "--worktree""#
        ));
        assert!(!is_unknown_mode_d_error(
            "chump gap reserve: --external-repo a/b requires a Mode-D marker (--mode-d); refusing"
        ));

        let original: Vec<String> = [
            "gap",
            "reserve",
            "--domain",
            "INFRA",
            "--external-repo",
            "acme/widget",
            "--mode-d",
        ]
        .iter()
        .map(|s| s.to_string())
        .collect();
        let stripped = strip_mode_d_flag(&original);
        assert_eq!(
            stripped,
            vec![
                "gap",
                "reserve",
                "--domain",
                "INFRA",
                "--external-repo",
                "acme/widget",
            ]
        );
    }

    #[test]
    fn empty_set_message_names_received_fields() {
        let req: GapWriteRequest =
            serde_json::from_str(r#"{"op":"set","gap_id":"INFRA-1","note":"x","source":"holler"}"#)
                .unwrap();
        let mut args = vec![];
        assert!(!append_set_args(&mut args, &req));
        let msg = empty_set_message(&req);
        assert!(
            msg.contains("received fields: [op, gap_id, note, source]"),
            "{msg}"
        );
        assert!(msg.contains("unrecognised: [note, source]"), "{msg}");
    }

    #[test]
    fn is_valid_op_allows_only_the_allowlisted_ops() {
        assert!(is_valid_op("reserve"));
        assert!(is_valid_op("set"));
        assert!(is_valid_op("ship"));
        assert!(is_valid_op("link-pr"));
        assert!(!is_valid_op("delete"));
        assert!(!is_valid_op(""));
        assert!(!is_valid_op("RESERVE")); // case-sensitive at this layer; execute_gap_write lowercases first
    }

    // INFRA-9617: op=link-pr requires gap_id, pr_number, and head_sha before
    // ever shelling out — same caller-error-before-shell-out discipline as
    // reserve/set/ship above.
    #[test]
    fn execute_gap_write_link_pr_requires_gap_id_pr_number_and_sha() {
        let missing_gap_id = GapWriteRequest {
            op: "link-pr".into(),
            pr_number: Some(42),
            head_sha: Some("abc123".into()),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), missing_gap_id).unwrap_err();
        assert!(err.to_string().contains("gap_id"), "{err}");

        let missing_pr_number = GapWriteRequest {
            op: "link-pr".into(),
            gap_id: Some("INFRA-1".into()),
            head_sha: Some("abc123".into()),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), missing_pr_number).unwrap_err();
        assert!(err.to_string().contains("pr_number"), "{err}");

        let missing_sha = GapWriteRequest {
            op: "link-pr".into(),
            gap_id: Some("INFRA-1".into()),
            pr_number: Some(42),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), missing_sha).unwrap_err();
        assert!(err.to_string().contains("head_sha"), "{err}");
    }

    #[test]
    fn execute_gap_write_rejects_bad_op_before_shelling_out() {
        let req = GapWriteRequest {
            op: "delete".into(),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), req).unwrap_err();
        assert!(err.to_string().contains("unsupported op"));
    }

    #[test]
    fn execute_gap_write_reserve_requires_domain_and_title() {
        let req = GapWriteRequest {
            op: "reserve".into(),
            title: Some("t".into()),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), req).unwrap_err();
        assert!(err.to_string().contains("domain"));
    }

    #[test]
    fn execute_gap_write_set_requires_gap_id_and_a_field() {
        let req = GapWriteRequest {
            op: "set".into(),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), req).unwrap_err();
        assert!(err.to_string().contains("gap_id"));
    }

    #[test]
    fn execute_gap_write_ship_requires_gap_id() {
        let req = GapWriteRequest {
            op: "ship".into(),
            ..Default::default()
        };
        let err = execute_gap_write(Path::new("/nonexistent"), req).unwrap_err();
        assert!(err.to_string().contains("gap_id"));
    }

    #[test]
    fn append_set_args_preserves_nontrivial_mutation_fields() {
        let req = GapWriteRequest {
            title: Some("new title".into()),
            depends_on: Some("INFRA-1,INFRA-2".into()),
            add_note: Some("operator note".into()),
            closed_pr: Some(42),
            artifact_type: Some("design".into()),
            ..Default::default()
        };
        let mut args = vec!["gap".into(), "set".into(), "INFRA-9".into()];

        assert!(append_set_args(&mut args, &req));
        assert_eq!(
            args,
            vec![
                "gap",
                "set",
                "INFRA-9",
                "--title",
                "new title",
                "--depends-on",
                "INFRA-1,INFRA-2",
                "--add-note",
                "operator note",
                "--closed-pr",
                "42",
                "--artifact-type",
                "design",
            ]
        );
    }

    // RESILIENT-1030: the evidence gate must forward real evidence when
    // given, and otherwise exempt the (already bearer-authed) dispatch via
    // `--no-evidence-required` instead of letting P0/P1 RESILIENT/MISSION/
    // CREDIBLE reserves 500 against the CREDIBLE-107 CLI gate.
    #[test]
    fn evidence_gate_forwards_real_evidence_when_present() {
        let args = evidence_gate_args(Some("COMMAND/OUTPUT/THEORY/ALT"));
        assert_eq!(args, vec!["--evidence", "COMMAND/OUTPUT/THEORY/ALT"]);
    }

    #[test]
    fn evidence_gate_exempts_authed_dispatch_when_absent() {
        assert_eq!(evidence_gate_args(None), vec!["--no-evidence-required"]);
        assert_eq!(evidence_gate_args(Some("")), vec!["--no-evidence-required"]);
        assert_eq!(
            evidence_gate_args(Some("   ")),
            vec!["--no-evidence-required"]
        );
    }

    #[test]
    fn parse_gap_list_json_accepts_a_valid_array() {
        let parsed = parse_gap_list_json(r#"[{"id":"RESILIENT-1","status":"open"}]"#).unwrap();
        assert_eq!(parsed[0]["id"], "RESILIENT-1");
    }

    #[test]
    fn parse_gap_list_json_rejects_garbage() {
        let err = parse_gap_list_json("not json").unwrap_err();
        assert!(err.to_string().contains("could not parse"));
    }

    #[test]
    fn priority_rank_orders_p0_through_p3_and_critical_through_low() {
        assert_eq!(priority_rank("P0"), 0);
        assert_eq!(priority_rank("critical"), 0);
        assert_eq!(priority_rank("P1"), 1);
        assert_eq!(priority_rank("high"), 1);
        assert_eq!(priority_rank("P2"), 2);
        assert_eq!(priority_rank("medium"), 2);
        assert_eq!(priority_rank("P3"), 3);
        assert_eq!(priority_rank("low"), 3);
        assert!(priority_rank("P0") < priority_rank("P1"));
        assert!(priority_rank("P1") < priority_rank("P2"));
        assert!(priority_rank("P2") < priority_rank("P3"));
        assert!(priority_rank("critical") < priority_rank("high"));
        assert!(priority_rank("high") < priority_rank("medium"));
        assert!(priority_rank("medium") < priority_rank("low"));
    }

    #[test]
    fn sort_and_filter_gaps_value_sorts_p0_first_and_honors_filters() {
        let raw = serde_json::json!([
            {"id": "INFRA-100", "priority": "P2", "status": "open", "domain": "INFRA"},
            {"id": "INFRA-200", "priority": "P0", "status": "open", "domain": "INFRA"},
            {"id": "INFRA-300", "priority": "high", "status": "open", "domain": "INFRA"},
            {"id": "INFRA-400", "priority": "critical", "status": "done", "domain": "INFRA"}
        ]);

        // Default open filter: drops INFRA-400 (done) and orders P0 < high(P1) < P2.
        let sorted = sort_and_filter_gaps_value(raw.clone(), Some("open"), None, None);
        let arr = sorted.as_array().unwrap();
        let ids: Vec<&str> = arr.iter().map(|g| g["id"].as_str().unwrap()).collect();
        assert_eq!(ids, vec!["INFRA-200", "INFRA-300", "INFRA-100"]);

        // Priority filter ?priority=P0 returns only P0 / critical open gaps.
        let p0_only = sort_and_filter_gaps_value(raw.clone(), Some("open"), Some("P0"), None);
        let p0_arr = p0_only.as_array().unwrap();
        assert_eq!(p0_arr.len(), 1);
        assert_eq!(p0_arr[0]["id"], "INFRA-200");

        // Status filter ?status=done&priority=P0 matches critical (rank 0) done gap.
        let done_p0 = sort_and_filter_gaps_value(raw, Some("done"), Some("P0"), None);
        let done_arr = done_p0.as_array().unwrap();
        assert_eq!(done_arr.len(), 1);
        assert_eq!(done_arr[0]["id"], "INFRA-400");
    }

    #[test]
    fn query_store_gaps_and_by_id_match_canonical_sqlite_rows_resilient_1700() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");

        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).expect("create .chump");
        let db_path = chump_dir.join("state.db");
        let conn = rusqlite::Connection::open(&db_path).expect("open db");
        conn.execute_batch(
            "CREATE TABLE gaps (
                id TEXT PRIMARY KEY,
                title TEXT,
                description TEXT,
                domain TEXT,
                priority TEXT,
                status TEXT,
                effort TEXT,
                skills_required TEXT,
                acceptance_criteria TEXT,
                depends_on TEXT,
                parent_id TEXT,
                notes TEXT,
                closed_pr INTEGER,
                closed_date TEXT,
                created_at INTEGER
            );
            INSERT INTO gaps VALUES
                ('INFRA-200', 'Beta gap', 'beta desc', 'INFRA', 'P0', 'open', 's', 'rust', '[\"ac1\"]', '[]', NULL, 'note2', NULL, '', 1778700200),
                ('INFRA-100', 'Alpha gap', 'alpha desc', 'INFRA', 'P2', 'open', 'm', '', '[\"ac1\",\"ac2\"]', '[\"INFRA-200\"]', 'RESILIENT-1691', 'note1', NULL, '', 1778700100),
                ('RESILIENT-050', 'Gamma gap', 'gamma desc', 'RESILIENT', 'P1', 'done', 'xs', '', '[]', '[]', NULL, '', 42, '2026-10-25', 1778700050);",
        )
        .expect("seed gaps");
        drop(conn);

        // 1. order=id returns deterministic ORDER BY id ASC matching canonical SQLite schema.
        let rows = query_store_gaps(tmp.path(), None, None, None, None, Some("id"))
            .expect("query_store_gaps");
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].id, serde_json::json!("INFRA-100"));
        assert_eq!(rows[1].id, serde_json::json!("INFRA-200"));
        assert_eq!(rows[2].id, serde_json::json!("RESILIENT-050"));
        assert_eq!(rows[0].parent_id, serde_json::json!("RESILIENT-1691"));
        assert_eq!(rows[1].parent_id, serde_json::Value::Null);
        assert_eq!(rows[2].closed_pr, serde_json::json!(42));

        // Verify serialized JSON has exact field order and sqlite3 -json row formatting.
        let json_str = format_sqlite_json_array(&rows);
        let expected = concat!(
            "[{\"id\":\"INFRA-100\",\"title\":\"Alpha gap\",\"description\":\"alpha desc\",\"domain\":\"INFRA\",\"priority\":\"P2\",\"status\":\"open\",\"effort\":\"m\",\"skills_required\":\"\",\"acceptance_criteria\":\"[\\\"ac1\\\",\\\"ac2\\\"]\",\"depends_on\":\"[\\\"INFRA-200\\\"]\",\"parent_id\":\"RESILIENT-1691\",\"notes\":\"note1\",\"closed_pr\":null,\"closed_date\":\"\",\"created_at\":1778700100},\n",
            "{\"id\":\"INFRA-200\",\"title\":\"Beta gap\",\"description\":\"beta desc\",\"domain\":\"INFRA\",\"priority\":\"P0\",\"status\":\"open\",\"effort\":\"s\",\"skills_required\":\"rust\",\"acceptance_criteria\":\"[\\\"ac1\\\"]\",\"depends_on\":\"[]\",\"parent_id\":null,\"notes\":\"note2\",\"closed_pr\":null,\"closed_date\":\"\",\"created_at\":1778700200},\n",
            "{\"id\":\"RESILIENT-050\",\"title\":\"Gamma gap\",\"description\":\"gamma desc\",\"domain\":\"RESILIENT\",\"priority\":\"P1\",\"status\":\"done\",\"effort\":\"xs\",\"skills_required\":\"\",\"acceptance_criteria\":\"[]\",\"depends_on\":\"[]\",\"parent_id\":null,\"notes\":\"\",\"closed_pr\":42,\"closed_date\":\"2026-10-25\",\"created_at\":1778700050}]\n"
        );
        assert_eq!(json_str, expected);

        // 2. Filters + order=priority + limit.
        let open_by_prio = query_store_gaps(
            tmp.path(),
            Some("open"),
            None,
            Some("INFRA"),
            Some(1),
            Some("priority"),
        )
        .expect("filtered query");
        assert_eq!(open_by_prio.len(), 1);
        assert_eq!(open_by_prio[0].id, serde_json::json!("INFRA-200"));

        // 3. Single gap lookup by ID.
        let single = query_store_gap_by_id(tmp.path(), "INFRA-100")
            .expect("query by id")
            .expect("gap exists");
        assert_eq!(single, rows[0]);

        let missing = query_store_gap_by_id(tmp.path(), "DOES-NOT-EXIST").expect("query missing");
        assert!(missing.is_none());
    }

    #[test]
    fn pick_and_claim_write_lease_row_resilient_2254() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");

        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
                worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
             INSERT INTO gaps VALUES ('A-1','a','', 'A','P2','open','s','','[\"x\"]','[]',NULL,'',NULL,'',1),
                                     ('A-2','b','', 'A','P1','open','m','','[]','[]',NULL,'',NULL,'',2),
                                     ('A-3','c','', 'A','P0','done','s','','[]','[]',NULL,'',NULL,'',3);",
        )
        .unwrap();
        drop(conn);
        let next = pick_next_gap(tmp.path(), None, Some("P0,P1,P2"), None).unwrap();
        assert_eq!(next["gap"]["id"], "A-2");
        let c = claim_gap(tmp.path(), "A-2", "remote-1", 600).unwrap();
        assert_eq!(c["status"], "claimed");
        // lease row visible; second session blocked; picker skips it.
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        let sid: String = conn
            .query_row(
                "SELECT session_id FROM leases WHERE gap_id='A-2'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(sid, "remote-1");
        assert_eq!(
            claim_gap(tmp.path(), "A-2", "remote-2", 600).unwrap()["status"],
            "blocked"
        );
        assert_eq!(
            claim_gap(tmp.path(), "A-1", "remote-1", 600).unwrap()["status"],
            "blocked"
        );
        assert_eq!(
            claim_gap(tmp.path(), "A-3", "remote-2", 600).unwrap()["status"],
            "blocked"
        );
        assert_eq!(
            claim_gap(tmp.path(), "Z-9", "remote-2", 600).unwrap()["status"],
            "not_found"
        );
        let next = pick_next_gap(tmp.path(), None, None, None).unwrap();
        assert_eq!(next["gap"]["id"], "A-1");
    }

    // INFRA-8091 Slice 2: close_gap gate tests (pins G3 and G4 mutants)
    #[test]
    fn close_gap_rejects_unsupported_status() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");
        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
                worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
             INSERT INTO gaps VALUES ('X-1','x','', 'X','P2','open','s','','[]','[]',NULL,'',NULL,'',1);",
        )
        .unwrap();
        drop(conn);

        // Mutant: widen allowlist to accept "open" or other invalid statuses.
        // This test pins that only "already_satisfied", "superseded", "closed" are allowed.
        let res = close_gap(tmp.path(), "X-1", "open", "test", None).unwrap();
        assert_eq!(res["status"], "invalid", "should reject 'open' status");
        assert!(res["error"].as_str().unwrap().contains("unsupported"));

        let res = close_gap(tmp.path(), "X-1", "bogus", "test", None).unwrap();
        assert_eq!(res["status"], "invalid", "should reject 'bogus' status");

        // "done" is explicitly NOT allowed (INFRA-402 / CREDIBLE-1496 guard)
        let res = close_gap(tmp.path(), "X-1", "done", "test", None).unwrap();
        assert_eq!(res["status"], "invalid", "should reject 'done' status");
        let error = res["error"].as_str().unwrap();
        assert!(
            error.contains("unsupported"),
            "error should indicate unsupported: {error}"
        );
    }

    #[test]
    fn close_gap_accepts_valid_statuses_and_deletes_lease() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");
        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
                worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
             INSERT INTO gaps VALUES ('X-2','x','', 'X','P2','open','s','','[]','[]',NULL,'',NULL,'',1);
             INSERT INTO leases VALUES ('s1', 'X-2', '', 9999999999);",
        )
        .unwrap();
        drop(conn);

        // Test "already_satisfied" closes the gap and deletes the lease.
        let res = close_gap(tmp.path(), "X-2", "already_satisfied", "test reason", None).unwrap();
        assert_eq!(res["status"], "already_satisfied");
        assert_eq!(res["previous_status"], "open");

        // Verify the lease was deleted
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        let lease_exists: Option<String> = conn
            .query_row(
                "SELECT session_id FROM leases WHERE gap_id='X-2'",
                [],
                |r| r.get(0),
            )
            .ok();
        assert!(
            lease_exists.is_none(),
            "Mutant: lease was not deleted. This catches the 'drop lease DELETE' mutant."
        );

        // Verify gap status changed and notes appended
        let (gap_status, gap_notes): (String, String) = conn
            .query_row("SELECT status, notes FROM gaps WHERE id='X-2'", [], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .unwrap();
        assert_eq!(gap_status, "already_satisfied");
        assert!(gap_notes.contains("test reason"));
    }

    #[test]
    fn close_gap_accepts_closed_status() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");
        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
                worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
             INSERT INTO gaps VALUES ('X-3','x','', 'X','P2','open','s','','[]','[]',NULL,'',NULL,'',1);",
        )
        .unwrap();
        drop(conn);

        // Mutant: drop "closed" from the allowlist. This test pins that "closed" is accepted.
        let res = close_gap(tmp.path(), "X-3", "closed", "superseded by work in Y", None).unwrap();
        assert_eq!(res["status"], "closed");
        assert_eq!(res["previous_status"], "open");
    }

    #[test]
    fn close_gap_accepts_superseded_and_refuses_already_done_gap() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");
        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
                worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
             INSERT INTO gaps VALUES ('X-SUP','sup','', 'X','P2','open','s','','[]','[]',NULL,'',NULL,'',1),
                                     ('X-DONE','done','', 'X','P2','done','s','','[]','[]',NULL,'shipped',42,'2026-12-01',2);
             INSERT INTO leases VALUES ('s-done', 'X-DONE', '', 9999999999);",
        )
        .unwrap();
        drop(conn);

        // Mutant: drop "superseded" from allowlist.
        let sup = close_gap(tmp.path(), "X-SUP", "superseded", "replaced by X-NEW", None).unwrap();
        assert_eq!(sup["status"], "superseded");
        assert_eq!(sup["previous_status"], "open");

        // Blocker guard (INFRA-456): already-done gap MUST be refused without mutating status or deleting lease.
        let refused = close_gap(
            tmp.path(),
            "X-DONE",
            "already_satisfied",
            "should fail",
            None,
        )
        .unwrap();
        assert_eq!(refused["status"], "refused");
        assert_eq!(refused["previous_status"], "done");
        assert!(refused["error"].as_str().unwrap().contains("INFRA-456"));

        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        let st: String = conn
            .query_row("SELECT status FROM gaps WHERE id='X-DONE'", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(st, "done", "already-done gap status must remain untouched");
        let lease: String = conn
            .query_row(
                "SELECT session_id FROM leases WHERE gap_id='X-DONE'",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(
            lease, "s-done",
            "refused close must not delete existing leases"
        );
    }

    #[test]
    fn close_gap_rejects_nonexistent_gap() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");
        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
                worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);",
        )
        .unwrap();
        drop(conn);

        let res = close_gap(
            tmp.path(),
            "DOES-NOT-EXIST",
            "already_satisfied",
            "test",
            None,
        )
        .unwrap();
        assert_eq!(res["status"], "not_found");
        assert!(res["error"].as_str().unwrap().contains("not found"));
    }

    #[test]
    fn preflight_gap_accepts_closed_status() {
        let _guard = EnvGuard::new("CHUMP_STATE_DB");
        let tmp = tempfile::tempdir().expect("tempdir");
        let chump_dir = tmp.path().join(".chump");
        std::fs::create_dir_all(&chump_dir).unwrap();
        let conn = rusqlite::Connection::open(chump_dir.join("state.db")).unwrap();
        conn.execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
                priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
                acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
                closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
             INSERT INTO gaps VALUES ('Y-1','y','', 'Y','P2','closed','s','','[]','[]',NULL,'',NULL,'',1),
                                     ('Y-2','y','', 'Y','P2','already_satisfied','s','','[]','[]',NULL,'',NULL,'',1);",
        )
        .unwrap();
        drop(conn);

        // Mutant: drop "closed" from preflight. This test pins that "closed" is accepted.
        let res = preflight_gap(tmp.path(), "Y-1").unwrap();
        assert_eq!(
            res["result"], "done",
            "closed status should return done result"
        );

        let res = preflight_gap(tmp.path(), "Y-2").unwrap();
        assert_eq!(
            res["result"], "done",
            "already_satisfied should return done result"
        );
    }
}
