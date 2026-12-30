# FLEET_MODELS - Exclusive Opus 5.6 Lock (4-6, 5-5 Fallbacks, Fable, Sonnet & Haiku Retired)

`FLEET_MODEL` selects the Claude model for fleet workers / `chump improve`. All Claude CLI and API paths lock exclusively to `claude-opus-5-6` with `--fallback-model` disabled (`none`) so transient errors retry `claude-opus-5-6` rather than downgrading.

| `FLEET_MODEL` | Model arg | `--fallback-model` |
|---|---|---|
| unset (default) | `claude-opus-5-6` | none |
| `opus` / `opus-5-6` | `claude-opus-5-6` | none |
| `opus-5-5` / `opus-4-6` / `fable` / `sonnet` / `haiku` (legacy) | clamped to `claude-opus-5-6` | none |
| non-Claude custom string | passed through verbatim | none |

Source: `default_claude_model()` / `claude_fallback_models()` in `src/improve.rs` and `select_model_for_gap()` / `enforce_routing_floor()` in `src/dispatch.rs`.
