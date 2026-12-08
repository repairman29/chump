//! RESILIENT-2285: remote-first reads for `chump gap show` / `chump gap preflight`
//! on batphone shard nodes.
//!
//! When `CHUMP_STORE_API_URL` (or `CHUMP_GAP_API_URL`) points at the canonical
//! hub fleet-server, the hub is the single source of truth: the shard's local
//! `state.db` is a stale replica, so consulting it reintroduces split-brain.
//! Both verbs therefore query the hub first and FAIL CLOSED on any transport,
//! auth, or parse error — they never fall back to local state.

use serde_json::Value;

pub const STORE_API_URL_ENV: &str = "CHUMP_STORE_API_URL";
pub const GAP_API_URL_ENV: &str = "CHUMP_GAP_API_URL";
pub const GAP_API_TOKEN_ENV: &str = "CHUMP_GAP_API_TOKEN";
pub const BATPHONE_TOKEN_ENV: &str = "CHUMP_BATPHONE_TOKEN";

/// Authoritative hub base URL, if this node is configured as a shard.
pub fn remote_base() -> Option<String> {
    [STORE_API_URL_ENV, GAP_API_URL_ENV]
        .iter()
        .filter_map(|k| std::env::var(k).ok())
        .map(|v| v.trim().trim_end_matches('/').to_string())
        .find(|v| !v.is_empty())
}

fn token() -> Option<String> {
    [GAP_API_TOKEN_ENV, BATPHONE_TOKEN_ENV]
        .iter()
        .filter_map(|k| std::env::var(k).ok())
        .map(|v| v.trim().to_string())
        .find(|v| !v.is_empty())
}

/// Hub verdict for `GET /api/gap/preflight/{id}`.
#[derive(Debug, PartialEq, Eq)]
pub enum RemotePreflight {
    Available,
    Done,
    Claimed(String),
    NotFound,
}

pub fn parse_preflight(status: u16, body: &str) -> anyhow::Result<RemotePreflight> {
    match status {
        401 | 403 => anyhow::bail!(
            "unauthorized (HTTP {status}); check CHUMP_GAP_API_TOKEN / CHUMP_BATPHONE_TOKEN"
        ),
        200 | 404 => {}
        other => anyhow::bail!("unexpected HTTP {other}: {body}"),
    }
    let v: Value = serde_json::from_str(body)
        .map_err(|e| anyhow::anyhow!("unparsable preflight JSON ({e}): {body}"))?;
    match v["status"].as_str() {
        Some("available") => Ok(RemotePreflight::Available),
        Some("done") => Ok(RemotePreflight::Done),
        Some("not_found") => Ok(RemotePreflight::NotFound),
        Some("claimed") => Ok(RemotePreflight::Claimed(
            v["session_id"].as_str().unwrap_or("unknown").to_string(),
        )),
        other => anyhow::bail!("unknown preflight status {other:?}"),
    }
}

async fn http_get(url: &str) -> anyhow::Result<(u16, String)> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .build()?;
    let mut req = client.get(url);
    if let Some(t) = token() {
        req = req.bearer_auth(t);
    }
    let resp = req
        .send()
        .await
        .map_err(|e| anyhow::anyhow!("GET {url} failed: {e}"))?;
    let status = resp.status().as_u16();
    let body = resp.text().await.unwrap_or_default();
    Ok((status, body))
}

pub async fn preflight(base: &str, gap_id: &str) -> anyhow::Result<RemotePreflight> {
    let (s, b) = http_get(&format!("{base}/api/gap/preflight/{gap_id}")).await?;
    parse_preflight(s, &b)
}

/// Fetch one gap row (canonical GapRow JSON); `Ok(None)` on HTTP 404.
pub async fn show(base: &str, gap_id: &str) -> anyhow::Result<Option<Value>> {
    let (s, b) = http_get(&format!("{base}/api/store/gaps/{gap_id}")).await?;
    match s {
        200 => {
            Ok(Some(serde_json::from_str(&b).map_err(|e| {
                anyhow::anyhow!("unparsable gap JSON ({e}): {b}")
            })?))
        }
        404 => Ok(None),
        401 | 403 => anyhow::bail!("unauthorized (HTTP {s})"),
        other => anyhow::bail!("unexpected HTTP {other}: {b}"),
    }
}

