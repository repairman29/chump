# CSS Token Discipline (INFRA-1590)

Enforces the PWA's design-token system at commit time so new components cannot
introduce raw color literals or non-canonical variable names.

## The rules

| Rule | What is rejected |
|------|-----------------|
| **rule1-hex / rule1-fn** | Raw hex (`#rrggbb`), `rgb()`, `rgba()`, `hsl()` literals **outside** `:root { }` or `[data-theme]` blocks. Colors belong only in token definitions — uses must go through `var(--token)`. |
| **rule2-alias** | New `--*-primary` or `--*-secondary` CSS variable definitions. These are non-canonical aliases that diverge from the system. |
| **rule3-fallback** | `var(--token, FALLBACK)` where `FALLBACK` does not match the token's value in `:root`. Mismatched fallbacks silently break theming. |
| **rule4-drift** | A single color literal appearing in more than 3 different files. The first repeat is caught before it becomes an established pattern. |

## Canonical token names

Only these tokens are part of the design system:

```
--bg           --bg-surface     --bg-elevated
--text         --text-secondary
--accent       --accent-dim
--success      --warn           --error
--border
--radius       --radius-sm
```

Canonical values are defined in `web/v2/index.html` inside `:root { }` (dark mode
default) and overridden per theme in `html[data-theme="light"]` and
`html[data-theme="high-contrast"]` blocks.

## Adding a new color

1. Add a `--my-token: <value>;` line to `:root { }` in `web/v2/index.html`.
2. Add the corresponding overrides to the light and high-contrast blocks.
3. Use `var(--my-token)` everywhere. Never use the hex literal directly in component code.

Do **not** name the token `--*-primary` or `--*-secondary` — use descriptive
names like `--sidebar-bg` or `--badge-error`.

## Bypass mechanic

When a violation is intentional (e.g. a one-time data-visualization palette),
add this trailer to the commit body:

```
Token-Discipline-Bypass: <one-sentence reason>
```

The bypass is logged to `.chump-locks/ambient.jsonl` as `kind=token_discipline_bypass`
with `{commit_sha, reason, files}` for audit. It mirrors the `Rust-First-Bypass:`
pattern from `scripts/git-hooks/pre-commit-rust-first.sh` (META-064).


## Pre-existing violations

Existing violations at install time are whitelisted in `.css-discipline-baseline.txt`.
The baseline shrinks as files are cleaned up — do not add new entries to it.

## Scripts

| Path | Purpose |
|------|---------|
| `scripts/lint/css-token-discipline.sh` | Core linter (called by the hook and CI) |
| `scripts/git-hooks/pre-commit-css-token-discipline.sh` | Pre-commit hook wrapper |
| `scripts/ci/test-css-token-discipline.sh` | CI smoke test |
| `.css-discipline-baseline.txt` | Whitelisted pre-existing violations |
| `tests/fixtures/css-token-violation.html` | Dirty fixture (must fail linter) |
| `tests/fixtures/css-token-clean.html` | Clean fixture (must pass linter) |

## Manual invocation

```bash
# Staged files only (same as pre-commit):
bash scripts/lint/css-token-discipline.sh

# Full web/ tree:
bash scripts/lint/css-token-discipline.sh --all

# Custom index.html (token source):
bash scripts/lint/css-token-discipline.sh --index path/to/index.html
```

---

## Factory L3 Design Pass & Heuristic Checklist (`EFFECTIVE-358`)

While `css-token-discipline.sh` prevents raw color-literal drift, ChumpOS also enforces an active **Factory L3 Design Critic & Polish Pass** (`phase_role = "design_critic"` in `src/routes/missions.rs`) as the final sequential step of every user-facing UI wave (`artifact_kind != "system_spec"`).

Every UI wave evaluates and upgrades the integrated application against six written heuristics before marking the wave complete:

| # | Criterion | Pass Bar |
|---|-----------|----------|
| **1. Populated First-Paint Composition** | `first_paint` | Balanced split or bento workspace on initial load; visual centerpiece (inline `<svg>` radar/map/chart/canvas) + card list + primary controls visible immediately with 5–6 domain-authentic seeded records. |
| **2. Cohesive `:root` Token Palette & Contrast** | `tokens_contrast` | Domain-appropriate semantic `:root` custom properties (`--bg`, `--surface`, `--text`, `--accent`, `--border`); WCAG AA contrast across light/dark surfaces; zero garish raw `#ff0000`/`#00ff00` blocks. |
| **3. Expressive Typography & Tabular Numerics** | `typography` | Fluid `clamp()` display headings (`-0.025em` tracking), uppercase eyebrow kickers, comfortable body line-height (`1.5`), and `font-variant-numeric: tabular-nums` on live counters/timestamps. |
| **4. Tactile Micro-Interactions & States** | `interactions` | `160ms` hover/active transitions, visible `:focus-visible` rings, clear active filter/toggle pills, and non-blocking inline confirmation/empty/error states (no `window.alert()`). |
| **5. Responsive Desktop + Mobile Layout** | `responsive` | Zero horizontal scroll overflow at `<= 640px` and `>= 1024px`; `>= 40px` touch targets; adaptive grid columns. |
| **6. Semantic HTML & ARIA Accessibility** | `a11y` | Native `<button>`, `<label>`, `aria-live` status regions, keyboard-operable controls, and zero internal Chump planning jargon leaked into user-facing DOM. |

### Structured Design Review Receipt (`.chump-design-review.json`)

The L3 Design Critic writes `.chump-design-review.json` at the target project root (validated in `.github/workflows/design-pass.yml` whenever present):

```json
{
  "schema": "chumpos.l3_design_review.v1",
  "passed": true,
  "criteria": {
    "first_paint": true,
    "tokens_contrast": true,
    "typography": true,
    "interactions": true,
    "responsive": true,
    "a11y": true
  },
  "improvements": [
    "Consolidated inline card colors into :root semantic tokens",
    "Added tabular-nums and <=640px single-column responsive breakpoint"
  ]
}
```
