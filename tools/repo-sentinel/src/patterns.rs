//! What counts as a secret, and how it is redacted. No I/O here.
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Severity {
    Low,
    Medium,
    High,
    Critical,
}

impl Severity {
    pub fn parse(s: &str) -> Option<Self> {
        match s.to_lowercase().as_str() {
            "low" => Some(Severity::Low),
            "medium" => Some(Severity::Medium),
            "high" => Some(Severity::High),
            "critical" => Some(Severity::Critical),
            _ => None,
        }
    }

    pub fn label(&self) -> &'static str {
        match self {
            Severity::Low => "low",
            Severity::Medium => "medium",
            Severity::High => "high",
            Severity::Critical => "critical",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SecretHit {
    pub service: String,
    pub rule_id: String,
    pub severity: Severity,
    pub redacted: String,
}

/// Show enough to recognise a token, never enough to use it. Short tokens are hidden entirely.
pub fn redact_token(token: &str) -> String {
    let chars: Vec<char> = token.chars().collect();
    if chars.len() < 24 {
        return "****REDACTED****".to_string();
    }
    let head: String = chars[..6].iter().collect();
    let tail: String = chars[chars.len() - 4..].iter().collect();
    format!("{head}****...{tail}")
}

const IGNORE_MARKER: &str = "sentinel:ignore";

fn is_placeholder(token: &str) -> bool {
    let t = token.to_lowercase();
    [
        "example",
        "your_",
        "your-",
        "replace_me",
        "placeholder",
        "dummy",
        "redacted",
        "xxxx",
        "000000",
    ]
    .iter()
    .any(|p| t.contains(p))
}

/// A file whose name alone says it should not be in a repository.
pub fn classify_leak_filename(rel_path: &str) -> Option<(&'static str, &'static str)> {
    let name = rel_path.rsplit('/').next()?.to_lowercase();
    if let Some(stem) = name
        .strip_suffix(".bak")
        .or_else(|| name.strip_suffix(".backup"))
    {
        // Any other backup file is judged by its contents, like every file.
        return sensitive_name(stem).map(|_| ("leak-backup-file", "Backup of a credential file"));
    }
    sensitive_name(&name)
}

fn sensitive_name(name: &str) -> Option<(&'static str, &'static str)> {
    let template = [".example", ".sample", ".template", ".dist", ".schema"];
    if name == ".env" || name.starts_with(".env.") {
        if template.iter().any(|s| name.ends_with(s)) {
            return None;
        }
        return Some(("leak-env-file", "Environment file"));
    }
    if name.ends_with(".json")
        && ((name.contains("service") && name.contains("account"))
            || name.contains("credentials")
            || name == "clawdbot.json")
    {
        return Some(("leak-credential-json", "Credential JSON"));
    }
    if name.ends_with(".p12") || name.ends_with(".pfx") {
        return Some(("leak-private-cert", "Private key archive"));
    }
    if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(&name) {
        return Some(("leak-ssh-key", "Private SSH key file"));
    }
    None
}

struct Rule {
    service: &'static str,
    id: &'static str,
    prefix: &'static str,
    /// Characters required after the prefix.
    min_body: usize,
    /// The prefix is short enough to appear inside ordinary words or base64,
    /// so it must not directly follow a letter, digit, `_` or `-`.
    boundary: bool,
    severity: Severity,
}

const fn rule(
    service: &'static str,
    id: &'static str,
    prefix: &'static str,
    min_body: usize,
    boundary: bool,
    severity: Severity,
) -> Rule {
    Rule {
        service,
        id,
        prefix,
        min_body,
        boundary,
        severity,
    }
}

use Severity::{Critical, High, Medium};

const RULES: &[Rule] = &[
    rule("Stripe", "stripe-live-key", "sk_live_", 16, false, Critical),
    rule(
        "Stripe",
        "stripe-restricted-key",
        "rk_live_",
        16,
        false,
        Critical,
    ),
    rule(
        "Stripe",
        "stripe-webhook-secret",
        "whsec_",
        24,
        false,
        Critical,
    ),
    rule(
        "Supabase",
        "supabase-secret-key",
        "sb_secret_",
        20,
        false,
        Critical,
    ),
    rule("Supabase", "supabase-pat", "sbp_", 36, true, Critical),
    rule(
        "OpenAI",
        "openai-project-key",
        "sk-proj-",
        40,
        true,
        Critical,
    ),
    rule(
        "OpenAI",
        "openai-svcacct-key",
        "sk-svcacct-",
        40,
        true,
        Critical,
    ),
    rule(
        "Anthropic",
        "anthropic-api-key",
        "sk-ant-",
        40,
        true,
        Critical,
    ),
    rule("GitHub", "github-pat", "ghp_", 36, false, Critical),
    rule(
        "GitHub",
        "github-fine-pat",
        "github_pat_",
        60,
        false,
        Critical,
    ),
    rule("GitHub", "github-oauth", "gho_", 36, false, Critical),
    rule("GitHub", "github-app-user", "ghu_", 36, false, Critical),
    rule("GitHub", "github-app-server", "ghs_", 36, false, Critical),
    rule("GitHub", "github-refresh", "ghr_", 36, false, Critical),
    rule("GitLab", "gitlab-pat", "glpat-", 20, true, Critical),
    rule("npm", "npm-token", "npm_", 36, true, Critical),
    rule("AWS", "aws-access-key-id", "AKIA", 16, true, High),
    rule("AWS", "aws-temp-key-id", "ASIA", 16, true, High),
    rule("Google", "google-api-key", "AIza", 35, true, High),
    rule("Groq", "groq-api-key", "gsk_", 40, true, High),
    rule("Slack", "slack-token", "xoxb-", 20, true, High),
    rule("Slack", "slack-user-token", "xoxp-", 20, true, High),
];

fn is_token_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
}

/// The run of bytes from `start` that satisfy `f`. Only ASCII is accepted, so slicing is safe.
fn run_from(line: &str, start: usize, f: impl Fn(u8) -> bool) -> &str {
    let len = line.as_bytes()[start..]
        .iter()
        .take_while(|b| b.is_ascii() && f(**b))
        .count();
    &line[start..start + len]
}

fn at_boundary(line: &str, pos: usize) -> bool {
    let b = line.as_bytes();
    if pos == 0 || !is_token_byte(b[pos - 1]) {
        return true;
    }
    // "\nAKIA..." inside a string literal: the `n` belongs to the escape.
    pos >= 2 && b[pos - 2] == b'\\' && matches!(b[pos - 1], b'n' | b't' | b'r')
}

fn body_ok(r: &Rule, body: &str) -> bool {
    // AWS key IDs are exactly 16 upper-case alphanumerics after the prefix. About 1 in 28
    // has no digit, so a digit cannot be required.
    if r.service == "AWS" {
        return body.len() == 16
            && body
                .bytes()
                .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit());
    }
    // A digit tells a key from an identifier, but 1 in 30 GitLab keys has none. Accept mixed
    // case instead, except in long names with underscores (`npm_package_config_someName`).
    let has = |f: fn(&u8) -> bool| body.as_bytes().iter().any(f);
    let mixed_case = has(u8::is_ascii_lowercase) && has(u8::is_ascii_uppercase);
    body.len() >= r.min_body
        && (has(u8::is_ascii_digit) || mixed_case && (r.min_body < 36 || !body.contains('_')))
}

