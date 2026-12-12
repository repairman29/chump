//! INFRA-8220 — layer-aware dispatch model defaults.
//!
//! When `chump dispatch <GAP>` runs **without** an explicit `--model`, pick a
//! sensible default by inspecting the gap's file footprint — the `--paths`
//! lease scope plus any path hints parsed out of the gap description:
//!
//!   - any `.rs` under `src/` or `crates/`  → `opus`   + a 3600s subagent budget
//!     (Rust owns invariants per PHASE-R R6; it needs the strongest model and
//!     more wall-clock to land a correct, test-backed change)
//!   - **only** shell / yaml / markdown      → `sonnet` + an 1800s budget
//!     (glue + docs are cheaper and lower-stakes)
//!
//! A concrete `model:` on the gap's matched `docs/dispatch/routing.yaml` route
//! still overrides this heuristic — operators keep the routing table as the
//! final say. The selection is a pure function ([`select_default_model`]) so
//! both branches and the override are unit-testable; the thin CLI arm in
//! `main.rs` resolves the routing override, calls it, sets the budget env var,
//! and logs the choice via [`emit_dispatch_model_selected`]
//! (`kind=dispatch_model_selected`).

use chump_orchestrator::dispatch::DispatchBackend;
use chump_orchestrator::routing::Candidate;

/// Model id the Rust-under-`src/`/`crates/` branch selects.
pub const RUST_MODEL: &str = "opus";
/// Model id the shell/yaml/markdown-only branch selects.
pub const DOCS_MODEL: &str = "sonnet";
/// Subagent budget (seconds) for the Rust branch.
pub const RUST_BUDGET_SECS: u64 = 3600;
/// Subagent budget (seconds) for the shell/yaml/markdown branch.
pub const DOCS_BUDGET_SECS: u64 = 1800;

/// Which rule produced a [`ModelSelection`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Layer {
    /// At least one `.rs` file under `src/` or `crates/` in the footprint.
    RustSrc,
    /// Footprint has path signals, all of them shell/yaml/markdown.
    ShellDocs,
    /// A `docs/dispatch/routing.yaml` route pinned a concrete model.
    RoutingOverride,
}

/// The resolved default: model id, subagent budget, machine layer, and a
/// human-readable reason (logged verbatim in `dispatch_model_selected`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelSelection {
    pub model: String,
    pub budget_secs: u64,
    pub reason: String,
    pub layer: Layer,
}

/// Strip surrounding punctuation operators / code-span backticks / quotes so a
/// path mentioned inline in prose (`` `src/foo.rs`, `` or `(crates/bar/x.rs)`)
/// still classifies. Leaves interior `/`/`.` intact.
fn clean(token: &str) -> &str {
    token.trim_matches(|c: char| {
        c.is_whitespace()
            || matches!(
                c,
                '`' | '"' | '\'' | '(' | ')' | '[' | ']' | '{' | '}' | ',' | ';' | ':'
            )
    })
}

/// True for a `.rs` path under `src/` or `crates/` (either rooted or nested
/// under some prefix, e.g. `crates/chump-core/src/x.rs`).
fn is_rust_src(token: &str) -> bool {
    let t = clean(token);
    if !t.ends_with(".rs") {
        return false;
    }
    t.starts_with("src/")
        || t.starts_with("crates/")
        || t.contains("/src/")
        || t.contains("/crates/")
}

/// True for a shell / yaml / markdown path (the "glue + docs" layer).
fn is_docs_glue(token: &str) -> bool {
    let t = clean(token);
    t.ends_with(".sh") || t.ends_with(".yaml") || t.ends_with(".yml") || t.ends_with(".md")
}

/// Yield candidate path tokens from the `--paths` CSV and the description.
/// `--paths` is comma-separated; the description is split on whitespace (paths
/// are then de-punctuated by [`clean`] at classification time).
fn tokens<'a>(paths: Option<&'a str>, description: &'a str) -> Vec<&'a str> {
    let mut out: Vec<&str> = Vec::new();
    if let Some(p) = paths {
        out.extend(p.split(',').map(str::trim).filter(|s| !s.is_empty()));
    }
    out.extend(description.split_whitespace());
    out
}

