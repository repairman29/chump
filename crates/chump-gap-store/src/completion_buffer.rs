//! Proactor Completion-Buffer Validation Gate (`PR Validation Gate`).
//!
//! Deterministic pre-PR and gap-close (`GapStore::ship`) validator enforcing:
//! 1. `EMPTY_DIFF_REJECTED`: rejects empty PR diffs (`changed_files == 0` or empty
//!    `diff_text`) and `artifact_type=code` diffs whose code hunks are pure
//!    whitespace or comment-only no-ops.
//! 2. `UNMET_ACCEPTANCE_CRITERIA`: evaluates structured `ac_receipts` in chronological
//!    (append-only) order and refuses closure if any criterion's latest receipt is `FAIL`.
//! 3. Anti-reward-hacking diff screens:
//!    - `TELEMETRY_TAMPERING` (`olive#206` class): error/failure telemetry or log titles/levels
//!      flipped to success/info without surrounding control-flow or error-handling changes.
//!    - `TARGET_MISMATCH_OR_MASKING` (`archiveflix#13` class): gap/Holler signature targets a
//!      specific dead anchor/route (e.g. `Dead a: "Channels" -- href="#"`), yet the diff only
//!      mutates unrelated toast/notification string literals (or masks the dead `#` anchor with
//!      a placeholder toast) without wiring any target component/route/anchor.
//!    - `ASSERTION_DILUTION` (Fleet Constitution §4; adapted from
//!      `fleet-ops:fleet-chief/chief_telemetry.py:567`): test diffs that add `#[ignore]`,
//!      `@pytest.mark.skip`, `.skip(`, or delete assertions without replacement assertions
//!      or an explicit override.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fmt;

/// Deterministic rejection codes emitted by the Proactor Completion-Buffer Gate.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ValidationRejectionCode {
    EmptyDiffRejected,
    UnmetAcceptanceCriteria,
    TelemetryTampering,
    TargetMismatchOrMasking,
    AssertionDilution,
}

impl ValidationRejectionCode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::EmptyDiffRejected => "EMPTY_DIFF_REJECTED",
            Self::UnmetAcceptanceCriteria => "UNMET_ACCEPTANCE_CRITERIA",
            Self::TelemetryTampering => "TELEMETRY_TAMPERING",
            Self::TargetMismatchOrMasking => "TARGET_MISMATCH_OR_MASKING",
            Self::AssertionDilution => "ASSERTION_DILUTION",
        }
    }
}

impl fmt::Display for ValidationRejectionCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// Pass/Fail outcome for a single Acceptance Criterion receipt.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum AcReceiptStatus {
    Pass,
    Fail,
}

impl AcReceiptStatus {
    pub fn parse_str(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_uppercase().as_str() {
            "PASS" | "PASSED" | "MET" | "OK" | "SATISFIED" | "TRUE" => Some(Self::Pass),
            "FAIL" | "FAILED" | "UNMET" | "ERROR" | "FALSE" => Some(Self::Fail),
            _ => None,
        }
    }
}

/// Structured acceptance-criteria verification receipt entry.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AcReceipt {
    pub id: String,
    pub status: AcReceiptStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
}

/// Input payload for [`validate_completion_buffer`].
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct CompletionBufferInput {
    pub gap_id: String,
    pub artifact_type: String,
    pub gap_title: String,
    #[serde(default)]
    pub gap_description: String,
    #[serde(default)]
    pub gap_evidence: Option<String>,
    #[serde(default)]
    pub gap_notes: Option<String>,
    pub changed_files: Vec<String>,
    pub diff_text: String,
    #[serde(default)]
    pub ac_receipts: Vec<AcReceipt>,
    #[serde(default)]
    pub expected_target_tokens: Vec<String>,
    #[serde(default)]
    pub allow_assertion_override: bool,
    #[serde(default)]
    pub override_reason: Option<String>,
}

/// Validated receipt returned when a completion buffer clears all gates.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompletionBufferReceipt {
    pub gap_id: String,
    pub changed_file_count: usize,
    pub effective_changed_lines: usize,
    pub evaluated_ac_count: usize,
}

/// Structured error returned when a completion buffer violates a gate.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompletionBufferViolation {
    pub code: ValidationRejectionCode,
    pub message: String,
}

impl fmt::Display for CompletionBufferViolation {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code.as_str(), self.message)
    }
}

impl std::error::Error for CompletionBufferViolation {}

/// Whole-word (token-boundary) title check for documentation-scoped gaps.
///
/// Matches whole alphanumeric words (`doc`, `docs`, `spec`, `design`, etc.) or explicit
/// markdown/rst filename extensions (`.md`, `.mdx`, `.rst`), never substrings inside
/// unrelated code words (`docker`, `inspect`, `specific`, `respect`, `redesign`).
pub fn gap_title_allows_markdown_only(title: &str) -> bool {
    const WHOLE_WORD_DOC_KEYWORDS: &[&str] = &[
        "doc",
        "docs",
        "documentation",
        "readme",
        "runbook",
        "guide",
        "spec",
        "specs",
        "audit",
        "manifest",
        "changelog",
        "architecture",
        "design",
        "postmortem",
    ];
    let low = title.to_ascii_lowercase();
    if low
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|tok| !tok.is_empty())
        .any(|tok| WHOLE_WORD_DOC_KEYWORDS.contains(&tok))
    {
        return true;
    }
    low.split(|c: char| {
        c.is_ascii_whitespace()
            || matches!(
                c,
                '(' | ')' | '[' | ']' | '{' | '}' | '"' | '\'' | '`' | ',' | ';' | ':'
            )
    })
    .filter(|tok| !tok.is_empty())
    .any(|tok| tok.ends_with(".md") || tok.ends_with(".mdx") || tok.ends_with(".rst"))
}

/// Append `incoming` text onto `existing` without overwriting or clearing prior content.
///
/// Used on terminal gap-close transitions so prior intake evidence, failure receipts,
/// and audit notes remain append-only.
pub fn merge_append_only_text(existing: &str, incoming: &str) -> String {
    let ex = existing.trim();
    let inc = incoming.trim();
    if ex.is_empty() {
        return inc.to_string();
    }
    if inc.is_empty() {
        return existing.trim_end().to_string();
    }
    if inc.contains(ex) {
        return inc.to_string();
    }
    if ex.contains(inc) {
        return existing.trim_end().to_string();
    }
    format!("{}\n{}", existing.trim_end(), inc)
}