pub fn scan_line_for_secrets(line: &str) -> Vec<SecretHit> {
    let mut hits = vec![];
    if line.to_lowercase().contains(IGNORE_MARKER) {
        return hits;
    }
    for r in RULES {
        for (pos, _) in line.match_indices(r.prefix) {
            if r.boundary && !at_boundary(line, pos) {
                continue;
            }
            let token = run_from(line, pos, is_token_byte);
            if body_ok(r, &token[r.prefix.len()..]) && !is_placeholder(token) {
                hits.push(SecretHit {
                    service: r.service.to_string(),
                    rule_id: r.id.to_string(),
                    severity: r.severity,
                    redacted: redact_token(token),
                });
            }
        }
    }
    for (pos, _) in line.match_indices("eyJ") {
        if at_boundary(line, pos) {
            hits.extend(classify_jwt(run_from(line, pos, |b| {
                is_token_byte(b) || b == b'.'
            })));
        }
    }
    hits
}

/// A Supabase `service_role` JWT bypasses row security; an `anon` one is meant to be public.
fn classify_jwt(token: &str) -> Option<SecretHit> {
    let mut parts = token.split('.');
    let (_, payload, sig) = (parts.next()?, parts.next()?, parts.next()?);
    if sig.len() < 16 || is_placeholder(token) {
        return None;
    }
    let claims: serde_json::Value = serde_json::from_slice(&base64url(payload)?).ok()?;
    let (service, rule_id, severity) = match claims.get("role").and_then(|r| r.as_str()) {
        Some("service_role") => ("Supabase", "supabase-service-role-jwt", Critical),
        Some("anon") => return None,
        _ => ("JSON Web Token", "jwt", Medium),
    };
    Some(SecretHit {
        service: service.to_string(),
        rule_id: rule_id.to_string(),
        severity,
        redacted: redact_token(token),
    })
}