/// Pure layer-aware default selector. Returns `None` when the footprint has no
/// recognizable path signal **and** no routing override — the caller then
/// leaves the model unset (preserving the pre-INFRA-8220 behavior).
///
/// `routing_override` is the concrete `model:` from the gap's matched
/// `docs/dispatch/routing.yaml` route (`None` when the route pins no model, or
/// no route matched); when present it wins over the footprint heuristic.
pub fn select_default_model(
    paths: Option<&str>,
    description: &str,
    routing_override: Option<&str>,
) -> Option<ModelSelection> {
    let mut rust = false;
    let mut docs = false;
    for tok in tokens(paths, description) {
        if is_rust_src(tok) {
            rust = true;
        } else if is_docs_glue(tok) {
            docs = true;
        }
    }

    // Footprint branch (before any override).
    let base: Option<ModelSelection> = if rust {
        Some(ModelSelection {
            model: RUST_MODEL.to_string(),
            budget_secs: RUST_BUDGET_SECS,
            reason: format!(".rs under src/ or crates/ → {RUST_MODEL} ({RUST_BUDGET_SECS}s)"),
            layer: Layer::RustSrc,
        })
    } else if docs {
        Some(ModelSelection {
            model: DOCS_MODEL.to_string(),
            budget_secs: DOCS_BUDGET_SECS,
            reason: format!("only shell/yaml/markdown → {DOCS_MODEL} ({DOCS_BUDGET_SECS}s)"),
            layer: Layer::ShellDocs,
        })
    } else {
        None
    };

    // routing.yaml route with an explicit model still overrides the heuristic.
    if let Some(m) = routing_override.map(str::trim).filter(|m| !m.is_empty()) {
        let budget = base.as_ref().map_or(DOCS_BUDGET_SECS, |b| b.budget_secs);
        let base_note = base
            .as_ref()
            .map_or_else(|| "no footprint signal".to_string(), |b| b.reason.clone());
        return Some(ModelSelection {
            model: m.to_string(),
            budget_secs: budget,
            reason: format!("routing.yaml route pinned model={m} (overrides: {base_note})"),
            layer: Layer::RoutingOverride,
        });
    }

    base
}

/// RESILIENT-2238 — which routing.yaml candidate backend may pin a model for
/// the requested `--backend`. `None` for backends that take their model from
/// their own flags rather than from routing.yaml (`opencode`, `aider`,
/// `local`, anything unknown): those keep the pre-2238 behaviour.
pub fn routed_backend_for(work_backend: &str) -> Option<DispatchBackend> {
    match work_backend.trim().to_ascii_lowercase().as_str() {
        "headless" | "claude" | "interactive" => Some(DispatchBackend::Claude),
        "exec-gap" | "chump-local" | "chump_local" => Some(DispatchBackend::ChumpLocal),
        "agy" | "antigravity" | "gemini" => Some(DispatchBackend::Agy),
        _ => None,
    }
}

/// The routing.yaml override resolved for one dispatch: the model to pin (if
/// any) plus a note naming every pinned model that was skipped because it
/// belongs to a different backend. The note is logged and folded into the
/// `dispatch_model_selected` reason so the next reader sees why a route's
/// pinned model did not apply.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RoutingOverride {
    pub model: Option<String>,
    pub note: Option<String>,
}

