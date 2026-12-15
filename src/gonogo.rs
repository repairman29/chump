//! INFRA-3481/INFRA-5340: honest go/no-go gate on a user's vision
//! (evidence-before-build).
//!
//! `parse_verdict` is cloned from `pr_ac_coverage::parse_judge_verdicts`'s
//! keyword-anywhere-on-the-line parsing shape: robust to case and extra
//! prose from the LLM, format-agnostic ("GO -", "1. GO -", "VERDICT: GO -").

/// Verdict returned by the go/no-go judge for a single vision line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Go,
    NoGo,
    NeedsNarrowing,
    NoGoOnCost,
}

impl Verdict {
    /// True if this verdict should block the build path.
    pub fn blocks_build(self) -> bool {
        matches!(self, Verdict::NoGo | Verdict::NoGoOnCost)
    }

    /// Cost-axis gate: returns `NoGoOnCost` when the estimate exceeds the ceiling,
    /// otherwise returns the input verdict.
    pub fn cost_axis(self, estimate_usd: f64, ceiling_usd: f64) -> Verdict {
        if estimate_usd > ceiling_usd {
            Verdict::NoGoOnCost
        } else {
            self
        }
    }
}

/// Parse a single LLM-shaped go/no-go output line into a [`Verdict`].
/// `NO-GO` is checked before `GO` since "NO-GO" contains "GO" as a substring
/// (same ordering trick as `parse_judge_verdicts`'s `UNMET`-before-`MET`).
/// Returns `None` if the line contains none of the recognized keywords.
pub(crate) fn parse_verdict(line: &str) -> Option<Verdict> {
    let up = line.to_uppercase();
    if up.contains("NO-GO-ON-COST") || up.contains("NO GO ON COST") {
        Some(Verdict::NoGoOnCost)
    } else if up.contains("NO-GO") || up.contains("NO GO") || up.contains("NOGO") {
        Some(Verdict::NoGo)
    } else if up.contains("NEEDS-NARROWING") || up.contains("NEEDS NARROWING") {
        Some(Verdict::NeedsNarrowing)
    } else if up.contains("GO") {
        Some(Verdict::Go)
    } else {
        None
    }
}

/// Free-function form of [`Verdict::cost_axis`] (INFRA-3481 AC2).
pub fn cost_axis(verdict: Verdict, estimate_usd: f64, ceiling_usd: f64) -> Verdict {
    verdict.cost_axis(estimate_usd, ceiling_usd)
}

impl Verdict {
    pub fn label(self) -> &'static str {
        match self {
            Verdict::Go => "GO",
            Verdict::NoGo => "NO-GO",
            Verdict::NeedsNarrowing => "NEEDS-NARROWING",
            Verdict::NoGoOnCost => "NO-GO-ON-COST",
        }
    }
}

/// Full gate result.
#[derive(Debug, Clone)]
pub struct Outcome {
    pub verdict: Verdict,
    pub reason: String,
    pub cost_estimate_usd: f64,
    pub tier_ceiling_usd: f64,
}

/// Parse the judge reply. A line whose trimmed text starts with `VERDICT:` is
/// authoritative: the verdict is read only from the token between the prefix
/// and the first " - " (so prose like "Going through this…" before it, or a
/// reason containing "no good", cannot flip the verdict). Only when no
/// `VERDICT:` line exists do we fall back to the first keyword-bearing line.
/// Optional `COST_USD: <n>` line (non-finite values are ignored).
pub(crate) fn parse_reply(text: &str) -> Option<(Verdict, String, Option<f64>)> {
    let mut tagged: Option<(Verdict, String)> = None;
    let mut fallback: Option<(Verdict, String)> = None;
    let mut cost = None;
    let reason_of = |line: &str| {
        line.split_once(" - ")
            .map(|x| x.1.trim().to_string())
            .unwrap_or_else(|| line.trim().to_string())
    };
    for line in text.lines() {
        let trimmed = line.trim();
        let up = trimmed.to_uppercase();
        if let Some(rest) = up.strip_prefix("COST_USD:") {
            cost = parse_cost(rest.trim().trim_start_matches('$'));
            continue;
        }
        if up.starts_with("VERDICT:") {
            if tagged.is_none() {
                let body = &trimmed["VERDICT:".len()..];
                let token = body.split_once(" - ").map(|x| x.0).unwrap_or(body);
                if let Some(v) = parse_verdict(token) {
                    tagged = Some((v, reason_of(line)));
                }
            }
            continue;
        }
        if fallback.is_none() {
            if let Some(v) = parse_verdict(line) {
                fallback = Some((v, reason_of(line)));
            }
        }
    }
    tagged.or(fallback).map(|(v, r)| (v, r, cost))
}