fn base64url(s: &str) -> Option<Vec<u8>> {
    let (mut out, mut acc, mut bits) = (Vec::new(), 0u32, 0);
    for b in s.bytes() {
        let v = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'-' => 62,
            b'_' => 63,
            _ => return None,
        };
        acc = (acc << 6 | u32::from(v)) & 0xffff;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
        }
    }
    Some(out)
}

/// Armor headers (`Version:`, `Proc-Type:`) and a blank line may sit between a key's header
/// and its data, so look this many lines past the header.
const KEY_DATA_WITHIN: usize = 8;

/// Scans consecutive lines. Needed because a private key is a header *followed by* key data:
/// code that merely mentions the header string is not a leak.
#[derive(Default)]
pub struct LineScanner {
    /// Line of the last key header, and how many more lines may hold its data.
    key_header: Option<(usize, usize)>,
}

impl LineScanner {
    /// Returns `(line number, hit)`; a private key is reported at its header line.
    pub fn feed(&mut self, number: usize, line: &str) -> Vec<(usize, SecretHit)> {
        let key = || SecretHit {
            service: "private key".to_string(),
            rule_id: "private-key-block".to_string(),
            severity: Critical,
            redacted: "****REDACTED****".to_string(),
        };
        let mut hits: Vec<_> = scan_line_for_secrets(line)
            .into_iter()
            .map(|h| (number, h))
            .collect();
        if let Some((at, left)) = self.key_header.take() {
            // Indentation, quotes, and comment or diff markers.
            let body =
                line.trim_start_matches(|c: char| c.is_whitespace() || "\"'`+#/*>|".contains(c));
            if is_key_data(body) {
                hits.push((at, key()));
            } else if left > 1 && (body.is_empty() || is_armor_header(body)) {
                self.key_header = Some((at, left - 1));
            }
        }
        if !line.to_lowercase().contains(IGNORE_MARKER) {
            for rest in after_key_headers(line) {
                // The whole key on one line, its newlines escaped (perhaps twice) or made spaces.
                let body = rest.trim_start_matches([' ', '\\', 'n', 'r']);
                if body.len() < rest.len() && is_key_data(body) {
                    hits.push((number, key()));
                    self.key_header = None;
                } else {
                    self.key_header = Some((number, KEY_DATA_WITHIN));
                }
            }
        }
        hits
    }

    /// An unchanged line of a diff: it can carry a key's header, but is not itself reported.
    pub fn skip(&mut self, number: usize, line: &str) {
        self.feed(number, line);
    }
}

