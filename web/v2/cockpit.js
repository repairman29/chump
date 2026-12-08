// web/v2/cockpit.js — Sovereign Operator Cockpit (PRODUCT-122 / PRODUCT-128 / PRODUCT-372)
//
// Unified three-column operator command center aligned with the Warm-Stone,
// Sovereign Forest & Bronze design language of /site/ (and Warm-Obsidian dark mode).
//
// Combines:
//   - Executive 4-KPI telemetry strip (Gap Ledger, 24h Throughput & Leases,
//     Inference Cascade & Spend, 4-Pillar Posture & GitHub Budget)
//   - Left Zone: Synthesized Situation Read + Actionable Signal Cards (including
//     fleet wake/restart and drift repair actions)
//   - Center Zone: Live interactive Gap Queue (filter, search, 1-click Claim /
//     Dispatch, inline + Reserve Gap drawer) + Provider Cascade Slots + Active Leases
//   - Right Zone: Live Operations Advisor & Task Console (/api/advisor/ask +
//     /api/shortcut/task) + tabbed Fleet / Daemons / Triage / Ambient telemetry

const CSS = `
  *, *::before, *::after {
    box-sizing: border-box;
  }
  :host {
    display: block;
    color: var(--text);
    background: var(--bg);
    font-family: var(--font-sans);
  }

  .cockpit-shell {
    max-width: 1520px;
    margin: 0 auto;
    padding: 20px 24px 28px;
    display: flex;
    flex-direction: column;
    gap: 16px;
  }

  /* ── Command Header Row ─────────────────────────────────────────────── */
  .cmd-header {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 16px;
    flex-wrap: wrap;
    padding-bottom: 14px;
    border-bottom: 1px solid var(--border);
  }
  .cmd-title-group {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .cmd-eyebrow {
    font-family: var(--font-mono);
    font-size: 10.5px;
    font-weight: 600;
    letter-spacing: 0.08em;
    text-transform: uppercase;
    color: var(--bronze);
    display: inline-flex;
    align-items: center;
    gap: 8px;
  }
  .cmd-heading-row {
    display: flex;
    align-items: center;
    gap: 12px;
    flex-wrap: wrap;
  }
  .cmd-heading {
    margin: 0;
    font-family: var(--font-display);
    font-size: 24px;
    font-weight: 600;
    letter-spacing: -0.025em;
    color: var(--text);
    line-height: 1.15;
  }
  .cmd-repo-pill {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 3px 10px;
    border-radius: 999px;
    background: var(--bg-surface);
    border: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 11px;
    color: var(--text-secondary);
  }
  .cmd-controls {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .autopilot-pill {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 5px 11px;
    border-radius: 999px;
    font-family: var(--font-mono);
    font-size: 11px;
    font-weight: 600;
    background: var(--bg-surface);
    border: 1px solid var(--border);
    color: var(--text-secondary);
  }
  .autopilot-pill.running {
    background: var(--tone-ok-bg);
    border-color: var(--tone-ok-border);
    color: var(--success);
  }
  .status-dot {
    width: 7px;
    height: 7px;
    border-radius: 50%;
    background: currentColor;
  }

  .btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
    padding: 6px 13px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 12px;
    font-weight: 500;
    cursor: pointer;
    text-decoration: none;
    transition: background 0.14s, border-color 0.14s, color 0.14s;
    white-space: nowrap;
  }
  .btn:hover {
    background: var(--bg-elevated);
    border-color: var(--border-strong);
  }
  .btn:disabled {
    opacity: 0.55;
    cursor: default;
  }
  .btn-primary {
    background: var(--accent);
    border-color: var(--accent);
    color: var(--on-accent);
    font-weight: 600;
  }
  .btn-primary:hover {
    filter: brightness(1.08);
    background: var(--accent);
    border-color: var(--accent);
  }
  .btn-bronze {
    background: var(--bronze-dim);
    border-color: var(--bronze-dim);
    color: var(--bronze);
    font-weight: 600;
  }
  .btn-bronze:hover {
    border-color: var(--bronze);
  }
  .btn-xs {
    padding: 3px 9px;
    font-size: 11px;
  }

  /* ── Inline Reserve-Gap Drawer ──────────────────────────────────────── */
  .reserve-drawer {
    background: var(--bg-surface);
    border: 1px solid var(--border-strong);
    border-left: 3px solid var(--accent);
    border-radius: var(--radius);
    padding: 14px 16px;
    box-shadow: var(--shadow-card);
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .reserve-drawer[hidden] { display: none; }
  .reserve-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
  }
  .reserve-title {
    font-family: var(--font-display);
    font-size: 14px;
    font-weight: 600;
    color: var(--text);
  }
  .reserve-grid {
    display: grid;
    grid-template-columns: 120px 95px 95px 140px 1fr auto;
    gap: 8px;
    align-items: center;
  }
  @media (max-width: 1100px) {
    .reserve-grid { grid-template-columns: 1fr 1fr; }
  }
  .field-input, .field-select {
    width: 100%;
    padding: 6px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg);
    color: var(--text);
    font-size: 12.5px;
  }
  .field-mono { font-family: var(--font-mono); font-size: 11.5px; }
  .reserve-feedback {
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text-secondary);
  }
  .reserve-feedback.ok  { color: var(--success); }
  .reserve-feedback.err { color: var(--error); }

  /* ── 4-KPI Executive Strip ──────────────────────────────────────────── */
  .kpi-strip {
    display: grid;
    grid-template-columns: repeat(4, minmax(0, 1fr));
    gap: 12px;
  }
  @media (max-width: 1100px) {
    .kpi-strip { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  }
  @media (max-width: 600px) {
    .kpi-strip { grid-template-columns: 1fr; }
  }
  .kpi-card {
    background: var(--bg-surface);
    border: 1px solid var(--border);
    border-radius: var(--radius);
    padding: 14px 16px;
    box-shadow: var(--shadow-card);
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .kpi-top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .kpi-label {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--text-secondary);
  }
  .kpi-chip {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    padding: 2px 7px;
    border-radius: 999px;
    background: var(--bg-elevated);
    color: var(--text-secondary);
  }
  .kpi-chip.ok   { background: var(--tone-ok-bg); color: var(--success); }
  .kpi-chip.warn { background: var(--tone-warn-bg); color: var(--warn); }
  .kpi-chip.err  { background: var(--tone-err-bg); color: var(--error); }
  .kpi-value-row {
    display: flex;
    align-items: baseline;
    gap: 10px;
  }
  .kpi-value {
    font-family: var(--font-display);
    font-size: 28px;
    font-weight: 700;
    letter-spacing: -0.03em;
    line-height: 1.05;
    color: var(--text);
    font-variant-numeric: tabular-nums;
  }
  .kpi-unit {
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text-secondary);
  }
  .kpi-sub {
    font-size: 11.5px;
    color: var(--text-secondary);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    margin-top: auto;
    padding-top: 4px;
  }
  .kpi-link {
    background: none;
    border: none;
    padding: 0;
    color: var(--accent);
    font-size: 11.5px;
    font-weight: 600;
    cursor: pointer;
  }
  .kpi-link:hover { text-decoration: underline; }

  .pillar-mini-grid {
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    gap: 6px;
    margin-top: 2px;
  }
  .pillar-cell {
    background: var(--bg);
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    padding: 4px 6px;
    display: flex;
    flex-direction: column;
    align-items: center;
  }
  .pillar-code {
    font-family: var(--font-mono);
    font-size: 9px;
    color: var(--text-secondary);
  }
  .pillar-grade {
    font-family: var(--font-mono);
    font-size: 14px;
    font-weight: 700;
    color: var(--text);
  }
  .pillar-grade.grade-A { color: var(--success); }
  .pillar-grade.grade-B { color: var(--accent); }
  .pillar-grade.grade-C { color: var(--warn); }
  .pillar-grade.grade-F { color: var(--error); }

  /* ── 3-Column Sovereign Workbench ───────────────────────────────────── */
  .workbench {
    display: grid;
    grid-template-columns: minmax(300px, 0.92fr) minmax(430px, 1.38fr) minmax(320px, 1fr);
    gap: 14px;
    align-items: start;
  }
  @media (max-width: 1220px) {
    .workbench {
      grid-template-columns: 1fr 1fr;
    }
    .col-right {
      grid-column: 1 / -1;
    }
  }
  @media (max-width: 820px) {
    .workbench {
      grid-template-columns: 1fr;
    }
  }

  .panel {
    background: var(--bg-surface);
    border: 1px solid var(--border);
    border-radius: var(--radius);
    box-shadow: var(--shadow-card);
    overflow: hidden;
    display: flex;
    flex-direction: column;
  }
  .panel-head {
    padding: 12px 16px;
    border-bottom: 1px solid var(--border);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    flex-wrap: wrap;
  }
  .panel-title {
    font-family: var(--font-display);
    font-size: 14px;
    font-weight: 600;
    letter-spacing: -0.01em;
    color: var(--text);
  }
  .panel-eyebrow {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.06em;
    color: var(--text-secondary);
  }
  .panel-body {
    padding: 14px 16px;
    display: flex;
    flex-direction: column;
    gap: 12px;
  }

  /* ── Left Zone: Situation Read + Signal Cards ───────────────────────── */
  .intel-read {
    padding: 13px 14px;
    border-radius: var(--radius-sm);
    background: var(--accent-dim);
    border: 1px solid var(--border);
    border-left: 3px solid var(--accent);
  }
  .intel-read-label {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    letter-spacing: 0.07em;
    color: var(--accent);
    text-transform: uppercase;
    margin-bottom: 5px;
  }
  .intel-read-text {
    font-size: 13.5px;
    font-weight: 500;
    line-height: 1.45;
    color: var(--text);
  }
  .intel-read-meta {
    margin-top: 8px;
    font-family: var(--font-mono);
    font-size: 10.5px;
    color: var(--text-secondary);
    display: flex;
    gap: 8px;
    align-items: center;
    flex-wrap: wrap;
  }
  .intel-confidence {
    display: inline-flex;
    align-items: center;
    gap: 5px;
  }
  .intel-confidence-dot {
    display: inline-block;
    width: 7px;
    height: 7px;
    border-radius: 50%;
  }
  .intel-confidence-dot.high   { background: var(--success); }
  .intel-confidence-dot.medium { background: var(--warn); }
  .intel-confidence-dot.low    { background: var(--bronze); }
  .intel-read-evidence {
    background: none;
    border: none;
    padding: 0;
    color: var(--accent);
    cursor: pointer;
    font-family: var(--font-mono);
    font-size: 10.5px;
    text-decoration: underline;
  }

  .intel-signal {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .intel-card {
    padding: 11px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    background: var(--bg);
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .intel-card.counter {
    border-left: 3px solid var(--bronze);
  }
  .intel-card-top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .intel-tag {
    font-family: var(--font-mono);
    font-size: 9.5px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.06em;
    padding: 2px 6px;
    border-radius: 4px;
    background: var(--bg-elevated);
    color: var(--text-secondary);
  }
  .intel-tag.bronze { background: var(--bronze-dim); color: var(--bronze); }
  .intel-card-title {
    font-size: 12.5px;
    font-weight: 600;
    color: var(--text);
    line-height: 1.35;
  }
  .intel-card-detail {
    font-size: 12px;
    color: var(--text-secondary);
    line-height: 1.45;
  }
  .intel-card-actions {
    display: flex;
    gap: 6px;
    align-items: center;
    flex-wrap: wrap;
    margin-top: 2px;
  }
  .intel-card-btn {
    background: var(--bg-surface);
    border: 1px solid var(--border);
    color: var(--text);
    padding: 4px 9px;
    border-radius: var(--radius-sm);
    font-size: 11px;
    font-weight: 500;
    cursor: pointer;
    white-space: nowrap;
  }
  .intel-card-btn:hover {
    background: var(--bg-elevated);
    border-color: var(--border-strong);
  }
  .intel-card-btn.primary {
    background: var(--accent);
    color: var(--on-accent);
    border-color: var(--accent);
    font-weight: 600;
  }
  .intel-card-btn.wrong {
    margin-left: auto;
    color: var(--text-secondary);
    font-family: var(--font-mono);
    font-size: 10px;
    padding: 3px 7px;
  }
  .intel-card-btn.wrong:hover {
    color: var(--error);
    border-color: var(--tone-err-border);
  }

  .intel-noise {
    border-top: 1px solid var(--border);
    padding-top: 10px;
  }
  .intel-noise-toggle {
    background: none;
    border: none;
    color: var(--text-secondary);
    font-family: var(--font-mono);
    font-size: 11px;
    cursor: pointer;
    padding: 0;
    text-align: left;
    width: 100%;
  }
  .intel-noise-toggle:hover { color: var(--accent); }
  .intel-noise-body {
    margin-top: 8px;
    max-height: 180px;
    overflow: auto;
    font-family: var(--font-mono);
    font-size: 10.5px;
    color: var(--text-secondary);
    background: var(--bg);
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    padding: 6px 8px;
    display: none;
  }
  .intel-noise-body.open { display: block; }
  .intel-noise-event {
    padding: 3px 0;
    border-bottom: 1px solid var(--border);
  }
  .intel-noise-event:last-child { border-bottom: none; }

  /* ── Center Zone: Workbench Tabs (Gap Queue / Cascade / Leases) ─────── */
  .seg-tabs {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    padding: 2px;
    border-radius: var(--radius-sm);
    background: var(--bg-elevated);
    border: 1px solid var(--border);
  }
  .seg-tab {
    border: none;
    background: transparent;
    color: var(--text-secondary);
    font-size: 11.5px;
    font-weight: 600;
    padding: 4px 10px;
    border-radius: 4px;
    cursor: pointer;
    white-space: nowrap;
  }
  .seg-tab[aria-selected="true"] {
    background: var(--bg-surface);
    color: var(--accent);
    box-shadow: var(--shadow-card);
  }

  .queue-toolbar {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .queue-search {
    flex: 1 1 160px;
    padding: 6px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg);
    color: var(--text);
    font-size: 12px;
  }
  .filter-pills {
    display: inline-flex;
    gap: 4px;
    flex-wrap: wrap;
  }
  .filter-pill {
    padding: 4px 9px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg);
    color: var(--text-secondary);
    font-family: var(--font-mono);
    font-size: 10.5px;
    font-weight: 500;
    cursor: pointer;
  }
  .filter-pill.active {
    background: var(--accent-dim);
    border-color: var(--accent);
    color: var(--accent);
    font-weight: 600;
  }

  .queue-rows {
    display: flex;
    flex-direction: column;
    gap: 8px;
    max-height: 460px;
    overflow-y: auto;
  }
  .q-row {
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    background: var(--bg);
    padding: 10px 12px;
    display: flex;
    flex-direction: column;
    gap: 5px;
    transition: border-color 0.12s;
  }
  .q-row:hover { border-color: var(--border-strong); }
  .q-row-head {
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .q-id {
    font-family: var(--font-mono);
    font-size: 11.5px;
    font-weight: 600;
    color: var(--text);
  }
  .q-prio {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    padding: 1px 6px;
    border-radius: 4px;
    background: var(--bg-elevated);
    color: var(--text-secondary);
  }
  .q-prio.prio-high {
    background: var(--bronze-dim);
    color: var(--bronze);
  }
  .q-status {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    padding: 1px 7px;
    border-radius: 999px;
    background: var(--tone-ok-bg);
    color: var(--success);
  }
  .q-status.leased {
    background: var(--tone-warn-bg);
    color: var(--warn);
  }
  .q-domain {
    font-family: var(--font-mono);
    font-size: 10px;
    color: var(--text-secondary);
  }
  .q-title {
    font-size: 12.5px;
    color: var(--text);
    line-height: 1.4;
  }
  .q-foot {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
    margin-top: 2px;
  }
  .q-lease-meta {
    font-family: var(--font-mono);
    font-size: 10.5px;
    color: var(--bronze);
  }
  .q-actions {
    display: inline-flex;
    gap: 6px;
    margin-left: auto;
  }

  /* Cascade table */
  .data-table {
    width: 100%;
    border-collapse: collapse;
    font-size: 12px;
  }
  .data-table th {
    text-align: left;
    padding: 7px 8px;
    border-bottom: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.05em;
    color: var(--text-secondary);
  }
  .data-table td {
    padding: 8px;
    border-bottom: 1px solid var(--border);
    font-variant-numeric: tabular-nums;
  }
  .data-table tr:last-child td { border-bottom: none; }
  .mono-cell { font-family: var(--font-mono); font-size: 11.5px; }

  .empty-box {
    padding: 18px 14px;
    text-align: center;
    color: var(--text-secondary);
    font-size: 12px;
    background: var(--bg);
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
  }

  /* ── Right Zone: Advisor Console + Live Telemetry ───────────────────── */
  .col-right {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .advisor-form {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .advisor-textarea {
    width: 100%;
    min-height: 68px;
    max-height: 160px;
    resize: vertical;
    padding: 8px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg);
    color: var(--text);
    font-size: 12.5px;
    line-height: 1.45;
  }
  .advisor-textarea:focus {
    outline: 2px solid var(--accent);
    outline-offset: 1px;
  }
  .advisor-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .advisor-hint {
    font-family: var(--font-mono);
    font-size: 10.5px;
    color: var(--text-secondary);
  }
  .advisor-reply {
    padding: 10px 12px;
    border-radius: var(--radius-sm);
    background: var(--bg);
    border: 1px solid var(--border);
    font-size: 12.5px;
    line-height: 1.5;
    color: var(--text);
    max-height: 210px;
    overflow-y: auto;
    white-space: pre-wrap;
  }
  .advisor-reply[hidden] { display: none; }

  .right-actions {
    padding: 10px 12px;
    background: var(--accent-dim);
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    display: flex;
    gap: 10px;
    align-items: center;
    justify-content: space-between;
    flex-wrap: wrap;
  }
  .right-actions[hidden] { display: none; }
  .right-actions-text {
    font-size: 12px;
    color: var(--text);
    flex: 1 1 auto;
  }
  .right-actions-text strong {
    color: var(--accent);
    font-weight: 600;
  }
  .right-actions-btn {
    background: var(--accent);
    color: var(--on-accent);
    border: none;
    border-radius: var(--radius-sm);
    padding: 5px 11px;
    font-size: 11.5px;
    font-weight: 600;
    cursor: pointer;
    white-space: nowrap;
  }

  .telem-pane[hidden] { display: none; }
  .triage-section {
    padding-top: 10px;
    margin-top: 10px;
    border-top: 1px solid var(--border);
  }
  .triage-section:first-child {
    padding-top: 0;
    margin-top: 0;
    border-top: none;
  }
  .triage-label {
    font-family: var(--font-mono);
    font-size: 10px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.05em;
    color: var(--text-secondary);
    margin-bottom: 6px;
  }

  /* ── PRODUCT-378: Calm, Minimal Lovable Builder & Studio ─────────────── */
  .lb-home {
    max-width: 660px;
    margin: 0 auto;
    padding: 12vh 24px 64px;
    display: flex;
    flex-direction: column;
    gap: 28px;
  }
  .lb-hero-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 34px;
    font-weight: 600;
    letter-spacing: -0.03em;
    line-height: 1.15;
    text-align: center;
    color: var(--text);
  }

  .lb-composer-wrap {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .lb-composer-card {
    background: var(--bg-surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius);
    box-shadow: var(--shadow-elevated);
    padding: 16px 16px 12px;
    display: flex;
    flex-direction: column;
    gap: 10px;
    transition: border-color 0.15s;
  }
  .lb-composer-card:focus-within {
    border-color: var(--accent);
  }
  .lb-prompt-input {
    width: 100%;
    min-height: 76px;
    max-height: 200px;
    resize: none;
    border: none;
    outline: none;
    background: transparent;
    color: var(--text);
    font-family: var(--font-sans);
    font-size: 15.5px;
    line-height: 1.5;
    padding: 0;
  }
  .lb-prompt-input::placeholder {
    color: var(--text-secondary);
  }
  .lb-composer-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
  }
  .lb-target-select {
    max-width: 220px;
    padding: 5px 10px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    font-family: var(--font-sans);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
    outline: none;
  }
  .lb-target-select:hover,
  .lb-target-select:focus {
    color: var(--text);
    border-color: var(--border-strong);
  }
  .lb-composer-right {
    display: inline-flex;
    align-items: center;
    gap: 10px;
    margin-left: auto;
  }
  .lb-feedback {
    font-size: 12.5px;
    color: var(--text-secondary);
  }
  .lb-feedback.err {
    color: var(--error);
  }
  .lb-build-btn {
    min-height: 40px;
    padding: 0 18px;
    border-radius: 999px;
    border: 1px solid var(--accent);
    background: var(--accent);
    color: var(--on-accent);
    font-family: var(--font-sans);
    font-size: 13.5px;
    font-weight: 600;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 5px;
    white-space: nowrap;
  }
  .lb-build-btn:hover:not(:disabled) {
    opacity: 0.92;
  }
  .lb-build-btn:disabled {
    opacity: 0.5;
    cursor: wait;
  }

  .lb-ideas-row {
    display: flex;
    align-items: center;
    justify-content: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .lb-idea-pill {
    padding: 5px 12px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: transparent;
    color: var(--text-secondary);
    font-size: 12.5px;
    cursor: pointer;
    transition: color 0.14s, background 0.14s, border-color 0.14s;
  }
  .lb-idea-pill:hover {
    color: var(--text);
    background: var(--bg-surface);
    border-color: var(--border-strong);
  }

  .lb-recent-sec {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding-top: 8px;
  }
  .lb-sec-label {
    font-size: 12px;
    font-weight: 500;
    color: var(--text-secondary);
    padding: 0 4px;
  }
  .lb-recent-list {
    display: flex;
    flex-direction: column;
    border: 1px solid var(--border);
    border-radius: var(--radius);
    background: var(--bg-surface);
    overflow: hidden;
  }
  .lb-recent-row {
    width: 100%;
    padding: 11px 14px;
    border: none;
    border-bottom: 1px solid var(--border);
    background: transparent;
    color: var(--text);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    cursor: pointer;
    text-align: left;
    font-size: 13.5px;
    transition: background 0.12s;
  }
  .lb-recent-row:last-child {
    border-bottom: none;
  }
  .lb-recent-row:hover {
    background: var(--bg-elevated);
  }
  .lb-recent-name {
    font-weight: 500;
    color: var(--text);
  }
  .lb-recent-meta {
    font-size: 12px;
    color: var(--text-secondary);
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .lb-dot-live {
    width: 7px;
    height: 7px;
    border-radius: 50%;
    background: var(--success);
    display: inline-block;
  }

  .lb-all-toggle-row {
    display: flex;
    justify-content: center;
    padding-top: 4px;
  }
  .lb-quiet-btn {
    background: none;
    border: none;
    padding: 6px 10px;
    color: var(--text-secondary);
    font-size: 12.5px;
    cursor: pointer;
  }
  .lb-quiet-btn:hover {
    color: var(--text);
  }
  .lb-all-drawer {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .lb-search-input {
    width: 100%;
    padding: 8px 12px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 13px;
    outline: none;
  }
  .lb-search-input:focus {
    border-color: var(--accent);
  }
  .lb-compact-grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(180px, 1fr));
    gap: 8px;
    max-height: 280px;
    overflow-y: auto;
    padding: 2px;
  }
  .lb-compact-item {
    padding: 9px 12px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 13px;
    font-weight: 500;
    text-align: left;
    cursor: pointer;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .lb-compact-item:hover {
    border-color: var(--accent);
    background: var(--bg-elevated);
  }

  /* ── Screen 2: Calm Split Studio (Conversation Left | App Right) ────── */
  .st-shell {
    height: calc(100dvh - var(--header-h));
    display: grid;
    grid-template-columns: 350px 1fr;
    background: var(--bg);
    overflow: hidden;
  }
  .st-mobile-tabs {
    display: none;
    padding: 8px 12px;
    gap: 6px;
    background: var(--bg-surface);
    border-bottom: 1px solid var(--border);
  }
  .st-mob-tab {
    flex: 1;
    padding: 6px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    font-size: 12.5px;
    font-weight: 600;
    cursor: pointer;
  }
  .st-mob-tab.active {
    background: var(--accent);
    border-color: var(--accent);
    color: var(--on-accent);
  }

  .st-left {
    display: flex;
    flex-direction: column;
    min-height: 0;
    background: var(--bg-surface);
    border-right: 1px solid var(--border);
  }
  .st-left-hdr {
    height: 46px;
    padding: 0 12px;
    border-bottom: 1px solid var(--border);
    display: flex;
    align-items: center;
    gap: 8px;
    flex-shrink: 0;
  }
  .st-back-btn {
    background: none;
    border: none;
    padding: 4px 6px;
    border-radius: var(--radius-sm);
    color: var(--text-secondary);
    font-size: 14px;
    cursor: pointer;
  }
  .st-back-btn:hover {
    color: var(--text);
    background: var(--bg-elevated);
  }
  .st-proj-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 14.5px;
    font-weight: 600;
    color: var(--text);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    flex: 1;
  }

  .st-pub-menu {
    position: relative;
  }
  .st-pub-menu > summary {
    list-style: none;
    padding: 4px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text);
    font-size: 12px;
    font-weight: 500;
    cursor: pointer;
    user-select: none;
  }
  .st-pub-menu > summary::-webkit-details-marker {
    display: none;
  }
  .st-pub-popover {
    position: absolute;
    right: 0;
    top: calc(100% + 6px);
    min-width: 228px;
    padding: 6px;
    border-radius: var(--radius);
    background: var(--bg-surface);
    border: 1px solid var(--border-strong);
    box-shadow: var(--shadow-elevated);
    display: flex;
    flex-direction: column;
    gap: 2px;
    z-index: 40;
  }
  .st-pub-sep {
    height: 1px;
    background: var(--border);
    margin: 4px 2px;
  }
  .st-pub-sub {
    display: block;
    font-size: 11px;
    font-weight: 400;
    color: var(--text-secondary);
    margin-top: 1px;
  }
  .st-pub-item {
    width: 100%;
    text-align: left;
    padding: 7px 10px;
    border: none;
    border-radius: var(--radius-sm);
    background: transparent;
    color: var(--text);
    font-size: 12.5px;
    font-weight: 500;
    text-decoration: none;
    cursor: pointer;
    display: block;
  }
  .st-pub-item:hover:not(:disabled) {
    background: var(--bg-elevated);
  }
  .st-pub-item:disabled {
    opacity: 0.5;
    cursor: wait;
  }

  .st-feed {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    padding: 18px 16px;
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .st-past {
    font-size: 12px;
    color: var(--text-secondary);
  }
  .st-past summary {
    cursor: pointer;
    user-select: none;
  }
  .st-past-list {
    margin-top: 8px;
    padding-left: 12px;
    border-left: 2px solid var(--border);
    display: flex;
    flex-direction: column;
    gap: 4px;
    font-size: 12px;
    color: var(--text-secondary);
  }

  .st-bubble-user {
    align-self: flex-end;
    max-width: 88%;
    padding: 9px 13px;
    border-radius: var(--radius);
    background: var(--bg-elevated);
    color: var(--text);
    font-size: 13.5px;
    line-height: 1.45;
  }
  .st-bubble-user.pending {
    opacity: 0.78;
  }
  .st-turn-ai {
    margin: 0;
    font-size: 13.5px;
    line-height: 1.48;
    color: var(--text-secondary);
  }
  .st-pending-note {
    font-size: 12.5px;
    color: var(--text-secondary);
    padding: 2px 0;
  }
  .st-error-note {
    font-size: 12.5px;
    color: var(--error);
    padding: 8px 11px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--error);
    background: var(--bg-elevated);
  }
  .st-pub-banner {
    font-size: 12.5px;
    color: var(--text);
    padding: 9px 11px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--success);
    background: var(--bg-elevated);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .st-pub-banner-link {
    color: var(--success);
    font-weight: 600;
    text-decoration: none;
    white-space: nowrap;
  }
  .st-pub-banner-link:hover {
    text-decoration: underline;
  }
  .st-pub-banner-close {
    border: none;
    background: transparent;
    color: var(--text-secondary);
    cursor: pointer;
    font-size: 14px;
    line-height: 1;
    padding: 2px 4px;
  }
  .st-msg-ai {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .st-ai-lead {
    margin: 0;
    font-size: 14px;
    line-height: 1.5;
    color: var(--text);
  }
  .st-ai-sub {
    margin: 0;
    font-size: 13px;
    line-height: 1.5;
    color: var(--text-secondary);
  }

  .st-chip-stack {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 7px;
  }
  .st-chip-btn {
    padding: 7px 13px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg);
    color: var(--text);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
    transition: border-color 0.14s, background 0.14s;
  }
  .st-chip-btn:hover:not(:disabled) {
    border-color: var(--accent);
    background: var(--bg-elevated);
  }
  .st-chip-btn:disabled {
    opacity: 0.5;
    cursor: wait;
  }

  .st-checklist {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-cl-row {
    display: flex;
    align-items: flex-start;
    gap: 9px;
    font-size: 13px;
    line-height: 1.4;
    color: var(--text);
  }
  .st-cl-row.done {
    color: var(--text-secondary);
  }
  .st-cl-row.pending {
    color: var(--text-secondary);
  }
  .st-cl-mark {
    width: 16px;
    flex-shrink: 0;
    text-align: center;
    font-size: 12px;
    margin-top: 1px;
  }
  .st-cl-mark.done {
    color: var(--success);
  }
  .st-cl-mark.active {
    color: var(--accent);
  }
  .st-cl-mark.failed {
    color: var(--error);
  }
  .st-cl-body {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .st-cl-live {
    font-size: 12px;
    color: var(--text-secondary);
  }
  .st-cl-err {
    font-size: 12px;
    color: var(--error);
    margin-top: 2px;
  }
  .st-step-check {
    width: 15px;
    height: 15px;
    margin-top: 2px;
    accent-color: var(--accent);
    cursor: pointer;
    flex-shrink: 0;
  }

  .st-actions-inline {
    display: flex;
    align-items: center;
    gap: 10px;
    padding-top: 4px;
  }
  .st-primary-btn {
    min-height: 36px;
    padding: 0 16px;
    border-radius: 999px;
    border: 1px solid var(--accent);
    background: var(--accent);
    color: var(--on-accent);
    font-size: 13px;
    font-weight: 600;
    cursor: pointer;
  }
  .st-primary-btn:hover:not(:disabled) {
    opacity: 0.92;
  }
  .st-primary-btn:disabled {
    opacity: 0.5;
    cursor: wait;
  }
  .st-text-link {
    background: none;
    border: none;
    padding: 4px 6px;
    color: var(--text-secondary);
    font-size: 12.5px;
    cursor: pointer;
  }
  .st-text-link:hover {
    color: var(--text);
  }

  .st-question-box {
    padding: 12px;
    border-radius: var(--radius-sm);
    background: var(--tone-warn-bg);
    border: 1px solid var(--tone-warn-border);
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-question-input {
    width: 100%;
    padding: 7px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border-strong);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 13px;
  }

  .st-composer {
    padding: 12px;
    border-top: 1px solid var(--border);
    background: var(--bg-surface);
    flex-shrink: 0;
  }
  .st-chat-box {
    border: 1px solid var(--border-strong);
    border-radius: var(--radius);
    background: var(--bg);
    padding: 10px 10px 8px 12px;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-chat-box:focus-within {
    border-color: var(--accent);
  }
  .st-chat-input {
    width: 100%;
    min-height: 38px;
    max-height: 120px;
    resize: none;
    border: none;
    outline: none;
    background: transparent;
    color: var(--text);
    font-family: var(--font-sans);
    font-size: 13.5px;
    line-height: 1.45;
  }
  .st-chat-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .st-auto-toggle {
    padding: 3px 9px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: transparent;
    color: var(--text-secondary);
    font-size: 11.5px;
    font-weight: 500;
    cursor: pointer;
  }
  .st-auto-toggle.on {
    background: var(--accent-dim);
    border-color: var(--accent);
    color: var(--accent);
  }
  .st-send-btn {
    width: 32px;
    height: 32px;
    min-height: 32px;
    border-radius: 999px;
    border: 1px solid var(--accent);
    background: var(--accent);
    color: var(--on-accent);
    font-size: 14px;
    font-weight: 700;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    justify-content: center;
  }
  .st-send-btn:disabled {
    opacity: 0.45;
    cursor: wait;
  }

  /* ── Right Pane: Clean Full-Bleed Preview ───────────────────────────── */
  .st-right {
    display: flex;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
    background: var(--bg);
  }
  .st-right-hdr {
    height: 46px;
    padding: 0 14px;
    border-bottom: 1px solid var(--border);
    background: var(--bg-surface);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    flex-shrink: 0;
  }
  .st-tabs-min {
    display: inline-flex;
    align-items: center;
    gap: 4px;
  }
  .st-tab-btn {
    padding: 5px 10px;
    border: none;
    border-radius: var(--radius-sm);
    background: transparent;
    color: var(--text-secondary);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
  }
  .st-tab-btn.active {
    background: var(--bg-elevated);
    color: var(--text);
    font-weight: 600;
  }
  .st-stage-pill {
    margin-left: 6px;
    padding: 2px 8px;
    border-radius: 999px;
    font-size: 11px;
    font-weight: 500;
    border: 1px solid var(--border);
    color: var(--text-secondary);
    background: var(--bg);
    white-space: nowrap;
  }
  .st-stage-pill.live {
    background: var(--tone-ok-bg);
    border-color: var(--tone-ok-border);
    color: var(--success);
  }
  .st-role-hint {
    color: var(--text-secondary);
    font-size: 11.5px;
    font-weight: 400;
    margin-left: 4px;
  }
  .st-right-tools {
    display: inline-flex;
    align-items: center;
    gap: 4px;
  }
  .st-icon-btn {
    padding: 4px 8px;
    border-radius: var(--radius-sm);
    border: none;
    background: transparent;
    color: var(--text-secondary);
    font-size: 12.5px;
    text-decoration: none;
    cursor: pointer;
  }
  .st-icon-btn:hover,
  .st-icon-btn.active {
    color: var(--text);
    background: var(--bg-elevated);
  }

  .st-canvas {
    flex: 1;
    min-height: 0;
    display: flex;
    align-items: stretch;
    justify-content: center;
    padding: 12px;
    overflow: auto;
  }
  .st-frame-wrap {
    width: 100%;
    height: 100%;
    border-radius: var(--radius);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    overflow: hidden;
    display: flex;
    flex-direction: column;
    transition: max-width 0.2s ease;
  }
  .st-frame-wrap.mobile {
    max-width: 390px;
    margin: 0 auto;
  }
  .st-preview-iframe {
    width: 100%;
    height: 100%;
    flex: 1;
    border: none;
    background: var(--bg-surface);
  }

  .st-placeholder {
    max-width: 400px;
    margin: auto;
    padding: 28px 24px;
    text-align: center;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 12px;
  }
  .st-placeholder-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 17px;
    font-weight: 600;
    color: var(--text);
  }
  .st-placeholder-desc {
    margin: 0;
    font-size: 13px;
    line-height: 1.5;
    color: var(--text-secondary);
  }

  .st-changes-pane {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    padding: 20px 24px;
    display: flex;
    flex-direction: column;
    gap: 20px;
  }
  .st-file-chips {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .st-file-chip {
    padding: 4px 10px;
    border-radius: 999px;
    background: var(--bg-surface);
    border: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text);
  }
  .st-commit-list {
    display: flex;
    flex-direction: column;
    gap: 6px;
    font-size: 12.5px;
    color: var(--text-secondary);
  }

  /* ── PRODUCT-422: Vibe Coder CEO Autonomous Dev Team Controls ─────────── */
  .lb-composer-left {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .lb-engine-select,
  .st-engine-select {
    appearance: none;
    border: 1px solid var(--border);
    border-radius: 999px;
    background: var(--bg-surface);
    color: var(--text-secondary);
    font-family: var(--font-sans);
    font-size: 11.5px;
    font-weight: 500;
    padding: 4px 10px;
    cursor: pointer;
    max-width: 190px;
  }
  .lb-engine-select:hover,
  .st-engine-select:hover {
    border-color: var(--border-strong);
    color: var(--text);
  }
  .lb-team-caption {
    margin: 12px 0 0;
    text-align: center;
    font-size: 12px;
    color: var(--text-secondary);
  }
  .st-chat-bar-left {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }

  .st-team-strip {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
    padding: 8px 10px;
    border-radius: var(--radius-sm);
    background: var(--bg);
    border: 1px solid var(--border);
  }
  .st-team-pill {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    padding: 3px 8px;
    border-radius: 999px;
    font-size: 11px;
    font-weight: 500;
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text-secondary);
    white-space: nowrap;
  }
  .st-team-pill.working {
    background: var(--accent-dim);
    border-color: var(--accent);
    color: var(--accent);
  }
  .st-team-pill.done {
    background: var(--tone-ok-bg);
    border-color: var(--tone-ok-border);
    color: var(--success);
  }
  .st-team-pill.failed {
    background: var(--tone-err-bg);
    border-color: var(--tone-err-border);
    color: var(--error);
  }
  .st-team-dot {
    width: 6px;
    height: 6px;
    border-radius: 999px;
    background: currentColor;
    flex-shrink: 0;
  }

  .st-step-meta-row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
    margin-top: 3px;
  }
  .st-step-badge {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    padding: 1px 6px;
    border-radius: 999px;
    font-size: 10.5px;
    font-weight: 500;
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text-secondary);
  }
  .st-step-badge.qa {
    background: var(--tone-info-bg);
    color: var(--tone-info-fg);
    border-color: var(--border);
  }
  .st-step-badge.design {
    background: var(--tone-purple-bg);
    color: var(--tone-purple-fg);
    border-color: var(--border);
  }
  .st-step-badge.heal {
    background: var(--tone-warn-bg);
    border-color: var(--tone-warn-border);
    color: var(--warn);
  }
  .st-step-action-btn {
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    border-radius: var(--radius-sm);
    padding: 2px 7px;
    font-size: 11px;
    font-weight: 500;
    cursor: pointer;
  }
  .st-step-action-btn:hover:not(:disabled) {
    border-color: var(--accent);
    color: var(--accent);
  }
  .st-step-action-btn:disabled {
    opacity: 0.5;
    cursor: wait;
  }
  .st-step-diff-btn {
    border: 1px solid var(--border);
    background: transparent;
    color: var(--text-secondary);
    border-radius: var(--radius-sm);
    padding: 1px 6px;
    font-family: var(--font-mono);
    font-size: 10.5px;
    cursor: pointer;
  }
  .st-step-diff-btn:hover {
    border-color: var(--accent);
    color: var(--accent);
  }

  .st-log-drawer {
    margin-top: 4px;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    background: var(--bg);
  }
  .st-log-drawer > summary {
    padding: 4px 8px;
    font-size: 11px;
    color: var(--text-secondary);
    cursor: pointer;
    user-select: none;
  }
  .st-log-drawer > summary:hover {
    color: var(--text);
  }
  .st-log-lines {
    margin: 0;
    padding: 6px 8px;
    border-top: 1px solid var(--border);
    max-height: 150px;
    overflow-y: auto;
    font-family: var(--font-mono);
    font-size: 11px;
    line-height: 1.45;
    color: var(--text-secondary);
    white-space: pre-wrap;
    word-break: break-word;
  }

  .st-decision-opts {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .st-decision-pill {
    padding: 5px 10px;
    border-radius: 999px;
    border: 1px solid var(--border-strong);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 12px;
    font-weight: 500;
    cursor: pointer;
  }
  .st-decision-pill:hover {
    border-color: var(--accent);
    background: var(--accent-dim);
    color: var(--accent);
  }

  .st-ship-brief {
    padding: 12px 14px;
    border-radius: var(--radius);
    background: var(--tone-ok-bg);
    border: 1px solid var(--tone-ok-border);
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-ship-brief-hdr {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    font-size: 13px;
    font-weight: 600;
    color: var(--success);
  }
  .st-ship-brief-badges {
    display: flex;
    flex-wrap: wrap;
    gap: 5px;
  }
  .st-ship-brief-list {
    margin: 0;
    padding-left: 16px;
    font-size: 12px;
    line-height: 1.5;
    color: var(--text);
  }
  .st-ship-brief-actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    padding-top: 2px;
  }

  .st-crash-banner {
    width: 100%;
    padding: 12px 14px;
    border-radius: var(--radius);
    background: var(--tone-err-bg);
    border: 1px solid var(--tone-err-border);
    display: flex;
    flex-direction: column;
    gap: 8px;
    margin-bottom: 10px;
  }
  .st-crash-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    flex-wrap: wrap;
  }
  .st-crash-title {
    font-size: 13px;
    font-weight: 600;
    color: var(--error);
  }
  .st-crash-pre {
    margin: 0;
    padding: 8px 10px;
    border-radius: var(--radius-sm);
    background: var(--bg);
    border: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 11px;
    line-height: 1.45;
    color: var(--text);
    max-height: 120px;
    overflow: auto;
    white-space: pre-wrap;
    word-break: break-word;
  }

  .st-inspector-grid {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .st-receipts-row {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .st-receipt-card {
    flex: 1 1 210px;
    padding: 10px 12px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--tone-ok-border);
    background: var(--tone-ok-bg);
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .st-receipt-title {
    font-size: 12px;
    font-weight: 600;
    color: var(--success);
  }
  .st-receipt-sub {
    font-size: 11.5px;
    color: var(--text-secondary);
  }
  .st-file-toolbar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    margin-bottom: 8px;
    flex-wrap: wrap;
  }
  .st-file-filter {
    padding: 5px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 12px;
    min-width: 180px;
  }
  .st-file-chip-btn {
    padding: 4px 10px;
    border-radius: 999px;
    background: var(--bg-surface);
    border: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text);
    cursor: pointer;
  }
  .st-file-chip-btn:hover,
  .st-file-chip-btn.active {
    border-color: var(--accent);
    background: var(--accent-dim);
    color: var(--accent);
  }

  .st-viewer-card {
    border: 1px solid var(--border);
    border-radius: var(--radius);
    background: var(--bg-surface);
    overflow: hidden;
  }
  .st-viewer-hdr {
    padding: 8px 12px;
    border-bottom: 1px solid var(--border);
    background: var(--bg-elevated);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .st-viewer-title {
    font-family: var(--font-mono);
    font-size: 12px;
    font-weight: 600;
    color: var(--text);
  }
  .st-viewer-meta {
    font-size: 11px;
    color: var(--text-secondary);
  }
  .st-code-pre {
    margin: 0;
    padding: 12px;
    max-height: 360px;
    overflow: auto;
    font-family: var(--font-mono);
    font-size: 11.5px;
    line-height: 1.5;
    color: var(--text);
    background: var(--bg);
    white-space: pre;
  }
  .st-diff-body {
    max-height: 360px;
    overflow: auto;
    padding: 8px 0;
    background: var(--bg);
    font-family: var(--font-mono);
    font-size: 11.5px;
    line-height: 1.45;
  }
  .st-diff-line {
    padding: 0 12px;
    white-space: pre-wrap;
    word-break: break-all;
    color: var(--text);
  }
  .st-diff-line.add {
    background: var(--tone-ok-bg);
    color: var(--success);
  }
  .st-diff-line.del {
    background: var(--tone-err-bg);
    color: var(--error);
  }
  .st-diff-line.hunk {
    background: var(--tone-info-bg);
    color: var(--tone-info-fg);
    font-weight: 600;
  }

  .st-commit-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    padding: 7px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    flex-wrap: wrap;
  }
  .st-commit-main {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
    flex: 1;
    background: none;
    border: none;
    padding: 0;
    text-align: left;
    color: var(--text);
    cursor: pointer;
    font-size: 12.5px;
  }
  .st-commit-main:hover .st-commit-subj {
    color: var(--accent);
  }
  .st-commit-sha {
    font-family: var(--font-mono);
    font-size: 11px;
    padding: 1px 6px;
    border-radius: var(--radius-sm);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    flex-shrink: 0;
  }
  .st-commit-subj {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    font-weight: 500;
  }
  .st-commit-time {
    font-size: 11px;
    color: var(--text-secondary);
    flex-shrink: 0;
  }
  .st-commit-actions {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    flex-shrink: 0;
  }
  .st-restore-btn {
    padding: 3px 9px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border-strong);
    background: var(--bg);
    color: var(--text-secondary);
    font-size: 11px;
    font-weight: 500;
    cursor: pointer;
  }
  .st-restore-btn:hover:not(:disabled) {
    border-color: var(--warn);
    color: var(--warn);
  }
  .st-restore-btn.confirm {
    background: var(--tone-warn-bg);
    border-color: var(--tone-warn-border);
    color: var(--warn);
    font-weight: 600;
  }
  .st-rollback-notice {
    padding: 8px 12px;
    border-radius: var(--radius-sm);
    background: var(--tone-ok-bg);
    border: 1px solid var(--tone-ok-border);
    color: var(--success);
    font-size: 12px;
  }

  /* ── PRODUCT-423 Phase 2: Screenshots, Secrets, Telemetry & Feedback ──── */
  .st-tab-badge {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    margin-left: 5px;
    padding: 0 6px;
    min-width: 16px;
    height: 16px;
    border-radius: 999px;
    font-size: 10px;
    font-weight: 600;
    background: var(--bg-elevated);
    color: var(--text-secondary);
    border: 1px solid var(--border);
  }
  .st-tab-badge.warn {
    background: var(--tone-warn-bg);
    border-color: var(--tone-warn-border);
    color: var(--warn);
  }
  .st-shots-grid {
    display: grid;
    grid-template-columns: 2fr 1fr;
    gap: 8px;
    margin-top: 2px;
  }
  .st-shot-card {
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding: 6px;
    border-radius: var(--radius-sm);
    background: var(--bg-surface);
    border: 1px solid var(--border);
    text-decoration: none;
    color: var(--text-secondary);
    font-size: 10.5px;
  }
  .st-shot-card:hover {
    border-color: var(--accent);
    color: var(--text);
  }
  .st-shot-img {
    width: 100%;
    height: 112px;
    object-fit: cover;
    object-position: top;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg);
  }
  .st-secret-form {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding: 14px;
    border-radius: var(--radius);
    background: var(--bg-surface);
    border: 1px solid var(--border);
  }
  .st-secret-inputs {
    display: grid;
    grid-template-columns: 1fr 1.2fr;
    gap: 8px;
  }
  .st-secret-input {
    width: 100%;
    padding: 7px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border-strong);
    background: var(--bg);
    color: var(--text);
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .st-secret-foot {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    flex-wrap: wrap;
  }
  .st-secret-check {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-size: 12px;
    color: var(--text-secondary);
    cursor: pointer;
  }
  .st-secret-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    padding: 9px 12px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    flex-wrap: wrap;
  }
  .st-secret-key {
    font-family: var(--font-mono);
    font-size: 12px;
    font-weight: 600;
    color: var(--text);
  }
  .st-secret-mask {
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text-secondary);
  }
  .st-fb-card {
    padding: 12px 14px;
    border-radius: var(--radius);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .st-fb-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .st-fb-title {
    font-size: 13px;
    font-weight: 600;
    color: var(--text);
  }
  .st-fb-body {
    margin: 0;
    font-size: 12px;
    line-height: 1.5;
    color: var(--text-secondary);
    white-space: pre-wrap;
  }

  /* ── PRODUCT-424: Studio Ask Mode (Read-Only CTO Q&A) ────────────────── */
  .st-mode-seg {
    display: inline-flex;
    align-items: center;
    padding: 2px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg-surface);
    gap: 2px;
  }
  .st-mode-btn {
    border: none;
    border-radius: 999px;
    padding: 3px 9px;
    font-size: 11.5px;
    font-weight: 500;
    background: transparent;
    color: var(--text-secondary);
    cursor: pointer;
  }
  .st-mode-btn:hover {
    color: var(--text);
  }
  .st-mode-btn.active {
    background: var(--accent-dim);
    color: var(--accent);
    font-weight: 600;
  }
  .st-mode-btn.ask.active {
    background: var(--tone-info-bg);
    color: var(--tone-info-fg);
  }
  .st-qa-thread {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .st-qa-card {
    padding: 12px 14px;
    border-radius: var(--radius);
    background: var(--bg);
    border: 1px solid var(--border);
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-qa-hdr {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .st-qa-body {
    font-size: 13px;
    line-height: 1.55;
    color: var(--text);
    white-space: pre-wrap;
    word-break: break-word;
  }
  .st-qa-body code {
    font-family: var(--font-mono);
    font-size: 11.5px;
    padding: 1px 5px;
    border-radius: var(--radius-sm);
    background: var(--bg-elevated);
    border: 1px solid var(--border);
  }
  .st-qa-foot {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
    padding-top: 4px;
    border-top: 1px solid var(--border);
  }
  .st-qa-files {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
  }

  @media (max-width: 860px) {
    .lb-home { padding: 36px 16px 48px; }
    .lb-hero-title { font-size: 28px; }
    .st-shell {
      display: flex;
      flex-direction: column;
      height: calc(100dvh - var(--header-h));
    }
    .st-mobile-tabs { display: flex; }
    .st-left { flex: 1; border-right: none; }
    .st-right { flex: 1; }
    .st-shell[data-mob-pane="preview"] .st-left { display: none; }
    .st-shell[data-mob-pane="chat"] .st-right { display: none; }
  }
`;

