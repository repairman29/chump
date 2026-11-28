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

  /* ── PRODUCT-378: Lovable-Simple Builder Home & Split Project Studio ─── */
  .lb-home {
    max-width: 840px;
    margin: 0 auto;
    padding: 52px 24px 72px;
    display: flex;
    flex-direction: column;
    gap: 36px;
  }
  .lb-hero {
    display: flex;
    flex-direction: column;
    align-items: center;
    text-align: center;
    gap: 10px;
  }
  .lb-hero-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 38px;
    font-weight: 700;
    letter-spacing: -0.03em;
    line-height: 1.12;
    color: var(--text);
  }
  .lb-hero-sub {
    margin: 0;
    max-width: 540px;
    font-size: 15px;
    line-height: 1.55;
    color: var(--text-secondary);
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
    gap: 12px;
    transition: border-color 0.16s;
  }
  .lb-composer-card:focus-within {
    border-color: var(--accent);
  }
  .lb-prompt-input {
    width: 100%;
    min-height: 84px;
    max-height: 220px;
    resize: vertical;
    border: none;
    outline: none;
    background: transparent;
    color: var(--text);
    font-family: var(--font-sans);
    font-size: 15.5px;
    line-height: 1.55;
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
    flex-wrap: wrap;
    padding-top: 8px;
    border-top: 1px solid var(--border);
  }
  .lb-target-wrap {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }
  .lb-target-select {
    max-width: 240px;
    padding: 6px 12px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text);
    font-family: var(--font-sans);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
    outline: none;
  }
  .lb-target-select:focus {
    border-color: var(--accent);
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
    min-height: 42px;
    padding: 0 20px;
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
    justify-content: center;
    gap: 6px;
    transition: opacity 0.14s, transform 0.1s;
    white-space: nowrap;
  }
  .lb-build-btn:hover:not(:disabled) {
    opacity: 0.92;
  }
  .lb-build-btn:disabled {
    opacity: 0.55;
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
    padding: 6px 13px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text-secondary);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
    transition: border-color 0.14s, color 0.14s, background 0.14s;
  }
  .lb-idea-pill:hover {
    color: var(--text);
    border-color: var(--border-strong);
    background: var(--bg-elevated);
  }

  .lb-projects-sec {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .lb-projects-hdr {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    flex-wrap: wrap;
  }
  .lb-projects-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 16px;
    font-weight: 600;
    color: var(--text);
    display: inline-flex;
    align-items: center;
    gap: 8px;
  }
  .lb-count-badge {
    padding: 2px 8px;
    border-radius: 999px;
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    font-size: 11.5px;
    font-weight: 500;
    color: var(--text-secondary);
  }
  .lb-search-input {
    width: 210px;
    padding: 6px 12px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 12.5px;
    outline: none;
  }
  .lb-search-input:focus {
    border-color: var(--accent);
  }
  .lb-projects-grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(240px, 1fr));
    gap: 12px;
  }
  .lb-proj-card {
    text-align: left;
    padding: 15px 16px;
    border-radius: var(--radius);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    box-shadow: var(--shadow-card);
    cursor: pointer;
    display: flex;
    flex-direction: column;
    gap: 10px;
    transition: border-color 0.14s, transform 0.12s, background 0.14s;
  }
  .lb-proj-card:hover {
    border-color: var(--accent);
    transform: translateY(-1px);
  }
  .lb-proj-top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .lb-proj-avatar {
    width: 30px;
    height: 30px;
    border-radius: var(--radius-sm);
    background: var(--accent-dim);
    color: var(--accent);
    font-family: var(--font-display);
    font-size: 13.5px;
    font-weight: 700;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .lb-proj-pill {
    padding: 2px 8px;
    border-radius: 999px;
    font-size: 11px;
    font-weight: 600;
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    white-space: nowrap;
  }
  .lb-proj-pill.running {
    background: var(--tone-ok-bg);
    border-color: var(--tone-ok-border);
    color: var(--success);
  }
  .lb-proj-pill.draft {
    background: var(--bronze-dim);
    border-color: var(--bronze);
    color: var(--bronze);
  }
  .lb-proj-pill.warn {
    background: var(--tone-warn-bg);
    border-color: var(--tone-warn-border);
    color: var(--warn);
  }
  .lb-proj-pill.done {
    background: var(--tone-ok-bg);
    border-color: var(--tone-ok-border);
    color: var(--success);
  }
  .lb-proj-name {
    font-family: var(--font-display);
    font-size: 15px;
    font-weight: 600;
    color: var(--text);
    line-height: 1.25;
  }
  .lb-proj-slug {
    font-family: var(--font-mono);
    font-size: 11px;
    color: var(--text-secondary);
    margin-top: -6px;
  }
  .lb-proj-pill.repo {
    font-family: var(--font-mono);
    font-weight: 500;
  }
  .lb-proj-desc {
    font-size: 12.5px;
    color: var(--text-secondary);
    line-height: 1.45;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }
  .lb-show-more-wrap {
    display: flex;
    justify-content: center;
    padding-top: 4px;
  }
  .lb-ghost-btn {
    padding: 7px 15px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text-secondary);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
  }
  .lb-ghost-btn:hover {
    color: var(--text);
    border-color: var(--border-strong);
    background: var(--bg-elevated);
  }

  /* ── Screen 2: Split Project Studio (Chat + Live Preview) ───────────── */
  .st-shell {
    height: calc(100dvh - var(--header-h));
    display: grid;
    grid-template-columns: minmax(340px, 415px) 1fr;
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
    padding: 10px 14px;
    border-bottom: 1px solid var(--border);
    display: flex;
    align-items: center;
    gap: 10px;
    flex-shrink: 0;
  }
  .st-back-btn {
    padding: 5px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    font-size: 12px;
    font-weight: 500;
    cursor: pointer;
    white-space: nowrap;
  }
  .st-back-btn:hover {
    color: var(--text);
    border-color: var(--border-strong);
  }
  .st-proj-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 15px;
    font-weight: 600;
    color: var(--text);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    flex: 1;
  }

  .st-feed {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    padding: 16px 14px;
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .st-bubble-user {
    align-self: flex-end;
    max-width: 90%;
    padding: 10px 13px;
    border-radius: var(--radius);
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    color: var(--text);
    font-size: 13.5px;
    line-height: 1.5;
  }
  .st-card {
    padding: 15px;
    border-radius: var(--radius);
    background: var(--bg);
    border: 1px solid var(--border);
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .st-card-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 15px;
    font-weight: 600;
    color: var(--text);
    line-height: 1.35;
  }
  .st-card-sub {
    margin: 0;
    font-size: 13px;
    line-height: 1.5;
    color: var(--text-secondary);
  }
  .st-quick-actions {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-primary-btn {
    min-height: 40px;
    padding: 8px 16px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--accent);
    background: var(--accent);
    color: var(--on-accent);
    font-size: 13.5px;
    font-weight: 600;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
  }
  .st-primary-btn:hover:not(:disabled) {
    opacity: 0.92;
  }
  .st-primary-btn:disabled {
    opacity: 0.55;
    cursor: wait;
  }
  .st-secondary-btn {
    min-height: 36px;
    padding: 6px 13px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border-strong);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 12.5px;
    font-weight: 500;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
  }
  .st-secondary-btn:hover:not(:disabled) {
    border-color: var(--accent);
    background: var(--bg-elevated);
  }

  .st-progress-row {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .st-progress-meta {
    display: flex;
    align-items: center;
    justify-content: space-between;
    font-size: 12px;
    font-weight: 500;
    color: var(--text-secondary);
  }
  .st-progress-track {
    height: 6px;
    border-radius: 999px;
    background: var(--bg-elevated);
    overflow: hidden;
  }
  .st-progress-fill {
    height: 100%;
    border-radius: 999px;
    background: var(--accent);
    transition: width 0.35s ease;
  }

  .st-steps {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-wave-history {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-wave-item {
    border: 1px solid var(--border);
    border-radius: var(--radius);
    background: var(--bg);
    padding: 11px 13px;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-wave-top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .st-wave-badge {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    padding: 2px 8px;
    border-radius: 999px;
    background: var(--tone-ok-bg);
    border: 1px solid var(--tone-ok-border);
    color: var(--success);
    font-size: 11px;
    font-weight: 600;
  }
  .st-wave-title {
    font-family: var(--font-display);
    font-size: 13.5px;
    font-weight: 600;
    color: var(--text);
  }
  .st-wave-ship-bar {
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .st-ship-btn {
    padding: 5px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border-strong);
    background: var(--bg-surface);
    color: var(--text);
    font-size: 11.5px;
    font-weight: 600;
    cursor: pointer;
    text-decoration: none;
    display: inline-flex;
    align-items: center;
    gap: 4px;
  }
  .st-ship-btn:hover:not(:disabled) {
    border-color: var(--accent);
    color: var(--accent);
  }
  .st-ship-btn.primary {
    background: var(--accent-dim);
    border-color: var(--accent);
    color: var(--accent);
  }
  .st-ship-btn:disabled {
    opacity: 0.55;
    cursor: wait;
  }
  .st-autopilot-box {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px 11px;
    border-radius: var(--radius-sm);
    background: var(--bg-surface);
    border: 1px solid var(--border);
  }
  .st-autopilot-lbl {
    font-size: 11.5px;
    font-weight: 600;
    color: var(--text-secondary);
  }
  .st-autopilot-pills {
    display: flex;
    gap: 6px;
    flex-wrap: wrap;
  }
  .st-auto-pill {
    flex: 1;
    min-width: 88px;
    padding: 6px 9px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    font-size: 11.5px;
    font-weight: 600;
    cursor: pointer;
    text-align: center;
  }
  .st-auto-pill:hover {
    color: var(--text);
    border-color: var(--border-strong);
  }
  .st-auto-pill.active {
    background: var(--accent-dim);
    border-color: var(--accent);
    color: var(--accent);
  }
  .st-horizon-grid {
    display: flex;
    flex-direction: column;
    gap: 7px;
  }
  .st-horizon-btn {
    text-align: left;
    padding: 10px 12px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text);
    cursor: pointer;
    display: flex;
    flex-direction: column;
    gap: 2px;
    transition: border-color 0.14s, background 0.14s;
  }
  .st-horizon-btn:hover:not(:disabled) {
    border-color: var(--accent);
    background: var(--bg-elevated);
  }
  .st-horizon-title {
    font-size: 12.5px;
    font-weight: 600;
    color: var(--text);
  }
  .st-horizon-sub {
    font-size: 11.5px;
    color: var(--text-secondary);
    line-height: 1.4;
  }
  .st-step {
    padding: 10px 11px;
    border-radius: var(--radius-sm);
    background: var(--bg-surface);
    border: 1px solid var(--border);
    display: flex;
    align-items: flex-start;
    gap: 10px;
  }
  .st-step.active {
    border-color: var(--accent);
    background: var(--accent-dim);
  }
  .st-step.failed {
    border-color: var(--tone-err-border);
    background: var(--tone-err-bg);
  }
  .st-step.disabled {
    opacity: 0.52;
  }
  .st-step-icon {
    width: 20px;
    height: 20px;
    border-radius: 999px;
    border: 1px solid var(--border-strong);
    background: var(--bg-elevated);
    color: var(--text-secondary);
    font-size: 11px;
    font-weight: 700;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
    margin-top: 1px;
  }
  .st-step-icon.done {
    background: var(--tone-ok-bg);
    border-color: var(--tone-ok-border);
    color: var(--success);
  }
  .st-step-icon.active {
    background: var(--accent);
    border-color: var(--accent);
    color: var(--on-accent);
  }
  .st-step-icon.failed {
    background: var(--tone-err-bg);
    border-color: var(--tone-err-border);
    color: var(--error);
  }
  .st-step-check {
    width: 16px;
    height: 16px;
    margin-top: 2px;
    accent-color: var(--accent);
    cursor: pointer;
    flex-shrink: 0;
  }
  .st-step-body {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 3px;
  }
  .st-step-title {
    font-size: 13px;
    font-weight: 600;
    color: var(--text);
    line-height: 1.35;
  }
  .st-step-desc {
    font-size: 12px;
    color: var(--text-secondary);
    line-height: 1.45;
  }
  .st-step-err {
    font-size: 11.5px;
    color: var(--error);
    margin-top: 3px;
  }
  .st-step-btns {
    display: flex;
    gap: 6px;
    margin-top: 6px;
  }
  .st-plan-cta-row {
    display: flex;
    align-items: center;
    gap: 8px;
    padding-top: 4px;
  }
  .st-plan-cta-row .st-primary-btn {
    flex: 1;
  }
  .st-text-link {
    background: none;
    border: none;
    padding: 4px 8px;
    color: var(--text-secondary);
    font-size: 12px;
    cursor: pointer;
  }
  .st-text-link:hover {
    color: var(--text);
    text-decoration: underline;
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
  .st-question-title {
    font-size: 12.5px;
    font-weight: 600;
    color: var(--warn);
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

  .st-log-details {
    font-size: 12px;
    color: var(--text-secondary);
  }
  .st-log-details summary {
    cursor: pointer;
    user-select: none;
    font-weight: 500;
  }
  .st-log-pre {
    margin-top: 6px;
    padding: 8px 10px;
    border-radius: var(--radius-sm);
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 11px;
    line-height: 1.45;
    max-height: 140px;
    overflow-y: auto;
    white-space: pre-wrap;
    word-break: break-word;
  }

  .st-composer {
    padding: 12px 14px;
    border-top: 1px solid var(--border);
    background: var(--bg-surface);
    display: flex;
    flex-direction: column;
    gap: 8px;
    flex-shrink: 0;
  }
  .st-chat-box {
    border: 1px solid var(--border-strong);
    border-radius: var(--radius);
    background: var(--bg);
    padding: 10px 12px 8px;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .st-chat-box:focus-within {
    border-color: var(--accent);
  }
  .st-chat-input {
    width: 100%;
    min-height: 44px;
    max-height: 130px;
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
  .st-chat-hint {
    font-size: 11.5px;
    color: var(--text-secondary);
  }
  .st-send-btn {
    min-height: 40px;
    padding: 0 16px;
    border-radius: 999px;
    border: 1px solid var(--accent);
    background: var(--accent);
    color: var(--on-accent);
    font-size: 12.5px;
    font-weight: 600;
    cursor: pointer;
  }
  .st-send-btn:disabled {
    opacity: 0.55;
    cursor: wait;
  }

  /* ── Right Pane: Live App Preview & Changes ─────────────────────────── */
  .st-right {
    display: flex;
    flex-direction: column;
    min-width: 0;
    min-height: 0;
    background: var(--bg);
  }
  .st-right-hdr {
    padding: 8px 14px;
    border-bottom: 1px solid var(--border);
    background: var(--bg-surface);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    flex-shrink: 0;
  }
  .st-seg {
    display: inline-flex;
    padding: 2px;
    border-radius: var(--radius-sm);
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    gap: 2px;
  }
  .st-seg-btn {
    padding: 4px 11px;
    border: none;
    border-radius: 4px;
    background: transparent;
    color: var(--text-secondary);
    font-size: 12px;
    font-weight: 600;
    cursor: pointer;
  }
  .st-seg-btn.active {
    background: var(--bg-surface);
    color: var(--text);
    box-shadow: var(--shadow-card);
  }
  .st-right-tools {
    display: inline-flex;
    align-items: center;
    gap: 8px;
  }
  .st-tool-btn {
    padding: 4px 10px;
    border-radius: var(--radius-sm);
    border: 1px solid var(--border);
    background: var(--bg-surface);
    color: var(--text-secondary);
    font-size: 12px;
    font-weight: 500;
    text-decoration: none;
    cursor: pointer;
  }
  .st-tool-btn:hover {
    color: var(--text);
    border-color: var(--border-strong);
    background: var(--bg-elevated);
  }

  .st-canvas {
    flex: 1;
    min-height: 0;
    display: flex;
    align-items: stretch;
    justify-content: center;
    padding: 14px;
    overflow: auto;
  }
  .st-frame-wrap {
    width: 100%;
    height: 100%;
    border-radius: var(--radius);
    border: 1px solid var(--border-strong);
    background: var(--bg-surface);
    box-shadow: var(--shadow-card);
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
    max-width: 520px;
    margin: auto;
    padding: 32px 28px;
    border-radius: var(--radius);
    background: var(--bg-surface);
    border: 1px solid var(--border);
    box-shadow: var(--shadow-card);
    text-align: center;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 14px;
  }
  .st-pulse-orb {
    width: 44px;
    height: 44px;
    border-radius: 999px;
    background: var(--accent-dim);
    border: 1px solid var(--accent);
    color: var(--accent);
    display: inline-flex;
    align-items: center;
    justify-content: center;
    font-size: 18px;
    font-weight: 700;
  }
  .st-placeholder-title {
    margin: 0;
    font-family: var(--font-display);
    font-size: 19px;
    font-weight: 600;
    color: var(--text);
  }
  .st-placeholder-desc {
    margin: 0;
    font-size: 13.5px;
    line-height: 1.55;
    color: var(--text-secondary);
  }
  .st-readme-box {
    width: 100%;
    text-align: left;
    padding: 12px 14px;
    border-radius: var(--radius-sm);
    background: var(--bg);
    border: 1px solid var(--border);
    font-size: 12.5px;
    line-height: 1.5;
    color: var(--text-secondary);
    max-height: 150px;
    overflow-y: auto;
    white-space: pre-wrap;
  }

  .st-changes-pane {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    padding: 20px 24px;
    display: flex;
    flex-direction: column;
    gap: 18px;
  }
  .st-changes-card {
    padding: 16px;
    border-radius: var(--radius);
    background: var(--bg-surface);
    border: 1px solid var(--border);
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .st-file-chips {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .st-file-chip {
    padding: 4px 10px;
    border-radius: 999px;
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    font-family: var(--font-mono);
    font-size: 11.5px;
    color: var(--text);
  }
  .st-commit-list {
    display: flex;
    flex-direction: column;
    gap: 6px;
    font-family: var(--font-mono);
    font-size: 12px;
    color: var(--text-secondary);
  }

  @media (max-width: 860px) {
    .lb-home { padding: 28px 16px 52px; gap: 26px; }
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
    chip: 'Habit tracker with streaks',
    vision:
      'Build a clean, encouraging daily habit tracker web app with streak counters, one-click daily check-ins, a weekly completion chart, and local persistence.',
  },
  {
    chip: 'Personal budget dashboard',
    vision:
      'Build a calm personal budget and expense tracker web app with category spending cards, monthly budget progress bars, quick add-expense form, and instant filtering.',
  },
  {
    chip: 'Reading list & notes app',
    vision:
      'Build a reading list and book notes web app where I can track books I am reading, save favorite quotes and takeaways, rate finished books, and filter by tag.',
  },
  {
    chip: 'Pomodoro focus timer',
    vision:
      'Build a minimalist Pomodoro focus timer and task session log web app with customizable focus/break intervals, ambient session progress ring, and daily focus history.',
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

  // Lovable-Simple Builder Home & Split Studio state
  #studioProjectPath = null;
  #projectSearch = '';
  #showAllProjects = false;
  #studioRightTab = 'preview';
  #previewViewport = 'desktop';
  #mobilePane = 'chat';
  #selectedWaveSpan = 1;
  #projectInfo = null;
  #devPreviewUrl = '';
  #lastPreviewSig = '';
  #previewBust = Date.now();
  #discoveredRepos = [];
  #missions = [];
  #repoCtx = null;

  constructor() {
    super();
    this.#shadow = this.attachShadow({ mode: 'open' });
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
        this.#closeStudio();
      }
    };
    document.addEventListener('chump:ui-mode-changed', this.#modeListener);
    document.addEventListener('chump:repo-changed', this.#repoListener);
    document.addEventListener('chump:studio-home', this.#homeListener);
  }

  disconnectedCallback() {
    if (this.#pollTimer) clearInterval(this.#pollTimer);
    if (this.#modeListener) document.removeEventListener('chump:ui-mode-changed', this.#modeListener);
    if (this.#repoListener) document.removeEventListener('chump:repo-changed', this.#repoListener);
    if (this.#homeListener) document.removeEventListener('chump:studio-home', this.#homeListener);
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
    const anyRunning = this.#missions.some((m) => m.is_running || m.status === 'running');
    const intervalMs = anyRunning ? 3_500 : 12_000;
    this.#pollTimer = setInterval(() => this.#refreshSimple(), intervalMs);
  }

  #openStudio(repoPath) {
    if (!repoPath) return;
    this.#studioProjectPath = repoPath;
    this.#studioRightTab = 'preview';
    this.#mobilePane = 'chat';
    this.#projectInfo = null;
    this.#devPreviewUrl = '';
    this.#lastPreviewSig = '';
    this.#previewBust = Date.now();
    try {
      const u = new URL(location.href);
      u.searchParams.set('project', repoPath);
      history.replaceState(null, '', u.toString());
    } catch {}
    this.#renderSimpleCurrentScreen();
    this.#refreshSimple();
  }

  #closeStudio() {
    this.#studioProjectPath = null;
    this.#projectInfo = null;
    this.#devPreviewUrl = '';
    this.#lastPreviewSig = '';
    try {
      const u = new URL(location.href);
      u.searchParams.delete('project');
      history.replaceState(null, '', u.toString());
    } catch {}
    this.#renderSimpleCurrentScreen();
    this.#refreshSimple();
  }

  #renderSimpleCurrentScreen() {
    if (this.#studioProjectPath) {
      this.#renderStudioShell();
    } else {
      this.#renderHomeShell();
    }
  }

  /* ── Screen 1: Clean Lovable Builder Home ───────────────────────────── */
  #renderHomeShell() {
    this.#shadow.innerHTML = `
      <style>${CSS}</style>
      <div class="lb-home" data-screen="home" role="region" aria-label="Chump Builder Home">
        <header class="lb-hero">
          <h1 class="lb-hero-title">What do you want to build?</h1>
          <p class="lb-hero-sub">
            Describe an app or an idea in plain English — Chump plans the steps and builds it for you.
          </p>
        </header>

        <section class="lb-composer-wrap" aria-label="Describe your project">
          <form class="lb-composer-card" id="lb-home-form">
            <textarea
              id="msg-input"
              class="lb-prompt-input"
              rows="3"
              placeholder="Build a habit tracker with daily streaks and a weekly progress chart…"
              aria-label="What do you want to build?"></textarea>
            <div class="lb-composer-bar">
              <div class="lb-target-wrap">
                <select id="lb-target-select" class="lb-target-select" aria-label="Where to build">
                  <option value="__new__">✦ Start a brand-new app</option>
                </select>
              </div>
              <div class="lb-composer-right">
                <span class="lb-feedback" id="lb-home-feedback" aria-live="polite"></span>
                <button type="submit" class="lb-build-btn" id="send-btn">
                  <span>Build</span>
                  <span aria-hidden="true">↑</span>
                </button>
              </div>
            </div>
          </form>

          <div class="lb-ideas-row" aria-label="Starter ideas">
            ${STARTER_IDEAS.map((item, idx) => `
              <button type="button" class="lb-idea-pill" data-idea-idx="${idx}">
                ${this.#escape(item.chip)}
              </button>
            `).join('')}
          </div>
        </section>

        <section class="lb-projects-sec" aria-label="Your Codebases">
          <div class="lb-projects-hdr">
            <h2 class="lb-projects-title">
              <span>Your Codebases</span>
              <span class="lb-count-badge" style="font-family:var(--font-mono)">~/Projects</span>
              <span class="lb-count-badge" id="lb-proj-count">0</span>
            </h2>
            <input
              type="search"
              id="lb-proj-search"
              class="lb-search-input"
              placeholder="Filter codebases…"
              aria-label="Filter codebases"
              value="${this.#escape(this.#projectSearch)}" />
          </div>
          <div class="lb-projects-grid" id="lb-projects-grid"></div>
          <div class="lb-show-more-wrap" id="lb-show-more-wrap"></div>
        </section>
      </div>
    `;

    const form = this.#shadow.getElementById('lb-home-form');
    const promptEl = this.#shadow.getElementById('msg-input');
    const targetSel = this.#shadow.getElementById('lb-target-select');
    const sendBtn = this.#shadow.getElementById('send-btn');
    const fb = this.#shadow.getElementById('lb-home-feedback');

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
      if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
        e.preventDefault();
        form?.requestSubmit();
      }
    });

    this.#shadow.getElementById('lb-proj-search')?.addEventListener('input', (e) => {
      this.#projectSearch = e.target.value || '';
      this.#renderHomeProjects();
    });

    form?.addEventListener('submit', async (e) => {
      e.preventDefault();
      const vision = (promptEl?.value || '').trim();
      if (!vision) {
        promptEl?.focus();
        return;
      }
      const targetVal = targetSel?.value || '__new__';
      const isNew = targetVal === '__new__';
      if (sendBtn) sendBtn.disabled = true;
      if (fb) {
        fb.classList.remove('err');
        fb.textContent = 'Designing your build plan…';
      }
      try {
        const res = await fetch('/api/missions/architect', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            vision,
            repo_mode: isNew ? 'new' : 'existing',
            repo_path: isNew ? null : targetVal,
            runner: 'auto',
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) {
          throw new Error(data.error || `HTTP ${res.status}`);
        }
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

  /* ── Screen 2: Split Project Studio (Co-Builder + Live App Preview) ── */
  #renderStudioShell() {
    const title = humanizeProjectName(this.#studioProjectPath);
    this.#shadow.innerHTML = `
      <style>${CSS}</style>
      <div class="st-shell" id="st-shell" data-screen="studio" data-mob-pane="${this.#escape(this.#mobilePane)}" role="region" aria-label="Project Studio">
        <div class="st-mobile-tabs">
          <button type="button" class="st-mob-tab ${this.#mobilePane === 'chat' ? 'active' : ''}" data-mob-switch="chat">Plan &amp; Chat</button>
          <button type="button" class="st-mob-tab ${this.#mobilePane === 'preview' ? 'active' : ''}" data-mob-switch="preview">Live Preview</button>
        </div>

        <aside class="st-left" aria-label="Co-Builder Plan and Chat">
          <header class="st-left-hdr">
            <button type="button" class="st-back-btn" id="st-back-btn">← All</button>
            <h1 class="st-proj-title" id="st-proj-title">${this.#escape(title)}</h1>
            <span class="lb-proj-pill" id="st-status-pill">Ready</span>
          </header>

          <div class="st-feed" id="st-feed" aria-live="polite"></div>

          <form class="st-composer" id="st-chat-form">
            <div class="st-chat-box">
              <textarea
                id="msg-input"
                class="st-chat-input"
                rows="2"
                placeholder="Ask Chump to add a feature, tweak the design, or change something…"
                aria-label="Ask Chump to build or update"></textarea>
              <div class="st-chat-bar">
                <span class="st-chat-hint" id="st-chat-feedback">Plain English · Enter to send</span>
                <button type="submit" class="st-send-btn" id="send-btn">Send ↑</button>
              </div>
            </div>
          </form>
        </aside>

        <section class="st-right" aria-label="Project Preview and Changes">
          <header class="st-right-hdr">
            <div class="st-seg" role="tablist" aria-label="Studio View">
              <button type="button" class="st-seg-btn ${this.#studioRightTab === 'preview' ? 'active' : ''}" data-right-tab="preview">Preview</button>
              <button type="button" class="st-seg-btn ${this.#studioRightTab === 'changes' ? 'active' : ''}" data-right-tab="changes">Changes &amp; Files</button>
            </div>
            <div class="st-right-tools">
              <div class="st-seg" id="st-vp-toggle" ${this.#studioRightTab === 'changes' ? 'hidden' : ''}>
                <button type="button" class="st-seg-btn ${this.#previewViewport === 'desktop' ? 'active' : ''}" data-vp="desktop">Desktop</button>
                <button type="button" class="st-seg-btn ${this.#previewViewport === 'mobile' ? 'active' : ''}" data-vp="mobile">Mobile</button>
              </div>
              <button type="button" class="st-tool-btn" id="st-refresh-preview" title="Refresh preview">↻ Refresh</button>
              <a class="st-tool-btn" id="st-open-external" href="#" target="_blank" rel="noopener" hidden>↗ Open</a>
            </div>
          </header>
          <div class="st-canvas" id="st-preview-body" ${this.#studioRightTab === 'changes' ? 'hidden' : ''}></div>
          <div class="st-changes-pane" id="st-changes-body" ${this.#studioRightTab === 'preview' ? 'hidden' : ''}></div>
        </section>
      </div>
    `;

    this.#shadow.getElementById('st-back-btn')?.addEventListener('click', () => this.#closeStudio());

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

    this.#shadow.querySelectorAll('[data-right-tab]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#studioRightTab = btn.dataset.rightTab || 'preview';
        this.#shadow.querySelectorAll('[data-right-tab]').forEach((b) => {
          b.classList.toggle('active', b.dataset.rightTab === this.#studioRightTab);
        });
        const vp = this.#shadow.getElementById('st-vp-toggle');
        const prev = this.#shadow.getElementById('st-preview-body');
        const chg = this.#shadow.getElementById('st-changes-body');
        if (vp) vp.hidden = this.#studioRightTab === 'changes';
        if (prev) prev.hidden = this.#studioRightTab === 'changes';
        if (chg) chg.hidden = this.#studioRightTab === 'preview';
        this.#renderStudioRightPane(true);
      });
    });

    this.#shadow.querySelectorAll('[data-vp]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.#previewViewport = btn.dataset.vp || 'desktop';
        this.#shadow.querySelectorAll('[data-vp]').forEach((b) => {
          b.classList.toggle('active', b.dataset.vp === this.#previewViewport);
        });
        const wrap = this.#shadow.querySelector('.st-frame-wrap');
        if (wrap) wrap.classList.toggle('mobile', this.#previewViewport === 'mobile');
      });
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
      await this.#submitStudioPrompt(prompt);
    });
  }

  async #submitStudioPrompt(prompt, autoLaunchFollowup = true) {
    const chatInput = this.#shadow.getElementById('msg-input');
    const sendBtn = this.#shadow.getElementById('send-btn');
    const hint = this.#shadow.getElementById('st-chat-feedback');
    const currentMsn = this.#currentOpenWaveForPath(this.#studioProjectPath);
    const completedWaves = this.#completedWavesForPath(this.#studioProjectPath);
    const nextWaveNum = completedWaves.length + 1;

    if (sendBtn) sendBtn.disabled = true;
    if (hint) {
      hint.textContent = currentMsn
        ? 'Adding step to current wave…'
        : `Designing Wave ${nextWaveNum} plan…`;
    }

    try {
      if (currentMsn && currentMsn.status !== 'draft') {
        const res = await fetch(`/api/missions/${encodeURIComponent(currentMsn.id)}/followup`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ message: prompt, auto_run: autoLaunchFollowup }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      } else {
        const maxWaves = nextWaveNum + Math.max(0, this.#selectedWaveSpan - 1);
        const res = await fetch('/api/missions/architect', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            vision: prompt,
            repo_mode: 'existing',
            repo_path: this.#studioProjectPath,
            runner: 'auto',
            max_waves: maxWaves,
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || !data.ok) throw new Error(data.error || `HTTP ${res.status}`);
      }
      if (chatInput) chatInput.value = '';
      if (hint) hint.textContent = 'Plain English · Enter to send';
      await this.#refreshSimple();
    } catch (err) {
      if (hint) hint.textContent = err.message || 'Request failed — try again';
    } finally {
      if (sendBtn) sendBtn.disabled = false;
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
    if (!this.isConnected || this.#currentUiMode() !== 'simple') return;

    const jsonOr = async (s, fallback) => {
      try {
        if (s && s.status === 'fulfilled' && s.value.ok) return await s.value.json();
      } catch {}
      return fallback;
    };

    const missionsDoc = await jsonOr(settled[0], {});
    const repo = await jsonOr(settled[1], {});
    this.#repoCtx = repo;
    if (Array.isArray(missionsDoc.repos) && missionsDoc.repos.length > 0) {
      this.#discoveredRepos = missionsDoc.repos;
    }
    this.#missions = Array.isArray(missionsDoc.missions) ? missionsDoc.missions : [];

    if (this.#studioProjectPath && settled[2]) {
      const info = await jsonOr(settled[2], null);
      if (info && typeof info === 'object') this.#projectInfo = info;
    }

    if (this.#studioProjectPath) {
      if (!this.#shadow.querySelector('[data-screen="studio"]')) {
        this.#renderStudioShell();
      }
      this.#renderStudioLeftFeed();
      this.#renderStudioRightPane(false);
    } else {
      if (!this.#shadow.querySelector('[data-screen="home"]')) {
        this.#renderHomeShell();
      }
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
      if (!byPath.has(p)) {
        byPath.set(p, {
          path: p,
          rawName: m.repo_name || p.split('/').pop() || 'project',
          title: humanizeProjectName(m.repo_name || p),
          mission: m,
        });
      } else {
        const entry = byPath.get(p);
        if (!entry.mission) entry.mission = m;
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
    if (!sel) return;
    const prev = sel.value || '__new__';
    const entries = this.#mergedProjectEntries();
    const opts = [
      `<option value="__new__">✦ Start a brand-new app</option>`,
      ...entries.map(
        (e) =>
          `<option value="${this.#escape(e.path)}">Repo: ${this.#escape(e.title)} (${this.#escape(e.rawName)})</option>`
      ),
    ];
    sel.innerHTML = opts.join('');
    if ([...sel.options].some((o) => o.value === prev)) {
      sel.value = prev;
    } else {
      sel.value = '__new__';
    }
  }

  #renderHomeProjects() {
    const grid = this.#shadow.getElementById('lb-projects-grid');
    const countBadge = this.#shadow.getElementById('lb-proj-count');
    const moreWrap = this.#shadow.getElementById('lb-show-more-wrap');
    if (!grid) return;

    const all = this.#mergedProjectEntries();
    if (countBadge) countBadge.textContent = String(all.length);

    const q = this.#projectSearch.trim().toLowerCase();
    const filtered = q
      ? all.filter(
          (e) =>
            e.title.toLowerCase().includes(q) ||
            e.rawName.toLowerCase().includes(q) ||
            String(e.mission?.title || '').toLowerCase().includes(q)
        )
      : all;

    const limit = q || this.#showAllProjects ? filtered.length : 9;
    const visible = filtered.slice(0, limit);

    if (!visible.length) {
      grid.innerHTML = `
        <div class="st-card">
          <p class="st-card-sub">No matching projects yet — describe an idea above to create one.</p>
        </div>
      `;
      if (moreWrap) moreWrap.innerHTML = '';
      return;
    }

    grid.innerHTML = visible
      .map((entry) => {
        const waves = this.#missionsForPath(entry.path);
        const doneCount = waves.filter((w) => w.status === 'completed').length;
        const openWave = this.#currentOpenWaveForPath(entry.path);
        const m = openWave || (waves.length ? waves[waves.length - 1] : entry.mission);
        const initial = (entry.title[0] || 'P').toUpperCase();
        let pillClass = 'repo';
        let pillText = 'git repo';
        let desc = 'Local repository · Open in Studio to plan Wave 1 or ship features.';
        if (m) {
          const wNum = m.wave_number || Math.max(1, waves.length);
          const maxW = m.max_waves || wNum;
          desc = m.title || m.summary || desc;
          if (m.is_running || m.status === 'running') {
            const total = m.enabled_steps ?? m.total_steps ?? (m.steps ? m.steps.length : 1);
            pillClass = 'running';
            pillText =
              maxW > wNum
                ? `⚡ Autopilot W${wNum}/${maxW} · ${m.completed_steps || 0}/${total}`
                : `Wave ${wNum} · ${m.completed_steps || 0}/${total}`;
          } else if (m.status === 'draft') {
            pillClass = 'draft';
            pillText = `Wave ${wNum} ready`;
          } else if (m.status === 'needs_decision') {
            pillClass = 'warn';
            pillText = 'Needs input';
          } else if (m.status === 'completed') {
            pillClass = 'done';
            pillText =
              doneCount > 1
                ? `${doneCount} waves shipped · Next →`
                : `Wave 1 shipped · Next →`;
            desc = `Latest: ${m.title} · Open to launch Wave ${doneCount + 1} or Push/PR`;
          } else if (m.status === 'failed') {
            pillClass = 'warn';
            pillText = `Wave ${wNum} paused`;
          } else if (m.status === 'paused') {
            pillClass = '';
            pillText = `Wave ${wNum} paused`;
          }
        }
        return `
          <button type="button" class="lb-proj-card" data-open-project="${this.#escape(entry.path)}">
            <div class="lb-proj-top">
              <span class="lb-proj-avatar" aria-hidden="true">${this.#escape(initial)}</span>
              <span class="lb-proj-pill ${pillClass}">${this.#escape(pillText)}</span>
            </div>
            <div class="lb-proj-name">${this.#escape(entry.title)}</div>
            <div class="lb-proj-slug">~/Projects/${this.#escape(entry.rawName)}</div>
            <div class="lb-proj-desc">${this.#escape(desc)}</div>
          </button>
        `;
      })
      .join('');

    grid.querySelectorAll('[data-open-project]').forEach((card) => {
      card.addEventListener('click', () => this.#openStudio(card.dataset.openProject));
    });

    if (moreWrap) {
      if (!q && filtered.length > 9) {
        moreWrap.innerHTML = `
          <button type="button" class="lb-ghost-btn" id="lb-toggle-all-btn">
            ${this.#showAllProjects ? 'Show fewer codebases' : `Show all ${filtered.length} codebases`}
          </button>
        `;
        moreWrap.querySelector('#lb-toggle-all-btn')?.addEventListener('click', () => {
          this.#showAllProjects = !this.#showAllProjects;
          this.#renderHomeProjects();
        });
      } else {
        moreWrap.innerHTML = '';
      }
    }
  }

  #renderStudioLeftFeed() {
    const feed = this.#shadow.getElementById('st-feed');
    const statusPill = this.#shadow.getElementById('st-status-pill');
    const projTitleEl = this.#shadow.getElementById('st-proj-title');
    if (!feed) return;

    // If the user is actively typing in the inline decision input, skip clobbering focus.
    const activeEl = this.#shadow.activeElement;
    if (activeEl && activeEl.matches && activeEl.matches('[data-decision-input]')) {
      return;
    }

    const title = humanizeProjectName(this.#studioProjectPath);
    if (projTitleEl) projTitleEl.textContent = title;

    const completedWaves = this.#completedWavesForPath(this.#studioProjectPath);
    const openWave = this.#currentOpenWaveForPath(this.#studioProjectPath);
    const nextWaveNum = completedWaves.length + 1;
    const gitSync = this.#projectInfo?.git_sync || {};

    const shippedWavesHtml = completedWaves.length
      ? `
        <div class="st-wave-history" aria-label="Shipped Waves">
          ${completedWaves
            .map((w, idx) => {
              const wNum = w.wave_number || idx + 1;
              const wSteps = Array.isArray(w.steps) ? w.steps : [];
              const remoteUrl = w.shipped_remote_url || '';
              return `
                <div class="st-wave-item">
                  <div class="st-wave-top">
                    <span class="st-wave-badge">✓ Wave ${wNum} shipped · ${wSteps.length} steps</span>
                    <div class="st-wave-ship-bar">
                      ${
                        remoteUrl
                          ? `<a class="st-ship-btn primary" href="${this.#escape(remoteUrl)}" target="_blank" rel="noopener">✓ View on GitHub ↗</a>`
                          : gitSync.can_push
                          ? `
                            <button type="button" class="st-ship-btn primary" data-ship-id="${this.#escape(w.id)}" data-ship-mode="pr">↗ Push &amp; Open PR</button>
                            <button type="button" class="st-ship-btn" data-ship-id="${this.#escape(w.id)}" data-ship-mode="push">↑ Push ${this.#escape(gitSync.branch || 'Branch')}</button>
                          `
                          : ''
                      }
                    </div>
                  </div>
                  <div class="st-wave-title">${this.#escape(w.title)}</div>
                  <details class="st-log-details">
                    <summary>View ${wSteps.length} completed milestones${gitSync.ahead_commits ? ` · ${gitSync.ahead_commits} local commit(s)` : ''}</summary>
                    <pre class="st-log-pre">${wSteps
                      .map((s, i) => `✓ ${i + 1}. ${s.title}${s.commit_sha ? ` (${s.commit_sha})` : ''}`)
                      .join('\n')}</pre>
                  </details>
                </div>
              `;
            })
            .join('')}
        </div>
      `
      : '';

    const autopilotBoxHtml = `
      <div class="st-autopilot-box">
        <span class="st-autopilot-lbl">Execution cadence</span>
        <div class="st-autopilot-pills" role="group" aria-label="Wave Autopilot">
          <button type="button" class="st-auto-pill ${this.#selectedWaveSpan === 1 ? 'active' : ''}" data-wave-span="1">1 Wave · Review</button>
          <button type="button" class="st-auto-pill ${this.#selectedWaveSpan === 3 ? 'active' : ''}" data-wave-span="3">⚡ Autopilot · 3 Waves</button>
          <button type="button" class="st-auto-pill ${this.#selectedWaveSpan === 5 ? 'active' : ''}" data-wave-span="5">⚡ Autopilot · 5 Waves</button>
        </div>
      </div>
    `;

    if (!openWave) {
      if (statusPill) {
        statusPill.className = completedWaves.length ? 'lb-proj-pill done' : 'lb-proj-pill';
        statusPill.textContent = completedWaves.length
          ? `Wave ${completedWaves.length} shipped`
          : 'Ready';
      }
      feed.innerHTML = `
        ${shippedWavesHtml}
        <div class="st-card">
          <h2 class="st-card-title">
            ${
              completedWaves.length
                ? `Wave ${nextWaveNum} — What’s next for ${this.#escape(title)}?`
                : `What should we build in ${this.#escape(title)}?`
            }
          </h2>
          <p class="st-card-sub">
            ${
              completedWaves.length
                ? 'Chump re-scans the updated codebase so each wave builds forward without repeating prior work.'
                : 'Describe a feature, redesign, or fix in the chat box below — or let Chump inspect the project and suggest a step-by-step plan.'
            }
          </p>
          ${autopilotBoxHtml}
          <div class="st-quick-actions">
            <button type="button" class="st-primary-btn" id="st-scout-btn">
              ${
                this.#selectedWaveSpan > 1
                  ? `⚡ Launch ${this.#selectedWaveSpan}-Wave Autopilot`
                  : completedWaves.length
                  ? `✨ Suggest Wave ${nextWaveNum} Plan`
                  : '✨ Suggest a Build Plan'
              }
            </button>
            ${
              !completedWaves.length
                ? `<button type="button" class="st-secondary-btn" id="st-webui-btn">🎨 Build an Interactive Web App UI</button>`
                : ''
            }
          </div>
          <div class="st-horizon-grid" aria-label="Next Wave Directions">
            <button type="button" class="st-horizon-btn" data-horizon-prompt="Inspect what is built so far and ship the highest-value next user-facing feature end-to-end with UI and automated tests.">
              <span class="st-horizon-title">🚀 Ship Next Feature Slice</span>
              <span class="st-horizon-sub">Add the highest-impact user capability missing right now</span>
            </button>
            <button type="button" class="st-horizon-btn" data-horizon-prompt="Upgrade UX, visual polish, responsive layout, empty/loading states, and keyboard ergonomics across the interface.">
              <span class="st-horizon-title">🎨 Elevate UX &amp; Polish</span>
              <span class="st-horizon-sub">Refine interactions, states, layout, and responsiveness</span>
            </button>
            <button type="button" class="st-horizon-btn" data-horizon-prompt="Audit failure paths, edge cases, performance bottlenecks, and expand automated test coverage with zero regressions.">
              <span class="st-horizon-title">🛡️ Harden Reliability &amp; Tests</span>
              <span class="st-horizon-sub">Close edge-case gaps and strengthen test verification</span>
            </button>
          </div>
        </div>
      `;
      this.#wireStudioFeedActions(feed, nextWaveNum);
      return;
    }

    const m = openWave;
    const isDraft = m.status === 'draft';
    const isRunning = m.is_running || m.status === 'running';
    const isNeedsDecision = m.status === 'needs_decision' || Boolean(m.pending_decision);
    const isFailed = m.status === 'failed';
    const isPaused = m.status === 'paused';
    const wNum = m.wave_number || nextWaveNum;
    const maxW = m.max_waves || wNum;

    const steps = Array.isArray(m.steps) ? m.steps : [];
    const enabledCount = steps.filter((s) => s.enabled !== false).length || m.total_steps || 1;

    if (statusPill) {
      statusPill.className = `lb-proj-pill ${
        isRunning ? 'running' : isDraft ? 'draft' : isNeedsDecision || isFailed ? 'warn' : ''
      }`;
      statusPill.textContent = isRunning
        ? maxW > wNum
          ? `⚡ W${wNum}/${maxW} · ${m.completed_steps || 0}/${enabledCount}`
          : `Wave ${wNum} · ${m.completed_steps || 0}/${enabledCount}`
        : isDraft
        ? `Wave ${wNum} ready`
        : isNeedsDecision
        ? 'Question'
        : isFailed
        ? 'Needs attention'
        : 'Paused';
    }

    const stepsHtml = steps
      .map((s, idx) => {
        const st = s.state || 'pending';
        const enabled = s.enabled !== false;
        if (isDraft) {
          return `
            <div class="st-step ${enabled ? '' : 'disabled'}">
              <input type="checkbox" class="st-step-check"
                     data-step-toggle="${this.#escape(s.id)}"
                     data-msn-id="${this.#escape(m.id)}"
                     ${enabled ? 'checked' : ''}
                     aria-label="Include step ${idx + 1}" />
              <div class="st-step-body">
                <div class="st-step-title">${idx + 1}. ${this.#escape(s.title)}</div>
                <div class="st-step-desc">${this.#escape(s.done_criterion || s.description || '')}</div>
              </div>
            </div>
          `;
        }
        const iconCls =
          st === 'completed' ? 'done' : st === 'in_progress' ? 'active' : st === 'failed' ? 'failed' : '';
        const iconChar =
          st === 'completed' ? '✓' : st === 'in_progress' ? '●' : st === 'failed' ? '!' : String(idx + 1);
        return `
          <div class="st-step ${st === 'in_progress' ? 'active' : st === 'failed' ? 'failed' : enabled ? '' : 'disabled'}">
            <span class="st-step-icon ${iconCls}">${iconChar}</span>
            <div class="st-step-body">
              <div class="st-step-title">${this.#escape(s.title)}</div>
              <div class="st-step-desc">
                ${
                  st === 'in_progress'
                    ? this.#escape(m.live_activity || 'Building this step now…')
                    : this.#escape(s.done_criterion || s.description || '')
                }
              </div>
              ${s.error ? `<div class="st-step-err">${this.#escape(s.error)}</div>` : ''}
              ${
                st === 'failed' && !isRunning
                  ? `<div class="st-step-btns">
                       <button type="button" class="st-secondary-btn" data-msn-action="retry_step" data-msn-id="${this.#escape(m.id)}" data-step-id="${this.#escape(s.id)}">Retry step</button>
                       <button type="button" class="st-text-link" data-msn-action="skip_step" data-msn-id="${this.#escape(m.id)}" data-step-id="${this.#escape(s.id)}">Skip</button>
                     </div>`
                  : ''
              }
            </div>
          </div>
        `;
      })
      .join('');

    const decisionHtml = m.pending_decision
      ? `
        <div class="st-question-box">
          <div class="st-question-title">Quick question before I continue:</div>
          <div class="st-step-desc">${this.#escape(m.pending_decision.question)}</div>
          <input type="text" class="st-question-input"
                 data-decision-input="${this.#escape(m.id)}"
                 placeholder="Type your preference…" />
          <button type="button" class="st-primary-btn"
                  data-msn-action="resolve_decision"
                  data-msn-id="${this.#escape(m.id)}"
                  data-step-id="${this.#escape(m.pending_decision.step_id)}">
            Answer &amp; Continue Building
          </button>
        </div>
      `
      : '';

    const logTail = Array.isArray(m.live_log_tail) && m.live_log_tail.length
      ? `
        <details class="st-log-details">
          <summary>Show build activity</summary>
          <pre class="st-log-pre">${this.#escape(m.live_log_tail.slice(-10).join('\n'))}</pre>
        </details>
      `
      : '';

    feed.innerHTML = `
      ${shippedWavesHtml}
      ${m.vision ? `<div class="st-bubble-user">${this.#escape(m.vision)}</div>` : ''}
      <div class="st-card">
        <h2 class="st-card-title">
          ${
            isDraft
              ? `Wave ${wNum} Plan: ${this.#escape(m.title)} (${enabledCount} steps)`
              : maxW > wNum
              ? `⚡ Wave ${wNum} of ${maxW}: ${this.#escape(m.title)}`
              : `Wave ${wNum}: ${this.#escape(m.title)}`
          }
        </h2>
        ${m.summary ? `<p class="st-card-sub">${this.#escape(m.summary)}</p>` : ''}

        ${
          !isDraft
            ? `
              <div class="st-progress-row">
                <div class="st-progress-meta">
                  <span>${
                    isRunning
                      ? `Building step ${Math.min((m.completed_steps || 0) + 1, enabledCount)} of ${enabledCount}…`
                      : `${m.completed_steps || 0} of ${enabledCount} steps finished`
                  }</span>
                  <span>${m.progress_pct || 0}%</span>
                </div>
                <div class="st-progress-track">
                  <div class="st-progress-fill" style="width:${Math.min(100, m.progress_pct || 0)}%"></div>
                </div>
              </div>
            `
            : ''
        }

        ${decisionHtml}

        <div class="st-steps">${stepsHtml}</div>

        ${isDraft ? autopilotBoxHtml : ''}

        ${
          isDraft
            ? `
              <div class="st-plan-cta-row">
                <button type="button" class="st-primary-btn" data-launch-id="${this.#escape(m.id)}" data-wave-num="${wNum}">
                  ${
                    this.#selectedWaveSpan > 1
                      ? `⚡ Start Building (${this.#selectedWaveSpan} Waves)`
                      : '▶ Start Building'
                  }
                </button>
                <button type="button" class="st-text-link" data-discard-id="${this.#escape(m.id)}">
                  Discard
                </button>
              </div>
            `
            : `
              <div class="st-plan-cta-row">
                ${
                  isRunning
                    ? `<button type="button" class="st-secondary-btn" data-msn-action="pause" data-msn-id="${this.#escape(m.id)}">Pause</button>`
                    : ''
                }
                ${
                  isRunning && maxW <= wNum
                    ? `<button type="button" class="st-secondary-btn" data-enable-autopilot="${this.#escape(m.id)}" data-target-max="${wNum + 2}">⚡ Keep Shipping (+2 Waves)</button>`
                    : ''
                }
                ${
                  isPaused || isFailed
                    ? `<button type="button" class="st-primary-btn" data-msn-action="resume" data-msn-id="${this.#escape(m.id)}">▶ Continue Building</button>`
                    : ''
                }
              </div>
            `
        }

        ${logTail}
      </div>
    `;

    this.#wireStudioFeedActions(feed, wNum);
  }

  #wireStudioFeedActions(feed, baseWaveNum = 1) {
    const title = humanizeProjectName(this.#studioProjectPath);

    feed.querySelectorAll('[data-wave-span]').forEach((pill) => {
      pill.addEventListener('click', () => {
        this.#selectedWaveSpan = Number(pill.dataset.waveSpan) || 1;
        this.#renderStudioLeftFeed();
      });
    });

    feed.querySelector('#st-scout-btn')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      const autoLaunch = this.#selectedWaveSpan > 1;
      const maxWaves = baseWaveNum + Math.max(0, this.#selectedWaveSpan - 1);
      btn.textContent = autoLaunch
        ? `Architecting & launching ${this.#selectedWaveSpan}-wave autopilot…`
        : `Designing Wave ${baseWaveNum} plan…`;
      try {
        const res = await fetch('/api/missions/architect', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({
            vision: '',
            repo_mode: 'existing',
            repo_path: this.#studioProjectPath,
            runner: 'auto',
            max_waves: maxWaves,
          }),
        });
        const data = await res.json().catch(() => ({}));
        if (autoLaunch && res.ok && data.ok && data.mission?.id) {
          await fetch(`/api/missions/${encodeURIComponent(data.mission.id)}/launch`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({ max_waves: maxWaves }),
          }).catch(() => {});
        }
      } catch {}
      await this.#refreshSimple();
    });

    feed.querySelector('#st-webui-btn')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = 'Planning interactive web UI…';
      await this.#submitStudioPrompt(
        `Create a clean, modern interactive web UI (index.html, styles, and JavaScript) for ${title} so it can be used and previewed visually right in the browser.`,
        false
      );
    });

    feed.querySelectorAll('[data-horizon-prompt]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const prompt = btn.dataset.horizonPrompt || '';
        if (!prompt) return;
        btn.disabled = true;
        const maxWaves = baseWaveNum + Math.max(0, this.#selectedWaveSpan - 1);
        try {
          const res = await fetch('/api/missions/architect', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({
              vision: prompt,
              repo_mode: 'existing',
              repo_path: this.#studioProjectPath,
              runner: 'auto',
              max_waves: maxWaves,
            }),
          });
          const data = await res.json().catch(() => ({}));
          if (this.#selectedWaveSpan > 1 && res.ok && data.ok && data.mission?.id) {
            await fetch(`/api/missions/${encodeURIComponent(data.mission.id)}/launch`, {
              method: 'POST',
              headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
              body: JSON.stringify({ max_waves: maxWaves }),
            }).catch(() => {});
          }
        } catch {}
        await this.#refreshSimple();
      });
    });

    feed.querySelectorAll('[data-ship-id]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const msnId = btn.dataset.shipId;
        const mode = btn.dataset.shipMode || 'pr';
        if (!msnId) return;
        const origLabel = btn.textContent;
        btn.disabled = true;
        btn.textContent = mode === 'pr' ? 'Opening PR…' : 'Pushing…';
        try {
          const res = await fetch(`/api/missions/${encodeURIComponent(msnId)}/ship`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
            body: JSON.stringify({ mode }),
          });
          const data = await res.json().catch(() => ({}));
          if (res.ok && data.ok && data.url && data.url.startsWith('http')) {
            window.open(data.url, '_blank', 'noopener');
          } else if (!res.ok) {
            btn.textContent = data.error || 'Push failed';
            setTimeout(() => {
              btn.textContent = origLabel;
              btn.disabled = false;
            }, 3500);
            return;
          }
        } catch {
          btn.textContent = 'Push failed';
          btn.disabled = false;
          return;
        }
        await this.#refreshSimple();
      });
    });

    feed.querySelectorAll('[data-enable-autopilot]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const msnId = btn.dataset.enableAutopilot;
        const targetMax = Number(btn.dataset.targetMax) || 3;
        if (!msnId) return;
        btn.disabled = true;
        await fetch(`/api/missions/${encodeURIComponent(msnId)}`, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': 'pwa' },
          body: JSON.stringify({ max_waves: targetMax }),
        }).catch(() => {});
        await this.#refreshSimple();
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
        const maxWaves = wNum + Math.max(0, this.#selectedWaveSpan - 1);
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
    const openExt = this.#shadow.getElementById('st-open-external');
    if (!previewBody || !changesBody) return;

    const info = this.#projectInfo || {};
    const m = this.#activeMissionForPath(this.#studioProjectPath);
    const liveUrl = this.#devPreviewUrl || (info.has_web_preview && info.preview_url ? info.preview_url : '');

    if (openExt) {
      if (liveUrl) {
        openExt.href = liveUrl;
        openExt.hidden = false;
      } else {
        openExt.hidden = true;
      }
    }

    // Render Changes & Files tab content cleanly
    const files = Array.isArray(info.files) ? info.files : [];
    const commits = Array.isArray(info.recent_commits) ? info.recent_commits : [];
    changesBody.innerHTML = `
      <div class="st-changes-card">
        <h3 class="st-card-title">Recent Updates</h3>
        ${
          commits.length
            ? `<div class="st-commit-list">${commits
                .map((c) => {
                  const text =
                    typeof c === 'string'
                      ? c
                      : `${c.subject || 'Update'}${c.rel_time ? ` · ${c.rel_time}` : ''}`;
                  return `<div>• ${this.#escape(text)}</div>`;
                })
                .join('')}</div>`
            : `<p class="st-card-sub">No updates recorded yet — start building on the left to see milestones land here.</p>`
        }
      </div>
      <div class="st-changes-card">
        <h3 class="st-card-title">Project Files</h3>
        ${
          files.length
            ? `<div class="st-file-chips">${files
                .map((f) => `<span class="st-file-chip">${this.#escape(f)}</span>`)
                .join('')}</div>`
            : `<p class="st-card-sub">Files will appear here as Chump creates your project.</p>`
        }
      </div>
      ${
        m && !m.is_running && m.status !== 'running'
          ? `
            <div class="st-changes-card">
              <h3 class="st-card-title">Plan Controls</h3>
              <div>
                <button type="button" class="st-secondary-btn" id="st-archive-msn-btn">
                  Start Fresh Plan
                </button>
              </div>
            </div>
          `
          : ''
      }
    `;
    changesBody.querySelector('#st-archive-msn-btn')?.addEventListener('click', async () => {
      if (!m) return;
      await fetch(`/api/missions/${encodeURIComponent(m.id)}`, {
        method: 'DELETE',
        headers: { 'X-CSRF-Token': 'pwa' },
      }).catch(() => {});
      await this.#refreshSimple();
    });

    // Avoid reloading an active iframe unless completed_steps, preview URL, or status changed!
    const completedSteps = m?.completed_steps || 0;
    const mStatus = m?.status || 'idle';
    const sig = `${liveUrl}|${completedSteps}|${Boolean(info.has_dev_script)}|${mStatus}|${this.#previewBust}`;
    if (!forceRender && sig === this.#lastPreviewSig) {
      return;
    }
    if (liveUrl && this.#lastPreviewSig && !this.#lastPreviewSig.startsWith(`${liveUrl}|${completedSteps}|`)) {
      this.#previewBust = Date.now();
    }
    this.#lastPreviewSig = sig;

    if (liveUrl) {
      const sep = liveUrl.includes('?') ? '&' : '?';
      const busted = `${liveUrl}${sep}v=${this.#previewBust}`;
      previewBody.innerHTML = `
        <div class="st-frame-wrap ${this.#previewViewport === 'mobile' ? 'mobile' : ''}">
          <iframe class="st-preview-iframe" src="${this.#escape(busted)}" title="Live App Preview"></iframe>
        </div>
      `;
      return;
    }

    if (info.has_dev_script) {
      previewBody.innerHTML = `
        <div class="st-placeholder">
          <span class="st-pulse-orb" aria-hidden="true">▶</span>
          <h3 class="st-placeholder-title">Live App Server Available</h3>
          <p class="st-placeholder-desc">
            Start this project’s local web server to interact with the live app right inside Studio.
          </p>
          <button type="button" class="st-primary-btn" id="st-start-dev-btn">
            ▶ Start Live Preview
          </button>
        </div>
      `;
      previewBody.querySelector('#st-start-dev-btn')?.addEventListener('click', async (e) => {
        const btn = e.currentTarget;
        btn.disabled = true;
        btn.textContent = 'Starting live preview…';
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
            btn.textContent = data.error || 'Could not start preview';
            btn.disabled = false;
          }
        } catch {
          btn.textContent = 'Could not start preview';
          btn.disabled = false;
        }
      });
      return;
    }

    if (m && (m.is_running || m.status === 'running' || m.status === 'draft')) {
      const isDraft = m.status === 'draft';
      previewBody.innerHTML = `
        <div class="st-placeholder">
          <span class="st-pulse-orb" aria-hidden="true">✦</span>
          <h3 class="st-placeholder-title">
            ${isDraft ? 'Ready to build your live preview' : 'Crafting your live app…'}
          </h3>
          <p class="st-placeholder-desc">
            ${
              isDraft
                ? 'Click "Start Building" on the left — your interactive app preview will appear right here as soon as Step 1 finishes.'
                : this.#escape(
                    m.live_activity ||
                      'Building Step 1 now — your live preview will light up here automatically.'
                  )
            }
          </p>
        </div>
      `;
      return;
    }

    const title = humanizeProjectName(this.#studioProjectPath);
    const excerpt = String(info.readme_excerpt || '').trim();
    previewBody.innerHTML = `
      <div class="st-placeholder">
        <span class="st-pulse-orb" aria-hidden="true">${this.#escape((title[0] || 'P').toUpperCase())}</span>
        <h3 class="st-placeholder-title">${this.#escape(title)}</h3>
        <p class="st-placeholder-desc">
          This project doesn’t have a visual web interface yet — you can add one in a single click or ask for any feature on the left.
        </p>
        ${excerpt ? `<div class="st-readme-box">${this.#escape(excerpt)}</div>` : ''}
        <button type="button" class="st-primary-btn" id="st-build-ui-cta">
          ✨ Build an Interactive Web UI
        </button>
      </div>
    `;
    previewBody.querySelector('#st-build-ui-cta')?.addEventListener('click', async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = 'Designing web UI plan…';
      await this.#submitStudioPrompt(
        `Create a clean, modern interactive web UI (index.html, styles, and JavaScript) for ${title} so it can be used visually right in the browser.`,
        false
      );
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