/// RESILIENT-2238 — pick the routing.yaml model override ONLY from a candidate
/// whose backend is the one this dispatch will run.
///
/// Before this, the override was `candidates.find_map(|c| c.model)`: the first
/// candidate with a pinned model, whatever its backend. The xs/s/P0-floor
/// routes list a `chump-local` + `openai/gpt-oss-120b` (GROQ) candidate first,
/// so `--backend headless` handed that provider id to the `claude` CLI, which
/// refuses it ("There's an issue with the selected model") and exits 1 — every
/// review-organ repair that passed preflight died there (#6020, #6018, #6009
/// on 2026-12-07). `claude` candidates pin no model by design (the CLI picks
/// its own), so a headless dispatch on such a route now gets NO override and
/// falls back to the footprint heuristic / the CLI default.
///
/// Backends with no routed model (see [`routed_backend_for`]) keep the legacy
/// first-pinned-model behaviour so this fix changes nothing for them.
pub fn routing_override_for_backend(cands: &[Candidate], work_backend: &str) -> RoutingOverride {
    let pinned = |c: &Candidate| {
        c.model
            .as_deref()
            .map(str::trim)
            .filter(|m| !m.is_empty())
            .map(str::to_string)
    };
    let Some(want) = routed_backend_for(work_backend) else {
        return RoutingOverride {
            model: cands.iter().find_map(pinned),
            note: None,
        };
    };
    let mut skipped: Vec<String> = Vec::new();
    let mut model = None;
    for c in cands {
        let Some(m) = pinned(c) else { continue };
        if c.backend == want {
            model = Some(m);
            break;
        }
        skipped.push(format!("{m}@{}", c.backend.label()));
    }
    let note = (!skipped.is_empty()).then(|| {
        format!(
            "skipped pinned {} for --backend {} (RESILIENT-2238: a route's model applies only to its own backend)",
            skipped.join(", "),
            work_backend.trim()
        )
    });
    RoutingOverride { model, note }
}