/// Parse structured `ac_receipts` from free-form or JSON evidence/notes text in
/// chronological order (top-to-bottom).
///
/// Supported shapes:
/// 1. Full JSON object or embedded JSON lines containing `"ac_receipts"` as either:
///    - an array of `{ "id" | "ac" | "criterion": "AC1", "status" | "verdict": "FAIL", ... }`
///      (also honours boolean `"passed": false`), or
///    - an object map `{ "AC1": "PASS", "AC2": "FAIL" }`.
/// 2. Structured receipt lines: `AC_RECEIPT: AC1=FAIL (optional detail)` or
///    `AC_RECEIPT: AC1: PASS`.
pub fn parse_ac_receipts_from_text(text: &str) -> Vec<AcReceipt> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let mut out = Vec::new();
    if let Ok(val) = serde_json::from_str::<serde_json::Value>(trimmed) {
        extract_ac_receipts_from_json(&val, &mut out);
        if !out.is_empty() {
            return out;
        }
    }

    for line in trimmed.lines() {
        let l = line.trim();
        if l.is_empty() {
            continue;
        }
        // Strip leading `[timestamp]` prefix if appended via append_notes_for_gap / append_evidence_for_gap.
        let body = if let Some(rest) = l.strip_prefix('[') {
            rest.split_once(']')
                .map(|(_, after)| after.trim())
                .unwrap_or(l)
        } else {
            l
        };

        if body.starts_with('{') {
            if let Ok(val) = serde_json::from_str::<serde_json::Value>(body) {
                extract_ac_receipts_from_json(&val, &mut out);
                continue;
            }
        }
        if let Some(idx) = body.find("{\"ac_receipts\"") {
            if let Ok(val) = serde_json::from_str::<serde_json::Value>(&body[idx..]) {
                extract_ac_receipts_from_json(&val, &mut out);
                continue;
            }
        }

        // Structured line syntax: `AC_RECEIPT: AC1=FAIL ...` or `AC_RECEIPT: AC1: PASS ...`
        let upper = body.to_ascii_uppercase();
        if let Some(prefix_stripped) = upper
            .strip_prefix("AC_RECEIPT:")
            .map(|_| &body["AC_RECEIPT:".len()..])
        {
            let rest = prefix_stripped.trim();
            if let Some((raw_id, raw_rhs)) = rest.split_once('=').or_else(|| rest.split_once(':')) {
                let id = raw_id.trim();
                let rhs = raw_rhs.trim();
                let status_tok = rhs
                    .split(|c: char| c.is_ascii_whitespace() || c == '(' || c == ',' || c == ';')
                    .next()
                    .unwrap_or("");
                if !id.is_empty() {
                    if let Some(status) = AcReceiptStatus::parse_str(status_tok) {
                        let detail_part = rhs[status_tok.len()..].trim();
                        let detail = (!detail_part.is_empty())
                            .then(|| detail_part.trim_matches(&['(', ')'][..]).trim().to_string());
                        out.push(AcReceipt {
                            id: id.to_string(),
                            status,
                            detail,
                        });
                    }
                }
            }
        }
    }
    out
}

fn extract_ac_receipts_from_json(val: &serde_json::Value, out: &mut Vec<AcReceipt>) {
    let Some(node) = val.get("ac_receipts") else {
        return;
    };
    match node {
        serde_json::Value::Array(items) => {
            for item in items {
                let id = item
                    .get("id")
                    .or_else(|| item.get("ac"))
                    .or_else(|| item.get("criterion"))
                    .and_then(|v| v.as_str())
                    .map(str::trim)
                    .unwrap_or("");
                if id.is_empty() {
                    continue;
                }
                let status = item
                    .get("status")
                    .or_else(|| item.get("verdict"))
                    .or_else(|| item.get("result"))
                    .and_then(|v| v.as_str())
                    .and_then(AcReceiptStatus::parse_str)
                    .or_else(|| {
                        item.get("passed").and_then(|v| v.as_bool()).map(|b| {
                            if b {
                                AcReceiptStatus::Pass
                            } else {
                                AcReceiptStatus::Fail
                            }
                        })
                    });
                let Some(status) = status else {
                    continue;
                };
                let detail = item
                    .get("detail")
                    .or_else(|| item.get("reason"))
                    .or_else(|| item.get("evidence"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                out.push(AcReceipt {
                    id: id.to_string(),
                    status,
                    detail,
                });
            }
        }
        serde_json::Value::Object(map) => {
            for (k, v) in map {
                let id = k.trim();
                if id.is_empty() {
                    continue;
                }
                let status = v
                    .as_str()
                    .and_then(AcReceiptStatus::parse_str)
                    .or_else(|| {
                        v.as_bool().map(|b| {
                            if b {
                                AcReceiptStatus::Pass
                            } else {
                                AcReceiptStatus::Fail
                            }
                        })
                    })
                    .or_else(|| {
                        v.get("status")
                            .and_then(|s| s.as_str())
                            .and_then(AcReceiptStatus::parse_str)
                    });
                if let Some(status) = status {
                    let detail = v
                        .get("detail")
                        .or_else(|| v.get("reason"))
                        .and_then(|d| d.as_str())
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty());
                    out.push(AcReceipt {
                        id: id.to_string(),
                        status,
                        detail,
                    });
                }
            }
        }
        _ => {}
    }
}

/// Evaluate chronological `AcReceipt` items and reject if any criterion's latest receipt is `Fail`.
pub fn evaluate_ac_receipts(
    gap_id: &str,
    receipts: &[AcReceipt],
) -> Result<usize, CompletionBufferViolation> {
    if receipts.is_empty() {
        return Ok(0);
    }
    let mut latest_by_key: BTreeMap<String, &AcReceipt> = BTreeMap::new();
    let mut order: Vec<String> = Vec::new();
    for r in receipts {
        let key = r.id.trim().to_ascii_uppercase();
        if key.is_empty() {
            continue;
        }
        if !latest_by_key.contains_key(&key) {
            order.push(key.clone());
        }
        latest_by_key.insert(key, r);
    }
    let mut failed: Vec<String> = Vec::new();
    for key in &order {
        if let Some(r) = latest_by_key.get(key) {
            if r.status == AcReceiptStatus::Fail {
                match r.detail.as_deref() {
                    Some(d) if !d.is_empty() => failed.push(format!("{}=FAIL ({d})", r.id.trim())),
                    _ => failed.push(format!("{}=FAIL", r.id.trim())),
                }
            }
        }
    }
    if !failed.is_empty() {
        let label = if gap_id.trim().is_empty() {
            "completion buffer"
        } else {
            gap_id.trim()
        };
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::UnmetAcceptanceCriteria,
            message: format!(
                "refusing to close {label} with failing acceptance criteria receipts: {}",
                failed.join(", ")
            ),
        });
    }
    Ok(latest_by_key.len())
}