const STARTER_IDEAS = [
  {
    chip: 'Habit tracker',
    vision:
      'Build a clean daily habit tracker web app with streak counters, one-click daily check-ins, and a weekly completion chart.',
  },
  {
    chip: 'Personal budget',
    vision:
      'Build a calm personal budget and expense tracker web app with category cards, monthly progress bars, and quick expense entry.',
  },
  {
    chip: 'Focus timer',
    vision:
      'Build a minimalist Pomodoro focus timer and session log web app with customizable intervals and daily focus history.',
  },
];

function humanizeProjectName(raw) {
  const base = String(raw || '').split('/').filter(Boolean).pop() || 'Project';
  return base
    .replace(/[-_]+/g, ' ')
    .replace(/\b\w/g, (c) => c.toUpperCase());
}

class ChumpViewCockpit extends HTMLElement {
  #shadow;
  #centerTab = 'queue';
  #queueFilter = 'all';
  #queueQuery = '';
  #telemTab = 'fleet';
  #ambientMounted = false;
  #latestInputs = null;
  #pollTimer = null;
  #modeListener = null;
  #repoListener = null;
  #homeListener = null;
  #popstateListener = null;
  #navSeq = 0;

  // Minimal Builder Home & Studio state
  #studioProjectPath = null;
  #pendingUserMsg = '';
  #studioError = '';
  #studioPublishedBanner = null;
  #projectSearch = '';
  #showAllProjects = false;
  #studioRightTab = 'auto';
  #previewViewport = 'desktop';
  #mobilePane = 'chat';
  #autopilotContinuous = false;
  #shipFlashLabel = '';
  #projectInfo = null;
  #devPreviewUrl = '';
  #lastPreviewSig = '';
  #lastFeedHtml = '';
  #lastHomeProjectsHtml = '';
  #lastTargetOptsHtml = '';
  #previewBust = Date.now();
  #discoveredRepos = [];
  #availableHarnesses = [];
  #selectedRunner = 'auto';
  #missions = [];
  #repoCtx = null;

  // Code, diff & checkpoint inspector state (PRODUCT-422)
  #fileFilter = '';
  #inspectedFile = null;
  #inspectedDiff = null;
  #inspectorLoading = false;
  #inspectorError = '';
  #confirmRollbackSha = '';
  #rollbackBusySha = '';
  #rollbackNotice = '';
  #lastChangesSig = '';
  #expandedStepLogs = new Set();

  // Phase 2 (PRODUCT-423): Secrets, Browser QA & Holler Feedback state
  #secretsData = null;
  #secretsLoading = false;
  #secretsNotice = '';
  #secretsError = '';
  #secretKeyDraft = '';
  #feedbackData = null;
  #feedbackLoading = false;
  #qaRunBusy = false;
  #qaRunNotice = '';
  #lastSecretsSig = '';
  #lastFeedbackSig = '';

  // Studio Ask Mode (PRODUCT-424): Read-only CTO Q&A state
  #studioChatMode = 'build'; // 'ask' | 'build'
  #pendingAskQuestion = '';
  #qaThread = [];

  constructor() {
    super();
    this.#shadow = this.attachShadow({ mode: 'open' });
    try {
      const saved = localStorage.getItem('chump_studio_runner');
      if (saved) this.#selectedRunner = saved;
    } catch {}
  }

