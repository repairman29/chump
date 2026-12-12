# FLEET_MODELS — default model selection (ZERO-WASTE-156)

`FLEET_MODEL` selects the Claude model for fleet workers / `chump improve`.

| `FLEET_MODEL` | Model arg | `--fallback-model` |
|---|---|---|
| unset (default) | `claude-sonnet-4-6` | none |
| `sonnet` | `claude-sonnet-4-6` | none |
| `opus` | `claude-opus-4-7` | `sonnet` |
| `fable` | `claude-fable-5` | `opus,sonnet` |
| `haiku` | falls to default (sonnet) in `improve` | none |
| other string | passed through verbatim | none |

Rules:
- The frontier models (fable/opus) are **explicit opt-in only**; the unset default is sonnet.
- Fallbacks only step *down* in cost.
- `chump init` defaults the prompt to `sonnet` (option 2); `haiku` is option 1.

Source: `default_claude_model()` / `claude_fallback_models()` in `src/improve.rs`
(tests: `zero_waste_156_default_model_tests`).