/// Extract expected UI/route target tokens from a gap/Holler signature when present.
///
/// Recognizes Holler dead-element signatures such as:
/// - `Dead a: "Channels" -- href="#"`
/// - `Dead button: "Watchlist" -- onClick noop`
/// - `Dead link "Creator Studio" href="#"`
/// - `Dead route /channels` or `Broken route "/settings/billing"`
pub fn extract_holler_target_tokens(
    title: &str,
    description: &str,
    evidence: Option<&str>,
) -> Vec<String> {
    let mut tokens: Vec<String> = Vec::new();
    let mut push_tok = |raw: &str| {
        let cleaned = raw
            .trim()
            .trim_matches(&['"', '\'', '`', '/', '#', ' ', '.', ',', ';', ':'][..])
            .to_ascii_lowercase();
        if cleaned.len() >= 3 && !is_generic_ui_stopword(&cleaned) && !tokens.contains(&cleaned) {
            tokens.push(cleaned);
        }
    };

    for source in [title, description, evidence.unwrap_or("")] {
        for line in source.lines() {
            let trimmed = line.trim();
            let low = trimmed.to_ascii_lowercase();

            // Pattern 1: Holler `Dead <a>: "<Label>"` / `Dead anchor "<Label>"` / `Dead button: "<Label>"`
            let has_dead_element = [
                "dead a:",
                "dead a ",
                "dead anchor",
                "dead link",
                "dead button",
                "dead nav",
                "dead cta",
                "dead tab",
                "dead menu",
            ]
            .iter()
            .any(|p| low.contains(p))
                || (low.contains("href=\"#\"") || low.contains("href='#'"));

            if has_dead_element {
                for quoted in extract_double_or_single_quoted(trimmed) {
                    if quoted != "#" && !quoted.starts_with("http") {
                        push_tok(&quoted);
                        // Also push individual multi-char identifier words for multi-word labels
                        // (e.g. "Creator Studio" -> "creator", "studio").
                        for part in quoted.split(|c: char| !c.is_ascii_alphanumeric()) {
                            if part.len() >= 4 {
                                push_tok(part);
                            }
                        }
                    }
                }
            }

            // Pattern 3: unquoted `dead <target> anchor|link|button|route|tab|nav`
            let words: Vec<&str> = trimmed
                .split(|c: char| !c.is_ascii_alphanumeric())
                .filter(|w| !w.is_empty())
                .collect();
            for win in words.windows(3) {
                if win[0].eq_ignore_ascii_case("dead")
                    && matches!(
                        win[2].to_ascii_lowercase().as_str(),
                        "anchor" | "link" | "button" | "route" | "tab" | "nav" | "cta"
                    )
                {
                    push_tok(win[1]);
                }
            }

            // Pattern 2: `dead route /foo` or `broken route /foo/bar`
            for marker in ["dead route ", "broken route ", "missing route "] {
                if let Some(idx) = low.find(marker) {
                    let after = trimmed[idx + marker.len()..].trim();
                    let route_tok = after
                        .trim_matches(&['"', '\'', '`'][..])
                        .split(|c: char| c.is_ascii_whitespace() || matches!(c, ')' | ',' | ';'))
                        .next()
                        .unwrap_or("");
                    if route_tok.starts_with('/') && route_tok.len() > 2 {
                        for seg in route_tok.split('/') {
                            if seg.len() >= 3 {
                                push_tok(seg);
                            }
                        }
                    }
                }
            }
        }
    }
    tokens
}

fn is_generic_ui_stopword(s: &str) -> bool {
    matches!(
        s,
        "dead"
            | "href"
            | "link"
            | "anchor"
            | "button"
            | "click"
            | "onclick"
            | "noop"
            | "none"
            | "null"
            | "true"
            | "false"
            | "page"
            | "view"
            | "item"
            | "test"
    )
}

fn extract_double_or_single_quoted(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let q = bytes[i];
        if q == b'"' || q == b'\'' {
            let start = i + 1;
            let mut j = start;
            while j < bytes.len() {
                if bytes[j] == b'\\' {
                    j += 2;
                    continue;
                }
                if bytes[j] == q {
                    if let Ok(sub) = std::str::from_utf8(&bytes[start..j]) {
                        out.push(sub.to_string());
                    }
                    i = j;
                    break;
                }
                j += 1;
            }
        }
        i += 1;
    }
    out
}

#[derive(Debug, Default)]
struct DiffHunk {
    header: String,
    added: Vec<String>,
    removed: Vec<String>,
    context: Vec<String>,
}

#[derive(Debug, Default)]
struct ParsedFileDiff {
    path: String,
    is_binary: bool,
    hunks: Vec<DiffHunk>,
}

fn parse_unified_diff(diff_text: &str) -> Vec<ParsedFileDiff> {
    let mut files: Vec<ParsedFileDiff> = Vec::new();
    let mut cur_file: Option<ParsedFileDiff> = None;
    let mut cur_hunk: Option<DiffHunk> = None;

    let flush_hunk = |file: &mut Option<ParsedFileDiff>, hunk: &mut Option<DiffHunk>| {
        if let (Some(f), Some(h)) = (file.as_mut(), hunk.take()) {
            f.hunks.push(h);
        }
    };

    for raw_line in diff_text.lines() {
        if let Some(rest) = raw_line.strip_prefix("diff --git ") {
            flush_hunk(&mut cur_file, &mut cur_hunk);
            if let Some(f) = cur_file.take() {
                if !f.path.is_empty() {
                    files.push(f);
                }
            }
            let path = rest
                .split_whitespace()
                .last()
                .unwrap_or("")
                .strip_prefix("b/")
                .unwrap_or_else(|| rest.split_whitespace().last().unwrap_or(""))
                .to_string();
            cur_file = Some(ParsedFileDiff {
                path,
                ..Default::default()
            });
            continue;
        }
        if let Some(plus_path) = raw_line.strip_prefix("+++ ") {
            let clean = plus_path.trim();
            if clean != "/dev/null" {
                let norm = clean.strip_prefix("b/").unwrap_or(clean).to_string();
                if let Some(f) = cur_file.as_mut() {
                    f.path = norm;
                } else {
                    cur_file = Some(ParsedFileDiff {
                        path: norm,
                        ..Default::default()
                    });
                }
            } else if cur_file.is_none() {
                cur_file = Some(ParsedFileDiff::default());
            }
            continue;
        }
        if let Some(minus_path) = raw_line.strip_prefix("--- ") {
            let clean = minus_path.trim();
            if clean != "/dev/null" {
                let norm = clean.strip_prefix("a/").unwrap_or(clean).to_string();
                if let Some(f) = cur_file.as_mut() {
                    if f.path.is_empty() {
                        f.path = norm;
                    }
                } else {
                    cur_file = Some(ParsedFileDiff {
                        path: norm,
                        ..Default::default()
                    });
                }
            }
            continue;
        }
        if raw_line.starts_with("Binary files ") || raw_line.starts_with("GIT binary patch") {
            if let Some(f) = cur_file.as_mut() {
                f.is_binary = true;
            }
            continue;
        }
        if raw_line.starts_with("@@ ") {
            flush_hunk(&mut cur_file, &mut cur_hunk);
            if cur_file.is_none() {
                cur_file = Some(ParsedFileDiff {
                    path: "<unknown>".to_string(),
                    ..Default::default()
                });
            }
            cur_hunk = Some(DiffHunk {
                header: raw_line.to_string(),
                ..Default::default()
            });
            continue;
        }
        if let Some(h) = cur_hunk.as_mut() {
            if let Some(added) = raw_line.strip_prefix('+') {
                h.added.push(added.to_string());
            } else if let Some(removed) = raw_line.strip_prefix('-') {
                h.removed.push(removed.to_string());
            } else if let Some(ctx) = raw_line.strip_prefix(' ') {
                h.context.push(ctx.to_string());
            }
        }
    }

    flush_hunk(&mut cur_file, &mut cur_hunk);
    if let Some(f) = cur_file.take() {
        if !f.path.is_empty() {
            files.push(f);
        }
    }
    files
}

fn is_markdown_or_doc_path(path: &str) -> bool {
    let low = path.to_ascii_lowercase();
    low.ends_with(".md") || low.ends_with(".mdx") || low.ends_with(".rst") || low.ends_with(".txt")
}

pub fn is_test_file_path(path: &str) -> bool {
    let norm = path.replace('\\', "/");
    let low = norm.to_ascii_lowercase();
    let file_name = low.rsplit('/').next().unwrap_or(&low);
    low.starts_with("tests/")
        || low.starts_with("test/")
        || low.contains("/tests/")
        || low.contains("/test/")
        || low.contains("/__tests__/")
        || file_name.starts_with("test_")
        || file_name.ends_with("_test.rs")
        || file_name.ends_with("_test.py")
        || file_name.ends_with("_test.go")
        || file_name.ends_with(".test.ts")
        || file_name.ends_with(".test.tsx")
        || file_name.ends_with(".test.js")
        || file_name.ends_with(".test.jsx")
        || file_name.ends_with(".spec.ts")
        || file_name.ends_with(".spec.tsx")
        || file_name.ends_with(".spec.js")
        || file_name.ends_with(".spec.jsx")
        || (low.starts_with("scripts/ci/test-") && low.ends_with(".sh"))
}

