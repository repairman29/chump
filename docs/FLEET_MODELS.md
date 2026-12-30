# FLEET_MODELS - Opus 4.6+ Hard Floor (Sonnet Retired)

`FLEET_MODEL` selects the Claude model for fleet workers / `chump improve`. Sonnet and Haiku are retired on Claude worker paths; `claude-opus-4-6` is the hard floor.

| `FLEET_MODEL` | Model arg | `--fallback-model` |
|---|---|---|
| unset (default) | `claude-opus-5-6` | `claude-opus-5-5,claude-opus-4-6` |
| `opus` | `claude-opus-5-6` | `claude-opus-5-5,claude-opus-4-6` |
| `opus-5-5` | `claude-opus-5-5` | `claude-opus-4-6` |
| `opus-4-6` | `claude-opus-4-6` | none |
| `fable` | `claude-fable-5-2` | `claude-opus-5-6,claude-opus-5-5,claude-opus-4-6` |
| `sonnet` / `haiku` (legacy) | clamped to `claude-opus-4-6` | none |
| other non-Sonnet/non-Haiku string | passed through verbatim | none |

Source: `default_claude_model()` / `claude_fallback_models()` in `src/improve.rs` and `select_model_for_gap()` / `enforce_routing_floor()` in `src/dispatch.rs`.