/// Parse a USD estimate; rejects NaN/inf so `NaN > ceiling` can't slip past the cost axis.
pub(crate) fn parse_cost(s: &str) -> Option<f64> {
    s.trim().parse::<f64>().ok().filter(|c| c.is_finite())
}

/// Ask the LLM judge (same `chump llm-complete` rail as `llm_judge_ac`).
/// Model via `CHUMP_GONOGO_MODEL` (default `opus`). `None` if unavailable/unparseable.
pub(crate) fn run_llm_gonogo(vision: &str) -> Option<(Verdict, String, Option<f64>)> {
    use std::io::Write;
    use std::process::{Command, Stdio};
    let prompt = format!(
        "You are a skeptical venture reviewer giving an honest go/no-go on a user's vision BEFORE \
         anything is built. Default-bias NO-GO. Demand evidence of real demand; be skeptical of \
         incumbents already serving it; evidence-before-build.\n\n\
         Vision: {vision}\n\n\
         Reply with EXACTLY two lines and nothing else:\n\
         VERDICT: GO|NO-GO|NEEDS-NARROWING - <=25-word plain-language reason\n\
         COST_USD: <estimated USD to build a first working version>\n"
    );
    let bin = std::env::var("CHUMP_REAL_BINARY").unwrap_or_else(|_| "chump".to_string());
    let model = std::env::var("CHUMP_GONOGO_MODEL").unwrap_or_else(|_| "opus".to_string());
    let mut child = Command::new(&bin)
        .args(["llm-complete", "--model", &model, "--max-tokens", "200"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    if let Some(mut si) = child.stdin.take() {
        let _ = si.write_all(prompt.as_bytes());
    }
    let out = child.wait_with_output().ok()?;
    // A failed judge run is "unavailable" (fail-open path in evaluate), never a
    // verdict scraped from whatever error text it printed.
    if !out.status.success() {
        return None;
    }
    parse_reply(&String::from_utf8_lossy(&out.stdout))
}

/// Evaluate the gate. Honors `CHUMP_GONOGO_FORCE_VERDICT` (test seam) and
/// `CHUMP_GONOGO_TIER` (xs|s|m|l, default m) / `CHUMP_GONOGO_COST_ESTIMATE_USD`.
/// Fails open (Go + note) when the judge is unavailable and nothing is forced.
pub fn evaluate(vision: &str) -> Outcome {
    let tier = std::env::var("CHUMP_GONOGO_TIER").unwrap_or_else(|_| "m".to_string());
    let ceiling = crate::budget_tracker::tier_default_cost_usd(&tier);
    let env_cost = std::env::var("CHUMP_GONOGO_COST_ESTIMATE_USD")
        .ok()
        .and_then(|v| parse_cost(&v));
    let (verdict, reason, llm_cost) = if let Ok(f) = std::env::var("CHUMP_GONOGO_FORCE_VERDICT") {
        match parse_verdict(&f) {
            Some(v) => (v, format!("forced verdict {} (test seam)", v.label()), None),
            None => (
                Verdict::Go,
                format!("unrecognized forced verdict {f:?}"),
                None,
            ),
        }
    } else {
        run_llm_gonogo(vision).unwrap_or((
            Verdict::Go,
            "go/no-go judge unavailable; failing open".to_string(),
            None,
        ))
    };
    let cost = env_cost.or(llm_cost).unwrap_or(0.0);
    let verdict = cost_axis(verdict, cost, ceiling);
    let reason = if verdict == Verdict::NoGoOnCost {
        format!("estimated build cost ${cost:.2} exceeds tier ceiling ${ceiling:.2}")
    } else {
        reason
    };
    Outcome {
        verdict,
        reason,
        cost_estimate_usd: cost,
        tier_ceiling_usd: ceiling,
    }
}

pub fn render_json(o: &Outcome) -> String {
    serde_json::json!({
        "verdict": o.verdict.label(),
        "reason": o.reason,
        "cost_estimate_usd": o.cost_estimate_usd,
        "tier_ceiling_usd": o.tier_ceiling_usd,
    })
    .to_string()
}

pub fn render_human(o: &Outcome) -> String {
    format!(
        "go/no-go: {}\n  {}\n  est. cost ${:.2} vs tier ceiling ${:.2}",
        o.verdict.label(),
        o.reason,
        o.cost_estimate_usd,
        o.tier_ceiling_usd
    )
}

/// `chump gonogo "<vision>" [--json]`; exit 1 when the verdict blocks the build.
pub fn run_cli(args: &[String]) -> i32 {
    let json = args.iter().any(|a| a == "--json");
    let vision = args
        .iter()
        .skip(1)
        .filter(|a| !a.starts_with("--"))
        .cloned()
        .collect::<Vec<_>>()
        .join(" ");
    if vision.trim().is_empty() {
        eprintln!("Usage: chump gonogo \"<vision>\" [--json]");
        return 2;
    }
    let o = evaluate(&vision);
    if json {
        println!("{}", render_json(&o));
    } else {
        println!("{}", render_human(&o));
    }
    if o.verdict.blocks_build() {
        1
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn test_cost_axis_free_fn() {
        assert_eq!(cost_axis(Verdict::Go, 8.0, 5.0), Verdict::NoGoOnCost);
        assert_eq!(cost_axis(Verdict::Go, 3.0, 5.0), Verdict::Go);
        // Boundary: estimate == ceiling is not over budget (pins `>` vs `>=`).
        assert_eq!(cost_axis(Verdict::Go, 5.0, 5.0), Verdict::Go);
        assert_eq!(parse_verdict("NO-GO-ON-COST"), Some(Verdict::NoGoOnCost));
        assert_eq!(
            cost_axis(Verdict::NeedsNarrowing, 3.0, 5.0),
            Verdict::NeedsNarrowing
        );
    }

    #[test]
    fn test_parse_reply() {
        let (v, r, c) = parse_reply("VERDICT: NO-GO - incumbents win\nCOST_USD: 12.5").unwrap();
        assert_eq!(v, Verdict::NoGo);
        assert_eq!(r, "incumbents win");
        assert_eq!(c, Some(12.5));
        assert!(parse_reply("nothing").is_none());
    }

    #[test]
    fn test_parse_reply_preamble_cannot_flip_no_go() {
        // B1: GO-ish prose before the VERDICT: line must not win.
        let (v, r, _) = parse_reply(
            "Going through this carefully, good ago category Google.\nVERDICT: NO-GO - no demand",
        )
        .unwrap();
        assert_eq!(v, Verdict::NoGo);
        assert_eq!(r, "no demand");
        // Reason text cannot flip the verdict token either.
        let (v, _, _) = parse_reply("VERDICT: GO - no good incumbents exist").unwrap();
        assert_eq!(v, Verdict::Go);
        // No VERDICT: line: fall back to first keyword line.
        let (v, _, _) = parse_reply("1. NEEDS-NARROWING - too broad").unwrap();
        assert_eq!(v, Verdict::NeedsNarrowing);
    }

    #[test]
    fn test_parse_cost_rejects_non_finite() {
        assert_eq!(parse_cost("NaN"), None);
        assert_eq!(parse_cost("inf"), None);
        assert_eq!(parse_cost("12.5"), Some(12.5));
        let (_, _, c) = parse_reply("VERDICT: GO - ok\nCOST_USD: NaN").unwrap();
        assert_eq!(c, None);
    }

    #[test]
    fn test_render_json_keys() {
        let o = Outcome {
            verdict: Verdict::NoGoOnCost,
            reason: "x".into(),
            cost_estimate_usd: 8.0,
            tier_ceiling_usd: 5.0,
        };
        let j: serde_json::Value = serde_json::from_str(&render_json(&o)).unwrap();
        assert_eq!(j["verdict"], "NO-GO-ON-COST");
        assert_eq!(j["tier_ceiling_usd"], 5.0);
    }

    use super::*;

    #[test]
    fn test_parse_verdict_fixture() {
        let fixture = [
            (
                "VERDICT: GO - clear demand signal, no incumbent risk",
                Some(Verdict::Go),
            ),
            ("1. GO - evidence supports build", Some(Verdict::Go)),
            (
                "VERDICT: NO-GO - no evidence of demand",
                Some(Verdict::NoGo),
            ),
            (
                "2. NO-GO - incumbent already dominates this niche",
                Some(Verdict::NoGo),
            ),
            (
                "VERDICT: NEEDS-NARROWING - vision too broad, narrow the ICP first",
                Some(Verdict::NeedsNarrowing),
            ),
        ];
        for (line, expected) in fixture {
            assert_eq!(parse_verdict(line), expected, "line={line:?}");
        }
    }

    #[test]
    fn test_parse_verdict_unrecognized() {
        assert_eq!(parse_verdict("no keyword here"), None);
    }

    #[test]
    fn test_blocks_build() {
        assert!(Verdict::NoGo.blocks_build());
        assert!(Verdict::NoGoOnCost.blocks_build());
        assert!(!Verdict::Go.blocks_build());
        assert!(!Verdict::NeedsNarrowing.blocks_build());
    }
}