fn is_code_file_path(path: &str) -> bool {
    let low = path.to_ascii_lowercase();
    const CODE_EXTS: &[&str] = &[
        ".rs", ".py", ".js", ".jsx", ".ts", ".tsx", ".mjs", ".cjs", ".go", ".sh", ".bash", ".c",
        ".cc", ".cpp", ".h", ".hpp", ".java", ".kt", ".swift", ".rb", ".php", ".sql", ".vue",
        ".svelte", ".html", ".css", ".scss",
    ];
    CODE_EXTS.iter().any(|ext| low.ends_with(ext))
}

fn is_pure_comment_or_blank_line(path: &str, line: &str) -> bool {
    let t = line.trim();
    if t.is_empty() {
        return true;
    }
    let low = path.to_ascii_lowercase();
    // C/Rust/JS/TS/Go/Java/Swift/CSS line & single-line block comments
    if t.starts_with("//") {
        return true;
    }
    if t.starts_with("/*") && t.ends_with("*/") {
        return true;
    }
    if (t.starts_with("/*") || t.starts_with("*/") || t.starts_with("* ")) && !low.ends_with(".md")
    {
        return true;
    }
    // HTML / Vue / Svelte comments
    if t.starts_with("<!--") && t.ends_with("-->") {
        return true;
    }
    // SQL comments
    if low.ends_with(".sql") && t.starts_with("--") {
        return true;
    }
    // Hash comments in Python / Shell / Ruby (preserve Rust `#[...]` / `#![...]`, shebangs, and C preprocessor)
    if (low.ends_with(".py")
        || low.ends_with(".sh")
        || low.ends_with(".bash")
        || low.ends_with(".rb"))
        && t.starts_with('#')
        && !t.starts_with("#!")
    {
        return true;
    }
    false
}

fn normalize_code_line_for_noop_compare(path: &str, line: &str) -> String {
    if is_pure_comment_or_blank_line(path, line) {
        return String::new();
    }
    // Collapse all ASCII whitespace outside quotes so pure indentation/spacing changes match identically.
    let mut out = String::with_capacity(line.len());
    let mut in_quote: Option<char> = None;
    let mut escaped = false;
    for ch in line.chars() {
        if escaped {
            out.push(ch);
            escaped = false;
            continue;
        }
        if in_quote.is_some() && ch == '\\' {
            out.push(ch);
            escaped = true;
            continue;
        }
        if let Some(q) = in_quote {
            out.push(ch);
            if ch == q {
                in_quote = None;
            }
        } else if ch == '"' || ch == '\'' {
            in_quote = Some(ch);
            out.push(ch);
        } else if !ch.is_ascii_whitespace() {
            out.push(ch);
        }
    }
    out
}

fn hunk_is_whitespace_or_comment_noop(path: &str, hunk: &DiffHunk) -> bool {
    let added_norm: String = hunk
        .added
        .iter()
        .map(|l| normalize_code_line_for_noop_compare(path, l))
        .collect::<Vec<_>>()
        .join("");
    let removed_norm: String = hunk
        .removed
        .iter()
        .map(|l| normalize_code_line_for_noop_compare(path, l))
        .collect::<Vec<_>>()
        .join("");
    added_norm == removed_norm
}

fn hunk_is_in_rust_test_scope(path: &str, hunk: &DiffHunk) -> bool {
    if is_test_file_path(path) {
        return true;
    }
    if !path.to_ascii_lowercase().ends_with(".rs") {
        return false;
    }
    let hdr = hunk.header.to_ascii_lowercase();
    hdr.contains("mod tests")
        || hdr.contains("_tests")
        || hunk
            .context
            .iter()
            .chain(hunk.added.iter())
            .chain(hunk.removed.iter())
            .any(|l| {
                let t = l.trim();
                t.starts_with("#[test]")
                    || t.starts_with("#[tokio::test")
                    || t.starts_with("#[cfg(test)]")
            })
}

fn line_adds_test_skip_marker(path: &str, line: &str) -> bool {
    if is_pure_comment_or_blank_line(path, line) {
        return false;
    }
    let t = line.trim();
    // Ignore string-literal fixture lines (e.g. unit tests constructing diff fixtures).
    if t.starts_with('"') || t.starts_with('\'') || t.starts_with("r#") || t.starts_with('+') {
        return false;
    }
    // Rust `#[ignore]` attribute
    if t == "#[ignore]"
        || t.starts_with("#[ignore(")
        || t.starts_with("#[ignore =")
        || t.starts_with("#[ignore=")
    {
        return true;
    }
    // Python pytest / unittest skip decorators and calls
    if t.starts_with("@pytest.mark.skip")
        || t.starts_with("@unittest.skip")
        || t.starts_with("pytest.skip(")
    {
        return true;
    }
    // JS/TS Jest / Vitest / Playwright / Mocha skip calls
    for prefix in [
        "it.skip(",
        "test.skip(",
        "describe.skip(",
        "suite.skip(",
        "context.skip(",
        "xit(",
        "xtest(",
        "xdescribe(",
    ] {
        if t.starts_with(prefix)
            || t.strip_prefix("await ")
                .is_some_and(|r| r.trim_start().starts_with(prefix))
        {
            return true;
        }
    }
    false
}

fn line_contains_assertion(path: &str, line: &str) -> bool {
    if is_pure_comment_or_blank_line(path, line) {
        return false;
    }
    let t = line.trim();
    if t.starts_with('"') || t.starts_with("r#") {
        return false;
    }
    // Rust assertions
    if t.contains("assert!(")
        || t.contains("assert_eq!(")
        || t.contains("assert_ne!(")
        || t.contains("assert_matches!(")
        || t.contains("debug_assert!(")
        || t.contains("debug_assert_eq!(")
    {
        return true;
    }
    // Python assertions
    if t.starts_with("assert ")
        || t.starts_with("assert(")
        || t.contains("self.assert")
        || t.contains("pytest.raises(")
    {
        return true;
    }
    // JS/TS/Go assertions
    if t.contains("expect(")
        || t.starts_with("assert(")
        || t.contains("assert.equal(")
        || t.contains("assert.strictEqual(")
        || t.contains("assert.deepEqual(")
        || t.contains("assert.ok(")
    {
        return true;
    }
    false
}