// scanner-anchor: "kind":"dispatch_model_selected"
/// Append a `kind=dispatch_model_selected` event to `ambient.jsonl` (and emit
/// over NATS unless `CHUMP_AMBIENT_NATS=0`). Mirrors
/// `dispatch.rs::emit_dispatch_exit`'s best-effort append pattern — failures
/// are swallowed so logging can never break a dispatch.
pub fn emit_dispatch_model_selected(gap_id: &str, sel: &ModelSelection) {
    let repo_root = crate::repo_path::runtime_base();
    let lock_dir = repo_root.join(".chump-locks");
    let _ = std::fs::create_dir_all(&lock_dir);
    let ambient_path = std::env::var("CHUMP_AMBIENT_LOG")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|_| lock_dir.join("ambient.jsonl"));

    let session = crate::ambient_stream::env_session_id().unwrap_or_else(|| "unknown".to_string());
    let ts = chrono::Utc::now().format("%Y-%m-%dT%H:%M:%SZ").to_string();
    let reason_escaped = sel.reason.replace('\\', "\\\\").replace('"', "\\\"");
    let layer = match sel.layer {
        Layer::RustSrc => "rust_src",
        Layer::ShellDocs => "shell_docs",
        Layer::RoutingOverride => "routing_override",
    };

    let line = format!(
        "{{\"ts\":\"{ts}\",\"kind\":\"dispatch_model_selected\",\"session\":\"{session}\",\
         \"gap_id\":\"{gap_id}\",\"model\":\"{model}\",\"budget_secs\":{budget},\
         \"layer\":\"{layer}\",\"reason\":\"{reason_escaped}\"}}",
        model = sel.model,
        budget = sel.budget_secs,
    );

    use std::io::Write as _;
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&ambient_path)
    {
        let _ = writeln!(f, "{line}");
    }

    if std::env::var("CHUMP_AMBIENT_NATS").as_deref() != Ok("0") {
        let _ = std::process::Command::new("chump-coord")
            .arg("emit")
            .arg("dispatch_model_selected")
            .arg(format!("gap_id={gap_id}"))
            .arg(format!("model={}", sel.model))
            .arg(format!("budget_secs={}", sel.budget_secs))
            .arg(format!("layer={layer}"))
            .status();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rust_src_selects_opus_3600() {
        let sel = select_default_model(Some("src/dispatch.rs"), "", None)
            .expect("rust footprint selects a model");
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.budget_secs, 3600);
        assert_eq!(sel.layer, Layer::RustSrc);
    }

    #[test]
    fn crates_src_rust_selects_opus() {
        let sel = select_default_model(Some("crates/chump-core/src/lib.rs"), "", None).unwrap();
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.budget_secs, 3600);
        assert_eq!(sel.layer, Layer::RustSrc);
    }

    #[test]
    fn shell_yaml_markdown_only_selects_sonnet_1800() {
        let sel = select_default_model(
            Some("scripts/coord/foo.sh,docs/dispatch/routing.yaml,README.md"),
            "",
            None,
        )
        .expect("docs/glue footprint selects a model");
        assert_eq!(sel.model, "sonnet");
        assert_eq!(sel.budget_secs, 1800);
        assert_eq!(sel.layer, Layer::ShellDocs);
    }

    #[test]
    fn mixed_footprint_prefers_rust() {
        // Any .rs under src/ wins even when shell/yaml are also present.
        let sel =
            select_default_model(Some("scripts/x.sh,src/main.rs,docs/a.md"), "", None).unwrap();
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.layer, Layer::RustSrc);
    }

    #[test]
    fn description_path_hints_are_scanned() {
        // No --paths; the .rs hint lives in the description prose/backticks.
        let sel = select_default_model(
            None,
            "Rough shape: edit `crates/chump-gap-store/src/store.rs` to add a column.",
            None,
        )
        .unwrap();
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.layer, Layer::RustSrc);
    }

    #[test]
    fn rs_outside_src_or_crates_does_not_trigger_rust_branch() {
        // A .rs not under src/ or crates/ is not a Rust-invariant signal.
        let sel = select_default_model(Some("examples/demo.rs,notes.md"), "", None).unwrap();
        // Falls to the docs branch via notes.md; the examples/demo.rs is ignored.
        assert_eq!(sel.model, "sonnet");
        assert_eq!(sel.layer, Layer::ShellDocs);
    }

    #[test]
    fn no_signal_returns_none() {
        assert!(select_default_model(Some("data/blob.bin"), "no paths here", None).is_none());
        assert!(select_default_model(None, "", None).is_none());
    }

    #[test]
    fn routing_override_wins_over_rust_branch() {
        let sel = select_default_model(Some("src/dispatch.rs"), "", Some("sonnet"))
            .expect("override selects a model");
        assert_eq!(sel.model, "sonnet");
        assert_eq!(sel.layer, Layer::RoutingOverride);
        // Budget is carried over from the footprint branch (rust → 3600).
        assert_eq!(sel.budget_secs, 3600);
        assert!(sel.reason.contains("routing.yaml"));
    }

    #[test]
    fn routing_override_wins_over_docs_branch() {
        let sel = select_default_model(Some("scripts/x.sh"), "", Some("opus")).unwrap();
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.layer, Layer::RoutingOverride);
        assert_eq!(sel.budget_secs, 1800);
    }

    #[test]
    fn routing_override_applies_with_no_footprint_signal() {
        let sel = select_default_model(None, "no path hints", Some("opus")).unwrap();
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.layer, Layer::RoutingOverride);
        assert_eq!(sel.budget_secs, 1800);
    }

    #[test]
    fn empty_routing_override_is_ignored() {
        // An empty/whitespace override must not pre-empt the footprint branch.
        let sel = select_default_model(Some("src/main.rs"), "", Some("  ")).unwrap();
        assert_eq!(sel.model, "opus");
        assert_eq!(sel.layer, Layer::RustSrc);
    }

    // ── RESILIENT-2238: a route's pinned model applies only to its own backend ──

    fn cand(backend: DispatchBackend, model: Option<&str>) -> Candidate {
        Candidate {
            backend,
            model: model.map(str::to_string),
            provider_pfx: model.map(|_| "GROQ".to_string()),
            why: "test".to_string(),
        }
    }

    /// The live xs/s/P0-floor shape: chump-local + gpt-oss first, claude second.
    fn groq_first_route() -> Vec<Candidate> {
        vec![
            cand(DispatchBackend::ChumpLocal, Some("openai/gpt-oss-120b")),
            cand(DispatchBackend::Claude, None),
        ]
    }

    #[test]
    fn resilient_2238_headless_skips_chump_local_pinned_model() {
        let r = routing_override_for_backend(&groq_first_route(), "headless");
        assert_eq!(
            r.model, None,
            "a chump-local pin must never reach claude -p"
        );
        let note = r.note.expect("skip is explained");
        assert!(note.contains("openai/gpt-oss-120b@chump-local"), "{note}");
        assert!(note.contains("--backend headless"), "{note}");
        assert!(note.contains("RESILIENT-2238"), "{note}");
        // The selector then falls back to the footprint heuristic, or to
        // nothing (claude CLI default) when the footprint has no signal.
        let sel = select_default_model(Some("scripts/x.sh"), "", r.model.as_deref()).unwrap();
        assert_eq!(sel.model, "sonnet");
        assert_eq!(sel.layer, Layer::ShellDocs);
        assert!(select_default_model(None, "", r.model.as_deref()).is_none());
    }

    #[test]
    fn resilient_2238_chump_local_keeps_its_pinned_model() {
        for b in ["exec-gap", "chump-local"] {
            let r = routing_override_for_backend(&groq_first_route(), b);
            assert_eq!(
                r.model.as_deref(),
                Some("openai/gpt-oss-120b"),
                "backend {b}"
            );
            assert_eq!(r.note, None, "nothing skipped for {b}");
        }
    }

    #[test]
    fn resilient_2238_first_matching_backend_candidate_wins_and_skips_are_listed() {
        let cands = vec![
            cand(DispatchBackend::ChumpLocal, Some("openai/gpt-oss-120b")),
            cand(DispatchBackend::Agy, Some("gemini-4-neon")),
            cand(DispatchBackend::Claude, Some("sonnet")),
            cand(DispatchBackend::Claude, Some("opus")),
        ];
        let r = routing_override_for_backend(&cands, "headless");
        assert_eq!(r.model.as_deref(), Some("sonnet"));
        let note = r.note.unwrap();
        assert!(
            note.contains("openai/gpt-oss-120b@chump-local, gemini-4-neon@agy"),
            "{note}"
        );
        let r = routing_override_for_backend(&cands, "agy");
        assert_eq!(r.model.as_deref(), Some("gemini-4-neon"));
        assert!(r.note.unwrap().contains("openai/gpt-oss-120b@chump-local"));
    }

    #[test]
    fn resilient_2238_empty_and_blank_pins_are_not_models() {
        let cands = vec![
            cand(DispatchBackend::Claude, Some("  ")),
            cand(DispatchBackend::Claude, None),
        ];
        let r = routing_override_for_backend(&cands, "headless");
        assert_eq!(r, RoutingOverride::default());
    }

    #[test]
    fn resilient_2238_unrouted_backends_keep_legacy_first_pin() {
        // opencode / aider / local take their --model from routing exactly as
        // before this fix: first pinned model, whatever its backend.
        for b in ["opencode", "aider", "local", "something-new"] {
            let r = routing_override_for_backend(&groq_first_route(), b);
            assert_eq!(
                r.model.as_deref(),
                Some("openai/gpt-oss-120b"),
                "backend {b}"
            );
            assert_eq!(r.note, None);
        }
    }

    #[test]
    fn resilient_2238_backend_names_are_case_and_space_tolerant() {
        assert_eq!(
            routed_backend_for(" Headless "),
            Some(DispatchBackend::Claude)
        );
        assert_eq!(routed_backend_for("claude"), Some(DispatchBackend::Claude));
        assert_eq!(
            routed_backend_for("chump_local"),
            Some(DispatchBackend::ChumpLocal)
        );
        assert_eq!(
            routed_backend_for("antigravity"),
            Some(DispatchBackend::Agy)
        );
        assert_eq!(routed_backend_for("opencode"), None);
    }

    /// Pin the LIVE table: for every priority × effort × task class the
    /// production docs/dispatch/routing.yaml hands a headless dispatch no
    /// provider-form model id (`vendor/model`) — the form the claude CLI
    /// refuses. This is the exact shape that killed #6020/#6018 on 2026-12-07.
    #[test]
    fn resilient_2238_production_routing_yaml_never_pins_a_provider_model_for_headless() {
        let root = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"));
        let table = chump_orchestrator::routing::RoutingTable::load(&root)
            .expect("load production docs/dispatch/routing.yaml");
        for p in ["P0", "P1", "P2", "P3"] {
            for e in ["xs", "s", "m", "l", "xl"] {
                for tc in [None, Some("research"), Some("cognition")] {
                    let cands = table.select(p, e, tc);
                    let r = routing_override_for_backend(&cands, "headless");
                    if let Some(m) = r.model.as_deref() {
                        assert!(
                            !m.contains('/'),
                            "{p}/{e}/{tc:?}: headless would get provider model {m}"
                        );
                    }
                }
            }
        }
    }
}