fn text(v: &Value, k: &str) -> String {
    match &v[k] {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

/// Render a hub gap row for `chump gap show` (json / --brief / --field / yaml-ish).
pub fn render_show(
    row: &Value,
    json_out: bool,
    brief: bool,
    field: Option<&str>,
) -> Result<String, String> {
    if json_out {
        return Ok(serde_json::to_string_pretty(row).unwrap_or_default());
    }
    let closed_pr = row["closed_pr"].as_i64();
    if brief {
        let pr = closed_pr.map(|n| format!("#{n}")).unwrap_or_default();
        return Ok(format!(
            "[{}] {} — {} {}/{} {}",
            text(row, "status"),
            text(row, "id"),
            text(row, "title"),
            text(row, "priority"),
            text(row, "effort"),
            pr
        ));
    }
    if let Some(f) = field {
        return match f {
            "id"
            | "domain"
            | "title"
            | "status"
            | "priority"
            | "effort"
            | "description"
            | "acceptance_criteria"
            | "notes"
            | "depends_on"
            | "closed_date" => Ok(text(row, f).trim().to_string()),
            "closed_pr" => Ok(closed_pr.map(|n| n.to_string()).unwrap_or_default()),
            other => Err(format!("chump gap show --field: unknown field '{other}'")),
        };
    }
    let mut out = format!(
        "- id: {}\n  domain: {}\n  title: {:?}\n  status: {}\n  priority: {}\n  effort: {}\n",
        text(row, "id"),
        text(row, "domain"),
        text(row, "title"),
        text(row, "status"),
        text(row, "priority"),
        text(row, "effort"),
    );
    if let Some(n) = closed_pr {
        out.push_str(&format!("  closed_pr: {n}\n"));
    }
    let desc = text(row, "description");
    if !desc.is_empty() {
        out.push_str("  description: |\n");
        for l in desc.lines() {
            out.push_str(&format!("    {l}\n"));
        }
    }
    let ac_raw = text(row, "acceptance_criteria");
    let ac: Vec<String> = serde_json::from_str(&ac_raw).unwrap_or_default();
    if !ac.is_empty() {
        out.push_str("  acceptance_criteria:\n");
        for (i, a) in ac.iter().enumerate() {
            out.push_str(&format!("    {}. {a}\n", i + 1));
        }
    } else if !ac_raw.trim().is_empty() {
        out.push_str(&format!(
            "  acceptance_criteria:\n    1. {}\n",
            ac_raw.trim()
        ));
    }
    let notes = text(row, "notes");
    if !notes.is_empty() {
        out.push_str("  notes: |\n");
        for l in notes.lines() {
            out.push_str(&format!("    {l}\n"));
        }
    }
    Ok(out.trim_end().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_all_preflight_verdicts() {
        assert_eq!(
            parse_preflight(200, r#"{"status":"available"}"#).unwrap(),
            RemotePreflight::Available
        );
        assert_eq!(
            parse_preflight(200, r#"{"status":"done"}"#).unwrap(),
            RemotePreflight::Done
        );
        assert_eq!(
            parse_preflight(200, r#"{"status":"claimed","session_id":"s1"}"#).unwrap(),
            RemotePreflight::Claimed("s1".into())
        );
        assert_eq!(
            parse_preflight(404, r#"{"status":"not_found"}"#).unwrap(),
            RemotePreflight::NotFound
        );
    }

    #[test]
    fn unauthorized_and_garbage_fail_closed() {
        assert!(parse_preflight(401, r#"{"error":"unauthorized"}"#).is_err());
        assert!(parse_preflight(503, "").is_err());
        assert!(parse_preflight(200, "not json").is_err());
        assert!(parse_preflight(200, r#"{"status":"???"}"#).is_err());
    }

    /// Minimal one-shot HTTP server returning `status`+`body`; asserts the
    /// request carried the bearer token and path.
    async fn mock(status: u16, body: &'static str) -> (String, tokio::task::JoinHandle<String>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", l.local_addr().unwrap());
        let h = tokio::spawn(async move {
            let (mut s, _) = l.accept().await.unwrap();
            let mut buf = vec![0u8; 4096];
            let n = s.read(&mut buf).await.unwrap();
            let resp = format!(
                "HTTP/1.1 {status} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                body.len()
            );
            s.write_all(resp.as_bytes()).await.unwrap();
            String::from_utf8_lossy(&buf[..n]).to_string()
        });
        (base, h)
    }

    #[tokio::test]
    async fn remote_preflight_and_show_over_http() {
        std::env::set_var(GAP_API_TOKEN_ENV, "tok");
        let (base, h) = mock(200, r#"{"status":"claimed","session_id":"other"}"#).await;
        assert_eq!(
            preflight(&base, "X-1").await.unwrap(),
            RemotePreflight::Claimed("other".into())
        );
        let req = h.await.unwrap().to_lowercase();
        assert!(req.contains("get /api/gap/preflight/x-1") && req.contains("bearer tok"));

        let (base, _h) = mock(200, r#"{"id":"X-1","title":"t","status":"open","priority":"P1","effort":"s","acceptance_criteria":"[\"a\"]","closed_pr":null}"#).await;
        let row = show(&base, "X-1").await.unwrap().unwrap();
        let out = render_show(&row, false, false, None).unwrap();
        assert!(out.contains("- id: X-1") && out.contains("1. a"));
        assert_eq!(
            render_show(&row, false, false, Some("status")).unwrap(),
            "open"
        );

        let (base, _h) = mock(404, r#"{"error":"nf"}"#).await;
        assert!(show(&base, "X-9").await.unwrap().is_none());

        // transport failure => Err (fail closed), never a local fallback.
        assert!(preflight("http://127.0.0.1:1", "X-1").await.is_err());
    }
}