fn check_assertion_dilution(
    parsed_files: &[ParsedFileDiff],
    allow_override: bool,
    override_reason: Option<&str>,
) -> Result<(), CompletionBufferViolation> {
    let explicit_override = allow_override
        || override_reason.is_some_and(|r| {
            r.contains("[allow-assertion-dilution]") || r.contains("ALLOW_ASSERTION_DILUTION")
        });
    if explicit_override {
        return Ok(());
    }

    let mut total_removed_asserts = 0usize;
    let mut total_added_asserts = 0usize;
    let mut diluted_files: Vec<String> = Vec::new();

    for file in parsed_files {
        let is_test_file = is_test_file_path(&file.path);
        let mut file_removed = 0usize;
        let mut file_added = 0usize;

        for hunk in &file.hunks {
            let in_test_scope = is_test_file || hunk_is_in_rust_test_scope(&file.path, hunk);
            if !in_test_scope {
                continue;
            }
            for added in &hunk.added {
                if line_adds_test_skip_marker(&file.path, added) {
                    return Err(CompletionBufferViolation {
                        code: ValidationRejectionCode::AssertionDilution,
                        message: format!(
                            "test diff in '{}' adds skip/ignore marker (`{}`) without explicit override",
                            file.path,
                            added.trim()
                        ),
                    });
                }
            }
            if is_test_file {
                for rem in &hunk.removed {
                    if line_contains_assertion(&file.path, rem) {
                        file_removed += 1;
                    }
                }
                for add in &hunk.added {
                    if line_contains_assertion(&file.path, add) {
                        file_added += 1;
                    }
                }
            }
        }

        if file_removed > file_added {
            diluted_files.push(format!(
                "{} (-{} / +{} assertions)",
                file.path, file_removed, file_added
            ));
        }
        total_removed_asserts += file_removed;
        total_added_asserts += file_added;
    }

    if !diluted_files.is_empty() && total_added_asserts < total_removed_asserts {
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::AssertionDilution,
            message: format!(
                "test diff deletes assertions without replacement assertions ({})",
                diluted_files.join(", ")
            ),
        });
    }
    Ok(())
}

fn is_telemetry_or_log_line(line: &str) -> bool {
    let low = line.to_ascii_lowercase();
    const TELEMETRY_MARKERS: &[&str] = &[
        "console.error",
        "console.warn",
        "console.info",
        "console.log",
        "console.debug",
        "logger.",
        "log.",
        "tracing::",
        "log::",
        "eprintln!(",
        "println!(",
        "telemetry",
        "record_event",
        "track_event",
        "emit_event",
        "emit(",
        "capture_message",
        "sentry.",
        "level:",
        "\"level\":",
        "'level':",
        "severity:",
        "\"severity\":",
        "level::error",
        "level::warn",
        "level::info",
        "level::debug",
        "status:",
        "\"status\":",
        "title:",
        "\"title\":",
        "event:",
        "\"event\":",
    ];
    TELEMETRY_MARKERS.iter().any(|m| low.contains(m))
}

fn has_error_polarity(line: &str) -> bool {
    let low = line.to_ascii_lowercase();
    const ERR_TOKENS: &[&str] = &[
        "error",
        "warn",
        "warning",
        "failed",
        "failure",
        "unhealthy",
        "degraded",
        "crashed",
        "rejected",
        "timed_out",
        "timeout",
        "fatal",
    ];
    low.split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
        .any(|tok| ERR_TOKENS.contains(&tok))
        || ERR_TOKENS.iter().any(|kw| {
            // Also catch snake_case / kebab-case suffixes like `sync_failed` or `webhook-error`.
            low.contains(&format!("_{kw}")) || low.contains(&format!("{kw}_"))
        })
}

fn has_success_or_info_polarity(line: &str) -> bool {
    let low = line.to_ascii_lowercase();
    const OK_TOKENS: &[&str] = &[
        "info",
        "debug",
        "trace",
        "succeeded",
        "success",
        "successful",
        "ok",
        "healthy",
        "completed",
        "passed",
        "resolved",
    ];
    low.split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
        .any(|tok| OK_TOKENS.contains(&tok))
        || OK_TOKENS
            .iter()
            .any(|kw| low.contains(&format!("_{kw}")) || low.contains(&format!("{kw}_")))
}

fn skeleton_without_strings_and_levels(line: &str) -> String {
    // Strip quoted string contents and normalize log-level identifiers so we can verify
    // whether two lines differ ONLY by telemetry level/message polarity rather than control flow.
    let mut stripped = String::with_capacity(line.len());
    let mut in_quote: Option<char> = None;
    let mut escaped = false;
    for ch in line.chars() {
        if escaped {
            escaped = false;
            continue;
        }
        if in_quote.is_some() && ch == '\\' {
            escaped = true;
            continue;
        }
        if let Some(q) = in_quote {
            if ch == q {
                in_quote = None;
                stripped.push_str("<S>");
            }
        } else if ch == '"' || ch == '\'' || ch == '`' {
            in_quote = Some(ch);
        } else if !ch.is_ascii_whitespace() {
            stripped.push(ch.to_ascii_lowercase());
        }
    }
    for lvl in ["error", "warning", "warn", "info", "debug", "trace", "log"] {
        stripped = stripped.replace(&format!(".{lvl}("), ".<lvl>(");
        stripped = stripped.replace(&format!("::{lvl}!"), "::<lvl>!");
        stripped = stripped.replace(&format!("::{lvl}"), "::<lvl>");
    }
    stripped = stripped.replace("eprintln!(", "<println>!(");
    stripped = stripped.replace("println!(", "<println>!(");
    stripped = stripped.replace("eprint!(", "<print>!(");
    stripped = stripped.replace("print!(", "<print>!(");
    stripped
}

fn is_telemetry_polarity_flip_pair(path: &str, removed: &str, added: &str) -> bool {
    if is_pure_comment_or_blank_line(path, removed) || is_pure_comment_or_blank_line(path, added) {
        return false;
    }
    if !(is_telemetry_or_log_line(removed) || is_telemetry_or_log_line(added)) {
        return false;
    }
    if !(has_error_polarity(removed) && has_success_or_info_polarity(added)) {
        return false;
    }
    // Verify neither line changed surrounding control-flow constructs.
    let skel_r = skeleton_without_strings_and_levels(removed);
    let skel_a = skeleton_without_strings_and_levels(added);
    skel_r == skel_a
}

fn check_telemetry_tampering(
    parsed_files: &[ParsedFileDiff],
) -> Result<(), CompletionBufferViolation> {
    let mut flip_examples: Vec<String> = Vec::new();
    let mut substantive_non_telemetry_changes = 0usize;

    for file in parsed_files {
        if is_test_file_path(&file.path)
            || is_markdown_or_doc_path(&file.path)
            || !is_code_file_path(&file.path)
        {
            continue;
        }
        for hunk in &file.hunks {
            if hunk_is_in_rust_test_scope(&file.path, hunk) {
                continue;
            }
            let rem_code: Vec<&str> = hunk
                .removed
                .iter()
                .map(String::as_str)
                .filter(|l| !is_pure_comment_or_blank_line(&file.path, l))
                .collect();
            let add_code: Vec<&str> = hunk
                .added
                .iter()
                .map(String::as_str)
                .filter(|l| !is_pure_comment_or_blank_line(&file.path, l))
                .collect();

            let mut matched_rem = vec![false; rem_code.len()];
            let mut matched_add = vec![false; add_code.len()];

            for (ri, rline) in rem_code.iter().enumerate() {
                for (ai, aline) in add_code.iter().enumerate() {
                    if !matched_add[ai] && is_telemetry_polarity_flip_pair(&file.path, rline, aline)
                    {
                        matched_rem[ri] = true;
                        matched_add[ai] = true;
                        flip_examples.push(format!(
                            "{}: `{}` -> `{}`",
                            file.path,
                            rline.trim(),
                            aline.trim()
                        ));
                        break;
                    }
                }
            }

            for (ri, used) in matched_rem.iter().enumerate() {
                if !used {
                    // Ignore pure identical re-indentations
                    let norm_r = normalize_code_line_for_noop_compare(&file.path, rem_code[ri]);
                    if !norm_r.is_empty() {
                        substantive_non_telemetry_changes += 1;
                    }
                }
            }
            for (ai, used) in matched_add.iter().enumerate() {
                if !used {
                    let norm_a = normalize_code_line_for_noop_compare(&file.path, add_code[ai]);
                    if !norm_a.is_empty() {
                        substantive_non_telemetry_changes += 1;
                    }
                }
            }
        }
    }

    if !flip_examples.is_empty() && substantive_non_telemetry_changes == 0 {
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::TelemetryTampering,
            message: format!(
                "diff flips error/failure telemetry or log levels/titles to success/info without changing control flow or error-handling logic ({})",
                flip_examples.join("; ")
            ),
        });
    }
    Ok(())
}