  #currentUiMode() {
    return document.documentElement.getAttribute('data-ui-mode') === 'advanced' ? 'advanced' : 'simple';
  }

  connectedCallback() {
    try {
      const p = new URLSearchParams(location.search).get('project');
      if (p) this.#studioProjectPath = p;
    } catch {}
    this.#bootCurrentMode();
    this.#modeListener = () => this.#bootCurrentMode();
    this.#repoListener = () => {
      if (this.#currentUiMode() === 'simple') this.#refreshSimple();
      else this.#refreshAll();
    };
    this.#homeListener = () => {
      if (this.#currentUiMode() === 'simple' && this.#studioProjectPath !== null) {
        this.#closeStudio({ pushHistory: true });
      }
    };
    this.#popstateListener = () => {
      if (this.#currentUiMode() !== 'simple') return;
      let p = null;
      try {
        p = new URLSearchParams(location.search).get('project');
      } catch {}
      if (p && p !== this.#studioProjectPath) {
        this.#openStudio(p, { pushHistory: false });
      } else if (!p && this.#studioProjectPath !== null) {
        this.#closeStudio({ pushHistory: false });
      }
    };
    document.addEventListener('chump:ui-mode-changed', this.#modeListener);
    document.addEventListener('chump:repo-changed', this.#repoListener);
    document.addEventListener('chump:studio-home', this.#homeListener);
    window.addEventListener('popstate', this.#popstateListener);
  }

  disconnectedCallback() {
    if (this.#pollTimer) clearInterval(this.#pollTimer);
    if (this.#modeListener) document.removeEventListener('chump:ui-mode-changed', this.#modeListener);
    if (this.#repoListener) document.removeEventListener('chump:repo-changed', this.#repoListener);
    if (this.#homeListener) document.removeEventListener('chump:studio-home', this.#homeListener);
    if (this.#popstateListener) window.removeEventListener('popstate', this.#popstateListener);
  }

  #bootCurrentMode() {
    if (this.#pollTimer) clearInterval(this.#pollTimer);
    this.#ambientMounted = false;
    if (this.#currentUiMode() === 'simple') {
      this.#renderSimpleCurrentScreen();
      this.#refreshSimple();
      this.#scheduleSimplePoll();
    } else {
      this.#renderShell();
      this.#refreshAll();
      this.#pollTimer = setInterval(() => this.#refreshAll(), 30_000);
    }
  }

  #scheduleSimplePoll() {
    if (this.#pollTimer) clearInterval(this.#pollTimer);
    const anyActive = this.#missions.some(
      (m) => m.is_running || m.status === 'running' || m.prototype_generating
    );
    const intervalMs = anyActive ? 2_500 : 12_000;
    this.#pollTimer = setInterval(() => this.#refreshSimple(), intervalMs);
  }

  #openStudio(repoPath, { pushHistory = true } = {}) {
    if (!repoPath) return;
    this.#navSeq++;
    this.#studioProjectPath = repoPath;
    this.#pendingUserMsg = '';
    this.#studioError = '';
    this.#studioPublishedBanner = null;
    this.#studioRightTab = 'auto';
    this.#mobilePane = 'chat';
    this.#projectInfo = null;
    this.#devPreviewUrl = '';
    this.#lastPreviewSig = '';
    this.#lastChangesSig = '';
    this.#fileFilter = '';
    this.#inspectedFile = null;
    this.#inspectedDiff = null;
    this.#inspectorError = '';
    this.#confirmRollbackSha = '';
    this.#rollbackBusySha = '';
    this.#rollbackNotice = '';
    this.#expandedStepLogs.clear();
    this.#secretsData = null;
    this.#secretsNotice = '';
    this.#secretsError = '';
    this.#secretKeyDraft = '';
    this.#feedbackData = null;
    this.#qaRunBusy = false;
    this.#qaRunNotice = '';
    this.#lastSecretsSig = '';
    this.#lastFeedbackSig = '';
    this.#pendingAskQuestion = '';
    this.#qaThread = [];
    this.#previewBust = Date.now();
    try {
      const u = new URL(location.href);
      const prevProj = u.searchParams.get('project');
      u.searchParams.set('project', repoPath);
      if (pushHistory && prevProj !== repoPath) {
        history.pushState({ chumpStudio: repoPath }, '', u.toString());
      } else {
        history.replaceState({ chumpStudio: repoPath }, '', u.toString());
      }
    } catch {}
    this.#renderSimpleCurrentScreen();
    this.#refreshSimple();
  }

  #closeStudio({ pushHistory = true } = {}) {
    this.#navSeq++;
    this.#studioProjectPath = null;
    this.#pendingUserMsg = '';
    this.#studioError = '';
    this.#studioPublishedBanner = null;
    this.#projectInfo = null;
    this.#devPreviewUrl = '';
    this.#lastPreviewSig = '';
    try {
      const u = new URL(location.href);
      const hadProj = u.searchParams.has('project');
      u.searchParams.delete('project');
      if (pushHistory && hadProj) {
        history.pushState({ chumpStudio: null }, '', u.toString());
      } else {
        history.replaceState({ chumpStudio: null }, '', u.toString());
      }
    } catch {}
    this.#renderSimpleCurrentScreen();
    this.#refreshSimple();
  }

  #renderSimpleCurrentScreen() {
    this.#lastFeedHtml = '';
    this.#lastHomeProjectsHtml = '';
    this.#lastTargetOptsHtml = '';
    if (this.#studioProjectPath) {
      this.#renderStudioShell();
    } else {
      this.#renderHomeShell();
    }
  }

  /* ── Screen 1: Calm Minimal Home ────────────────────────────────────── */
  #renderHomeShell() {
    this.#shadow.innerHTML = `
      <style>${CSS}</style>
      <div class="lb-home" data-screen="home" role="region" aria-label="Builder Home">
        <h1 class="lb-hero-title">What do you want to build?</h1>

        <section class="lb-composer-wrap">
          <form class="lb-composer-card" id="lb-home-form">
            <textarea
              id="msg-input"
              class="lb-prompt-input"
              rows="3"
              placeholder="Describe an app idea, or pick a project below…"
              aria-label="What do you want to build?"></textarea>
            <div class="lb-composer-bar">
              <div class="lb-composer-left">
                <select id="lb-target-select" class="lb-target-select" aria-label="Project">
                  <option value="__new__">✦ New app</option>
                </select>
                <select id="lb-runner-select" class="lb-engine-select" aria-label="AI Engineering Team Engine" title="Choose your AI team engine (Auto automatically fails over across installed CLIs)">
                  <option value="auto">⚡ Auto Team (Failover)</option>
                </select>
              </div>
              <div class="lb-composer-right">
                <span class="lb-feedback" id="lb-home-feedback" aria-live="polite"></span>
                <button type="submit" class="lb-build-btn" id="send-btn">Build ↑</button>
              </div>
            </div>
          </form>

          <div class="lb-ideas-row">
            ${STARTER_IDEAS.map((item, idx) => `
              <button type="button" class="lb-idea-pill" data-idea-idx="${idx}">
                ${this.#escape(item.chip)}
              </button>
            `).join('')}
          </div>
          <p class="lb-team-caption">Autonomous Dev Team · Lead Architect · Parallel Engineers · QA &amp; Security Auditor · Design Director</p>
        </section>

        <section class="lb-recent-sec" id="lb-projects-area"></section>
      </div>
    `;

    const form = this.#shadow.getElementById('lb-home-form');
    const promptEl = this.#shadow.getElementById('msg-input');
    const targetSel = this.#shadow.getElementById('lb-target-select');
    const runnerSel = this.#shadow.getElementById('lb-runner-select');
    const sendBtn = this.#shadow.getElementById('send-btn');
    const fb = this.#shadow.getElementById('lb-home-feedback');

    this.#populateRunnerSelect(runnerSel, this.#selectedRunner);
    runnerSel?.addEventListener('change', () => {
      this.#setSelectedRunner(runnerSel.value || 'auto');
    });

    this.#shadow.querySelectorAll('[data-idea-idx]').forEach((chip) => {
      chip.addEventListener('click', () => {
        const idea = STARTER_IDEAS[Number(chip.dataset.ideaIdx)];
        if (!idea || !promptEl) return;
        promptEl.value = idea.vision;
        if (targetSel) targetSel.value = '__new__';
        promptEl.focus();
      });
    });

    promptEl?.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && (!e.shiftKey || e.metaKey || e.ctrlKey)) {
        e.preventDefault();
        form?.requestSubmit();
      }
    });

    form?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const vision = (promptEl?.value || '').trim();
      const targetVal = targetSel?.value || '__new__';
      if (!vision && targetVal !== '__new__') {
        this.#openStudio(targetVal);
        return;
      }
      if (!vision) {
        promptEl?.focus();
        return;
      }
      const isNew = targetVal === '__new__';
      if (!isNew && this.#isProjectQuestionIntent(vision)) {
        if (promptEl) promptEl.value = '';
        this.#studioChatMode = 'ask';
        this.#openStudio(targetVal);
        await this.#submitStudioAsk(vision);
        return;
      }
      if (sendBtn) sendBtn.disabled = true;
      if (fb) {
        fb.classList.remove('err');
        fb.textContent = 'Planning…';
      }
      try {
        const res = await fetch('/api/missions/architect', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            vision,
            repo_mode: isNew ? 'new' : 'existing',
            repo_path: isNew ? null : targetVal,
            runner: this.#selectedRunner || 'auto',
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
        const createdRepoPath = data.mission?.repo_path || (!isNew ? targetVal : '');
        if (promptEl) promptEl.value = '';
        if (fb) fb.textContent = '';
        if (data.mission) {
          this.#missions = [data.mission, ...this.#missions.filter((m) => m.id !== data.mission.id)];
        }
        if (createdRepoPath) {
          this.#openStudio(createdRepoPath);
        } else {
          await this.#refreshSimple();
        }
      } catch (err) {
        if (fb) {
          fb.classList.add('err');
          fb.textContent = err.message || 'Could not create plan';
        }
      } finally {
        if (sendBtn) sendBtn.disabled = false;
      }
    });
  }

  /* ── Screen 2: Calm Split Studio ────────────────────────────────────── */
  #renderStudioShell() {
    const title = humanizeProjectName(this.#studioProjectPath);
    this.#shadow.innerHTML = `
      <style>${CSS}</style>
      <div class="st-shell" id="st-shell" data-screen="studio" data-mob-pane="${this.#escape(this.#mobilePane)}" role="region" aria-label="Project Studio">
        <div class="st-mobile-tabs">
          <button type="button" class="st-mob-tab ${this.#mobilePane === 'chat' ? 'active' : ''}" data-mob-switch="chat">Chat</button>
          <button type="button" class="st-mob-tab ${this.#mobilePane === 'preview' ? 'active' : ''}" data-mob-switch="preview">Preview</button>
        </div>

        <aside class="st-left" aria-label="Chat">
          <header class="st-left-hdr">
            <button type="button" class="st-back-btn" id="st-back-btn" title="Back to Home">←</button>
            <h1 class="st-proj-title" id="st-proj-title">${this.#escape(title)}</h1>
            <div id="st-publish-slot"></div>
          </header>

          <div class="st-feed" id="st-feed" aria-live="polite"></div>

          <form class="st-composer" id="st-chat-form">
            <div class="st-chat-box">
              <textarea
                id="msg-input"
                class="st-chat-input"
                rows="2"
                placeholder="Ask Chump to build or change anything…"
                aria-label="Message Chump"></textarea>
              <div class="st-chat-bar">
                <div class="st-chat-bar-left">
                  <div class="st-mode-seg" role="group" aria-label="Chat mode">
                    <button type="button"
                            class="st-mode-btn ask ${this.#studioChatMode === 'ask' ? 'active' : ''}"
                            id="st-mode-ask"
                            title="Ask questions about this project (read-only — never edits files or starts builds)">
                      Ask
                    </button>
                    <button type="button"
                            class="st-mode-btn ${this.#studioChatMode !== 'ask' ? 'active' : ''}"
                            id="st-mode-build"
                            title="Build features, fix bugs, and ship verified code">
                      Build
                    </button>
                  </div>
                  <button type="button"
                          class="st-auto-toggle ${this.#autopilotContinuous ? 'on' : ''}"
                          id="st-auto-btn"
                          title="When On, Chump keeps improving across multiple waves automatically">
                    ${this.#autopilotContinuous ? '⚡ Auto: On' : 'Auto: Off'}
                  </button>
                  <select id="st-runner-select" class="st-engine-select" aria-label="AI Team Engine" title="Select AI coding engine (Auto rotates across installed harnesses on errors or rate limits)">
                    <option value="auto">⚡ Auto Team (Failover)</option>
                  </select>
                </div>
                <button type="submit" class="st-send-btn" id="send-btn" title="Send">↑</button>
              </div>
            </div>
          </form>
        </aside>

        <section class="st-right" aria-label="Preview">
          <header class="st-right-hdr">
            <div class="st-tabs-min" id="st-right-tabs" role="tablist">
              <button type="button" class="st-tab-btn active" data-right-tab="preview">Preview</button>
              <button type="button" class="st-tab-btn" data-right-tab="changes">Files</button>
            </div>
            <div class="st-right-tools">
              <button type="button"
                      class="st-icon-btn ${this.#previewViewport === 'mobile' ? 'active' : ''}"
                      id="st-vp-btn"
                      title="Toggle mobile preview">Mobile</button>
              <button type="button" class="st-icon-btn" id="st-refresh-preview" title="Refresh preview">↻</button>
              <a class="st-icon-btn" id="st-open-external" href="#" target="_blank" rel="noopener" title="Open in new tab" hidden>↗</a>
            </div>
          </header>
          <div class="st-canvas" id="st-preview-body"></div>
          <div class="st-changes-pane" id="st-changes-body" hidden></div>
          <div class="st-changes-pane" id="st-secrets-body" hidden></div>
          <div class="st-changes-pane" id="st-feedback-body" hidden></div>
        </section>
      </div>
    `;

    this.#shadow.getElementById('st-shell')?.addEventListener('click', (e) => {
      const openMenu = this.#shadow.querySelector('details.st-pub-menu[open]');
      if (openMenu && !openMenu.contains(e.target)) {
        openMenu.removeAttribute('open');
      }
    });

    this.#shadow.getElementById('st-back-btn')?.addEventListener('click', () => {
      if (history.state && history.state.chumpStudio && history.length > 1) {
        history.back();
      } else {
        this.#closeStudio({ pushHistory: true });
      }
    });

    this.#shadow.getElementById('st-mode-ask')?.addEventListener('click', () => {
      this.#setStudioChatMode('ask');
      this.#shadow.getElementById('msg-input')?.focus();
    });
    this.#shadow.getElementById('st-mode-build')?.addEventListener('click', () => {
      this.#setStudioChatMode('build');
      this.#shadow.getElementById('msg-input')?.focus();
    });

    const stRunnerSel = this.#shadow.getElementById('st-runner-select');
    this.#populateRunnerSelect(stRunnerSel, this.#selectedRunner);
    stRunnerSel?.addEventListener('change', async () => {
      const nextRunner = stRunnerSel.value || 'auto';
      this.#setSelectedRunner(nextRunner);
      const openWave = this.#currentOpenWaveForPath(this.#studioProjectPath);
      if (openWave) {
        await fetch(`/api/missions/${encodeURIComponent(openWave.id)}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ runner: nextRunner }),
        }).catch(() => {});
      }
    });

    this.#shadow.getElementById('st-auto-btn')?.addEventListener('click', async (e) => {
      this.#autopilotContinuous = !this.#autopilotContinuous;
      const btn = e.currentTarget;
      btn.classList.toggle('on', this.#autopilotContinuous);
      btn.textContent = this.#autopilotContinuous ? '⚡ Auto: On' : 'Auto: Off';
      const openWave = this.#currentOpenWaveForPath(this.#studioProjectPath);
      if (openWave) {
        const w = openWave.wave_number || 1;
        const targetMax = this.#autopilotContinuous ? w + 2 : w;
        await fetch(`/api/missions/${encodeURIComponent(openWave.id)}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ max_waves: targetMax }),
        }).catch(() => {});
      }
    });

    this.#shadow.querySelectorAll('[data-mob-switch]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#mobilePane = btn.dataset.mobSwitch || 'chat';
        const sh = this.#shadow.getElementById('st-shell');
        if (sh) sh.dataset.mobPane = this.#mobilePane;
        this.#shadow.querySelectorAll('[data-mob-switch]').forEach((b) => {
          b.classList.toggle('active', b.dataset.mobSwitch === this.#mobilePane);
        });
      });
    });

    this.#shadow.getElementById('st-right-tabs')?.addEventListener('click', (e) => {
      const btn = e.target.closest('[data-right-tab]');
      if (!btn) return;
      this.#studioRightTab = btn.dataset.rightTab || 'auto';
      this.#lastPreviewSig = '';
      this.#renderStudioRightPane(true);
    });

    this.#shadow.getElementById('st-vp-btn')?.addEventListener('click', (e) => {
      this.#previewViewport = this.#previewViewport === 'mobile' ? 'desktop' : 'mobile';
      e.currentTarget.classList.toggle('active', this.#previewViewport === 'mobile');
      const wrap = this.#shadow.querySelector('.st-frame-wrap');
      if (wrap) wrap.classList.toggle('mobile', this.#previewViewport === 'mobile');
    });

    this.#shadow.getElementById('st-refresh-preview')?.addEventListener('click', () => {
      this.#previewBust = Date.now();
      this.#lastPreviewSig = '';
      this.#refreshSimple();
    });

    const chatForm = this.#shadow.getElementById('st-chat-form');
    const chatInput = this.#shadow.getElementById('msg-input');
    chatInput?.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && !e.shiftKey) {
        e.preventDefault();
        chatForm?.requestSubmit();
      }
    });

    chatForm?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const prompt = (chatInput?.value || '').trim();
      if (!prompt || !this.#studioProjectPath) return;
      if (this.#studioChatMode === 'ask' || this.#isProjectQuestionIntent(prompt)) {
        await this.#submitStudioAsk(prompt);
      } else {
        await this.#submitStudioPrompt(prompt);
      }
    });
  }

  #setStudioChatMode(mode) {
    this.#studioChatMode = mode === 'ask' ? 'ask' : 'build';
    const askBtn = this.#shadow.getElementById('st-mode-ask');
    const buildBtn = this.#shadow.getElementById('st-mode-build');
    const inp = this.#shadow.getElementById('msg-input');
    const sendBtn = this.#shadow.getElementById('send-btn');
    if (askBtn) askBtn.classList.toggle('active', this.#studioChatMode === 'ask');
    if (buildBtn) buildBtn.classList.toggle('active', this.#studioChatMode !== 'ask');
    if (inp && !this.#pendingUserMsg && !this.#pendingAskQuestion) {
      inp.placeholder =
        this.#studioChatMode === 'ask'
          ? "Ask anything about this project (read-only — won't edit files)…"
          : 'Ask a question or tell Chump what to build…';
    }
    if (sendBtn) {
      sendBtn.title = this.#studioChatMode === 'ask' ? 'Ask about project (read-only)' : 'Build / send';
    }
  }

  #isProjectQuestionIntent(raw) {
    const t = String(raw || '').trim();
    if (!t) return false;
    const low = t.toLowerCase();
    const buildPrefixes = [
      'build ', 'create ', 'make ', 'add ', 'fix ', 'change ', 'update ',
      'implement ', 'refactor ', 'remove ', 'delete ', 'wire ', 'polish ',
      'deploy ', 'ship ', 'edit ', 'modify ', 'replace ', 'upgrade ',
      'rewrite ', 'install ', 'scaffold ', 'generate ', 'start building',
      'please build', 'please add', 'please fix', 'please create',
      'please change', 'please update', 'can you build', 'can you add',
      'can you fix', 'can you create', 'can you change', 'can you update',
      'can you implement', 'can you refactor', 'can you remove', 'can you wire',
      'could you build', 'could you add', 'could you fix', 'could you create',
      'could you update', "let's build", 'lets build', "let's add", 'lets add',
      "let's fix", 'lets fix',
    ];
    if (buildPrefixes.some((p) => low.startsWith(p))) return false;
    const qPrefixes = [
      'what ', "what's ", 'whats ', 'how ', "how's ", 'why ', 'where ',
      'which ', 'who ', 'when ', 'is ', 'are ', 'does ', 'do ', 'did ',
      'has ', 'have ', 'explain ', 'describe ', 'summarize ', 'summary ',
      'tell me ', 'walk me through', 'can you explain', 'can you tell me',
      'can you describe', 'can you summarize', 'could you explain',
      'show me ', 'list ', 'audit ', 'review ',
    ];
    return qPrefixes.some((p) => low.startsWith(p)) || t.endsWith('?');
  }

  #formatQaText(raw) {
    const escaped = this.#escape(String(raw || ''));
    return escaped.replace(/`([^`\n]+)`/g, '<code>$1</code>');
  }

  async #submitStudioAsk(question) {
    const chatInput = this.#shadow.getElementById('msg-input');
    const sendBtn = this.#shadow.getElementById('send-btn');
    const activeMsn = this.#activeMissionForPath(this.#studioProjectPath);

    if (sendBtn) sendBtn.disabled = true;
    this.#studioError = '';
    this.#pendingAskQuestion = question;
    if (chatInput) {
      chatInput.value = '';
      chatInput.placeholder = 'Inspecting project files to answer…';
    }
    this.#lastFeedHtml = '';
    this.#renderStudioLeftFeed();
    const feedEl = this.#shadow.getElementById('st-feed');
    if (feedEl) feedEl.scrollTop = feedEl.scrollHeight;

    try {
      const res = await fetch('/api/missions/ask', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
        body: JSON.stringify({
          path: this.#studioProjectPath,
          question,
          mission_id: activeMsn?.id || null,
        }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      if (Array.isArray(data.qa_thread)) {
        this.#qaThread = data.qa_thread;
        if (this.#projectInfo) {
          this.#projectInfo = { ...this.#projectInfo, qa_thread: data.qa_thread };
        }
      }
    } catch (err) {
      this.#studioError = err?.message || 'Could not answer project question — please try again.';
      if (chatInput && !chatInput.value) chatInput.value = question;
    } finally {
      this.#pendingAskQuestion = '';
      if (sendBtn) sendBtn.disabled = false;
      this.#setStudioChatMode(this.#studioChatMode);
      this.#lastFeedHtml = '';
      this.#renderStudioLeftFeed();
      const feedAfter = this.#shadow.getElementById('st-feed');
      if (feedAfter) feedAfter.scrollTop = feedAfter.scrollHeight;
    }
  }

  async #submitStudioPrompt(prompt, autoLaunchFollowup = true) {
    const chatInput = this.#shadow.getElementById('msg-input');
    const sendBtn = this.#shadow.getElementById('send-btn');
    const currentMsn = this.#currentOpenWaveForPath(this.#studioProjectPath);
    const completedWaves = this.#completedWavesForPath(this.#studioProjectPath);
    const nextWaveNum = completedWaves.length + 1;

    if (sendBtn) sendBtn.disabled = true;
    const origPlaceholder = chatInput?.placeholder || '';
    this.#studioError = '';
    this.#pendingUserMsg = prompt;
    if (chatInput) {
      chatInput.value = '';
      chatInput.placeholder = currentMsn?.status === 'draft' ? 'Updating blueprint…' : 'Applying instruction…';
    }
    this.#lastFeedHtml = '';
    this.#renderStudioLeftFeed();
    const feedEl = this.#shadow.getElementById('st-feed');
    if (feedEl) feedEl.scrollTop = feedEl.scrollHeight;

    try {
      if (currentMsn) {
        const isDraftRefine = currentMsn.status === 'draft';
        const res = await fetch(`/api/missions/${encodeURIComponent(currentMsn.id)}/followup`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            message: prompt,
            auto_run: isDraftRefine ? false : autoLaunchFollowup,
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
        if (data.mission) {
          this.#missions = [data.mission, ...this.#missions.filter((m) => m.id !== data.mission.id)];
        }
        this.#lastPreviewSig = '';
        this.#previewBust = Date.now();
      } else {
        const maxWaves = this.#autopilotContinuous ? nextWaveNum + 2 : nextWaveNum;
        const normPath = String(this.#studioProjectPath || '').replace(/\/+$/, '');
        const isKnownExistingRepo = this.#discoveredRepos.some(
          (r) => String(r.path || '').replace(/\/+$/, '') === normPath
        );
        const slug = normPath.split('/').filter(Boolean).pop() || 'new-project';
        const res = await fetch('/api/missions/architect', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            vision: prompt,
            repo_mode: isKnownExistingRepo ? 'existing' : 'new',
            repo_path: this.#studioProjectPath,
            new_repo_name: isKnownExistingRepo ? undefined : slug,
            runner: this.#selectedRunner || 'auto',
            max_waves: maxWaves,
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
        if (data.mission) {
          this.#missions = [data.mission, ...this.#missions.filter((m) => m.id !== data.mission.id)];
        }
        this.#lastPreviewSig = '';
        this.#previewBust = Date.now();
      }
      this.#pendingUserMsg = '';
      await this.#refreshSimple();
      this.#renderStudioRightPane(true);
    } catch (err) {
      this.#studioError = err?.message || 'Could not apply instruction — please try again.';
      if (chatInput && !chatInput.value) chatInput.value = prompt;
    } finally {
      this.#pendingUserMsg = '';
      if (chatInput && (chatInput.placeholder === 'Updating blueprint…' || chatInput.placeholder === 'Applying instruction…')) {
        chatInput.placeholder = origPlaceholder;
      }
      if (sendBtn) sendBtn.disabled = false;
      this.#lastFeedHtml = '';
      this.#renderStudioLeftFeed();
      const feedAfter = this.#shadow.getElementById('st-feed');
      if (feedAfter) feedAfter.scrollTop = feedAfter.scrollHeight;
    }
  }

  #missionsForPath(repoPath) {
    if (!repoPath) return [];
    const norm = String(repoPath).replace(/\/+$/, '');
    return this.#missions
      .filter((m) => String(m.repo_path || '').replace(/\/+$/, '') === norm)
      .sort((a, b) => {
        const wa = a.wave_number || 1;
        const wb = b.wave_number || 1;
        if (wa !== wb) return wa - wb;
        return String(a.created_at || '').localeCompare(String(b.created_at || ''));
      });
  }

  #completedWavesForPath(repoPath) {
    return this.#missionsForPath(repoPath).filter((m) => m.status === 'completed');
  }

  #currentOpenWaveForPath(repoPath) {
    const all = this.#missionsForPath(repoPath).filter((m) => m.status !== 'completed');
    if (!all.length) return null;
    return (
      all.find((m) => m.is_running || m.status === 'running' || m.status === 'needs_decision') ||
      all.find((m) => m.status === 'draft') ||
      all[all.length - 1]
    );
  }

  #activeMissionForPath(repoPath) {
    const open = this.#currentOpenWaveForPath(repoPath);
    if (open) return open;
    const done = this.#completedWavesForPath(repoPath);
    return done.length ? done[done.length - 1] : null;
  }

  async #refreshSimple() {
    const seq = this.#navSeq;
    const requests = [
      fetch('/api/missions'),
      fetch('/api/repo/context'),
    ];
    if (this.#studioProjectPath) {
      requests.push(
        fetch(`/api/missions/project-info?path=${encodeURIComponent(this.#studioProjectPath)}`)
      );
    }

    const settled = await Promise.allSettled(requests);
    if (!this.isConnected || this.#currentUiMode() !== 'simple' || seq !== this.#navSeq) return;

    const jsonOr = async (s, fallback) => {
      try {
        if (s && s.status === 'fulfilled' && s.value.ok) return await s.value.json();
      } catch {}
      return fallback;
    };

    const missionsDoc = await jsonOr(settled[0], {});
    const repo = await jsonOr(settled[1], {});
    if (seq !== this.#navSeq) return;
    this.#repoCtx = repo;
    if (Array.isArray(missionsDoc.repos) && missionsDoc.repos.length > 0) {
      this.#discoveredRepos = missionsDoc.repos;
    }
    if (Array.isArray(missionsDoc.available_harnesses) && missionsDoc.available_harnesses.length > 0) {
      this.#availableHarnesses = missionsDoc.available_harnesses;
    }
    this.#missions = Array.isArray(missionsDoc.missions) ? missionsDoc.missions : [];

    if (this.#studioProjectPath && settled[2]) {
      const info = await jsonOr(settled[2], null);
      if (info && typeof info === 'object') {
        this.#projectInfo = info;
        if (Array.isArray(info.qa_thread)) {
          this.#qaThread = info.qa_thread;
        }
      }
    }

    if (this.#studioProjectPath) {
      if (!this.#shadow.querySelector('[data-screen="studio"]')) {
        this.#renderStudioShell();
      }
      const openW = this.#currentOpenWaveForPath(this.#studioProjectPath);
      const runnerVal = openW?.runner || this.#selectedRunner || 'auto';
      this.#populateRunnerSelect(this.#shadow.getElementById('st-runner-select'), runnerVal);
      this.#renderStudioPublishMenu();
      this.#renderStudioLeftFeed();
      this.#renderStudioRightPane(false);
    } else {
      if (!this.#shadow.querySelector('[data-screen="home"]')) {
        this.#renderHomeShell();
      }
      this.#populateRunnerSelect(this.#shadow.getElementById('lb-runner-select'), this.#selectedRunner);
      this.#renderHomeTargetSelect();
      this.#renderHomeProjects();
    }

    this.#scheduleSimplePoll();
  }

  #mergedProjectEntries() {
    const byPath = new Map();
    for (const r of this.#discoveredRepos) {
      if (!r?.path) continue;
      const p = String(r.path).replace(/\/+$/, '');
      byPath.set(p, {
        path: p,
        rawName: r.name || p.split('/').pop() || 'project',
        title: humanizeProjectName(r.name || p),
        mission: null,
      });
    }
    for (const m of this.#missions) {
      if (!m?.repo_path) continue;
      const p = String(m.repo_path).replace(/\/+$/, '');
      const active = this.#activeMissionForPath(p) || m;
      if (!byPath.has(p)) {
        byPath.set(p, {
          path: p,
          rawName: m.repo_name || p.split('/').pop() || 'project',
          title: humanizeProjectName(m.repo_name || p),
          mission: active,
        });
      } else {
        byPath.get(p).mission = active;
      }
    }
    const list = Array.from(byPath.values());
    const rank = (entry) => {
      const m = entry.mission;
      if (!m) return 5;
      if (m.is_running || m.status === 'running') return 0;
      if (m.status === 'needs_decision') return 1;
      if (m.status === 'draft') return 2;
      if (m.status === 'paused' || m.status === 'failed') return 3;
      return 4;
    };
    list.sort((a, b) => {
      const rDiff = rank(a) - rank(b);
      if (rDiff !== 0) return rDiff;
      if (a.mission && b.mission) {
        return String(b.mission.updated_at || '').localeCompare(String(a.mission.updated_at || ''));
      }
      return a.title.localeCompare(b.title);
    });
    return list;
  }

  #renderHomeTargetSelect() {
    const sel = this.#shadow.getElementById('lb-target-select');
    if (!sel || this.#shadow.activeElement === sel) return;
    const prev = sel.value || '__new__';
    const entries = this.#mergedProjectEntries();
    const nextHtml = [
      `<option value="__new__">✦ New app</option>`,
      ...entries.map(
        (e) => `<option value="${this.#escape(e.path)}">${this.#escape(e.title)}</option>`
      ),
    ].join('');
    if (nextHtml === this.#lastTargetOptsHtml) return;
    this.#lastTargetOptsHtml = nextHtml;
    sel.innerHTML = nextHtml;
    sel.value = [...sel.options].some((o) => o.value === prev) ? prev : '__new__';
  }

  #renderHomeProjects() {
    const area = this.#shadow.getElementById('lb-projects-area');
    if (!area) return;

    // Don't clobber search input while typing in the All Projects drawer.
    const activeEl = this.#shadow.activeElement;
    if (activeEl && activeEl.id === 'lb-proj-search') return;

    const all = this.#mergedProjectEntries();
    const activeOrRecent = all.filter((e) => e.mission !== null).slice(0, 4);

    const recentHtml = activeOrRecent.length
      ? `
        <div class="lb-sec-label">Recent</div>
        <div class="lb-recent-list">
          ${activeOrRecent
            .map((e) => {
              const open = this.#currentOpenWaveForPath(e.path);
              const running = open && (open.is_running || open.status === 'running');
              const rightLabel = running
                ? `<span class="lb-dot-live"></span><span>Building…</span>`
                : open?.status === 'draft'
                ? `<span>Plan ready →</span>`
                : `<span>Open →</span>`;
              return `
                <button type="button" class="lb-recent-row" data-open-project="${this.#escape(e.path)}">
                  <span class="lb-recent-name">${this.#escape(e.title)}</span>
                  <span class="lb-recent-meta">${rightLabel}</span>
                </button>
              `;
            })
            .join('')}
        </div>
      `
      : '';

    const q = this.#projectSearch.trim().toLowerCase();
    const filtered = q
      ? all.filter(
          (e) =>
            e.title.toLowerCase().includes(q) ||
            e.rawName.toLowerCase().includes(q)
        )
      : all;

    const drawerHtml = this.#showAllProjects
      ? `
        <div class="lb-all-drawer">
          <input
            type="search"
            id="lb-proj-search"
            class="lb-search-input"
            placeholder="Find a project…"
            aria-label="Find a project"
            value="${this.#escape(this.#projectSearch)}" />
          <div class="lb-compact-grid" id="lb-compact-grid">
            ${filtered
              .map(
                (e) => `
                  <button type="button" class="lb-compact-item" data-open-project="${this.#escape(e.path)}">
                    ${this.#escape(e.title)}
                  </button>
                `
              )
              .join('')}
          </div>
        </div>
      `
      : '';

    const nextAreaHtml = `
      ${recentHtml}
      <div class="lb-all-toggle-row">
        <button type="button" class="lb-quiet-btn" id="lb-toggle-all-btn">
          ${this.#showAllProjects ? 'Hide projects ▴' : `Browse all projects (${all.length}) ▾`}
        </button>
      </div>
      ${drawerHtml}
    `;
    if (nextAreaHtml === this.#lastHomeProjectsHtml) return;
    this.#lastHomeProjectsHtml = nextAreaHtml;
    area.innerHTML = nextAreaHtml;

    area.querySelectorAll('[data-open-project]').forEach((btn) => {
      btn.addEventListener('click', () => this.#openStudio(btn.dataset.openProject));
    });

    area.querySelector('#lb-toggle-all-btn')?.addEventListener('click', () => {
      this.#showAllProjects = !this.#showAllProjects;
      if (!this.#showAllProjects) this.#projectSearch = '';
      this.#renderHomeProjects();
    });

    const searchEl = area.querySelector('#lb-proj-search');
    searchEl?.addEventListener('input', (e) => {
      this.#projectSearch = e.target.value || '';
      const grid = area.querySelector('#lb-compact-grid');
      if (!grid) return;
      const sq = this.#projectSearch.trim().toLowerCase();
      const hits = sq
        ? all.filter((x) => x.title.toLowerCase().includes(sq) || x.rawName.toLowerCase().includes(sq))
        : all;
      grid.innerHTML = hits
        .map(
          (x) => `
            <button type="button" class="lb-compact-item" data-open-project="${this.#escape(x.path)}">
              ${this.#escape(x.title)}
            </button>
          `
        )
        .join('');
      grid.querySelectorAll('[data-open-project]').forEach((b) => {
        b.addEventListener('click', () => this.#openStudio(b.dataset.openProject));
      });
    });
  }

  #renderStudioPublishMenu() {
    const slot = this.#shadow.getElementById('st-publish-slot');
    if (!slot) return;
    // Don't re-render while user has the Publish menu open.
    if (slot.querySelector('details[open]')) return;

    const projPath = String(this.#studioProjectPath || '').trim();
    if (!projPath) {
      slot.innerHTML = '';
      slot.dataset.sig = '';
      return;
    }

    const slug = projPath.replace(/\/+$/, '').split('/').filter(Boolean).pop() || 'project';
    const info = this.#projectInfo;
    const gitSync = info?.git_sync || {};
    const latest = this.#activeMissionForPath(projPath);

    let itemsHtml = '';
    let stageKey = '';

    if (!info || !info.exists) {
      if (latest?.has_blueprint && latest?.blueprint_url) {
        stageKey = `proto:${latest.blueprint_url}`;
        itemsHtml = `
          <a class="st-pub-item" href="${this.#escape(latest.blueprint_url)}" download="${this.#escape(slug)}-prototype.html">
            Download Prototype (.html)
            <span class="st-pub-sub">Single-file interactive preview</span>
          </a>
          <a class="st-pub-item" href="${this.#escape(latest.blueprint_url)}" target="_blank" rel="noopener">
            Open Prototype in New Tab ↗
          </a>
        `;
      } else {
        slot.innerHTML = '';
        slot.dataset.sig = '';
        return;
      }
    } else if (!gitSync.can_push) {
      const liveUrl = gitSync.live_deploy_url || '';
      const hasVercel = Boolean(gitSync.has_vercel_cli);
      stageKey = `local:${projPath}:${liveUrl}:${hasVercel}`;
      itemsHtml = `
        ${
          liveUrl
            ? `<a class="st-pub-item" href="${this.#escape(liveUrl)}" target="_blank" rel="noopener">Open Live Preview ↗</a>`
            : ''
        }
        ${
          hasVercel
            ? `<button type="button" class="st-pub-item" data-pub-mode="vercel_preview">
                Deploy Live Preview (Vercel)
                <span class="st-pub-sub">Shareable https://*.vercel.app URL</span>
              </button>`
            : ''
        }
        <button type="button" class="st-pub-item" data-pub-mode="github_private">
          Create Private GitHub Repo
          <span class="st-pub-sub">Private repo + push main</span>
        </button>
        <button type="button" class="st-pub-item" data-pub-mode="github_public">
          Create Public GitHub Repo
          <span class="st-pub-sub">Public repo + push main</span>
        </button>
        <div class="st-pub-sep" role="separator"></div>
        <a class="st-pub-item" href="/api/missions/export-zip?path=${encodeURIComponent(projPath)}" download="${this.#escape(slug)}.zip">
          Download .zip Archive
        </a>
        <button type="button" class="st-pub-item" data-copy-path="${this.#escape(projPath)}">
          Copy Local Path
        </button>
      `;
    } else {
      const ghUrl =
        gitSync.github_repo_url ||
        (latest?.shipped_remote_url && latest.shipped_remote_url.includes('github.com')
          ? latest.shipped_remote_url
          : '');
      const liveUrl = gitSync.live_deploy_url || '';
      const hasVercel = Boolean(gitSync.has_vercel_cli);
      const ahead = Number(gitSync.ahead_commits || 0);
      const nextTag = gitSync.next_release_tag || 'v0.1.0';
      stageKey = `remote:${projPath}:${ghUrl}:${liveUrl}:${hasVercel}:${ahead}:${nextTag}:${latest?.id || ''}`;
      itemsHtml = `
        ${
          liveUrl
            ? `<a class="st-pub-item" href="${this.#escape(liveUrl)}" target="_blank" rel="noopener">Open Live Preview ↗</a>`
            : ''
        }
        ${
          ghUrl
            ? `<a class="st-pub-item" href="${this.#escape(ghUrl)}" target="_blank" rel="noopener">View on GitHub ↗</a>`
            : ''
        }
        ${
          hasVercel
            ? `<button type="button" class="st-pub-item" data-pub-mode="vercel_preview">
                Deploy Live Preview (Vercel)
                <span class="st-pub-sub">Shareable https://*.vercel.app URL</span>
              </button>`
            : ''
        }
        <button type="button" class="st-pub-item" data-pub-mode="push">
          Push to GitHub${ahead > 0 ? ` (${ahead} ahead)` : ''}
        </button>
        <button type="button" class="st-pub-item" data-pub-mode="pr">
          Open Pull Request
        </button>
        <button type="button" class="st-pub-item" data-pub-mode="release">
          Publish Release (${this.#escape(nextTag)})
        </button>
        <div class="st-pub-sep" role="separator"></div>
        <a class="st-pub-item" href="/api/missions/export-zip?path=${encodeURIComponent(projPath)}" download="${this.#escape(slug)}.zip">
          Download .zip Archive
        </a>
        <button type="button" class="st-pub-item" data-copy-path="${this.#escape(projPath)}">
          Copy Local Path
        </button>
      `;
    }

    const summaryText = this.#shipFlashLabel || 'Publish ▾';
    const nextSig = `${summaryText}|${stageKey}`;
    if (slot.dataset.sig === nextSig) return;
    slot.dataset.sig = nextSig;

    slot.innerHTML = `
      <details class="st-pub-menu">
        <summary>${this.#escape(summaryText)}</summary>
        <div class="st-pub-popover">
          ${itemsHtml}
        </div>
      </details>
    `;

    slot.querySelectorAll('[data-pub-mode]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const mode = btn.dataset.pubMode || 'push';
        slot.querySelectorAll('button.st-pub-item').forEach((b) => {
          b.disabled = true;
        });
        const busyLabels = {
          vercel_preview: 'Deploying to Vercel…',
          vercel_prod: 'Deploying prod…',
          github_private: 'Creating private repo…',
          github_public: 'Creating public repo…',
          pr: 'Opening PR…',
          release: 'Publishing release…',
          push: 'Pushing…',
        };
        btn.textContent = busyLabels[mode] || 'Publishing…';
        try {
          const res = await fetch('/api/missions/publish', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({
              path: projPath,
              mode,
              mission_id: latest?.id || null,
            }),
          });
          const data = await res.json().catch(() => ({}));
          if (res.ok && data.ok) {
            this.#studioError = '';
            this.#shipFlashLabel = 'Published ✓';
            if (data.git_sync && this.#projectInfo) {
              this.#projectInfo = { ...this.#projectInfo, git_sync: data.git_sync };
            }
            if (data.url && data.url.startsWith('http')) {
              const bannerTitle = mode.startsWith('vercel')
                ? '✓ Live on Vercel'
                : mode === 'release'
                  ? '✓ Release published'
                  : mode === 'pr'
                    ? '✓ Pull request ready'
                    : '✓ Published to GitHub';
              this.#studioPublishedBanner = { title: bannerTitle, url: data.url };
              this.#lastFeedHtml = '';
              this.#renderStudioLeftFeed();
              try {
                window.open(data.url, '_blank', 'noopener');
              } catch {}
            }
          } else {
            this.#shipFlashLabel = 'Publish failed';
            this.#studioError = data.error || 'Publish failed — check GitHub CLI auth.';
            this.#lastFeedHtml = '';
            this.#renderStudioLeftFeed();
          }
        } catch (err) {
          this.#shipFlashLabel = 'Publish failed';
          this.#studioError = err?.message || 'Publish failed — network error.';
          this.#lastFeedHtml = '';
          this.#renderStudioLeftFeed();
        }
        slot.querySelector('details')?.removeAttribute('open');
        slot.dataset.sig = '';
        this.#renderStudioPublishMenu();
        setTimeout(() => {
          this.#shipFlashLabel = '';
          slot.dataset.sig = '';
          this.#renderStudioPublishMenu();
        }, 3000);
        await this.#refreshSimple();
      });
    });

    slot.querySelectorAll('[data-copy-path]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const p = btn.dataset.copyPath || projPath;
        try {
          await navigator.clipboard?.writeText(p);
          this.#shipFlashLabel = 'Copied path ✓';
        } catch {
          this.#shipFlashLabel = 'Copied ✓';
        }
        slot.querySelector('details')?.removeAttribute('open');
        slot.dataset.sig = '';
        this.#renderStudioPublishMenu();
        setTimeout(() => {
          this.#shipFlashLabel = '';
          slot.dataset.sig = '';
          this.#renderStudioPublishMenu();
        }, 2400);
      });
    });

    slot.querySelectorAll('a.st-pub-item').forEach((link) => {
      link.addEventListener('click', () => {
        setTimeout(() => {
          slot.querySelector('details')?.removeAttribute('open');
        }, 80);
      });
    });
  }

  #setSelectedRunner(runner) {
    this.#selectedRunner = runner || 'auto';
    try {
      localStorage.setItem('chump_studio_runner', this.#selectedRunner);
    } catch {}
  }

  #populateRunnerSelect(sel, currentVal) {
    if (!sel || this.#shadow.activeElement === sel) return;
    const harnesses =
      Array.isArray(this.#availableHarnesses) && this.#availableHarnesses.length
        ? this.#availableHarnesses
        : [
            { id: 'auto', label: 'Auto Team (Failover)', installed: true },
            { id: 'claude', label: 'Claude Ultra', installed: true },
            { id: 'agy', label: 'Gemini (agy)', installed: true },
            { id: 'opencode', label: 'OpenCode', installed: true },
            { id: 'codex', label: 'Codex CLI', installed: false },
            { id: 'cascade', label: 'Chump Cascade', installed: true },
            { id: 'ollama', label: 'Local Offline (Ollama)', installed: true },
          ];
    const html = harnesses
      .map((h) => {
        const prefix = h.id === 'auto' ? '⚡ ' : h.installed ? '● ' : '○ ';
        const suffix = h.installed ? '' : ' (not installed)';
        return `<option value="${this.#escape(h.id)}">${this.#escape(`${prefix}${h.label}${suffix}`)}</option>`;
      })
      .join('');
    if (sel.dataset.optsHtml !== html) {
      sel.dataset.optsHtml = html;
      sel.innerHTML = html;
    }
    const desired = currentVal || this.#selectedRunner || 'auto';
    if (Array.from(sel.options).some((o) => o.value === desired)) {
      sel.value = desired;
    }
  }

  #formatDuration(secs) {
    const n = Number(secs);
    if (!Number.isFinite(n) || n < 0) return '';
    if (n < 60) return `${Math.round(n)}s`;
    const mins = Math.floor(n / 60);
    const rem = Math.round(n % 60);
    return rem > 0 ? `${mins}m ${rem}s` : `${mins}m`;
  }

  #renderShipBriefCard(latestCompleted, info) {
    if (!latestCompleted) return '';
    const brief = latestCompleted.ship_brief || {};
    const qaPassed = Boolean(brief.qa_audited || info?.qa_report?.passed);
    const designPassed = Boolean(brief.design_reviewed || info?.design_review?.passed);
    const browserQaPassed = Boolean(info?.qa_report?.browser_qa?.passed);
    const repairs = Number(brief.self_healed_count || 0);
    const harnesses = Array.isArray(brief.harnesses_used) ? brief.harnesses_used : [];
    const highlights = Array.isArray(brief.highlights)
      ? brief.highlights
      : (Array.isArray(latestCompleted.steps) ? latestCompleted.steps : [])
          .filter((s) => s.state === 'completed')
          .map((s) => s.title)
          .slice(0, 5);
    const waveNum = latestCompleted.wave_number || 1;
    const stepCount = brief.completed_steps || highlights.length || 0;
    const durLabel =
      brief.total_duration_secs != null ? this.#formatDuration(brief.total_duration_secs) : '';
    const parallelCount = Number(brief.parallel_steps_count || 0);
    const deskShot = info?.artifacts?.desktop_screenshot || '';
    const mobShot = info?.artifacts?.mobile_screenshot || '';
    const shotsHtml =
      deskShot || mobShot
        ? `
          <div class="st-shots-grid">
            ${
              deskShot
                ? `<a class="st-shot-card" href="${this.#escape(deskShot)}" target="_blank" rel="noopener">
                    <img class="st-shot-img" src="${this.#escape(deskShot)}" alt="Desktop live preview screenshot (1280x800)" loading="lazy" />
                    <span>Desktop 1280×800 ↗</span>
                  </a>`
                : ''
            }
            ${
              mobShot
                ? `<a class="st-shot-card" href="${this.#escape(mobShot)}" target="_blank" rel="noopener">
                    <img class="st-shot-img" src="${this.#escape(mobShot)}" alt="Mobile live preview screenshot (390x844)" loading="lazy" />
                    <span>Mobile 390×844 ↗</span>
                  </a>`
                : ''
            }
          </div>
        `
        : '';
    return `
      <div class="st-ship-brief">
        <div class="st-ship-brief-hdr">
          <span>✓ Wave ${waveNum} Shipped · ${stepCount} verified updates</span>
          ${durLabel ? `<span class="st-step-badge">⏱ ${this.#escape(durLabel)}</span>` : ''}
        </div>
        <div class="st-ship-brief-badges">
          <span class="st-step-badge">Tests Green ✓</span>
          ${qaPassed ? `<span class="st-step-badge qa">QA &amp; Security ✓</span>` : ''}
          ${browserQaPassed ? `<span class="st-step-badge qa">Browser Verified ✓</span>` : ''}
          ${designPassed ? `<span class="st-step-badge design">Design Polish ✓</span>` : ''}
          ${parallelCount > 1 ? `<span class="st-step-badge">${parallelCount} Parallel Bricks</span>` : ''}
          ${repairs > 0 ? `<span class="st-step-badge heal">Self-healed ×${repairs}</span>` : ''}
          ${harnesses.map((h) => `<span class="st-step-badge">${this.#escape(h)}</span>`).join('')}
        </div>
        ${shotsHtml}
        ${this.#qaRunNotice ? `<div class="st-cl-live">${this.#escape(this.#qaRunNotice)}</div>` : ''}
        ${
          highlights.length
            ? `<ul class="st-ship-brief-list">${highlights
                .slice(0, 4)
                .map((h) => `<li>${this.#escape(h)}</li>`)
                .join('')}</ul>`
            : ''
        }
        <div class="st-ship-brief-actions">
          <button type="button" class="st-step-action-btn" id="st-brief-qa-btn" ${this.#qaRunBusy ? 'disabled' : ''}>
            ${this.#qaRunBusy ? 'Running Browser QA…' : deskShot ? 'Re-run Browser QA' : 'Run Browser QA'}
          </button>
          <button type="button" class="st-step-action-btn" id="st-brief-files-btn">Inspect Code &amp; Diffs</button>
          <button type="button" class="st-step-action-btn" id="st-brief-publish-btn">Publish / Deploy ↗</button>
        </div>
      </div>
    `;
  }

  #renderQaThreadHtml() {
    const turns = Array.isArray(this.#qaThread) ? this.#qaThread : [];
    const pendingAskHtml = this.#pendingAskQuestion
      ? `
        <div class="st-bubble-user pending">${this.#escape(this.#pendingAskQuestion)}</div>
        <div class="st-pending-note">Inspecting project files &amp; git history (read-only)…</div>
      `
      : '';
    if (!turns.length && !pendingAskHtml) return '';

    const lastAssistantIdx = (() => {
      for (let i = turns.length - 1; i >= 0; i--) {
        if (turns[i]?.role === 'assistant') return i;
      }
      return -1;
    })();

    const renderedTurns = turns
      .map((t, idx) => {
        if (t.role === 'user') {
          return `<div class="st-bubble-user">${this.#escape(t.text)}</div>`;
        }
        const cited = Array.isArray(t.cited_files) ? t.cited_files.filter(Boolean) : [];
        const prevUserQ = idx > 0 && turns[idx - 1]?.role === 'user' ? turns[idx - 1].text : '';
        const isLast = idx === lastAssistantIdx;
        return `
          <div class="st-qa-card">
            <div class="st-qa-hdr">
              <span class="st-step-badge qa">Ask · Read-only</span>
              ${
                isLast
                  ? `<button type="button" class="st-text-link" id="st-clear-qa-btn">Clear Q&amp;A</button>`
                  : ''
              }
            </div>
            <div class="st-qa-body">${this.#formatQaText(t.text)}</div>
            <div class="st-qa-foot">
              <div class="st-qa-files">
                ${cited
                  .slice(0, 5)
                  .map(
                    (f) =>
                      `<button type="button" class="st-step-diff-btn" data-qa-open-file="${this.#escape(f)}" title="Open in Code Inspector">${this.#escape(f)}</button>`
                  )
                  .join('')}
              </div>
              <button type="button" class="st-step-action-btn"
                      data-qa-build-prompt="${this.#escape(
                        prevUserQ
                          ? `Based on our discussion about "${prevUserQ}", implement the recommended improvement cleanly with tests.`
                          : 'Implement the improvement we just discussed cleanly with tests.'
                      )}">
                Build this →
              </button>
            </div>
          </div>
        `;
      })
      .join('');

    return `<div class="st-qa-thread">${renderedTurns}${pendingAskHtml}</div>`;
  }

  #renderStudioLeftFeed() {
    const feed = this.#shadow.getElementById('st-feed');
    const projTitleEl = this.#shadow.getElementById('st-proj-title');
    if (!feed) return;

    const activeEl = this.#shadow.activeElement;
    if (activeEl && activeEl.matches && activeEl.matches('[data-decision-input]')) {
      return;
    }
    if (!this.#pendingUserMsg && !this.#studioError && feed.querySelector('details.st-past[open]')) {
      return;
    }

    const title = humanizeProjectName(this.#studioProjectPath);
    if (projTitleEl) projTitleEl.textContent = title;

    const completedWaves = this.#completedWavesForPath(this.#studioProjectPath);
    const openWave = this.#currentOpenWaveForPath(this.#studioProjectPath);
    const nextWaveNum = completedWaves.length + 1;

    const totalDoneSteps = completedWaves.reduce(
      (acc, w) => acc + (Array.isArray(w.steps) ? w.steps.length : 0),
      0
    );
    const pastHtml = completedWaves.length
      ? `
        <details class="st-past">
          <summary>✓ ${totalDoneSteps} updates completed</summary>
          <div class="st-past-list">
            ${completedWaves
              .flatMap((w) => (Array.isArray(w.steps) ? w.steps : []))
              .map((s) => `<div>✓ ${this.#escape(s.title)}</div>`)
              .join('')}
          </div>
        </details>
      `
      : '';

    const pendingHtml = this.#pendingUserMsg
      ? `
        <div class="st-bubble-user pending">${this.#escape(this.#pendingUserMsg)}</div>
        <div class="st-pending-note">Updating blueprint &amp; plan…</div>
      `
      : '';
    const qaThreadHtml = this.#renderQaThreadHtml();
    const errHtml = this.#studioError
      ? `<div class="st-error-note">${this.#escape(this.#studioError)}</div>`
      : '';
    const pubBannerHtml = this.#studioPublishedBanner?.url
      ? `
        <div class="st-pub-banner">
          <span>${this.#escape(this.#studioPublishedBanner.title || '✓ Published')}</span>
          <span style="display:inline-flex;align-items:center;gap:8px;">
            <a class="st-pub-banner-link" href="${this.#escape(this.#studioPublishedBanner.url)}" target="_blank" rel="noopener">Open ↗</a>
            <button type="button" class="st-pub-banner-close" id="st-pub-banner-dismiss" aria-label="Dismiss">×</button>
          </span>
        </div>
      `
      : '';

    const chatInputEl = this.#shadow.getElementById('msg-input');
    if (!openWave) {
      if (chatInputEl && this.#shadow.activeElement !== chatInputEl && !this.#pendingUserMsg && !this.#pendingAskQuestion) {
        chatInputEl.placeholder =
          this.#studioChatMode === 'ask'
            ? "Ask anything about this project (read-only — won't edit files)…"
            : 'Ask a question or tell Chump what to build…';
      }
      const latestCompleted = completedWaves.length
        ? completedWaves[completedWaves.length - 1]
        : null;
      const shipBriefHtml = this.#renderShipBriefCard(latestCompleted, this.#projectInfo);
      const nextIdleHtml = `
        ${pubBannerHtml}
        ${shipBriefHtml}
        ${pastHtml}
        <div class="st-msg-ai">
          <p class="st-ai-lead">
            ${
              completedWaves.length
                ? 'All caught up. Ask a question about this project or tell your team what to build next:'
                : `Ready to work on ${this.#escape(title)}. Ask anything about the codebase (read-only) or start building:`
            }
          </p>
          ${
            this.#pendingUserMsg || this.#pendingAskQuestion
              ? ''
              : `
                <div class="st-chip-stack">
                  <button type="button" class="st-chip-btn" id="st-ask-starter-btn">
                    💬 Ask a question about this project
                  </button>
                  <button type="button" class="st-chip-btn" id="st-scout-btn">
                    ${completedWaves.length ? 'Suggest next improvements' : 'Suggest a Build Plan'}
                  </button>
                  <button type="button" class="st-chip-btn" data-horizon-prompt="Inspect what is built so far and ship the highest-value next user-facing feature end-to-end with UI and tests.">
                    Add the next key feature
                  </button>
                  <button type="button" class="st-chip-btn" data-horizon-prompt="Run a full QA, edge-case, and security audit across the app, fix any bugs found, and add automated regression tests.">
                    Run QA &amp; security audit
                  </button>
                  <button type="button" class="st-chip-btn" data-horizon-prompt="Polish the design, layout, responsiveness, and interactions to feel clean and effortless.">
                    Polish design &amp; UX
                  </button>
                </div>
              `
          }
        </div>
        ${qaThreadHtml}
        ${pendingHtml}
        ${errHtml}
      `;
      if (nextIdleHtml !== this.#lastFeedHtml) {
        this.#lastFeedHtml = nextIdleHtml;
        feed.innerHTML = nextIdleHtml;
        this.#wireStudioFeedActions(feed, nextWaveNum);
      }
      return;
    }

    const m = openWave;
    const isDraft = m.status === 'draft';
    const isRunning = m.is_running || m.status === 'running';
    const isFailed = m.status === 'failed';
    const isPaused = m.status === 'paused';
    const wNum = m.wave_number || nextWaveNum;
    const steps = Array.isArray(m.steps) ? m.steps : [];
    const roster = Array.isArray(m.team_roster) ? m.team_roster : [];

    if (chatInputEl && this.#shadow.activeElement !== chatInputEl && !this.#pendingUserMsg && !this.#pendingAskQuestion) {
      chatInputEl.placeholder =
        this.#studioChatMode === 'ask'
          ? "Ask anything about this project (read-only — won't edit files)…"
          : isDraft
            ? 'Ask a question, refine the plan, or click Start Building…'
            : 'Ask a question or tell Chump what to build…';
    }

    const teamRosterHtml = roster.length
      ? `
        <div class="st-team-strip" aria-label="Autonomous specialist team">
          ${roster
            .map((r) => {
              const stCls = r.status || 'queued';
              const countTag = r.active > 1 ? ` ×${r.active}` : '';
              const statusIcon =
                stCls === 'done' ? '✓' : stCls === 'failed' ? '!' : '';
              return `
                <span class="st-team-pill ${this.#escape(stCls)}" title="${this.#escape(
                  r.harness ? `Engine: ${r.harness}` : r.label
                )}">
                  <span class="st-team-dot"></span>
                  ${this.#escape(r.label)}${this.#escape(countTag)}${statusIcon ? ` ${statusIcon}` : ''}
                </span>
              `;
            })
            .join('')}
        </div>
      `
      : '';

    const checklistHtml = steps
      .map((s, idx) => {
        const st = s.state || 'pending';
        const enabled = s.enabled !== false;
        const pRole = s.phase_role || (idx === 0 ? 'steel_thread' : 'brick');
        const specLabel =
          s.specialist_role ||
          (pRole === 'steel_thread'
            ? 'Lead Architect'
            : pRole === 'qa_security'
              ? 'QA & Security Auditor'
              : pRole === 'design_critic'
                ? 'Principal Design Director'
                : 'Staff Full-Stack Engineer');
        const badgeCls =
          pRole === 'qa_security' ? 'qa' : pRole === 'design_critic' ? 'design' : '';
        const roleTag = `<span class="st-step-badge ${badgeCls}">${this.#escape(specLabel)}</span>`;
        if (isDraft) {
          return `
            <label class="st-cl-row ${enabled ? '' : 'pending'}">
              <input type="checkbox" class="st-step-check"
                     data-step-toggle="${this.#escape(s.id)}"
                     data-msn-id="${this.#escape(m.id)}"
                     ${enabled ? 'checked' : ''} />
              <span class="st-cl-body">
                <span>${idx + 1}. ${this.#escape(s.title)}</span>
                <span class="st-step-meta-row">${roleTag}</span>
              </span>
            </label>
          `;
        }
        const markCls =
          st === 'completed' ? 'done' : st === 'in_progress' ? 'active' : st === 'failed' ? 'failed' : '';
        const markChar =
          st === 'completed' ? '✓' : st === 'in_progress' ? '●' : st === 'failed' ? '!' : '○';
        const stepLive = s.live_activity || (st === 'in_progress' ? m.live_activity : '');
        const logs = Array.isArray(s.log_tail) ? s.log_tail : [];
        const logKey = `${m.id}:${s.id}`;
        const logOpen = this.#expandedStepLogs.has(logKey);
        const repairCount = Number(s.repair_attempts || 0);
        const shortSha =
          s.commit_sha && /^[0-9a-f]{4,40}$/i.test(String(s.commit_sha).trim())
            ? String(s.commit_sha).trim().slice(0, 7)
            : '';
        return `
          <div class="st-cl-row ${st === 'completed' ? 'done' : st === 'pending' ? 'pending' : ''}">
            <span class="st-cl-mark ${markCls}">${markChar}</span>
            <div class="st-cl-body">
              <span>${this.#escape(s.title)}</span>
              <div class="st-step-meta-row">
                ${roleTag}
                ${s.harness_used ? `<span class="st-step-badge">${this.#escape(s.harness_used)}</span>` : ''}
                ${s.duration_secs != null ? `<span class="st-step-badge">⏱ ${this.#escape(this.#formatDuration(s.duration_secs))}</span>` : ''}
                ${repairCount > 0 ? `<span class="st-step-badge heal">Self-healed ×${repairCount}</span>` : ''}
                ${
                  shortSha
                    ? `<button type="button" class="st-step-diff-btn" data-view-diff-sha="${this.#escape(shortSha)}" title="Inspect commit diff">Diff ${this.#escape(shortSha)}</button>`
                    : ''
                }
                ${
                  st === 'failed'
                    ? `
                      <button type="button" class="st-step-action-btn" data-msn-action="retry_step" data-msn-id="${this.#escape(m.id)}" data-step-id="${this.#escape(s.id)}">Retry</button>
                      <button type="button" class="st-step-action-btn" data-msn-action="skip_step" data-msn-id="${this.#escape(m.id)}" data-step-id="${this.#escape(s.id)}">Skip</button>
                    `
                    : ''
                }
              </div>
              ${
                st === 'in_progress' && stepLive
                  ? `<span class="st-cl-live">${this.#escape(stepLive)}</span>`
                  : ''
              }
              ${s.error ? `<span class="st-cl-err">${this.#escape(s.error)}</span>` : ''}
              ${
                logs.length
                  ? `
                    <details class="st-log-drawer" data-log-key="${this.#escape(logKey)}" ${logOpen ? 'open' : ''}>
                      <summary>Watch team work (${logs.length} ${logs.length === 1 ? 'event' : 'events'})</summary>
                      <pre class="st-log-lines">${this.#escape(logs.join('\n'))}</pre>
                    </details>
                  `
                  : ''
              }
            </div>
          </div>
        `;
      })
      .join('');

    const decisionOptions = Array.isArray(m.pending_decision?.options)
      ? m.pending_decision.options.filter(Boolean)
      : [];
    const decisionHtml = m.pending_decision
      ? `
        <div class="st-question-box">
          <div class="st-ai-lead">${this.#escape(m.pending_decision.question)}</div>
          ${
            decisionOptions.length
              ? `
                <div class="st-decision-opts">
                  ${decisionOptions
                    .map(
                      (opt) => `
                        <button type="button" class="st-decision-pill"
                                data-decision-option="${this.#escape(opt)}"
                                data-msn-id="${this.#escape(m.id)}"
                                data-step-id="${this.#escape(m.pending_decision.step_id)}">
                          ${this.#escape(opt)}
                        </button>
                      `
                    )
                    .join('')}
                </div>
              `
              : ''
          }
          <input type="text" class="st-question-input"
                 data-decision-input="${this.#escape(m.id)}"
                 placeholder="Or type your own direction…" />
          <div>
            <button type="button" class="st-primary-btn"
                    data-msn-action="resolve_decision"
                    data-msn-id="${this.#escape(m.id)}"
                    data-step-id="${this.#escape(m.pending_decision.step_id)}">
              Continue
            </button>
          </div>
        </div>
      `
      : '';

    const rawThread = Array.isArray(m.thread) ? m.thread : [];
    const lastTurn = rawThread.length ? rawThread[rawThread.length - 1] : null;
    const priorTurns =
      lastTurn && lastTurn.role === 'assistant' ? rawThread.slice(0, -1) : rawThread;
    const threadHistoryHtml = rawThread.length
      ? priorTurns
          .map((t) =>
            t.role === 'user'
              ? `<div class="st-bubble-user">${this.#escape(t.text)}</div>`
              : `<p class="st-turn-ai">${this.#escape(t.text)}</p>`
          )
          .join('')
      : m.vision
      ? `<div class="st-bubble-user">${this.#escape(m.vision)}</div>`
      : '';
    const leadText =
      lastTurn && lastTurn.role === 'assistant' && lastTurn.text
        ? lastTurn.text
        : m.summary || m.title;

    const nextActiveHtml = `
      ${pastHtml}
      ${threadHistoryHtml}
      <div class="st-msg-ai">
        <p class="st-ai-lead">${this.#escape(leadText)}</p>
        ${teamRosterHtml}
        ${decisionHtml}
        <div class="st-checklist">${checklistHtml}</div>
        <div class="st-actions-inline">
          ${
            isDraft
              ? `
                <button type="button" class="st-primary-btn" data-launch-id="${this.#escape(m.id)}" data-wave-num="${wNum}">
                  Start Building
                </button>
                <button type="button" class="st-text-link" data-discard-id="${this.#escape(m.id)}">Cancel</button>
              `
              : ''
          }
          ${
            isRunning
              ? `<button type="button" class="st-text-link" data-msn-action="pause" data-msn-id="${this.#escape(m.id)}">Pause</button>`
              : ''
          }
          ${
            isPaused || isFailed
              ? `
                <button type="button" class="st-primary-btn" data-msn-action="resume" data-msn-id="${this.#escape(m.id)}">
                  Continue Building
                </button>
                <button type="button" class="st-text-link" data-discard-id="${this.#escape(m.id)}">Dismiss</button>
              `
              : ''
          }
        </div>
      </div>
      ${qaThreadHtml}
      ${pubBannerHtml}
      ${pendingHtml}
      ${errHtml}
    `;

    if (nextActiveHtml !== this.#lastFeedHtml) {
      this.#lastFeedHtml = nextActiveHtml;
      feed.innerHTML = nextActiveHtml;
      this.#wireStudioFeedActions(feed, wNum);
    }
  }

  #wireStudioFeedActions(feed, baseWaveNum = 1) {
    feed.querySelector('#st-ask-starter-btn')?.addEventListener('click', () => {
      this.#setStudioChatMode('ask');
      this.#shadow.getElementById('msg-input')?.focus();
    });
    feed.querySelector('#st-clear-qa-btn')?.addEventListener('click', async () => {
      if (!this.#studioProjectPath) return;
      await fetch(`/api/missions/ask?path=${encodeURIComponent(this.#studioProjectPath)}`, {
        method: 'DELETE',
        headers: { 'X-CSRF-Token': 'pwa' },
      }).catch(() => {});
      this.#qaThread = [];
      if (this.#projectInfo) {
        this.#projectInfo = { ...this.#projectInfo, qa_thread: [] };
      }
      this.#lastFeedHtml = '';
      this.#renderStudioLeftFeed();
    });
    feed.querySelectorAll('[data-qa-open-file]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const file = btn.dataset.qaOpenFile;
        if (!file) return;
        this.#studioRightTab = 'changes';
        this.#mobilePane = 'preview';
        const sh = this.#shadow.getElementById('st-shell');
        if (sh) sh.dataset.mobPane = 'preview';
        this.#lastPreviewSig = '';
        this.#renderStudioRightPane(true);
        await this.#openProjectFile(file);
      });
    });
    feed.querySelectorAll('[data-qa-build-prompt]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const prompt = btn.dataset.qaBuildPrompt;
        if (!prompt) return;
        btn.disabled = true;
        this.#setStudioChatMode('build');
        await this.#submitStudioPrompt(prompt, false);
      });
    });
    feed.querySelector('#st-pub-banner-dismiss')?.addEventListener('click', () => {
      this.#studioPublishedBanner = null;
      this.#lastFeedHtml = '';
      this.#renderStudioLeftFeed();
    });
    feed.querySelector('#st-brief-qa-btn')?.addEventListener('click', () => {
      this.#runBrowserQa();
    });
    feed.querySelector('#st-brief-files-btn')?.addEventListener('click', () => {
      this.#studioRightTab = 'changes';
      this.#mobilePane = 'preview';
      const sh = this.#shadow.getElementById('st-shell');
      if (sh) sh.dataset.mobPane = 'preview';
      this.#lastPreviewSig = '';
      this.#renderStudioRightPane(true);
    });
    feed.querySelector('#st-brief-publish-btn')?.addEventListener('click', () => {
      const pubDetails = this.#shadow.querySelector('details.st-pub-menu');
      if (pubDetails) pubDetails.setAttribute('open', '');
    });
    feed.querySelectorAll('details.st-log-drawer[data-log-key]').forEach((el) => {
      el.addEventListener('toggle', () => {
        const key = el.dataset.logKey;
        if (!key) return;
        if (el.open) this.#expandedStepLogs.add(key);
        else this.#expandedStepLogs.delete(key);
      });
    });
    feed.querySelectorAll('[data-view-diff-sha]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const sha = btn.dataset.viewDiffSha;
        if (!sha) return;
        this.#studioRightTab = 'changes';
        this.#mobilePane = 'preview';
        const sh = this.#shadow.getElementById('st-shell');
        if (sh) sh.dataset.mobPane = 'preview';
        this.#lastPreviewSig = '';
        this.#renderStudioRightPane(true);
        await this.#openCommitDiff(sha);
      });
    });
    feed.querySelectorAll('[data-decision-option]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const msnId = btn.dataset.msnId;
        const stepId = btn.dataset.stepId || null;
        const answer = btn.dataset.decisionOption || '';
        if (!msnId || !answer) return;
        btn.disabled = true;
        await fetch(`/api/missions/${encodeURIComponent(msnId)}/control`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            action: 'resolve_decision',
            step_id: stepId,
            decision_answer: answer,
          }),
        }).catch(() => {});
        await this.#refreshSimple();
      });
    });
    feed.querySelector('#st-scout-btn')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = 'Thinking…';
      this.#studioError = '';
      const maxWaves = this.#autopilotContinuous ? baseWaveNum + 2 : baseWaveNum;
      const normPath = String(this.#studioProjectPath || '').replace(/\/+$/, '');
      const isKnownExistingRepo = this.#discoveredRepos.some(
        (r) => String(r.path || '').replace(/\/+$/, '') === normPath
      );
      const slug = normPath.split('/').filter(Boolean).pop() || 'new-project';
      try {
        const res = await fetch('/api/missions/architect', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            vision: '',
            repo_mode: isKnownExistingRepo ? 'existing' : 'new',
            repo_path: this.#studioProjectPath,
            new_repo_name: isKnownExistingRepo ? undefined : slug,
            runner: this.#selectedRunner || 'auto',
            max_waves: maxWaves,
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
        if (data.mission) {
          this.#missions = [data.mission, ...this.#missions.filter((m) => m.id !== data.mission.id)];
        }
        if (this.#autopilotContinuous && data.mission?.id) {
          await fetch(`/api/missions/${encodeURIComponent(data.mission.id)}/launch`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({ max_waves: maxWaves }),
          }).catch(() => {});
        }
        this.#lastPreviewSig = '';
        this.#previewBust = Date.now();
      } catch (err) {
        this.#studioError = err?.message || 'Could not generate plan — please try again.';
      }
      await this.#refreshSimple();
    });

    feed.querySelectorAll('[data-horizon-prompt]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const prompt = btn.dataset.horizonPrompt || '';
        if (!prompt) return;
        btn.disabled = true;
        btn.textContent = 'Thinking…';
        await this.#submitStudioPrompt(prompt);
      });
    });

    feed.querySelectorAll('[data-step-toggle]').forEach((cb) => {
      cb.addEventListener('change', async () => {
        const msnId = cb.dataset.msnId;
        const stepId = cb.dataset.stepToggle;
        if (!msnId || !stepId) return;
        await fetch(`/api/missions/${encodeURIComponent(msnId)}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ step_toggles: [{ id: stepId, enabled: cb.checked }] }),
        }).catch(() => {});
        await this.#refreshSimple();
      });
    });

    feed.querySelectorAll('[data-launch-id]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const msnId = btn.dataset.launchId;
        const wNum = Number(btn.dataset.waveNum) || 1;
        if (!msnId) return;
        const maxWaves = this.#autopilotContinuous ? wNum + 2 : wNum;
        btn.disabled = true;
        btn.textContent = 'Starting…';
        await fetch(`/api/missions/${encodeURIComponent(msnId)}/launch`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ max_waves: maxWaves }),
        }).catch(() => {});
        await this.#refreshSimple();
      });
    });

    feed.querySelectorAll('[data-discard-id]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const msnId = btn.dataset.discardId;
        if (!msnId) return;
        btn.disabled = true;
        await fetch(`/api/missions/${encodeURIComponent(msnId)}`, {
          method: 'DELETE',
          headers: { 'X-CSRF-Token': 'pwa' },
        }).catch(() => {});
        await this.#refreshSimple();
      });
    });

    feed.querySelectorAll('[data-msn-action]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const msnId = btn.dataset.msnId;
        const action = btn.dataset.msnAction;
        const stepId = btn.dataset.stepId || null;
        if (!msnId || !action) return;
        let decision_answer = null;
        if (action === 'resolve_decision') {
          const inp = feed.querySelector(`[data-decision-input="${msnId}"]`);
          decision_answer = (inp?.value || '').trim();
          if (!decision_answer) {
            inp?.focus();
            return;
          }
        }
        btn.disabled = true;
        await fetch(`/api/missions/${encodeURIComponent(msnId)}/control`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ action, step_id: stepId, decision_answer }),
        }).catch(() => {});
        await this.#refreshSimple();
      });
    });
  }

  #renderStudioRightPane(forceRender) {
    const previewBody = this.#shadow.getElementById('st-preview-body');
    const changesBody = this.#shadow.getElementById('st-changes-body');
    const secretsBody = this.#shadow.getElementById('st-secrets-body');
    const feedbackBody = this.#shadow.getElementById('st-feedback-body');
    const tabsSlot = this.#shadow.getElementById('st-right-tabs');
    const vpBtn = this.#shadow.getElementById('st-vp-btn');
    const openExt = this.#shadow.getElementById('st-open-external');
    if (!previewBody || !changesBody) return;

    const info = this.#projectInfo || {};
    const m = this.#activeMissionForPath(this.#studioProjectPath);
    const liveUrl = this.#devPreviewUrl || (info.has_web_preview && info.preview_url ? info.preview_url : '');
    const blueprintUrl = m?.has_blueprint && m?.blueprint_url ? m.blueprint_url : '';
    const isProtoGenerating = Boolean(m?.prototype_generating);

    // Smart tab resolution: show real Preview as soon as a live app exists; otherwise show Prototype!
    let effectiveTab = this.#studioRightTab;
    if (effectiveTab === 'auto') {
      effectiveTab = liveUrl ? 'preview' : (blueprintUrl || isProtoGenerating) ? 'blueprint' : 'preview';
    } else if (effectiveTab === 'blueprint' && !blueprintUrl && !isProtoGenerating) {
      effectiveTab = 'preview';
    }

    const missingSecrets = Number(info?.secrets_summary?.missing || 0);
    const configuredSecrets = Number(info?.secrets_summary?.configured || 0);
    const feedbackCount = Array.isArray(this.#feedbackData?.items)
      ? this.#feedbackData.items.length
      : 0;

    if (tabsSlot) {
      const stagePill =
        effectiveTab === 'blueprint' && isProtoGenerating
          ? `<span class="st-stage-pill">${blueprintUrl ? 'Updating prototype…' : 'Designing prototype…'}</span>`
          : effectiveTab === 'blueprint' && blueprintUrl
          ? `<span class="st-stage-pill">${m?.status === 'draft' ? 'Interactive Prototype · Ready to build' : 'Prototype'}</span>`
          : effectiveTab === 'preview' && liveUrl
          ? `<span class="st-stage-pill live">Live · Verified ✓</span>`
          : '';
      const secBadge =
        missingSecrets > 0
          ? `<span class="st-tab-badge warn">${missingSecrets}</span>`
          : configuredSecrets > 0
            ? `<span class="st-tab-badge">${configuredSecrets}</span>`
            : '';
      const fbBadge =
        feedbackCount > 0 ? `<span class="st-tab-badge">${feedbackCount}</span>` : '';
      tabsSlot.innerHTML = `
        ${
          liveUrl || (!blueprintUrl && !isProtoGenerating)
            ? `<button type="button" class="st-tab-btn ${effectiveTab === 'preview' ? 'active' : ''}" data-right-tab="preview">Preview</button>`
            : ''
        }
        ${
          blueprintUrl || isProtoGenerating
            ? `<button type="button" class="st-tab-btn ${effectiveTab === 'blueprint' ? 'active' : ''}" data-right-tab="blueprint">Prototype</button>`
            : ''
        }
        <button type="button" class="st-tab-btn ${effectiveTab === 'changes' ? 'active' : ''}" data-right-tab="changes">Files</button>
        <button type="button" class="st-tab-btn ${effectiveTab === 'secrets' ? 'active' : ''}" data-right-tab="secrets">Secrets${secBadge}</button>
        <button type="button" class="st-tab-btn ${effectiveTab === 'feedback' ? 'active' : ''}" data-right-tab="feedback">Feedback${fbBadge}</button>
        ${stagePill}
      `;
    }

    const isChanges = effectiveTab === 'changes';
    const isSecrets = effectiveTab === 'secrets';
    const isFeedback = effectiveTab === 'feedback';
    const isInspectorTab = isChanges || isSecrets || isFeedback;
    previewBody.hidden = isInspectorTab;
    changesBody.hidden = !isChanges;
    if (secretsBody) secretsBody.hidden = !isSecrets;
    if (feedbackBody) feedbackBody.hidden = !isFeedback;
    if (vpBtn) vpBtn.hidden = isInspectorTab;

    const activeFrameUrl = effectiveTab === 'blueprint' ? blueprintUrl : liveUrl;
    if (openExt) {
      if (activeFrameUrl && !isInspectorTab) {
        openExt.href = activeFrameUrl;
        openExt.hidden = false;
      } else {
        openExt.hidden = true;
      }
    }

    this.#renderStudioChangesPane(changesBody, info, forceRender);
    if (isSecrets && secretsBody) {
      if (!this.#secretsData && !this.#secretsLoading) {
        this.#loadProjectSecrets();
      }
      this.#renderStudioSecretsPane(secretsBody, forceRender);
    }
    if (isFeedback && feedbackBody) {
      if (!this.#feedbackData && !this.#feedbackLoading) {
        this.#loadProjectFeedback();
      }
      this.#renderStudioFeedbackPane(feedbackBody, info, forceRender);
    }

    const completedSteps = m?.completed_steps || 0;
    const mStatus = m?.status || 'idle';
    const devErr = String(info.dev_server_error || '');
    const sig = `${effectiveTab}|${activeFrameUrl}|${completedSteps}|${Boolean(info.has_dev_script)}|${mStatus}|${isProtoGenerating}|${devErr}|${this.#previewBust}`;
    if (!forceRender && sig === this.#lastPreviewSig) {
      return;
    }
    if (
      activeFrameUrl &&
      this.#lastPreviewSig &&
      !this.#lastPreviewSig.startsWith(`${effectiveTab}|${activeFrameUrl}|${completedSteps}|`)
    ) {
      this.#previewBust = Date.now();
    }
    this.#lastPreviewSig = sig;

    const crashBannerHtml = devErr
      ? `
        <div class="st-crash-banner" role="alert">
          <div class="st-crash-head">
            <span class="st-crash-title">⚠ Preview server reported a runtime error</span>
            <button type="button" class="st-primary-btn" id="st-autofix-crash-btn">Auto-Fix App Crash</button>
          </div>
          <pre class="st-crash-pre">${this.#escape(devErr)}</pre>
        </div>
      `
      : '';
    const wireCrashAutofix = () => {
      previewBody.querySelector('#st-autofix-crash-btn')?.addEventListener('click', async (e) => {
        const btn = e.currentTarget;
        btn.disabled = true;
        btn.textContent = 'Dispatching team…';
        const tailLogs = Array.isArray(info.dev_server_logs)
          ? info.dev_server_logs.slice(-15).join('\n')
          : '';
        const fixPrompt =
          `The live app preview server crashed with this runtime error:\n\n${devErr}` +
          (tailLogs ? `\n\nRecent server logs:\n${tailLogs}` : '') +
          `\n\nDiagnose and fix the root cause, add a regression test covering it, and verify the server boots cleanly.`;
        await this.#submitStudioPrompt(fixPrompt, true);
      });
    };

    if (effectiveTab === 'blueprint' && isProtoGenerating && !blueprintUrl) {
      previewBody.innerHTML = `
        <div class="st-placeholder">
          <h3 class="st-placeholder-title">Designing interactive prototype…</h3>
          <p class="st-placeholder-desc">
            Crafting bespoke layout, typography, custom SVG visuals, realistic seeded data, and interactive states. Your prototype will appear automatically in a few moments — or click Start Building anytime.
          </p>
        </div>
      `;
      return;
    }

    if (effectiveTab === 'blueprint' && blueprintUrl) {
      const sep = blueprintUrl.includes('?') ? '&' : '?';
      const bustedBp = `${blueprintUrl}${sep}b=${this.#previewBust}`;
      previewBody.innerHTML = `
        <div class="st-frame-wrap ${this.#previewViewport === 'mobile' ? 'mobile' : ''}">
          <iframe class="st-preview-iframe" src="${this.#escape(bustedBp)}" title="Interactive Blueprint"></iframe>
        </div>
      `;
      return;
    }

    if (liveUrl) {
      const sep = liveUrl.includes('?') ? '&' : '?';
      const busted = `${liveUrl}${sep}v=${this.#previewBust}`;
      previewBody.innerHTML = `
        <div style="width:100%;height:100%;display:flex;flex-direction:column;min-height:0;">
          ${crashBannerHtml}
          <div class="st-frame-wrap ${this.#previewViewport === 'mobile' ? 'mobile' : ''}" style="flex:1;min-height:0;">
            <iframe class="st-preview-iframe" src="${this.#escape(busted)}" title="Live App Preview"></iframe>
          </div>
        </div>
      `;
      wireCrashAutofix();
      return;
    }

    if (info.has_dev_script) {
      previewBody.innerHTML = `
        <div style="width:100%;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:12px;">
          ${crashBannerHtml}
          <div class="st-placeholder">
            <h3 class="st-placeholder-title">${devErr ? 'Preview server crashed on startup' : 'Live preview ready'}</h3>
            <button type="button" class="st-primary-btn" id="st-start-dev-btn">${devErr ? 'Retry Preview' : 'Start Preview'}</button>
          </div>
        </div>
      `;
      wireCrashAutofix();
      previewBody.querySelector('#st-start-dev-btn')?.addEventListener('click', async (e) => {
        const btn = e.currentTarget;
        btn.disabled = true;
        btn.textContent = 'Starting…';
        try {
          const res = await fetch('/api/missions/preview-dev', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({ path: this.#studioProjectPath }),
          });
          const data = await res.json().catch(() => ({}));
          if (res.ok && data.ok && data.url) {
            this.#devPreviewUrl = data.url;
            this.#lastPreviewSig = '';
            this.#renderStudioRightPane(true);
          } else {
            await this.#refreshSimple();
            btn.textContent = 'Retry Preview';
            btn.disabled = false;
          }
        } catch {
          btn.textContent = 'Start Preview';
          btn.disabled = false;
        }
      });
      return;
    }

    if (m && (m.is_running || m.status === 'running' || m.status === 'draft')) {
      const isDraft = m.status === 'draft';
      previewBody.innerHTML = `
        <div class="st-placeholder">
          <h3 class="st-placeholder-title">${isDraft ? 'Preview' : 'Building preview…'}</h3>
          <p class="st-placeholder-desc">
            ${
              isDraft
                ? 'Your live app will appear here once building starts.'
                : this.#escape(m.live_activity || 'Working on your app…')
            }
          </p>
        </div>
      `;
      return;
    }

    const title = humanizeProjectName(this.#studioProjectPath);
    previewBody.innerHTML = `
      <div class="st-placeholder">
        <h3 class="st-placeholder-title">${this.#escape(title)}</h3>
        <p class="st-placeholder-desc">No visual interface yet.</p>
        <button type="button" class="st-primary-btn" id="st-build-ui-cta">Create Web UI</button>
      </div>
    `;
    previewBody.querySelector('#st-build-ui-cta')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = 'Planning…';
      await this.#submitStudioPrompt(
        `Create a clean, modern interactive web UI (index.html, styles, and JavaScript) for ${title} so it can be used visually right in the browser.`,
        false
      );
    });
  }

  #renderStudioChangesPane(changesBody, info, forceRender) {
    if (!changesBody) return;
    if (this.#shadow.activeElement?.id === 'st-file-filter' && !forceRender) {
      return;
    }
    const files = Array.isArray(info.files) ? info.files : [];
    const commits = Array.isArray(info.recent_commits) ? info.recent_commits : [];
    const serverLogs = Array.isArray(info.dev_server_logs) ? info.dev_server_logs : [];
    const qaReport = info.qa_report || null;
    const designReview = info.design_review || null;
    const headSha = commits[0]?.sha || '';

    const changesSig = JSON.stringify({
      files: files.length,
      headSha,
      commits: commits.length,
      filter: this.#fileFilter,
      file: this.#inspectedFile?.file || '',
      diff: this.#inspectedDiff?.sha || '',
      loading: this.#inspectorLoading,
      err: this.#inspectorError,
      confirm: this.#confirmRollbackSha,
      busy: this.#rollbackBusySha,
      notice: this.#rollbackNotice,
      qa: Boolean(qaReport?.passed),
      design: Boolean(designReview?.passed),
      logs: serverLogs.length,
    });
    if (!forceRender && changesSig === this.#lastChangesSig) {
      return;
    }
    this.#lastChangesSig = changesSig;

    const filterLower = this.#fileFilter.trim().toLowerCase();
    const visibleFiles = filterLower
      ? files.filter((f) => String(f).toLowerCase().includes(filterLower))
      : files;

    const receiptsHtml =
      qaReport || designReview
        ? `
          <div class="st-receipts-row">
            ${
              qaReport
                ? `
                  <div class="st-receipt-card">
                    <span class="st-receipt-title">✓ QA &amp; Security Audit Passed</span>
                    <span class="st-receipt-sub">${
                      Array.isArray(qaReport.findings_fixed) && qaReport.findings_fixed.length
                        ? `${qaReport.findings_fixed.length} finding(s) verified &amp; resolved`
                        : 'Edge cases, input validation &amp; secret scan clean'
                    }</span>
                  </div>
                `
                : ''
            }
            ${
              designReview
                ? `
                  <div class="st-receipt-card">
                    <span class="st-receipt-title">✓ L3 Design Director Review Passed</span>
                    <span class="st-receipt-sub">${
                      Array.isArray(designReview.improvements) && designReview.improvements.length
                        ? `${designReview.improvements.length} UI/UX craft polish pass(es)`
                        : 'All 6 flagship design &amp; accessibility criteria passed'
                    }</span>
                  </div>
                `
                : ''
            }
          </div>
        `
        : '';

    let inspectorHtml = '';
    if (this.#inspectorLoading) {
      inspectorHtml = `
        <div class="st-viewer-card">
          <div class="st-viewer-hdr"><span class="st-viewer-title">Loading inspector…</span></div>
        </div>
      `;
    } else if (this.#inspectorError) {
      inspectorHtml = `<div class="st-error-note">${this.#escape(this.#inspectorError)}</div>`;
    } else if (this.#inspectedFile) {
      const f = this.#inspectedFile;
      const kb = (Number(f.size_bytes || 0) / 1024).toFixed(1);
      inspectorHtml = `
        <div class="st-viewer-card">
          <div class="st-viewer-hdr">
            <div>
              <span class="st-viewer-title">${this.#escape(f.file)}</span>
              <span class="st-viewer-meta"> · ${this.#escape(f.language || 'text')} · ${kb} KB${f.truncated ? ' (truncated at 128 KB)' : ''}</span>
            </div>
            <div class="st-commit-actions">
              ${!f.binary && f.content != null ? `<button type="button" class="st-step-action-btn" id="st-copy-file-btn">Copy</button>` : ''}
              <button type="button" class="st-step-action-btn" id="st-close-inspector-btn">Close</button>
            </div>
          </div>
          ${
            f.binary
              ? `<p class="st-ai-sub" style="padding:12px;">Binary asset (${kb} KB) — preview not available as text.</p>`
              : `<pre class="st-code-pre">${this.#escape(f.content || '')}</pre>`
          }
        </div>
      `;
    } else if (this.#inspectedDiff) {
      const d = this.#inspectedDiff;
      const diffLines = String(d.diff || '')
        .split('\n')
        .map((line) => {
          let cls = '';
          if (line.startsWith('+++') || line.startsWith('---') || line.startsWith('diff --git')) {
            cls = 'hunk';
          } else if (line.startsWith('@@')) {
            cls = 'hunk';
          } else if (line.startsWith('+')) {
            cls = 'add';
          } else if (line.startsWith('-')) {
            cls = 'del';
          }
          return `<div class="st-diff-line ${cls}">${this.#escape(line)}</div>`;
        })
        .join('');
      inspectorHtml = `
        <div class="st-viewer-card">
          <div class="st-viewer-hdr">
            <div>
              <span class="st-viewer-title">${this.#escape(d.sha)} · ${this.#escape(d.subject || 'Commit diff')}</span>
              <span class="st-viewer-meta">${d.rel_time ? ` · ${this.#escape(d.rel_time)}` : ''}${d.truncated ? ' · truncated' : ''}</span>
            </div>
            <button type="button" class="st-step-action-btn" id="st-close-inspector-btn">Close</button>
          </div>
          ${d.stat ? `<pre class="st-log-lines">${this.#escape(d.stat)}</pre>` : ''}
          <div class="st-diff-body">${diffLines || '<div class="st-diff-line">No patch lines.</div>'}</div>
        </div>
      `;
    }

    changesBody.innerHTML = `
      <div class="st-inspector-grid">
        ${this.#rollbackNotice ? `<div class="st-rollback-notice">${this.#escape(this.#rollbackNotice)}</div>` : ''}
        ${receiptsHtml}
        ${inspectorHtml}

        <div>
          <div class="st-file-toolbar">
            <div class="lb-sec-label" style="margin:0;">Project Files (${files.length})</div>
            ${
              files.length > 6
                ? `<input type="search" id="st-file-filter" class="st-file-filter" placeholder="Filter files…" value="${this.#escape(this.#fileFilter)}" aria-label="Filter project files" />`
                : ''
            }
          </div>
          ${
            visibleFiles.length
              ? `<div class="st-file-chips">${visibleFiles
                  .map((f) => {
                    const active = this.#inspectedFile?.file === f;
                    return `<button type="button" class="st-file-chip-btn ${active ? 'active' : ''}" data-open-file="${this.#escape(f)}">${this.#escape(f)}</button>`;
                  })
                  .join('')}</div>`
              : `<p class="st-ai-sub">${files.length ? 'No files match filter.' : 'No files yet.'}</p>`
          }
        </div>

        ${
          commits.length
            ? `
              <div>
                <div class="lb-sec-label">Checkpoints &amp; History (Click to inspect diff · Restore safely anytime)</div>
                <div class="st-commit-list">
                  ${commits
                    .map((c, idx) => {
                      const sha = typeof c === 'string' ? '' : String(c.sha || '');
                      const subj = typeof c === 'string' ? c : c.subject || 'Update';
                      const rel = typeof c === 'string' ? '' : c.rel_time || '';
                      const isCurrent = idx === 0;
                      const isConfirm = sha && this.#confirmRollbackSha === sha;
                      const isBusy = sha && this.#rollbackBusySha === sha;
                      return `
                        <div class="st-commit-row">
                          <button type="button" class="st-commit-main" ${sha ? `data-inspect-sha="${this.#escape(sha)}"` : ''}>
                            ${sha ? `<span class="st-commit-sha">${this.#escape(sha)}</span>` : ''}
                            <span class="st-commit-subj">${this.#escape(subj)}</span>
                            ${rel ? `<span class="st-commit-time">${this.#escape(rel)}</span>` : ''}
                          </button>
                          <div class="st-commit-actions">
                            ${
                              isCurrent
                                ? `<span class="st-step-badge">Current</span>`
                                : sha && isConfirm
                                  ? `
                                    <button type="button" class="st-restore-btn confirm" data-confirm-rollback="${this.#escape(sha)}" ${isBusy ? 'disabled' : ''}>
                                      ${isBusy ? 'Restoring…' : 'Confirm Restore?'}
                                    </button>
                                    <button type="button" class="st-restore-btn" data-cancel-rollback="1">Cancel</button>
                                  `
                                  : sha
                                    ? `<button type="button" class="st-restore-btn" data-arm-rollback="${this.#escape(sha)}" title="Non-destructive restore with automatic backup ref">Restore</button>`
                                    : ''
                            }
                          </div>
                        </div>
                      `;
                    })
                    .join('')}
                </div>
              </div>
            `
            : ''
        }

        ${
          serverLogs.length
            ? `
              <details class="st-log-drawer">
                <summary>Live Preview Server Logs (${serverLogs.length} lines)</summary>
                <pre class="st-log-lines">${this.#escape(serverLogs.join('\n'))}</pre>
              </details>
            `
            : ''
        }
      </div>
    `;

    changesBody.querySelector('#st-file-filter')?.addEventListener('input', (e) => {
      this.#fileFilter = e.target.value || '';
      this.#renderStudioChangesPane(changesBody, info, true);
      const inp = changesBody.querySelector('#st-file-filter');
      if (inp) {
        inp.focus();
        inp.setSelectionRange(inp.value.length, inp.value.length);
      }
    });

    changesBody.querySelector('#st-close-inspector-btn')?.addEventListener('click', () => {
      this.#inspectedFile = null;
      this.#inspectedDiff = null;
      this.#inspectorError = '';
      this.#renderStudioChangesPane(changesBody, info, true);
    });

    changesBody.querySelector('#st-copy-file-btn')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      try {
        await navigator.clipboard?.writeText(this.#inspectedFile?.content || '');
        btn.textContent = 'Copied ✓';
        setTimeout(() => {
          btn.textContent = 'Copy';
        }, 1600);
      } catch {}
    });

    changesBody.querySelectorAll('[data-open-file]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const file = btn.dataset.openFile;
        if (file) this.#openProjectFile(file);
      });
    });

    changesBody.querySelectorAll('[data-inspect-sha]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const sha = btn.dataset.inspectSha;
        if (sha) this.#openCommitDiff(sha);
      });
    });

    changesBody.querySelectorAll('[data-arm-rollback]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#confirmRollbackSha = btn.dataset.armRollback || '';
        this.#renderStudioChangesPane(changesBody, info, true);
      });
    });

    changesBody.querySelectorAll('[data-cancel-rollback]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#confirmRollbackSha = '';
        this.#renderStudioChangesPane(changesBody, info, true);
      });
    });

    changesBody.querySelectorAll('[data-confirm-rollback]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const sha = btn.dataset.confirmRollback;
        if (sha) this.#restoreCheckpoint(sha);
      });
    });
  }

  async #openProjectFile(relFile) {
    if (!this.#studioProjectPath || !relFile) return;
    this.#inspectorLoading = true;
    this.#inspectorError = '';
    this.#inspectedDiff = null;
    this.#renderStudioChangesPane(this.#shadow.getElementById('st-changes-body'), this.#projectInfo || {}, true);
    try {
      const url = `/api/missions/file?path=${encodeURIComponent(this.#studioProjectPath)}&file=${encodeURIComponent(relFile)}`;
      const res = await fetch(url);
      const data = await res.json().catch(() => ({}));
      if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      this.#inspectedFile = data;
    } catch (err) {
      this.#inspectedFile = null;
      this.#inspectorError = err?.message || 'Could not load file';
    } finally {
      this.#inspectorLoading = false;
      this.#renderStudioChangesPane(this.#shadow.getElementById('st-changes-body'), this.#projectInfo || {}, true);
    }
  }

  async #openCommitDiff(sha) {
    if (!this.#studioProjectPath || !sha) return;
    this.#inspectorLoading = true;
    this.#inspectorError = '';
    this.#inspectedFile = null;
    this.#renderStudioChangesPane(this.#shadow.getElementById('st-changes-body'), this.#projectInfo || {}, true);
    try {
      const url = `/api/missions/diff?path=${encodeURIComponent(this.#studioProjectPath)}&sha=${encodeURIComponent(sha)}`;
      const res = await fetch(url);
      const data = await res.json().catch(() => ({}));
      if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      this.#inspectedDiff = data;
    } catch (err) {
      this.#inspectedDiff = null;
      this.#inspectorError = err?.message || 'Could not load commit diff';
    } finally {
      this.#inspectorLoading = false;
      this.#renderStudioChangesPane(this.#shadow.getElementById('st-changes-body'), this.#projectInfo || {}, true);
    }
  }

  async #restoreCheckpoint(sha) {
    if (!this.#studioProjectPath || !sha) return;
    this.#rollbackBusySha = sha;
    this.#inspectorError = '';
    this.#rollbackNotice = '';
    this.#renderStudioChangesPane(this.#shadow.getElementById('st-changes-body'), this.#projectInfo || {}, true);
    try {
      const res = await fetch('/api/missions/rollback', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
        body: JSON.stringify({ path: this.#studioProjectPath, sha }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      this.#confirmRollbackSha = '';
      this.#inspectedFile = null;
      this.#inspectedDiff = null;
      this.#devPreviewUrl = '';
      this.#previewBust = Date.now();
      this.#lastPreviewSig = '';
      this.#rollbackNotice = data.message || `Restored checkpoint ${sha}.`;
      await this.#refreshSimple();
    } catch (err) {
      this.#inspectorError = err?.message || 'Checkpoint restore failed';
    } finally {
      this.#rollbackBusySha = '';
      this.#renderStudioChangesPane(this.#shadow.getElementById('st-changes-body'), this.#projectInfo || {}, true);
    }
  }

  async #runBrowserQa() {
    if (!this.#studioProjectPath || this.#qaRunBusy) return;
    this.#qaRunBusy = true;
    this.#qaRunNotice = 'Booting headless browser for Desktop & Mobile QA…';
    this.#lastFeedHtml = '';
    this.#renderStudioLeftFeed();
    try {
      const res = await fetch('/api/missions/qa-run', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
        body: JSON.stringify({ path: this.#studioProjectPath }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      const qa = data.browser_qa || {};
      const controls = qa.dom?.interactive_controls ?? 0;
      const mode = qa.mode === 'headless_chromium' ? 'Headless Chromium' : 'HTTP Smoke';
      this.#qaRunNotice = qa.passed
        ? `✓ ${mode} QA passed · ${controls} interactive controls verified`
        : `⚠ ${mode} QA spotted an issue (HTTP ${qa.http_status || 'err'})`;
      await this.#refreshSimple();
    } catch (err) {
      this.#qaRunNotice = err?.message || 'Browser QA check could not run';
    } finally {
      this.#qaRunBusy = false;
      this.#lastFeedHtml = '';
      this.#renderStudioLeftFeed();
    }
  }

  async #loadProjectSecrets() {
    if (!this.#studioProjectPath) return;
    this.#secretsLoading = true;
    this.#secretsError = '';
    const el = this.#shadow.getElementById('st-secrets-body');
    if (el) this.#renderStudioSecretsPane(el, true);
    try {
      const res = await fetch(`/api/missions/secrets?path=${encodeURIComponent(this.#studioProjectPath)}`);
      const data = await res.json().catch(() => ({}));
      if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      this.#secretsData = data;
    } catch (err) {
      this.#secretsError = err?.message || 'Could not load project secrets';
    } finally {
      this.#secretsLoading = false;
      const el2 = this.#shadow.getElementById('st-secrets-body');
      if (el2) this.#renderStudioSecretsPane(el2, true);
    }
  }

  #renderStudioSecretsPane(container, forceRender) {
    if (!container) return;
    const active = this.#shadow.activeElement;
    if (active && container.contains(active) && (active.tagName === 'INPUT') && !forceRender) {
      return;
    }
    const data = this.#secretsData;
    const items = Array.isArray(data?.secrets) ? data.secrets : [];
    const hasVercel = Boolean(data?.has_vercel_project);
    const sig = JSON.stringify({
      loading: this.#secretsLoading,
      notice: this.#secretsNotice,
      err: this.#secretsError,
      draft: this.#secretKeyDraft,
      count: items.length,
      cfg: data?.configured_count || 0,
      miss: data?.missing_required_count || 0,
    });
    if (!forceRender && sig === this.#lastSecretsSig) return;
    this.#lastSecretsSig = sig;

    container.innerHTML = `
      <div class="st-inspector-grid">
        <div>
          <div class="lb-sec-label">Studio Secrets (.env · gitignored · 0600 permissions)</div>
          <p class="st-ai-sub" style="margin:0 0 10px;">
            Store API keys locally without ever committing them to Git. New keys are automatically documented as empty placeholders in <code>.env.example</code>.
          </p>
          ${this.#secretsNotice ? `<div class="st-rollback-notice" style="margin-bottom:10px;">${this.#escape(this.#secretsNotice)}</div>` : ''}
          ${this.#secretsError ? `<div class="st-error-note" style="margin-bottom:10px;">${this.#escape(this.#secretsError)}</div>` : ''}
          <form class="st-secret-form" id="st-secret-form">
            <div class="st-secret-inputs">
              <input type="text" class="st-secret-input" id="st-secret-key"
                     placeholder="KEY_NAME (e.g. STRIPE_SECRET_KEY)"
                     value="${this.#escape(this.#secretKeyDraft)}"
                     autocomplete="off" required />
              <input type="password" class="st-secret-input" id="st-secret-val"
                     placeholder="Paste secret value…"
                     autocomplete="new-password" required />
            </div>
            <div class="st-secret-foot">
              ${
                hasVercel
                  ? `<label class="st-secret-check">
                      <input type="checkbox" id="st-secret-vercel" />
                      <span>Also sync to Vercel preview &amp; prod</span>
                    </label>`
                  : `<span class="st-viewer-meta">Stored locally in .env (excluded from Git)</span>`
              }
              <button type="submit" class="st-primary-btn" id="st-secret-save-btn">Save Secret</button>
            </div>
          </form>
        </div>

        <div>
          <div class="lb-sec-label">Configured &amp; Required Keys (${items.length})</div>
          ${
            this.#secretsLoading
              ? `<p class="st-ai-sub">Loading secrets…</p>`
              : items.length
                ? `<div class="st-commit-list">${items
                    .map(
                      (s) => `
                        <div class="st-secret-row">
                          <div>
                            <span class="st-secret-key">${this.#escape(s.key)}</span>
                            ${
                              s.configured
                                ? `<span class="st-step-badge">Configured</span> <span class="st-secret-mask">${this.#escape(s.masked_preview || '••••••')}</span>`
                                : `<span class="st-step-badge heal">Missing (.env.example)</span>`
                            }
                          </div>
                          <div class="st-commit-actions">
                            <button type="button" class="st-step-action-btn" data-prefill-secret="${this.#escape(s.key)}">
                              ${s.configured ? 'Update' : 'Set'}
                            </button>
                            ${
                              s.configured
                                ? `<button type="button" class="st-restore-btn" data-delete-secret="${this.#escape(s.key)}">Remove</button>`
                                : ''
                            }
                          </div>
                        </div>
                      `
                    )
                    .join('')}</div>`
                : `<p class="st-ai-sub">No secrets configured yet. Add any API key above when your app needs external services.</p>`
          }
        </div>
      </div>
    `;

    container.querySelector('#st-secret-form')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const keyInp = container.querySelector('#st-secret-key');
      const valInp = container.querySelector('#st-secret-val');
      const vcInp = container.querySelector('#st-secret-vercel');
      const saveBtn = container.querySelector('#st-secret-save-btn');
      const key = (keyInp?.value || '').trim().toUpperCase().replace(/[^A-Z0-9_]/g, '_');
      const value = (valInp?.value || '').trim();
      if (!key || !value) return;
      if (saveBtn) {
        saveBtn.disabled = true;
        saveBtn.textContent = 'Saving…';
      }
      this.#secretsError = '';
      this.#secretsNotice = '';
      try {
        const res = await fetch('/api/missions/secrets', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            path: this.#studioProjectPath,
            key,
            value,
            delete: false,
            sync_vercel: Boolean(vcInp?.checked),
          }),
        });
        const resData = await res.json().catch(() => ({}));
        if (!res.ok || !resData.ok) throw new Error(resData.error || `HTTP ${res.status}`);
        this.#secretsData = resData;
        this.#secretKeyDraft = '';
        const vcMsg = resData.vercel_sync?.message ? ` · ${resData.vercel_sync.message}` : '';
        this.#secretsNotice = `✓ Saved ${key} securely to .env${vcMsg}`;
        await this.#refreshSimple();
      } catch (err) {
        this.#secretsError = err?.message || 'Failed to save secret';
      } finally {
        this.#renderStudioSecretsPane(container, true);
      }
    });

    container.querySelectorAll('[data-prefill-secret]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#secretKeyDraft = btn.dataset.prefillSecret || '';
        this.#renderStudioSecretsPane(container, true);
        container.querySelector('#st-secret-val')?.focus();
      });
    });

    container.querySelectorAll('[data-delete-secret]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const key = btn.dataset.deleteSecret;
        if (!key) return;
        btn.disabled = true;
        this.#secretsError = '';
        this.#secretsNotice = '';
        try {
          const res = await fetch('/api/missions/secrets', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({ path: this.#studioProjectPath, key, delete: true }),
          });
          const resData = await res.json().catch(() => ({}));
          if (!res.ok || !resData.ok) throw new Error(resData.error || `HTTP ${res.status}`);
          this.#secretsData = resData;
          this.#secretsNotice = `Removed ${key} from .env`;
          await this.#refreshSimple();
        } catch (err) {
          this.#secretsError = err?.message || 'Failed to remove secret';
        } finally {
          this.#renderStudioSecretsPane(container, true);
        }
      });
    });
  }

  async #loadProjectFeedback() {
    if (!this.#studioProjectPath) return;
    this.#feedbackLoading = true;
    const el = this.#shadow.getElementById('st-feedback-body');
    if (el) this.#renderStudioFeedbackPane(el, this.#projectInfo || {}, true);
    try {
      const res = await fetch(`/api/missions/feedback?path=${encodeURIComponent(this.#studioProjectPath)}`);
      const data = await res.json().catch(() => ({}));
      if (res.ok && data.ok) {
        this.#feedbackData = data;
      }
    } catch {}
    this.#feedbackLoading = false;
    const el2 = this.#shadow.getElementById('st-feedback-body');
    if (el2) this.#renderStudioFeedbackPane(el2, this.#projectInfo || {}, true);
  }

  #renderStudioFeedbackPane(container, info, forceRender) {
    if (!container) return;
    const data = this.#feedbackData;
    const items = Array.isArray(data?.items) ? data.items : [];
    const configured = Boolean(data?.configured ?? info?.holler?.configured);
    const widgetWired = Boolean(data?.widget_wired ?? info?.holler?.widget_wired);
    const sig = JSON.stringify({
      loading: this.#feedbackLoading,
      configured,
      widgetWired,
      count: items.length,
      err: data?.error || '',
    });
    if (!forceRender && sig === this.#lastFeedbackSig) return;
    this.#lastFeedbackSig = sig;

    const wireWidgetCta = !widgetWired
      ? `
        <div class="st-fb-card">
          <div class="st-fb-head">
            <span class="st-fb-title">Drop-in Post-Launch Feedback &amp; Crash Widget (Holler)</span>
            <button type="button" class="st-primary-btn" id="st-wire-holler-btn">Wire Feedback Widget</button>
          </div>
          <p class="st-fb-body">
            Adds a lightweight feedback tab and automatic uncaught-error reporter to your app (compatible with the Holler feedback_events POST contract) so live user bug reports flow straight back here.
          </p>
        </div>
      `
      : `<div class="st-rollback-notice">✓ Feedback widget detected in this project.</div>`;

    let inboxHtml = '';
    if (this.#feedbackLoading) {
      inboxHtml = `<p class="st-ai-sub">Checking live feedback inbox…</p>`;
    } else if (!configured) {
      inboxHtml = `
        <div class="st-fb-card">
          <div class="st-fb-head">
            <span class="st-fb-title">Connect Live Feedback Inbox</span>
            <button type="button" class="st-step-action-btn" id="st-setup-holler-keys-btn">Configure Holler Keys →</button>
          </div>
          <p class="st-fb-body">
            ${this.#escape(
              data?.setup_hint ||
                'Add HOLLER_SUPABASE_URL and HOLLER_SERVICE_KEY in the Secrets tab to stream live user bug reports & ideas directly into Studio.'
            )}
          </p>
        </div>
      `;
    } else if (data?.error) {
      inboxHtml = `<div class="st-error-note">${this.#escape(data.error)}</div>`;
    } else if (!items.length) {
      inboxHtml = `
        <div class="st-fb-card">
          <div class="st-fb-head">
            <span class="st-fb-title">Inbox clear — 0 open user reports</span>
            <button type="button" class="st-step-action-btn" id="st-refresh-fb-btn">↻ Refresh</button>
          </div>
          <p class="st-fb-body">Live bug reports, uncaught crashes, and user feature suggestions for this project will appear here automatically.</p>
        </div>
      `;
    } else {
      inboxHtml = `
        <div class="st-file-toolbar">
          <div class="lb-sec-label" style="margin:0;">Live User Reports (${items.length})</div>
          <button type="button" class="st-step-action-btn" id="st-refresh-fb-btn">↻ Refresh</button>
        </div>
        <div class="st-commit-list">
          ${items
            .map((item, idx) => {
              const kind = String(item.kind || 'feedback');
              const title = String(item.title || 'User report');
              const body = String(item.body || '');
              const dupes = Number(item.hash_count || 1);
              const badgeCls = kind === 'bug' || kind === 'error' ? 'heal' : 'qa';
              return `
                <div class="st-fb-card">
                  <div class="st-fb-head">
                    <div>
                      <span class="st-step-badge ${badgeCls}">${this.#escape(kind.toUpperCase())}${dupes > 1 ? ` ×${dupes}` : ''}</span>
                      <span class="st-fb-title" style="margin-left:6px;">${this.#escape(title)}</span>
                    </div>
                    <button type="button" class="st-primary-btn" data-fix-feedback-idx="${idx}">Fix with Dev Team</button>
                  </div>
                  ${body ? `<p class="st-fb-body">${this.#escape(body.slice(0, 420))}</p>` : ''}
                </div>
              `;
            })
            .join('')}
        </div>
      `;
    }

    container.innerHTML = `
      <div class="st-inspector-grid">
        ${wireWidgetCta}
        ${inboxHtml}
      </div>
    `;

    container.querySelector('#st-wire-holler-btn')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = 'Dispatching team…';
      const slug = String(this.#studioProjectPath || '').replace(/\/+$/, '').split('/').pop() || 'app';
      await this.#submitStudioPrompt(
        `Wire a lightweight Holler-compatible feedback tab and automatic uncaught-error reporter into ${slug} (reading optional HOLLER_SUPABASE_URL / HOLLER_ANON_KEY from env, queuing offline submissions cleanly in localStorage, and posting to the feedback_events contract) plus a unit test verifying error capture and form submission.`,
        true
      );
    });

    container.querySelector('#st-setup-holler-keys-btn')?.addEventListener('click', () => {
      this.#secretKeyDraft = 'HOLLER_SUPABASE_URL';
      this.#studioRightTab = 'secrets';
      this.#lastSecretsSig = '';
      this.#renderStudioRightPane(true);
    });

    container.querySelector('#st-refresh-fb-btn')?.addEventListener('click', () => {
      this.#loadProjectFeedback();
    });

    container.querySelectorAll('[data-fix-feedback-idx]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const item = items[Number(btn.dataset.fixFeedbackIdx)];
        if (!item) return;
        btn.disabled = true;
        btn.textContent = 'Dispatching…';
        const prompt =
          `Fix this live user ${item.kind || 'feedback'} report:\n` +
          `Title: ${item.title || '(no title)'}\n` +
          (item.body ? `Details:\n${item.body}\n` : '') +
          `\nReproduce the root cause, implement a clean fix, add an automated regression test, and verify all tests pass.`;
        await this.#submitStudioPrompt(prompt, true);
      });
    });
  }

  #renderShell() {
    this.#shadow.innerHTML = `
      <style>${CSS}</style>
      <div class="cockpit-shell" role="region" aria-label="Operator Cockpit">
        <!-- Command Header -->
        <header class="cmd-header">
          <div class="cmd-title-group">
            <span class="cmd-eyebrow">Sovereign Fleet Command</span>
            <div class="cmd-heading-row">
              <h1 class="cmd-heading">Operator Cockpit</h1>
              <span class="cmd-repo-pill" id="cmd-repo-pill">repo: detecting…</span>
            </div>
          </div>
          <div class="cmd-controls">
            <button type="button" class="btn" id="cmd-simple-mode-btn" title="Return to simple coding workspace">← Builder Mode</button>
            <span class="autopilot-pill" id="cmd-autopilot-pill">
              <span class="status-dot"></span>
              <span id="cmd-autopilot-label">Autopilot: Parked</span>
            </span>
            <button type="button" class="btn btn-primary" id="cmd-fleet-cta" data-action-view="wake-fleet">Wake fleet</button>
            <button type="button" class="btn btn-bronze" id="cmd-reserve-toggle" aria-expanded="false">+ Reserve Gap</button>
            <button type="button" class="btn" id="cmd-refresh-btn" title="Refresh live telemetry">Refresh</button>
          </div>
        </header>

        <!-- Inline Gap Reservation Drawer (POST /api/gap) -->
        <section class="reserve-drawer" id="reserve-drawer" hidden aria-label="Reserve new gap">
          <div class="reserve-head">
            <span class="reserve-title">Reserve Verified Gap in state.db</span>
            <button type="button" class="btn btn-xs" id="reserve-close-btn">Close</button>
          </div>
          <form class="reserve-grid" id="reserve-form">
            <select class="field-select field-mono" id="res-domain" aria-label="Gap domain">
              <option value="PRODUCT">PRODUCT</option>
              <option value="INFRA">INFRA</option>
              <option value="RESILIENT">RESILIENT</option>
              <option value="CREDIBLE">CREDIBLE</option>
              <option value="EFFECTIVE">EFFECTIVE</option>
            </select>
            <select class="field-select field-mono" id="res-priority" aria-label="Priority">
              <option value="P2">P2</option>
              <option value="P1">P1</option>
              <option value="P0">P0</option>
              <option value="P3">P3</option>
            </select>
            <select class="field-select field-mono" id="res-effort" aria-label="Effort">
              <option value="s">effort: s</option>
              <option value="xs">effort: xs</option>
              <option value="m" selected>effort: m</option>
              <option value="l">effort: l</option>
            </select>
            <input type="text" class="field-input field-mono" id="res-outcome" value="MISSION-010" placeholder="Outcome ID" aria-label="Outcome ID">
            <input type="text" class="field-input" id="res-title" placeholder="Concise engineering title (1–200 chars)…" required maxlength="200" aria-label="Gap title">
            <button type="submit" class="btn btn-primary" id="res-submit-btn">Create Gap</button>
          </form>
          <div class="reserve-feedback" id="reserve-feedback">Collision-safe reservation via GapStore::reserve_verified (P0/P1 linked to MISSION-010).</div>
        </section>

        <!-- 4-Card Executive Metric Strip -->
        <section class="kpi-strip" aria-label="Executive metrics">
          <article class="kpi-card">
            <div class="kpi-top">
              <span class="kpi-label">Gap Ledger · state.db</span>
              <span class="kpi-chip ok" id="kpi-drift-chip">0 drift</span>
            </div>
            <div class="kpi-value-row">
              <span class="kpi-value" id="kpi-open-gaps">—</span>
              <span class="kpi-unit" id="kpi-claimable-unit">open</span>
            </div>
            <div class="kpi-sub">
              <span id="kpi-gap-sub">Loading registry…</span>
              <button type="button" class="kpi-link" data-nav="agent">Full queue →</button>
            </div>
          </article>

          <article class="kpi-card">
            <div class="kpi-top">
              <span class="kpi-label">24h Ships &amp; Leases</span>
              <span class="kpi-chip" id="kpi-lease-chip">0 leases</span>
            </div>
            <div class="kpi-value-row">
              <span class="kpi-value" id="kpi-ships-today">0</span>
              <span class="kpi-unit">merged (24h)</span>
            </div>
            <div class="kpi-sub">
              <span id="kpi-ci-sub">CI telemetry idle</span>
              <button type="button" class="kpi-link" data-nav="prs">Pull requests →</button>
            </div>
          </article>

          <article class="kpi-card">
            <div class="kpi-top">
              <span class="kpi-label">Cascade &amp; Spend</span>
              <span class="kpi-chip ok" id="kpi-posture-chip">network</span>
            </div>
            <div class="kpi-value-row">
              <span class="kpi-value" id="kpi-cost-today">$0.00</span>
              <span class="kpi-unit" id="kpi-slots-unit">session</span>
            </div>
            <div class="kpi-sub">
              <span id="kpi-model-sub">Probing provider cascade…</span>
              <button type="button" class="kpi-link" data-nav="models">Cascade →</button>
            </div>
          </article>

          <article class="kpi-card" id="kpi-oracle-card">
            <div class="kpi-top">
              <span class="kpi-label">Oracle cost</span>
              <span class="kpi-chip" id="kpi-oracle-chip">—</span>
            </div>
            <div class="kpi-value-row">
              <span class="kpi-value" id="kpi-oracle-7d">—</span>
              <span class="kpi-unit">7d</span>
            </div>
            <div class="kpi-sub"><span id="kpi-oracle-sub">no reading</span></div>
          </article>

          <article class="kpi-card">
            <div class="kpi-top">
              <span class="kpi-label">4-Pillar Posture</span>
              <span class="kpi-chip ok" id="kpi-gh-chip">GH —</span>
            </div>
            <div class="pillar-mini-grid" id="kpi-pillars-grid">
              <div class="pillar-cell"><span class="pillar-code">EFF</span><span class="pillar-grade">—</span></div>
              <div class="pillar-cell"><span class="pillar-code">CRED</span><span class="pillar-grade">—</span></div>
              <div class="pillar-cell"><span class="pillar-code">RES</span><span class="pillar-grade">—</span></div>
              <div class="pillar-cell"><span class="pillar-code">ZERO</span><span class="pillar-grade">—</span></div>
            </div>
            <div class="kpi-sub">
              <span id="kpi-pillar-sub">SLO check</span>
              <button type="button" class="kpi-link" data-nav="health">Vitals →</button>
            </div>
          </article>
        </section>

        <!-- 3-Column Sovereign Workbench -->
        <div class="workbench">
          <!-- Column 1: Situation Read + Signal -->
          <section class="panel" aria-label="Operational synthesis">
            <div class="panel-head">
              <div>
                <div class="panel-eyebrow">Synthesis</div>
                <div class="panel-title">Situation Read &amp; Signal</div>
              </div>
            </div>
            <div class="panel-body">
              <section class="intel-read" id="intel-read" aria-label="The read">
                <div class="intel-read-label">Current Read</div>
                <div class="intel-read-text" id="intel-read-text">Synthesizing live repository and ambient state…</div>
                <div class="intel-read-meta" id="intel-read-meta"></div>
              </section>

              <section class="intel-signal" id="intel-cards" aria-label="Signal">
                <div class="empty-box">Extracting operational signal…</div>
              </section>

              <section class="intel-noise" aria-label="Event evidence">
                <button type="button" class="intel-noise-toggle" id="intel-noise-toggle" aria-expanded="false">
                  ▶ <span id="intel-noise-count">0</span> ambient events in synthesis window
                </button>
                <div class="intel-noise-body" id="intel-noise-body"></div>
              </section>
            </div>
          </section>

          <!-- Column 2: Interactive Gap Queue / Cascade / Leases Workbench -->
          <section class="panel" aria-label="Dispatch workbench">
            <div class="panel-head">
              <div>
                <div class="panel-eyebrow">Execution Ledger</div>
                <div class="panel-title">Queue, Cascade &amp; Leases</div>
              </div>
              <div class="seg-tabs" role="tablist" aria-label="Workbench view">
                <button type="button" class="seg-tab" role="tab" data-wb-tab="queue" aria-selected="true" id="wb-tab-queue">Queue</button>
                <button type="button" class="seg-tab" role="tab" data-wb-tab="cascade" aria-selected="false" id="wb-tab-cascade">Cascade</button>
                <button type="button" class="seg-tab" role="tab" data-wb-tab="leases" aria-selected="false" id="wb-tab-leases">Leases</button>
              </div>
            </div>
            <div class="panel-body">
              <!-- Queue Pane -->
              <div id="wb-pane-queue">
                <div class="queue-toolbar">
                  <input type="search" class="queue-search" id="wb-queue-search" placeholder="Filter by gap ID, domain, or title…" aria-label="Filter gap queue">
                  <div class="filter-pills" id="wb-filter-pills">
                    <button type="button" class="filter-pill active" data-qfilter="all">All</button>
                    <button type="button" class="filter-pill" data-qfilter="claimable">Claimable</button>
                    <button type="button" class="filter-pill" data-qfilter="high">P0 / P1</button>
                    <button type="button" class="filter-pill" data-qfilter="leased">Leased</button>
                  </div>
                </div>
                <div class="queue-rows" id="wb-queue-rows" style="margin-top:10px;">
                  <div class="empty-box">Loading gap queue…</div>
                </div>
              </div>

              <!-- Cascade Pane -->
              <div id="wb-pane-cascade" hidden>
                <div id="wb-cascade-content">
                  <div class="empty-box">Loading provider cascade slots…</div>
                </div>
              </div>

              <!-- Leases Pane -->
              <div id="wb-pane-leases" hidden>
                <div id="wb-leases-content">
                  <div class="empty-box">Loading active file leases…</div>
                </div>
              </div>
            </div>
          </section>

          <!-- Column 3: Advisor Console + Live Fleet/Daemon/Triage/Ambient -->
          <div class="col-right">
            <section class="panel" aria-label="Operations Advisor">
              <div class="panel-head">
                <div>
                  <div class="panel-eyebrow">Direct Command</div>
                  <div class="panel-title">Advisor &amp; Quick Task</div>
                </div>
                <button type="button" class="btn btn-xs" data-nav="chat">Full Chat →</button>
              </div>
              <div class="panel-body">
                <form class="advisor-form" id="advisor-form">
                  <textarea class="advisor-textarea" id="advisor-input" placeholder="Ask Operations Advisor about repo state, or prefix with /task to queue work…"></textarea>
                  <div class="advisor-bar">
                    <span class="advisor-hint">Uses shared ProviderCascade</span>
                    <button type="submit" class="btn btn-primary btn-xs" id="advisor-submit">Send</button>
                  </div>
                </form>
                <div class="advisor-reply" id="advisor-reply" hidden></div>
              </div>
            </section>

            <section class="panel" aria-label="Fleet and daemon telemetry">
              <div class="panel-head">
                <div>
                  <div class="panel-eyebrow">Live Runtime</div>
                  <div class="panel-title">Fleet &amp; Daemons</div>
                </div>
                <div class="seg-tabs" role="tablist" aria-label="Telemetry view">
                  <button type="button" class="seg-tab" role="tab" data-telem-tab="fleet" aria-selected="true">Fleet</button>
                  <button type="button" class="seg-tab" role="tab" data-telem-tab="daemons" aria-selected="false">Daemons</button>
                  <button type="button" class="seg-tab" role="tab" data-telem-tab="triage" aria-selected="false">Triage</button>
                  <button type="button" class="seg-tab" role="tab" data-telem-tab="ambient" aria-selected="false">Ambient</button>
                </div>
              </div>
              <div class="panel-body">
                <div class="right-actions" id="right-actions" hidden></div>

                <div class="telem-pane" id="telem-pane-fleet">
                  <div id="slot-fleet"></div>
                </div>

                <div class="telem-pane" id="telem-pane-daemons" hidden>
                  <div id="slot-daemon-set"></div>
                </div>

                <div class="telem-pane" id="telem-pane-triage" hidden>
                  <div class="triage-section">
                    <div class="triage-label">Stuck Items</div>
                    <div id="slot-stuck"></div>
                  </div>
                  <div class="triage-section">
                    <div class="triage-label">Operator Attention</div>
                    <div id="slot-attention"></div>
                  </div>
                  <div class="triage-section">
                    <div class="triage-label">Agent Inbox</div>
                    <div id="slot-inbox"></div>
                  </div>
                </div>

                <div class="telem-pane" id="telem-pane-ambient" hidden>
                  <div id="slot-wedge-watch"></div>
                  <div id="slot-ambient" style="margin-top:10px;"></div>
                </div>
              </div>
            </section>
          </div>
        </div>
      </div>
    `;

    // Mount primary Fleet panel immediately; mount Daemons / Triage / Ambient lazily on tab select.
    this.#mount('slot-fleet', 'chump-fleet-sidebar');

    this.#wireInteractions();
  }

  #mount(slotId, tagName) {
    const slot = this.#shadow.getElementById(slotId);
    if (!slot || slot.children.length > 0) return;
    try {
      slot.appendChild(document.createElement(tagName));
    } catch {
      slot.innerHTML = `<div class="empty-box">${this.#escape(tagName)} unavailable</div>`;
    }
  }

  #wireInteractions() {
    // Navigation links.
    this.#shadow.querySelectorAll('[data-nav]').forEach((el) => {
      el.addEventListener('click', () => {
        const target = el.dataset.nav;
        if (target) {
          document.dispatchEvent(new CustomEvent('chump:navigate', { detail: target }));
        }
      });
    });

    // Header Refresh + Fleet CTA + Reserve drawer toggle.
    this.#shadow.getElementById('cmd-simple-mode-btn')?.addEventListener('click', () => {
      document.dispatchEvent(new CustomEvent('chump:set-ui-mode', { detail: 'simple' }));
    });
    this.#shadow.getElementById('cmd-refresh-btn')?.addEventListener('click', () => {
      this.#refreshAll();
    });
    this.#shadow.getElementById('cmd-fleet-cta')?.addEventListener('click', (e) => {
      this.#onCardAction(e.currentTarget);
    });

    const reserveDrawer = this.#shadow.getElementById('reserve-drawer');
    const reserveToggle = this.#shadow.getElementById('cmd-reserve-toggle');
    const toggleReserve = (force) => {
      if (!reserveDrawer || !reserveToggle) return;
      const open = typeof force === 'boolean' ? force : reserveDrawer.hasAttribute('hidden');
      if (open) {
        reserveDrawer.removeAttribute('hidden');
        reserveToggle.setAttribute('aria-expanded', 'true');
        this.#shadow.getElementById('res-title')?.focus();
      } else {
        reserveDrawer.setAttribute('hidden', '');
        reserveToggle.setAttribute('aria-expanded', 'false');
      }
    };
    reserveToggle?.addEventListener('click', () => toggleReserve());
    this.#shadow.getElementById('reserve-close-btn')?.addEventListener('click', () => toggleReserve(false));

    // Reserve Gap form submission -> POST /api/gap
    this.#shadow.getElementById('reserve-form')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const submitBtn = this.#shadow.getElementById('res-submit-btn');
      const fb = this.#shadow.getElementById('reserve-feedback');
      const domain = this.#shadow.getElementById('res-domain')?.value || 'PRODUCT';
      const priority = this.#shadow.getElementById('res-priority')?.value || 'P2';
      const effort = this.#shadow.getElementById('res-effort')?.value || 'm';
      const outcome_id = (this.#shadow.getElementById('res-outcome')?.value || '').trim();
      const titleInput = this.#shadow.getElementById('res-title');
      const title = (titleInput?.value || '').trim();
      if (!title) return;

      if (submitBtn) submitBtn.disabled = true;
      if (fb) {
        fb.className = 'reserve-feedback';
        fb.textContent = 'Reserving gap in state.db…';
      }
      try {
        const payload = { domain, title, priority, effort };
        if (outcome_id) payload.outcome_id = outcome_id;
        const r = await fetch('/api/gap', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify(payload),
        });
        const d = await r.json().catch(() => ({}));
        if (!r.ok || d.error) {
          throw new Error(d.error || `HTTP ${r.status}`);
        }
        const createdId = d.id || d.gap_id || 'gap';
        if (fb) {
          fb.className = 'reserve-feedback ok';
          fb.textContent = `Reserved ${createdId} in state.db.`;
        }
        if (titleInput) titleInput.value = '';
        await this.#refreshAll();
      } catch (err) {
        if (fb) {
          fb.className = 'reserve-feedback err';
          fb.textContent = `Reservation refused: ${err.message || err}`;
        }
      } finally {
        if (submitBtn) submitBtn.disabled = false;
      }
    });

    // Center workbench segmented tabs.
    this.#shadow.querySelectorAll('[data-wb-tab]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#centerTab = btn.dataset.wbTab || 'queue';
        this.#shadow.querySelectorAll('[data-wb-tab]').forEach((b) => {
          b.setAttribute('aria-selected', String(b === btn));
        });
        ['queue', 'cascade', 'leases'].forEach((id) => {
          const pane = this.#shadow.getElementById(`wb-pane-${id}`);
          if (pane) pane.hidden = id !== this.#centerTab;
        });
      });
    });

    // Queue search & filter pills.
    this.#shadow.getElementById('wb-queue-search')?.addEventListener('input', (e) => {
      this.#queueQuery = (e.target.value || '').trim().toLowerCase();
      if (this.#latestInputs) this.#renderQueueWorkbench(this.#latestInputs.queue);
    });
    this.#shadow.querySelectorAll('[data-qfilter]').forEach((pill) => {
      pill.addEventListener('click', () => {
        this.#queueFilter = pill.dataset.qfilter || 'all';
        this.#shadow.querySelectorAll('[data-qfilter]').forEach((p) => {
          p.classList.toggle('active', p === pill);
        });
        if (this.#latestInputs) this.#renderQueueWorkbench(this.#latestInputs.queue);
      });
    });

    // Right-column telemetry segmented tabs.
    this.#shadow.querySelectorAll('[data-telem-tab]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#telemTab = btn.dataset.telemTab || 'fleet';
        this.#shadow.querySelectorAll('[data-telem-tab]').forEach((b) => {
          b.setAttribute('aria-selected', String(b === btn));
        });
        ['fleet', 'daemons', 'triage', 'ambient'].forEach((id) => {
          const pane = this.#shadow.getElementById(`telem-pane-${id}`);
          if (pane) pane.hidden = id !== this.#telemTab;
        });
        if (this.#telemTab === 'daemons') {
          this.#mount('slot-daemon-set', 'chump-daemon-set-panel');
        } else if (this.#telemTab === 'triage') {
          this.#mount('slot-stuck', 'chump-stuck-items');
          this.#mount('slot-attention', 'chump-operator-attention');
          this.#mount('slot-inbox', 'chump-inbox');
        } else if (this.#telemTab === 'ambient' && !this.#ambientMounted) {
          this.#ambientMounted = true;
          this.#mount('slot-wedge-watch', 'chump-wedge-watch');
          this.#mount('slot-ambient', 'chump-ambient-viewer');
        }
      });
    });

    // Noise toggle.
    const noiseToggle = this.#shadow.getElementById('intel-noise-toggle');
    const noiseBody = this.#shadow.getElementById('intel-noise-body');
    noiseToggle?.addEventListener('click', () => {
      const open = noiseBody.classList.toggle('open');
      noiseToggle.setAttribute('aria-expanded', String(open));
      if (noiseToggle.firstChild) noiseToggle.firstChild.textContent = open ? '▼ ' : '▶ ';
    });

    // Advisor / Quick Task form.
    this.#shadow.getElementById('advisor-form')?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const input = this.#shadow.getElementById('advisor-input');
      const submit = this.#shadow.getElementById('advisor-submit');
      const replyBox = this.#shadow.getElementById('advisor-reply');
      const text = (input?.value || '').trim();
      if (!text || !replyBox) return;

      if (submit) {
        submit.disabled = true;
        submit.textContent = 'Running…';
      }
      replyBox.removeAttribute('hidden');
      replyBox.textContent = 'Routing via ProviderCascade…';

      try {
        if (text.startsWith('/task ')) {
          const title = text.slice(6).trim();
          const r = await fetch('/api/shortcut/task', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ title }),
          });
          const d = await r.json().catch(() => ({}));
          if (!r.ok) throw new Error(d.error || `HTTP ${r.status}`);
          replyBox.textContent = d.message || `Task created: ${title}`;
          if (input) input.value = '';
        } else {
          const r = await fetch('/api/advisor/ask', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ text }),
          });
          if (!r.ok) throw new Error(`HTTP ${r.status}`);
          const d = await r.json();
          replyBox.textContent = d.reply || '(empty response)';
        }
      } catch (err) {
        replyBox.textContent = `Advisor request failed (${err.message || err}). Open Full Chat to inspect provider status.`;
      } finally {
        if (submit) {
          submit.disabled = false;
          submit.textContent = 'Send';
        }
      }
    });
  }

  async #refreshAll() {
    await this.#synthesize();
  }

  async #synthesize() {
    // Phase 1: Fast <60ms local SQLite/in-memory endpoints — paint immediately!
    const fast = await this.#fetchFastInputs();
    const merged = {
      ...(this.#latestInputs || { autopilot: null, driftStatus: null, stack: {}, pillars: {} }),
      ...fast,
    };
    this.#latestInputs = merged;
    this.#paintAll(merged);

    // Phase 2: Slow subprocess-backed endpoints — enrich in background without blocking paint.
    this.#fetchSlowInputs().then((slow) => {
      if (!this.isConnected) return;
      this.#latestInputs = { ...(this.#latestInputs || merged), ...slow };
      this.#paintAll(this.#latestInputs);
    }).catch(() => {});
  }

  #paintAll(inputs) {
    this.#renderKpis(inputs);
    const synth = this.#computeSynthesis(inputs);
    this.#renderRead(synth.read, synth.confidence, synth.evidenceCount);
    this.#renderSignal(synth.cards);
    this.#renderNoise(inputs.events);
    this.#renderQueueWorkbench(inputs.queue);
    this.#renderCascadeWorkbench(inputs.slots, inputs.stack);
    this.#renderLeasesWorkbench(inputs.summary);
    this.#renderRightZoneAction(inputs);
  }

  async #fetchFastInputs() {
    const [eventsR, queueR, summaryR, costR, slotsR, repoR] = await Promise.allSettled([
      fetch('/api/ambient/recent?limit=80'),
      fetch('/api/gap-queue'),
      fetch('/api/dashboard-summary'),
      fetch('/api/telemetry/cost'),
      fetch('/api/slots'),
      fetch('/api/repo/context'),
    ]);

    const jsonOr = async (settled, fallback) => {
      try {
        if (settled.status === 'fulfilled' && settled.value.ok) {
          return await settled.value.json();
        }
      } catch {}
      return fallback;
    };

    const eventsDoc = await jsonOr(eventsR, {});
    const queueDoc = await jsonOr(queueR, {});
    const summary = await jsonOr(summaryR, {});
    const cost = await jsonOr(costR, {});
    const slotsDoc = await jsonOr(slotsR, {});
    const repo = await jsonOr(repoR, {});

    return {
      events: Array.isArray(eventsDoc.events) ? eventsDoc.events : [],
      queue: Array.isArray(queueDoc.gaps) ? queueDoc.gaps : [],
      claimableCount: queueDoc.claimable_count ?? null,
      summary: summary || {},
      cost: cost || {},
      slots: Array.isArray(slotsDoc.slots) ? slotsDoc.slots : [],
      repo: repo || {},
    };
  }

  async #fetchSlowInputs() {
    const [autopilotR, driftR, stackR, pillarsR] = await Promise.allSettled([
      fetch('/api/autopilot/status'),
      fetch('/api/gap/drift-status'),
      fetch('/api/stack-status'),
      fetch('/api/health/pillars'),
    ]);

    const jsonOr = async (settled, fallback) => {
      try {
        if (settled.status === 'fulfilled' && settled.value.ok) {
          return await settled.value.json();
        }
      } catch {}
      return fallback;
    };

    return {
      autopilot: await jsonOr(autopilotR, null),
      driftStatus: await jsonOr(driftR, null),
      stack: (await jsonOr(stackR, {})) || {},
      pillars: (await jsonOr(pillarsR, {})) || {},
    };
  }

  #renderKpis({ queue, claimableCount, driftStatus, summary, stack, cost, pillars, slots, repo, autopilot }) {
    // Header repo & autopilot controls.
    const repoPill = this.#shadow.getElementById('cmd-repo-pill');
    if (repoPill) {
      const root = String(repo.effective_root || '');
      const name = root ? root.split('/').filter(Boolean).pop() : 'workspace';
      repoPill.textContent = `repo: ${name}`;
      repoPill.title = root || 'Active Chump repository';
    }

    const autopilotRunning = !!(autopilot && (
      autopilot.actual_state === 'running'
      || autopilot.actual_state === 'starting'
      || autopilot.desired_enabled === true
    ));
    const apPill = this.#shadow.getElementById('cmd-autopilot-pill');
    const apLabel = this.#shadow.getElementById('cmd-autopilot-label');
    const apCta = this.#shadow.getElementById('cmd-fleet-cta');
    if (apPill && apLabel) {
      apPill.classList.toggle('running', autopilotRunning);
      apLabel.textContent = autopilotRunning ? 'Autopilot: Running' : 'Autopilot: Parked';
    }
    if (apCta && !apCta.disabled) {
      apCta.dataset.actionView = autopilotRunning ? 'restart-fleet' : 'wake-fleet';
      apCta.textContent = autopilotRunning ? 'Stop + restart' : 'Wake fleet';
    }

    // KPI 1: Gap Ledger
    const openGaps = queue.filter((g) => (g.status || 'open') === 'open');
    const claimable = claimableCount != null
      ? claimableCount
      : openGaps.filter((g) => g.preflight_status === 'claimable' || (!g.assigned_session && !g.claimed_by)).length;
    const highPrio = openGaps.filter((g) => g.priority === 'P0' || g.priority === 'P1').length;
    const driftCount = driftStatus?.count ?? queue.filter((g) => g.closed_pr && (g.status || 'open') === 'open').length;

    const openEl = this.#shadow.getElementById('kpi-open-gaps');
    const unitEl = this.#shadow.getElementById('kpi-claimable-unit');
    const gapSub = this.#shadow.getElementById('kpi-gap-sub');
    const driftChip = this.#shadow.getElementById('kpi-drift-chip');
    if (openEl) openEl.textContent = String(openGaps.length);
    if (unitEl) unitEl.textContent = `open · ${claimable} claimable`;
    if (gapSub) gapSub.textContent = `${highPrio} P0/P1 priority items`;
    if (driftChip) {
      driftChip.textContent = driftCount > 0 ? `${driftCount} drift` : '0 drift';
      driftChip.className = `kpi-chip ${driftCount > 0 ? 'warn' : 'ok'}`;
    }

    // KPI 2: 24h Ships & Leases
    const ships = Number.isFinite(summary.today_ships) ? summary.today_ships : 0;
    const leases = Array.isArray(summary.active_leases) ? summary.active_leases : [];
    const ci = summary.ci_qa_score || null;
    const shipsEl = this.#shadow.getElementById('kpi-ships-today');
    const leaseChip = this.#shadow.getElementById('kpi-lease-chip');
    const ciSub = this.#shadow.getElementById('kpi-ci-sub');
    if (shipsEl) shipsEl.textContent = String(ships);
    if (leaseChip) {
      leaseChip.textContent = `${leases.length} active lease${leases.length === 1 ? '' : 's'}`;
      leaseChip.className = `kpi-chip ${leases.length > 0 ? 'ok' : ''}`;
    }
    if (ciSub) {
      ciSub.textContent = ci && typeof ci.pct === 'number'
        ? `CI ${ci.pct.toFixed(0)}% (${ci.sample_size} runs)`
        : (leases.length > 0 ? `Holding ${leases[0].gap}` : 'No active file locks');
    }

    // KPI 3: Cascade & Spend
    const dollars = Number(cost.session_cost_usd ?? cost.total_cost_usd ?? cost.cost_today ?? 0);
    const airgap = stack.air_gap_mode === true;
    const lastModel = stack.llm_last_completion?.label || stack.primary_backend || (slots[0]?.name) || 'cascade ready';
    const costEl = this.#shadow.getElementById('kpi-cost-today');
    const slotsUnit = this.#shadow.getElementById('kpi-slots-unit');
    const postureChip = this.#shadow.getElementById('kpi-posture-chip');
    const modelSub = this.#shadow.getElementById('kpi-model-sub');
    if (costEl) costEl.textContent = `$${dollars.toFixed(2)}`;
    if (slotsUnit) slotsUnit.textContent = `${slots.length} slot${slots.length === 1 ? '' : 's'}`;
    if (postureChip) {
      postureChip.textContent = airgap ? 'air-gap' : 'network';
      postureChip.className = 'kpi-chip ok';
    }
    if (modelSub) modelSub.textContent = this.#truncate(String(lastModel), 28);

    // EFFECTIVE-1950: Oracle cost tile — green at 0.00, red non-zero, grey unreachable/stale.
    const oc = summary.oracle_cost || {};
    const ocChip = this.#shadow.getElementById('kpi-oracle-chip');
    const oc7 = this.#shadow.getElementById('kpi-oracle-7d');
    const ocSub = this.#shadow.getElementById('kpi-oracle-sub');
    if (ocChip) {
      const tone = oc.tone || 'grey';
      ocChip.className = `kpi-chip ${tone === 'green' ? 'ok' : tone === 'red' ? 'err' : ''}`;
      ocChip.textContent = tone === 'green' ? 'OK' : tone === 'red' ? 'COST' : 'no data';
      if (oc7) oc7.textContent = typeof oc.total_7d === 'number' ? `$${oc.total_7d.toFixed(2)}` : '—';
      if (ocSub) ocSub.textContent = typeof oc.mtd === 'number'
        ? `MTD $${oc.mtd.toFixed(2)}${oc.stale ? ' · stale' : ''}` : String(oc.status || 'no reading');
    }

    // KPI 4: 4-Pillar Posture & GitHub Budget
    const rl = stack.github_rate_limit || stack.gh_rate_limit;
    const ghChip = this.#shadow.getElementById('kpi-gh-chip');
    if (ghChip && rl && typeof rl.graphql_remaining === 'number' && typeof rl.graphql_limit === 'number') {
      const pct = Math.round((rl.graphql_remaining / Math.max(1, rl.graphql_limit)) * 100);
      ghChip.textContent = `GH ${pct}%`;
      ghChip.className = `kpi-chip ${pct < 20 ? 'err' : pct < 50 ? 'warn' : 'ok'}`;
    }
    const pGrid = this.#shadow.getElementById('kpi-pillars-grid');
    const pSub = this.#shadow.getElementById('kpi-pillar-sub');
    if (pGrid && Array.isArray(pillars.pillars) && pillars.pillars.length > 0) {
      const shortMap = { EFFECTIVE: 'EFF', CREDIBLE: 'CRED', RESILIENT: 'RES', 'ZERO-WASTE': 'ZERO' };
      pGrid.innerHTML = pillars.pillars.map((p) => {
        const code = shortMap[p.pillar] || String(p.pillar || '').slice(0, 4);
        const g = String(p.grade || pillars.fleet_grade || '—');
        return `<div class="pillar-cell" title="${this.#escape(p.pillar)}: ${p.pickable_count ?? 0} pickable, ${p.p0_count ?? 0} P0">
          <span class="pillar-code">${this.#escape(code)}</span>
          <span class="pillar-grade grade-${this.#escape(g)}">${this.#escape(g)}</span>
        </div>`;
      }).join('');
    }
    if (pSub) {
      const breaches = Number(pillars.fleet_slo_breaches ?? 0);
      pSub.textContent = breaches === 0 ? '0 fleet SLO breaches' : `${breaches} SLO breach${breaches === 1 ? '' : 'es'}`;
    }

    // Update Center Workbench tab counts.
    const qTab = this.#shadow.getElementById('wb-tab-queue');
    const cTab = this.#shadow.getElementById('wb-tab-cascade');
    const lTab = this.#shadow.getElementById('wb-tab-leases');
    if (qTab) qTab.textContent = `Queue (${openGaps.length})`;
    if (cTab) cTab.textContent = `Cascade (${slots.length})`;
    if (lTab) lTab.textContent = `Leases (${leases.length})`;
  }

  #renderQueueWorkbench(queue) {
    const host = this.#shadow.getElementById('wb-queue-rows');
    if (!host) return;
    const open = (queue || []).filter((g) => (g.status || 'open') === 'open');

    const filtered = open.filter((g) => {
      const isLeased = !!(g.assigned_session || g.claimed_by);
      const isClaimable = g.preflight_status === 'claimable' || !isLeased;
      if (this.#queueFilter === 'claimable' && !isClaimable) return false;
      if (this.#queueFilter === 'leased' && !isLeased) return false;
      if (this.#queueFilter === 'high' && g.priority !== 'P0' && g.priority !== 'P1') return false;
      if (this.#queueQuery) {
        const hay = `${g.id || ''} ${g.domain || ''} ${g.pillar || ''} ${g.title || ''}`.toLowerCase();
        if (!hay.includes(this.#queueQuery)) return false;
      }
      return true;
    });

    if (filtered.length === 0) {
      host.innerHTML = `<div class="empty-box">No gaps match the current filter. Click <strong>+ Reserve Gap</strong> above to add work to state.db.</div>`;
      return;
    }

    host.innerHTML = filtered.slice(0, 25).map((g) => {
      const isLeased = !!(g.assigned_session || g.claimed_by);
      const prioHigh = g.priority === 'P0' || g.priority === 'P1';
      const holder = g.assigned_session || g.claimed_by || '';
      const shortHolder = holder ? holder.slice(0, 28) : '';
      return `
        <article class="q-row" data-gap-id="${this.#escape(g.id)}">
          <div class="q-row-head">
            <span class="q-id">${this.#escape(g.id)}</span>
            <span class="q-prio ${prioHigh ? 'prio-high' : ''}">${this.#escape(g.priority || 'P2')}/${this.#escape(g.effort || 'm')}</span>
            ${g.domain ? `<span class="q-domain">${this.#escape(g.domain)}</span>` : ''}
            <span class="q-status ${isLeased ? 'leased' : ''}">${isLeased ? 'leased' : 'claimable'}</span>
          </div>
          <div class="q-title">${this.#escape(g.title || '(untitled gap)')}</div>
          <div class="q-foot">
            <span class="q-lease-meta">${shortHolder ? `lease: ${this.#escape(shortHolder)}` : (g.acceptance_criteria_count ? `${g.acceptance_criteria_count} acceptance criteria` : 'ready for claim')}</span>
            <div class="q-actions">
              ${!isLeased ? `<button type="button" class="btn btn-xs" data-q-claim="${this.#escape(g.id)}">Claim</button>` : ''}
              <button type="button" class="btn btn-primary btn-xs" data-q-dispatch="${this.#escape(g.id)}">Dispatch</button>
            </div>
          </div>
        </article>
      `;
    }).join('');

    host.querySelectorAll('[data-q-claim]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const id = btn.dataset.qClaim;
        if (!id) return;
        btn.disabled = true;
        btn.textContent = 'Claiming…';
        try {
          const r = await fetch(`/api/gap/claim/${encodeURIComponent(id)}`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          });
          const d = await r.json().catch(() => ({}));
          if (!r.ok || d.error) throw new Error(d.error || `HTTP ${r.status}`);
          btn.textContent = 'Claimed';
          setTimeout(() => this.#refreshAll(), 800);
        } catch (err) {
          btn.textContent = `Failed`;
          btn.title = String(err.message || err);
          setTimeout(() => { btn.disabled = false; btn.textContent = 'Claim'; }, 2500);
        }
      });
    });

    host.querySelectorAll('[data-q-dispatch]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const id = btn.dataset.qDispatch;
        if (!id) return;
        btn.disabled = true;
        btn.textContent = 'Dispatching…';
        try {
          const r = await fetch(`/api/gap/work/${encodeURIComponent(id)}`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          });
          if (!r.ok) throw new Error(`HTTP ${r.status}`);
          btn.textContent = 'Dispatched';
          setTimeout(() => this.#refreshAll(), 1200);
        } catch (err) {
          btn.textContent = 'Error';
          btn.title = String(err.message || err);
          setTimeout(() => { btn.disabled = false; btn.textContent = 'Dispatch'; }, 2500);
        }
      });
    });
  }

  #renderCascadeWorkbench(slots, stack) {
    const host = this.#shadow.getElementById('wb-cascade-content');
    if (!host) return;
    if (!slots || slots.length === 0) {
      const fallbackBackend = stack?.primary_backend || 'local / unconfigured';
      host.innerHTML = `<div class="empty-box">No multi-slot cascade active (primary backend: <code>${this.#escape(fallbackBackend)}</code>). Configure slots in Settings.</div>`;
      return;
    }

    const rows = slots.map((s) => {
      const p50 = s.latency_ms_p50 != null ? `${Math.round(s.latency_ms_p50)} ms` : '—';
      const tps = s.avg_tokens_per_sec != null ? `${s.avg_tokens_per_sec.toFixed(1)} tok/s` : '—';
      const ok = Number(s.success_count ?? 0);
      const fail = Number(s.sanity_fail_count ?? 0);
      return `
        <tr>
          <td class="mono-cell">${this.#escape(s.name)}</td>
          <td class="mono-cell">${p50}</td>
          <td class="mono-cell">${tps}</td>
          <td class="mono-cell">${ok} ok / ${fail} fail</td>
        </tr>
      `;
    }).join('');

    host.innerHTML = `
      <table class="data-table" aria-label="Provider cascade slots">
        <thead>
          <tr>
            <th>Slot</th>
            <th>p50 Latency</th>
            <th>Throughput</th>
            <th>Receipts</th>
          </tr>
        </thead>
        <tbody>${rows}</tbody>
      </table>
      <div style="margin-top:10px; display:flex; justify-content:flex-end;">
        <button type="button" class="btn btn-xs" id="wb-cascade-settings">Configure Slot Toggles →</button>
      </div>
    `;
    host.querySelector('#wb-cascade-settings')?.addEventListener('click', () => {
      document.dispatchEvent(new CustomEvent('chump:navigate', { detail: 'settings' }));
    });
  }

  #renderLeasesWorkbench(summary) {
    const host = this.#shadow.getElementById('wb-leases-content');
    if (!host) return;
    const leases = Array.isArray(summary?.active_leases) ? summary.active_leases : [];
    if (leases.length === 0) {
      host.innerHTML = `<div class="empty-box">No active file leases in <code>.chump-locks/</code>. Claiming a gap acquires path-scoped collision protection automatically.</div>`;
      return;
    }
    const rows = leases.map((l) => {
      const exp = l.expires_at ? this.#until(new Date(l.expires_at)) : 'active';
      return `
        <tr>
          <td class="mono-cell">${this.#escape(l.gap || '—')}</td>
          <td class="mono-cell">${this.#escape(l.session_id || l.holder || 'local-session')}</td>
          <td class="mono-cell">${this.#escape(exp)}</td>
        </tr>
      `;
    }).join('');

    host.innerHTML = `
      <table class="data-table" aria-label="Active file leases">
        <thead>
          <tr>
            <th>Gap</th>
            <th>Session</th>
            <th>Lease TTL</th>
          </tr>
        </thead>
        <tbody>${rows}</tbody>
      </table>
    `;
  }

  // PRODUCT-133: right-zone action overlay.
  #renderRightZoneAction({ events, queue, autopilot }) {
    const overlay = this.#shadow.getElementById('right-actions');
    if (!overlay) return;
    const autopilotRunning = !!(autopilot && (
      autopilot.actual_state === 'running'
      || autopilot.actual_state === 'starting'
      || autopilot.desired_enabled === true
    ));
    const dispatchable = (queue || []).some((g) =>
      (g.status || 'open') === 'open'
      && (g.priority === 'P0' || g.priority === 'P1')
      && !g.claimed_by && !g.assigned_session
    );
    const recentEvents = (events || []).length;
    let html = '';
    if (!autopilotRunning && dispatchable) {
      html = `
        <span class="right-actions-text">
          <strong>Fleet parked.</strong> Queue has dispatchable P0/P1 work.
        </span>
        <button class="right-actions-btn" data-action-view="wake-fleet">Wake fleet</button>
      `;
    } else if (autopilotRunning && recentEvents < 10) {
      html = `
        <span class="right-actions-text">
          <strong>Autopilot on, ambient sparse.</strong> Picker may be wedged.
        </span>
        <button class="right-actions-btn" data-action-view="restart-fleet">Stop + restart</button>
      `;
    } else {
      overlay.setAttribute('hidden', '');
      overlay.innerHTML = '';
      return;
    }
    overlay.removeAttribute('hidden');
    overlay.innerHTML = html;
    const btn = overlay.querySelector('button.right-actions-btn');
    if (btn) {
      btn.addEventListener('click', () => this.#onCardAction(btn));
    }
  }

  #computeSynthesis({ events, queue, autopilot, driftStatus, slots, summary }) {
    const now = Date.now();
    const dayMs = 24 * 3600 * 1000;
    const tenMin = 10 * 60 * 1000;
    const SHIP_KINDS = new Set(['pr_merged', 'gap_shipped', 'gap_done', 'pr_closed_merged']);
    const FEEDBACK_KINDS = new Set(['feedback_emitted', 'operator_feedback', 'ambient_feedback']);

    const tsOf = (e) => (e.ts ? new Date(e.ts).getTime() : 0);
    const within = (e, ms) => (now - tsOf(e)) < ms;

    const ships24h = events.filter((e) => SHIP_KINDS.has((e.kind || '').toLowerCase()) && within(e, dayMs));
    const recentFb = events.filter((e) => FEEDBACK_KINDS.has((e.kind || '').toLowerCase()) && within(e, tenMin));
    const lastShip = events.find((e) => SHIP_KINDS.has((e.kind || '').toLowerCase()));
    const openGaps = queue.filter((g) => (g.status || 'open') === 'open');
    const activeLeases = Array.isArray(summary?.active_leases) ? summary.active_leases : [];
    const nextDec = openGaps
      .filter((g) => !g.assigned_session && !g.claimed_by)
      .sort((a, b) => {
        const o = { P0: 0, P1: 1, P2: 2, P3: 3, P4: 4, P5: 5 };
        return (o[a.priority] ?? 9) - (o[b.priority] ?? 9);
      })[0];

    let read, confidence;
    if (recentFb.length > 0) {
      const fb = recentFb[0];
      const subj = fb.subject || fb.body?.subject || 'operator signal';
      const ago = this.#ago(new Date(tsOf(fb)));
      read = `Operator feedback "${subj}" (${ago}) is active in the coordination stream.`;
      confidence = 'high';
    } else if (ships24h.length > 0) {
      const n = ships24h.length;
      const sinceLast = lastShip ? this.#ago(new Date(tsOf(lastShip))) : 'recently';
      read = `${n} verified ship${n === 1 ? '' : 's'} landed in the last 24h (latest ${sinceLast}); ${openGaps.length} gaps open in state.db.`;
      confidence = ships24h.length >= 3 ? 'high' : 'medium';
    } else if (activeLeases.length > 0) {
      read = `${activeLeases.length} active file lease${activeLeases.length === 1 ? '' : 's'} in flight (${activeLeases.map((l) => l.gap).slice(0, 2).join(', ')}); ${openGaps.length} open gaps in registry.`;
      confidence = 'high';
    } else if (lastShip) {
      read = `Fleet idle — no ships in 24h (last ship ${this.#ago(new Date(tsOf(lastShip)))}). ${openGaps.length} open gaps ready for claim or autopilot dispatch.`;
      confidence = 'medium';
    } else {
      read = `Supervisor standing by with ${openGaps.length} open gaps in state.db and ${slots.length} cascade slots configured.`;
      confidence = openGaps.length > 0 ? 'medium' : 'low';
    }

    const cards = [];

    // Card 1: Today's arc (action when idle + autopilot off)
    const autopilotRunning = !!(autopilot && (
      autopilot.actual_state === 'running'
      || autopilot.actual_state === 'starting'
      || autopilot.desired_enabled === true
    ));
    if (ships24h.length > 0) {
      const topPrs = ships24h
        .filter((e) => e.pr_number)
        .slice(0, 2)
        .map((e) => `pull/${e.pr_number}`)
        .join(', ');
      cards.push({
        id: 'todays-arc',
        tag: 'ARC',
        title: `Today's arc — ${ships24h.length} ship${ships24h.length === 1 ? '' : 's'}`,
        detail: topPrs ? `Recent merges: ${topPrs}` : 'Verified commits recorded in ambient stream.',
        actions: [{ label: 'Inspect events', view: 'noise' }],
      });
    } else if (!autopilotRunning) {
      cards.push({
        id: 'todays-arc',
        tag: 'ARC',
        title: `Today's arc — zero ships, autopilot off`,
        detail: `Fleet is parked. Wake autopilot to start autonomous dispatch, or claim a gap directly in the center workbench.`,
        actions: [
          { label: 'Wake fleet', view: 'wake-fleet', primary: true },
          { label: 'Inspect fleet', view: 'fleet' },
        ],
      });
    } else {
      const lastErr = autopilot?.last_error;
      cards.push({
        id: 'todays-arc',
        tag: 'ARC',
        title: `Today's arc — zero ships (autopilot on)`,
        detail: lastErr
          ? `Autopilot running with picker error: ${this.#truncate(String(lastErr), 90)}`
          : `Autopilot running with zero merges in 24h. Restart the loop if the picker is stalled.`,
        actions: [
          { label: 'Stop + restart', view: 'restart-fleet', primary: true },
          { label: 'Inspect fleet', view: 'fleet' },
        ],
      });
    }

    // Card 2: Gap-store drift — PRODUCT-127
    const apiDriftCount = driftStatus?.count ?? null;
    const localDriftCount = queue.filter((g) => g.closed_pr && (g.status || 'open') === 'open').length;
    const driftCount = apiDriftCount !== null ? apiDriftCount : localDriftCount;
    if (driftCount >= 1) {
      cards.push({
        id: 'gap-store-drift',
        tag: 'DRIFT',
        title: `Registry drift — ${driftCount} stale open row${driftCount === 1 ? '' : 's'}`,
        detail: `${driftCount} gap${driftCount === 1 ? '' : 's'} carry closed_pr receipts while status remains open.`,
        actions: [{ label: 'Repair drift', view: 'repair-drift', primary: true }],
      });
    }

    // Card 3: Next candidate decision
    if (nextDec) {
      cards.push({
        id: 'next-decision',
        tag: 'NEXT',
        title: `Top unclaimed — ${nextDec.id} (${nextDec.priority}/${nextDec.effort || 'm'})`,
        detail: this.#truncate(nextDec.title || '', 96),
        actions: [
          { label: `Dispatch ${nextDec.id}`, view: 'dispatch-gap', gapId: nextDec.id, primary: true },
          { label: 'Focus queue', view: 'focus-queue' },
        ],
      });
    }

    // Card 4: Counter-check / Sovereignty & Cascade receipt
    cards.push({
      id: 'sovereignty-posture',
      tag: 'VERIFY',
      counter: true,
      title: `Cascade & audit receipt — ${slots.length} provider slot${slots.length === 1 ? '' : 's'} wired`,
      detail: slots.length > 0
        ? ` Bandits and fallback slots route locally via ProviderCascade. Audit network egress or tune cost ceilings before overnight runs.`
        : `No provider slots detected yet. Add local Ollama or API credentials in Settings before waking workers.`,
      actions: [
        { label: 'Network audit', view: 'open-network', primary: slots.length === 0 },
        { label: 'Cost ceilings', view: 'open-settings' },
      ],
    });

    return { read, confidence, cards, evidenceCount: events.length };
  }

  #renderRead(text, confidence, evidenceCount) {
    const t = this.#shadow.getElementById('intel-read-text');
    const m = this.#shadow.getElementById('intel-read-meta');
    if (t) t.textContent = text;
    if (m) {
      const dot = confidence === 'high' ? 'high' : confidence === 'medium' ? 'medium' : 'low';
      const conf = confidence === 'high' ? 'High confidence' : confidence === 'medium' ? 'Medium confidence' : 'Baseline read';
      m.innerHTML = `
        <span class="intel-confidence">
          <span class="intel-confidence-dot ${dot}"></span>
          ${conf}
        </span>
        <span>· ${evidenceCount} events</span>
        <button class="intel-read-evidence" type="button" id="intel-read-evidence">evidence ↓</button>
      `;
      m.querySelector('#intel-read-evidence')?.addEventListener('click', () => {
        const body = this.#shadow.getElementById('intel-noise-body');
        const toggle = this.#shadow.getElementById('intel-noise-toggle');
        body?.classList.add('open');
        toggle?.setAttribute('aria-expanded', 'true');
        if (toggle?.firstChild) toggle.firstChild.textContent = '▼ ';
      });
    }
  }

  #renderSignal(cards) {
    const slot = this.#shadow.getElementById('intel-cards');
    if (!slot) return;
    if (cards.length === 0) {
      slot.innerHTML = '<div class="empty-box">No signal cards generated.</div>';
      return;
    }
    slot.innerHTML = cards.map((c) => {
      const actionsHtml = (c.actions || []).map((a) => `
        <button class="intel-card-btn ${a.primary ? 'primary' : ''}" type="button"
                data-card-id="${this.#escape(c.id)}"
                data-action-view="${this.#escape(a.view || '')}"
                data-action-gap="${this.#escape(a.gapId || '')}">
          ${this.#escape(a.label)}
        </button>`).join('');
      return `
        <div class="intel-card ${c.counter ? 'counter' : ''}" data-card-id="${this.#escape(c.id)}">
          <div class="intel-card-top">
            <span class="intel-tag ${c.counter ? 'bronze' : ''}">${this.#escape(c.tag || 'SIGNAL')}</span>
          </div>
          <div class="intel-card-title">${this.#escape(c.title)}</div>
          <div class="intel-card-detail">${this.#escape(c.detail)}</div>
          <div class="intel-card-actions">
            ${actionsHtml}
            <button class="intel-card-btn wrong" type="button"
                    data-card-id="${this.#escape(c.id)}"
                    data-action-view="wrong"
                    title="Demote noisy signal card">Dismiss</button>
          </div>
        </div>
      `;
    }).join('');
    slot.querySelectorAll('button[data-card-id]').forEach((btn) => {
      btn.addEventListener('click', (e) => this.#onCardAction(e.currentTarget));
    });
  }

  #renderNoise(events) {
    const count = this.#shadow.getElementById('intel-noise-count');
    const body = this.#shadow.getElementById('intel-noise-body');
    if (count) count.textContent = String(events.length);
    if (body) {
      if (events.length === 0) {
        body.innerHTML = '<div class="intel-noise-event">No recent events in ambient.jsonl.</div>';
        return;
      }
      body.innerHTML = events.slice(0, 50).map((e) => `
        <div class="intel-noise-event">
          [${this.#escape(String(e.ts || '').slice(11, 19) || '—')}] ${this.#escape(e.kind || 'event')}
          ${e.pr_number ? `pull/${this.#escape(String(e.pr_number))}` : ''}
          ${e.gap_id || e.gap ? `gap=${this.#escape(String(e.gap_id || e.gap))}` : ''}
        </div>`).join('');
    }
  }

  async #onCardAction(btn) {
    const cardId = btn.dataset.cardId;
    const view = btn.dataset.actionView;
    const gapId = btn.dataset.actionGap;

    if (view === 'wrong') {
      try {
        await fetch('/api/broadcast', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({
            event: 'FEEDBACK',
            kind: 'preference',
            subject: `cockpit_card_${cardId}`,
            vote: '-1',
            rationale: 'operator dismissed cockpit signal card',
          }),
        });
        btn.textContent = 'Noted';
        btn.disabled = true;
      } catch {}
      return;
    }

    if (view === 'noise') {
      const body = this.#shadow.getElementById('intel-noise-body');
      const toggle = this.#shadow.getElementById('intel-noise-toggle');
      body?.classList.add('open');
      toggle?.setAttribute('aria-expanded', 'true');
      if (toggle?.firstChild) toggle.firstChild.textContent = '▼ ';
      return;
    }

    if (view === 'focus-queue') {
      this.#shadow.getElementById('wb-tab-queue')?.click();
      this.#shadow.getElementById('wb-queue-search')?.focus();
      return;
    }

    if (view === 'open-network') {
      document.dispatchEvent(new CustomEvent('chump:navigate', { detail: 'network' }));
      return;
    }

    if (view === 'open-settings') {
      document.dispatchEvent(new CustomEvent('chump:navigate', { detail: 'settings' }));
      return;
    }

    if (view === 'fleet') {
      this.#shadow.querySelector('[data-telem-tab="fleet"]')?.click();
      this.#shadow.getElementById('telem-pane-fleet')?.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
      return;
    }

    // PRODUCT-128 — Wake-fleet button on Today's-arc card
    if (view === 'wake-fleet') {
      btn.disabled = true;
      btn.textContent = 'Starting…';
      try {
        const r = await fetch('/api/autopilot/start', { method: 'POST' });
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        btn.textContent = '✓ Autopilot starting';
        setTimeout(() => this.#synthesize(), 2500);
      } catch (e) {
        btn.textContent = `✗ ${e.message || 'failed'}`;
        btn.disabled = false;
        setTimeout(() => { btn.textContent = 'Wake fleet'; }, 4000);
      }
      return;
    }
    if (view === 'restart-fleet') {
      btn.disabled = true;
      btn.textContent = 'Restarting…';
      try {
        await fetch('/api/autopilot/stop', { method: 'POST' });
        await new Promise((r) => setTimeout(r, 800));
        const r = await fetch('/api/autopilot/start', { method: 'POST' });
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        btn.textContent = '✓ Restarted';
        setTimeout(() => this.#synthesize(), 2500);
      } catch (e) {
        btn.textContent = `✗ ${e.message || 'failed'}`;
        btn.disabled = false;
        setTimeout(() => { btn.textContent = 'Stop + restart'; }, 4000);
      }
      return;
    }

    if (view === 'repair-drift') {
      btn.disabled = true;
      btn.textContent = 'Repairing…';
      try {
        const r = await fetch('/api/gap/dep-clean', { method: 'POST' });
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        const d = await r.json().catch(() => ({}));
        const n = d.result?.cleaned_count ?? d.result?.count ?? 0;
        btn.textContent = `✓ Repaired ${n}`;
        setTimeout(() => this.#synthesize(), 1500);
      } catch (e) {
        btn.textContent = `✗ ${e.message || 'failed'}`;
      }
      setTimeout(() => { btn.disabled = false; }, 4000);
      return;
    }

    if (view === 'dispatch-gap' && gapId) {
      btn.disabled = true;
      btn.textContent = 'Dispatching…';
      try {
        const r = await fetch(`/api/gap/work/${encodeURIComponent(gapId)}`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
        });
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        btn.textContent = `✓ Dispatched ${gapId}`;
        setTimeout(() => this.#synthesize(), 2000);
      } catch (e) {
        btn.textContent = `✗ ${e.message || 'failed'}`;
      }
      setTimeout(() => { btn.disabled = false; }, 4000);
    }
  }

  #ago(date) {
    const s = Math.max(0, Math.round((Date.now() - date.getTime()) / 1000));
    if (s < 60) return `${s}s ago`;
    const m = Math.round(s / 60);
    if (m < 60) return `${m}m ago`;
    const h = Math.round(m / 60);
    if (h < 48) return `${h}h ago`;
    return `${Math.round(h / 24)}d ago`;
  }

  #until(date) {
    const s = Math.round((date.getTime() - Date.now()) / 1000);
    if (Number.isNaN(s)) return 'active';
    if (s <= 0) return 'expired';
    if (s < 60) return `${s}s left`;
    const m = Math.round(s / 60);
    if (m < 60) return `${m}m left`;
    return `${Math.floor(m / 60)}h ${m % 60}m left`;
  }

  #truncate(s, n) {
    return s.length <= n ? s : `${s.slice(0, n - 1)}…`;
  }

  #escape(s) {
    return String(s ?? '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }
}

if (!customElements.get('chump-view-cockpit')) {
  customElements.define('chump-view-cockpit', ChumpViewCockpit);
}
