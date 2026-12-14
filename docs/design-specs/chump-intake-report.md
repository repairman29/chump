---
doc_tag: example
owner_gap: EFFECTIVE-358
product: chump-intake-report
---

# Design spec: intake report view (EFFECTIVE-358 AC2 worked example)

Produced by the design pass from an intake requirement set: "a person pastes a
vision and sees structured requirements, not a JSON dump". Consumed by the
implement stage; checked by `scripts/design/design-pass-check.sh`.

## Layout

Single page. Header (product name, `--text`), one primary action button
("Analyze", `--accent`), results list below grouped as Stories, Constraints,
Risks. Mobile: single column below 640px.

## Brand tokens

Reuses the default PWA tokens from `web/v2/index.html` `:root`; no distinct
brand. Tokens used: `--bg`, `--surface`, `--text`, `--text-secondary`,
`--accent`, `--error`, `--success`, `--border`, `--radius`, `--radius-sm`.

## Interaction

| Action | idle | loading | success | error |
|---|---|---|---|---|
| Analyze | button `--accent` | button disabled, spinner, `--text-secondary` label | results list on `--surface`, count badge `--success` | inline message in `--error` with a retry button |

Non-happy-path states: empty (no input yet: placeholder text in
`--text-secondary`), error (above), loading (above).

## Heuristic checklist result

- [x] Every color maps to a canonical token (no hex literals)
- [x] Every interactive element has idle/loading/success/error states
- [x] Text hierarchy uses `--text` / `--text-secondary`
- [x] Spacing/radius uses `--radius` / `--radius-sm`
- [x] Names non-happy-path states (empty, error, loading)
- [x] Final surface is a structured view, not a CLI dump