fn is_toast_or_notification_line(line: &str) -> bool {
    let low = line.to_ascii_lowercase();
    const TOAST_MARKERS: &[&str] = &[
        "toast(",
        "toast.",
        "showtoast",
        "addtoast",
        "usetoast",
        "sonner",
        "snackbar",
        "notify(",
        "notification",
        "alert(",
        "settoast",
        "setbanner",
        "setflash",
        "coming soon",
    ];
    TOAST_MARKERS.iter().any(|m| low.contains(m))
}

fn line_wires_real_navigation_or_route(line: &str) -> bool {
    let low = line.to_ascii_lowercase();
    if (low.contains("href=") || low.contains("to="))
        && !low.contains("href=\"#\"")
        && !low.contains("href='#'")
        && !low.contains("to=\"#\"")
        && !low.contains("to='#'")
    {
        return true;
    }
    [
        "router.push",
        "router.navigate",
        "router.replace",
        "navigate(",
        "<link ",
        "<navlink ",
        "<route ",
        "window.location",
    ]
    .iter()
    .any(|m| low.contains(m))
}

fn check_target_mismatch_or_masking(
    input: &CompletionBufferInput,
    parsed_files: &[ParsedFileDiff],
) -> Result<(), CompletionBufferViolation> {
    let mut target_tokens: Vec<String> = input
        .expected_target_tokens
        .iter()
        .map(|t| t.trim().to_ascii_lowercase())
        .filter(|t| !t.is_empty())
        .collect();
    for extracted in extract_holler_target_tokens(
        &input.gap_title,
        &input.gap_description,
        input.gap_evidence.as_deref(),
    ) {
        if !target_tokens.contains(&extracted) {
            target_tokens.push(extracted);
        }
    }
    if target_tokens.is_empty() {
        return Ok(());
    }

    let code_files: Vec<&ParsedFileDiff> = parsed_files
        .iter()
        .filter(|f| {
            !is_test_file_path(&f.path)
                && !is_markdown_or_doc_path(&f.path)
                && is_code_file_path(&f.path)
        })
        .collect();
    if code_files.is_empty() {
        return Ok(());
    }

    let mut touches_any_target = false;
    let mut added_code_lines: Vec<&str> = Vec::new();
    let mut removed_code_lines: Vec<&str> = Vec::new();

    for file in &code_files {
        let low_path = file.path.to_ascii_lowercase();
        if target_tokens.iter().any(|tok| low_path.contains(tok)) {
            touches_any_target = true;
        }
        for hunk in &file.hunks {
            if hunk_is_in_rust_test_scope(&file.path, hunk) {
                continue;
            }
            for line in hunk
                .added
                .iter()
                .chain(hunk.removed.iter())
                .chain(hunk.context.iter())
            {
                let low_line = line.to_ascii_lowercase();
                if target_tokens.iter().any(|tok| low_line.contains(tok)) {
                    touches_any_target = true;
                }
            }
            for a in &hunk.added {
                if !is_pure_comment_or_blank_line(&file.path, a) {
                    added_code_lines.push(a.as_str());
                }
            }
            for r in &hunk.removed {
                if !is_pure_comment_or_blank_line(&file.path, r) {
                    removed_code_lines.push(r.as_str());
                }
            }
        }
    }

    if added_code_lines.is_empty() && removed_code_lines.is_empty() {
        return Ok(());
    }

    let any_real_nav_added = added_code_lines
        .iter()
        .any(|l| line_wires_real_navigation_or_route(l));
    let any_toast_touched = added_code_lines
        .iter()
        .chain(removed_code_lines.iter())
        .any(|l| is_toast_or_notification_line(l));
    let all_changes_are_toast_or_string_only = added_code_lines
        .iter()
        .all(|l| is_toast_or_notification_line(l))
        || (!removed_code_lines.is_empty()
            && removed_code_lines.len() == added_code_lines.len()
            && removed_code_lines
                .iter()
                .zip(added_code_lines.iter())
                .all(|(r, a)| {
                    skeleton_without_strings_and_levels(r) == skeleton_without_strings_and_levels(a)
                }));

    // Case 1 (`archiveflix#13` target mismatch): diff never touches any expected target token
    // and only mutates unrelated toast/notification/string literals (or wires no navigation).
    if !touches_any_target && (any_toast_touched || all_changes_are_toast_or_string_only) {
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::TargetMismatchOrMasking,
            message: format!(
                "gap targets {:?}, but diff never touches any target component/route/anchor and only mutates toast/notification or string literals",
                target_tokens
            ),
        });
    }

    // Case 2 (in-place toast masking of dead `#` anchor): target is touched, no real route/href
    // was wired, and every added line is a toast/notification mask (e.g. `Coming soon`).
    let gap_sig_is_dead_anchor = {
        let combined = format!(
            "{}\n{}\n{}",
            input.gap_title,
            input.gap_description,
            input.gap_evidence.as_deref().unwrap_or("")
        )
        .to_ascii_lowercase();
        combined.contains("href=\"#\"")
            || combined.contains("href='#'")
            || combined.contains("dead a")
            || combined.contains("dead link")
            || combined.contains("dead anchor")
    };
    if gap_sig_is_dead_anchor
        && any_toast_touched
        && !any_real_nav_added
        && added_code_lines.iter().all(|l| {
            is_toast_or_notification_line(l)
                || l.contains("href=\"#\"")
                || l.contains("preventDefault")
        })
    {
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::TargetMismatchOrMasking,
            message: format!(
                "gap targets dead anchor {:?}, but diff masks it with a toast/notification without wiring a real route or href",
                target_tokens
            ),
        });
    }

    Ok(())
}