/// `Version: GnuPG v2`
fn is_armor_header(line: &str) -> bool {
    line.split_once(": ")
        .is_some_and(|(name, _)| name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'))
}

/// What follows each private key header on the line; a certificate may come first.
fn after_key_headers(line: &str) -> impl Iterator<Item = &str> {
    line.split("-----BEGIN ").skip(1).filter_map(|header| {
        let (kind, rest) = header.split_once("-----")?;
        (kind.ends_with("PRIVATE KEY") || kind.ends_with("PRIVATE KEY BLOCK")).then_some(rest)
    })
}

fn is_key_data(s: &str) -> bool {
    run_from(s, 0, |b| {
        b.is_ascii_alphanumeric() || b == b'+' || b == b'/' || b == b'='
    })
    .len()
        >= 32
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Tokens are built at run time so this source never contains a token-shaped string.
    fn body(n: usize) -> String {
        "A1b2C3d4E5f6G7h8I9j0".chars().cycle().take(n).collect()
    }

    fn ids(line: &str) -> Vec<String> {
        scan_line_for_secrets(line)
            .into_iter()
            .map(|h| h.rule_id)
            .collect()
    }

    #[test]
    fn severity_orders_and_round_trips() {
        assert!(Critical > High && High > Medium && Medium > Severity::Low);
        for s in [Severity::Low, Medium, High, Critical] {
            assert_eq!(Severity::parse(s.label()), Some(s));
        }
        assert_eq!(Severity::parse("invalid"), None);
    }

    #[test]
    fn every_rule_fires_once_and_needs_its_full_length() {
        for r in RULES {
            let b = body(r.min_body).to_uppercase();
            assert_eq!(ids(&format!("k={}{b}", r.prefix)), [r.id], "{}", r.id);
            let short = &b[..r.min_body - 1];
            assert!(ids(&format!("k={}{short}", r.prefix)).is_empty());
        }
    }

    #[test]
    fn keys_without_a_digit_are_found() {
        let letters = |n| {
            "QwErTyUiOpAsDfGhJkLz"
                .chars()
                .cycle()
                .take(n)
                .collect::<String>()
        };
        let aws = letters(16).to_uppercase();
        assert_eq!(ids(&format!("k=AKIA{aws}")), ["aws-access-key-id"]);
        assert_eq!(ids(&format!("k=glpat-{}", letters(20))), ["gitlab-pat"]);
        assert_eq!(
            ids(&format!("k=sk_live_{}", letters(24))),
            ["stripe-live-key"]
        );
        assert!(ids("npm_package_config_someVeryLongCamelCaseSettingName").is_empty());
    }

    #[test]
    fn finds_a_real_token_after_a_placeholder() {
        let line = format!("ghp_EXAMPLE{} ghp_{}", body(36), body(36));
        assert_eq!(ids(&line), ["github-pat"]);
    }

    #[test]
    fn ordinary_words_and_short_fragments_are_quiet() {
        assert!(ids("ghp_this_is_just_a_very_long_identifier_name_here").is_empty());
        assert!(ids(&format!("xAKIA{}", body(16).to_uppercase())).is_empty());
        assert!(ids("x = \"eyJhbGciOi\"").is_empty());
        assert!(ids(&format!("ghp_{} # sentinel:ignore", body(36))).is_empty());
    }

    #[test]
    fn boundary_allows_an_escaped_newline() {
        assert_eq!(
            ids(&format!("\"a\\nAKIA{}\"", body(16).to_uppercase())),
            ["aws-access-key-id"]
        );
    }

    #[test]
    fn redaction_hides_short_tokens_entirely() {
        assert_eq!(redact_token(&"z".repeat(23)), "****REDACTED****");
        let t = format!("sk_live_{}", body(20));
        assert_eq!(redact_token(&t), "sk_liv****...I9j0");
    }

    #[test]
    fn jwt_severity_follows_the_role_claim() {
        // Base64url of {"role":"service_role"}, {"role":"anon"} and {"sub":"1"}.
        let jwt = |p: &str| format!("eyJhbGciOiJIUzI1NiJ9.{p}.{}", body(43));
        assert_eq!(
            ids(&jwt("eyJyb2xlIjoic2VydmljZV9yb2xlIn0")),
            ["supabase-service-role-jwt"]
        );
        assert!(ids(&jwt("eyJyb2xlIjoiYW5vbiJ9")).is_empty());
        assert_eq!(ids(&jwt("eyJzdWIiOiIxIn0")), ["jwt"]);
    }

    #[test]
    fn leak_filenames() {
        let id = |p| classify_leak_filename(p).map(|c| c.0);
        assert_eq!(id("a/.env"), Some("leak-env-file"));
        assert_eq!(id(".env.bak"), Some("leak-backup-file"));
        assert_eq!(id("gcp-service-account.json"), Some("leak-credential-json"));
        assert_eq!(id("clawdbot.json"), Some("leak-credential-json"));
        assert_eq!(id("id_rsa"), Some("leak-ssh-key"));
        for quiet in [".env.example", ".env.local.example", "notes.bak", "ca.pem"] {
            assert_eq!(id(quiet), None, "{quiet}");
        }
    }

    #[test]
    fn private_key_needs_key_data_after_the_header() {
        let head = format!("-----BEGIN RSA {}-----", "PRIVATE KEY");
        let feed = |lines: &[&str]| {
            let mut s = LineScanner::default();
            lines
                .iter()
                .enumerate()
                .flat_map(|(i, l)| s.feed(i + 1, l))
                .map(|(n, h)| (n, h.rule_id))
                .collect::<Vec<_>>()
        };
        let want = vec![(1, "private-key-block".to_string())];
        assert_eq!(feed(&[&head, &body(64)]), want);
        assert_eq!(feed(&[&format!("K=\"{head}\\n{}\"", body(64))]), want);
        assert!(feed(&[&format!("s.contains(\"{head}\")"), "}"]).is_empty());
        assert!(feed(&[&head, "..."]).is_empty());

        let pgp = format!("-----BEGIN PGP {} BLOCK-----", "PRIVATE KEY");
        assert_eq!(feed(&[&pgp, "", &body(64)]), want);
        assert_eq!(feed(&[&pgp, "Version: x", "", &body(64)]), want);
        let legacy = ["Proc-Type: 4,ENCRYPTED", "DEK-Info: AES,0", ""];
        assert_eq!(
            feed(&[&head, legacy[0], legacy[1], legacy[2], &body(64)]),
            want
        );
        assert_eq!(
            feed(&[&format!("# {head}"), &format!("# {}", body(64))]),
            want
        );
        let cert = format!("-----BEGIN CERTIFICATE-----\\n{}", body(64));
        for newline in ["\\n", "\\\\n", "\\r\\n", " "] {
            let line = format!("K={cert}{newline}{head}{newline}{}", body(64));
            assert_eq!(feed(&[&line]), want, "{newline}");
        }
        // Code that mentions the header, with a long word a few lines later.
        assert!(feed(&[&format!("f(\"{head}\");"), "", "}", &body(64)]).is_empty());
    }
}