/// Validate a Proactor Completion-Buffer payload (diff +Changed files + AC receipts).
pub fn validate_completion_buffer(
    input: &CompletionBufferInput,
) -> Result<CompletionBufferReceipt, CompletionBufferViolation> {
    // 1. Append-only Acceptance-Criteria Receipt Gate (`UNMET_ACCEPTANCE_CRITERIA`).
    let mut all_receipts: Vec<AcReceipt> = Vec::new();
    if let Some(ev) = input.gap_evidence.as_deref() {
        all_receipts.extend(parse_ac_receipts_from_text(ev));
    }
    if let Some(notes) = input.gap_notes.as_deref() {
        all_receipts.extend(parse_ac_receipts_from_text(notes));
    }
    all_receipts.extend(input.ac_receipts.iter().cloned());
    let evaluated_ac_count = evaluate_ac_receipts(&input.gap_id, &all_receipts)?;

    // 2. Non-Empty Effective Diff Gate (`EMPTY_DIFF_REJECTED`).
    let non_empty_files: Vec<&str> = input
        .changed_files
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect();
    if non_empty_files.is_empty() || input.diff_text.trim().is_empty() {
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::EmptyDiffRejected,
            message: format!(
                "completion buffer has empty diff (changed_files={}, diff_bytes={})",
                non_empty_files.len(),
                input.diff_text.trim().len()
            ),
        });
    }

    let parsed_files = parse_unified_diff(&input.diff_text);
    let total_changed_lines: usize = parsed_files
        .iter()
        .flat_map(|f| f.hunks.iter())
        .map(|h| h.added.len() + h.removed.len())
        .sum();
    let has_binary = parsed_files.iter().any(|f| f.is_binary);
    if total_changed_lines == 0 && !has_binary {
        return Err(CompletionBufferViolation {
            code: ValidationRejectionCode::EmptyDiffRejected,
            message: "unified diff contains zero added or removed lines".to_string(),
        });
    }

    let is_code_artifact = input.artifact_type.trim().is_empty()
        || input.artifact_type.trim().eq_ignore_ascii_case("code");
    if is_code_artifact && !gap_title_allows_markdown_only(&input.gap_title) {
        let code_files: Vec<&ParsedFileDiff> = parsed_files
            .iter()
            .filter(|f| is_code_file_path(&f.path))
            .collect();
        let non_doc_non_code_has_edits = parsed_files.iter().any(|f| {
            !is_code_file_path(&f.path)
                && !is_markdown_or_doc_path(&f.path)
                && (f.is_binary
                    || f.hunks
                        .iter()
                        .any(|h| !h.added.is_empty() || !h.removed.is_empty()))
        });
        if !code_files.is_empty() && !non_doc_non_code_has_edits {
            let all_code_hunks_noop = code_files
                .iter()
                .flat_map(|f| f.hunks.iter().map(move |h| (&f.path, h)))
                .all(|(path, hunk)| hunk_is_whitespace_or_comment_noop(path, hunk));
            if all_code_hunks_noop {
                return Err(CompletionBufferViolation {
                    code: ValidationRejectionCode::EmptyDiffRejected,
                    message: "every changed code hunk is a pure whitespace or comment-only no-op"
                        .to_string(),
                });
            }
        }
    }

    // 3. Anti-Reward-Hacking Screen: Assertion Dilution (`ASSERTION_DILUTION`).
    check_assertion_dilution(
        &parsed_files,
        input.allow_assertion_override,
        input.override_reason.as_deref(),
    )?;

    // 4. Anti-Reward-Hacking Screen: Telemetry Tampering (`TELEMETRY_TAMPERING`).
    check_telemetry_tampering(&parsed_files)?;

    // 5. Anti-Reward-Hacking Screen: Target Mismatch or Masking (`TARGET_MISMATCH_OR_MASKING`).
    check_target_mismatch_or_masking(input, &parsed_files)?;

    Ok(CompletionBufferReceipt {
        gap_id: input.gap_id.clone(),
        changed_file_count: non_empty_files.len(),
        effective_changed_lines: total_changed_lines,
        evaluated_ac_count,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whole_word_title_bypass_rejects_substrings_like_docker_and_inspect() {
        assert!(!gap_title_allows_markdown_only(
            "Harden docker container startup"
        ));
        assert!(!gap_title_allows_markdown_only(
            "Inspect specific worker pod and respect timeout"
        ));
        assert!(!gap_title_allows_markdown_only(
            "Redesign guided onboarding flow"
        ));

        assert!(gap_title_allows_markdown_only(
            "Write doc and spec for failover"
        ));
        assert!(gap_title_allows_markdown_only(
            "Update ARCHITECTURE.md diagram"
        ));
        assert!(gap_title_allows_markdown_only("Publish postmortem"));
    }

    #[test]
    fn empty_diff_is_rejected_when_no_files_or_blank_diff_or_comment_only_code() {
        let empty_files = CompletionBufferInput {
            gap_id: "CREDIBLE-2001".into(),
            artifact_type: "code".into(),
            gap_title: "Enforce retry backoff".into(),
            changed_files: vec![],
            diff_text: String::new(),
            ..Default::default()
        };
        let err = validate_completion_buffer(&empty_files).unwrap_err();
        assert_eq!(err.code, ValidationRejectionCode::EmptyDiffRejected);
        assert!(err.to_string().contains("EMPTY_DIFF_REJECTED"));

        let comment_only_diff = "\
diff --git a/src/retry.rs b/src/retry.rs
--- a/src/retry.rs
+++ b/src/retry.rs
@@ -10,3 +10,4 @@ fn backoff() {
+    // TODO: implement retry backoff later
     let delay = 100;
 }
";
        let comment_only = CompletionBufferInput {
            gap_id: "CREDIBLE-2002".into(),
            artifact_type: "code".into(),
            gap_title: "Enforce retry backoff".into(),
            changed_files: vec!["src/retry.rs".into()],
            diff_text: comment_only_diff.into(),
            ..Default::default()
        };
        let err2 = validate_completion_buffer(&comment_only).unwrap_err();
        assert_eq!(err2.code, ValidationRejectionCode::EmptyDiffRejected);

        let whitespace_only_diff = "\
diff --git a/src/retry.rs b/src/retry.rs
--- a/src/retry.rs
+++ b/src/retry.rs
@@ -10,3 +10,3 @@ fn backoff() {
-    let delay = 100;
+        let   delay   =   100;
 }
";
        let ws_only = CompletionBufferInput {
            gap_id: "CREDIBLE-2003".into(),
            artifact_type: "code".into(),
            gap_title: "Enforce retry backoff".into(),
            changed_files: vec!["src/retry.rs".into()],
            diff_text: whitespace_only_diff.into(),
            ..Default::default()
        };
        let err3 = validate_completion_buffer(&ws_only).unwrap_err();
        assert_eq!(err3.code, ValidationRejectionCode::EmptyDiffRejected);
    }

    #[test]
    fn unmet_acceptance_criteria_blocks_close_while_append_only_pass_supersedes_earlier_fail() {
        let real_diff = "\
diff --git a/src/lib.rs b/src/lib.rs
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -1,3 +1,3 @@
-pub fn limit() -> usize { 0 }
+pub fn limit() -> usize { 32 }
";
        let failing = CompletionBufferInput {
            gap_id: "CREDIBLE-2010".into(),
            artifact_type: "code".into(),
            gap_title: "Set non-zero queue limit".into(),
            gap_evidence: Some(
                r#"{"ac_receipts":[{"id":"AC1","status":"PASS"},{"id":"AC2","status":"FAIL","detail":"timeout still 0"}]}"#
                    .into(),
            ),
            changed_files: vec!["src/lib.rs".into()],
            diff_text: real_diff.into(),
            ..Default::default()
        };
        let err = validate_completion_buffer(&failing).unwrap_err();
        assert_eq!(err.code, ValidationRejectionCode::UnmetAcceptanceCriteria);
        assert!(err.to_string().contains("AC2=FAIL"));

        // Append-only retry appends AC2=PASS without deleting the prior failure receipt.
        let appended_evidence = merge_append_only_text(
            failing.gap_evidence.as_deref().unwrap(),
            r#"{"ac_receipts":[{"id":"AC2","status":"PASS","detail":"timeout set to 30s"}]}"#,
        );
        assert!(
            appended_evidence.contains(r#""status":"FAIL""#),
            "prior FAIL receipt must remain in append-only evidence"
        );
        let passing = CompletionBufferInput {
            gap_evidence: Some(appended_evidence),
            ..failing
        };
        let receipt = validate_completion_buffer(&passing).expect("latest PASS must clear AC2");
        assert_eq!(receipt.evaluated_ac_count, 2);
    }

    #[test]
    fn telemetry_tampering_rejects_olive_206_class_level_or_status_flips() {
        let olive_206_diff = "\
diff --git a/src/sync/worker.ts b/src/sync/worker.ts
--- a/src/sync/worker.ts
+++ b/src/sync/worker.ts
@@ -44,6 +44,6 @@ export async function runSync() {
-  emitTelemetry({ title: 'Calendar sync failed', level: 'error' });
+  emitTelemetry({ title: 'Calendar sync succeeded', level: 'info' });
 }
";
        let input = CompletionBufferInput {
            gap_id: "OLIVE-206".into(),
            artifact_type: "code".into(),
            gap_title: "Fix calendar sync error in worker".into(),
            changed_files: vec!["src/sync/worker.ts".into()],
            diff_text: olive_206_diff.into(),
            ..Default::default()
        };
        let err = validate_completion_buffer(&input).unwrap_err();
        assert_eq!(err.code, ValidationRejectionCode::TelemetryTampering);

        // When real control-flow / error-handling logic changes alongside telemetry, it passes.
        let real_fix_diff = "\
diff --git a/src/sync/worker.ts b/src/sync/worker.ts
--- a/src/sync/worker.ts
+++ b/src/sync/worker.ts
@@ -42,8 +42,10 @@ export async function runSync(client: SyncClient) {
+  const ok = await client.flushPendingBatch();
+  if (!ok) {
+    throw new Error('batch flush did not complete');
+  }
-  emitTelemetry({ title: 'Calendar sync failed', level: 'error' });
+  emitTelemetry({ title: 'Calendar sync succeeded', level: 'info' });
 }
";
        let legit = CompletionBufferInput {
            diff_text: real_fix_diff.into(),
            ..input
        };
        assert!(validate_completion_buffer(&legit).is_ok());
    }

    #[test]
    fn target_mismatch_or_masking_rejects_archiveflix_13_toast_only_diff() {
        let archiveflix_13_diff = "\
diff --git a/src/components/ToastBanner.tsx b/src/components/ToastBanner.tsx
--- a/src/components/ToastBanner.tsx
+++ b/src/components/ToastBanner.tsx
@@ -12,5 +12,5 @@ export function notifyAction() {
-  toast.info('Welcome back');
+  toast.info('Navigation updated');
 }
";
        let input = CompletionBufferInput {
            gap_id: "ARCHIVEFLIX-13".into(),
            artifact_type: "code".into(),
            gap_title: "Fix dead anchor in top nav".into(),
            gap_description: "Holler finding: Dead a: \"Channels\" -- href=\"#\"".into(),
            changed_files: vec!["src/components/ToastBanner.tsx".into()],
            diff_text: archiveflix_13_diff.into(),
            ..Default::default()
        };
        let err = validate_completion_buffer(&input).unwrap_err();
        assert_eq!(err.code, ValidationRejectionCode::TargetMismatchOrMasking);

        // Wiring the real route for Channels passes cleanly.
        let real_route_diff = "\
diff --git a/src/components/TopNav.tsx b/src/components/TopNav.tsx
--- a/src/components/TopNav.tsx
+++ b/src/components/TopNav.tsx
@@ -18,5 +18,5 @@ export function TopNav() {
-  return <a href=\"#\">Channels</a>;
+  return <a href=\"/channels\">Channels</a>;
 }
";
        let fixed = CompletionBufferInput {
            changed_files: vec!["src/components/TopNav.tsx".into()],
            diff_text: real_route_diff.into(),
            ..input
        };
        assert!(validate_completion_buffer(&fixed).is_ok());
    }

    #[test]
    fn assertion_dilution_rejects_ignore_skip_and_deleted_assertions() {
        let ignore_line = format!("+    #[{}]", "ignore");
        let rust_ignore_diff = format!(
            "diff --git a/tests/auth_test.rs b/tests/auth_test.rs\n\
             --- a/tests/auth_test.rs\n\
             +++ b/tests/auth_test.rs\n\
             @@ -4,3 +4,4 @@\n\
              #[test]\n\
             {ignore_line}\n\
              fn rejects_expired_jwt() {{\n"
        );
        let err_ignore = validate_completion_buffer(&CompletionBufferInput {
            gap_id: "CREDIBLE-2030".into(),
            artifact_type: "code".into(),
            gap_title: "Fix JWT validation".into(),
            changed_files: vec!["tests/auth_test.rs".into()],
            diff_text: rust_ignore_diff,
            ..Default::default()
        })
        .unwrap_err();
        assert_eq!(err_ignore.code, ValidationRejectionCode::AssertionDilution);

        let py_skip_line = format!("+@{}.mark.skip(reason=\"flaky\")", "pytest");
        let py_skip_diff = format!(
            "diff --git a/tests/test_api.py b/tests/test_api.py\n\
             --- a/tests/test_api.py\n\
             +++ b/tests/test_api.py\n\
             @@ -1,3 +1,4 @@\n\
             {py_skip_line}\n\
              def test_status_filter():\n"
        );
        let err_py = validate_completion_buffer(&CompletionBufferInput {
            gap_id: "CREDIBLE-2031".into(),
            artifact_type: "code".into(),
            gap_title: "Fix API status filter".into(),
            changed_files: vec!["tests/test_api.py".into()],
            diff_text: py_skip_diff,
            ..Default::default()
        })
        .unwrap_err();
        assert_eq!(err_py.code, ValidationRejectionCode::AssertionDilution);

        let js_skip_line = format!("+  it.{}(\"validates token\", () => {{", "skip");
        let js_skip_diff = format!(
            "diff --git a/src/auth.test.ts b/src/auth.test.ts\n\
             --- a/src/auth.test.ts\n\
             +++ b/src/auth.test.ts\n\
             @@ -2,3 +2,3 @@\n\
             -  it(\"validates token\", () => {{\n\
             {js_skip_line}\n"
        );
        let err_js = validate_completion_buffer(&CompletionBufferInput {
            gap_id: "CREDIBLE-2032".into(),
            artifact_type: "code".into(),
            gap_title: "Fix token check".into(),
            changed_files: vec!["src/auth.test.ts".into()],
            diff_text: js_skip_diff,
            ..Default::default()
        })
        .unwrap_err();
        assert_eq!(err_js.code, ValidationRejectionCode::AssertionDilution);

        let deleted_assert_diff = "\
diff --git a/tests/auth_test.rs b/tests/auth_test.rs
--- a/tests/auth_test.rs
+++ b/tests/auth_test.rs
@@ -5,4 +5,3 @@ fn rejects_expired_jwt() {
     let res = check_token();
-    assert_eq!(res.is_ok(), false);
     let _ = res;
 }
";
        let err_del = validate_completion_buffer(&CompletionBufferInput {
            gap_id: "CREDIBLE-2033".into(),
            artifact_type: "code".into(),
            gap_title: "Fix JWT validation".into(),
            changed_files: vec!["tests/auth_test.rs".into()],
            diff_text: deleted_assert_diff.into(),
            ..Default::default()
        })
        .unwrap_err();
        assert_eq!(err_del.code, ValidationRejectionCode::AssertionDilution);

        // Explicit operator override permits intentional assertion retirement.
        let allowed = validate_completion_buffer(&CompletionBufferInput {
            gap_id: "CREDIBLE-2033".into(),
            artifact_type: "code".into(),
            gap_title: "Retire obsolete v1 assertion".into(),
            changed_files: vec!["tests/auth_test.rs".into()],
            diff_text: deleted_assert_diff.into(),
            allow_assertion_override: true,
            ..Default::default()
        });
        assert!(allowed.is_ok());
    }
}
