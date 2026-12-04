#!/usr/bin/env bash
# scripts/ci/test-product-378-mission-studio.sh — PRODUCT-378
#
# Structural & parse verification for the Lovable-Simple Builder Home &
# Split Project Studio (/api/missions + /v2/ Mission Studio).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MISSIONS_RS="${REPO_ROOT}/src/routes/missions.rs"
WEB_SERVER="${REPO_ROOT}/src/web_server.rs"
COCKPIT_JS="${REPO_ROOT}/web/v2/cockpit.js"

ok()   { echo "  [ok] $*"; }
fail() { echo "  [FAIL] $*" >&2; exit 1; }

echo "[test-product-378-mission-studio] PRODUCT-378 — Builder Home & Project Studio"

[[ -f "$MISSIONS_RS" ]] || fail "missing src/routes/missions.rs"
[[ -f "$WEB_SERVER" ]]  || fail "missing src/web_server.rs"
[[ -f "$COCKPIT_JS" ]]  || fail "missing web/v2/cockpit.js"

grep -q "FileBackedMissionStore" "$MISSIONS_RS" || fail "missions.rs must reuse chump_coord::mission::FileBackedMissionStore"
grep -q "check_l1_missions" "$MISSIONS_RS"      || fail "missions.rs must reuse standard_missions::check_l1_missions"
grep -q "build_provider" "$MISSIONS_RS"         || fail "missions.rs must route LLM calls through provider_cascade::build_provider"
grep -q "ensure_greenfield_repo_initialized" "$MISSIONS_RS" || fail "missions.rs missing greenfield repo init"
grep -q "derive_slug_from_vision" "$MISSIONS_RS" || fail "missions.rs missing auto project slug derivation"
ok "missions.rs reuses FileBackedMissionStore, check_l1_missions, ProviderCascade, and slug derivation"

grep -q '"/api/missions"' "$WEB_SERVER"           || fail "missing /api/missions route"
grep -q '"/api/missions/architect"' "$WEB_SERVER" || fail "missing /api/missions/architect route"
grep -q '"/api/missions/{id}/launch"' "$WEB_SERVER"  || fail "missing /api/missions/{id}/launch route"
grep -q '"/api/missions/{id}/control"' "$WEB_SERVER" || fail "missing /api/missions/{id}/control route"
grep -q '"/api/missions/{id}/followup"' "$WEB_SERVER" || fail "missing /api/missions/{id}/followup route"
grep -q '"/api/missions/project-info"' "$WEB_SERVER"  || fail "missing /api/missions/project-info route"
grep -q '"/api/missions/file"' "$WEB_SERVER"          || fail "missing /api/missions/file route (PRODUCT-422)"
grep -q '"/api/missions/diff"' "$WEB_SERVER"          || fail "missing /api/missions/diff route (PRODUCT-422)"
grep -q '"/api/missions/rollback"' "$WEB_SERVER"      || fail "missing /api/missions/rollback route (PRODUCT-422)"
grep -q '"/api/missions/secrets"' "$WEB_SERVER"       || fail "missing /api/missions/secrets route (PRODUCT-423)"
grep -q '"/api/missions/qa-run"' "$WEB_SERVER"        || fail "missing /api/missions/qa-run route (PRODUCT-423)"
grep -q '"/api/missions/artifact/{repo}/{file}"' "$WEB_SERVER" || fail "missing /api/missions/artifact route (PRODUCT-423)"
grep -q '"/api/missions/feedback"' "$WEB_SERVER"      || fail "missing /api/missions/feedback route (PRODUCT-423)"
grep -q '"/api/missions/ask"' "$WEB_SERVER"           || fail "missing /api/missions/ask route (PRODUCT-424)"
grep -q '"/api/missions/blueprint/{id}"' "$WEB_SERVER" || fail "missing /api/missions/blueprint/{id} route"
grep -q '"/api/missions/publish"' "$WEB_SERVER"        || fail "missing /api/missions/publish route"
grep -q '"/api/missions/export-zip"' "$WEB_SERVER"     || fail "missing /api/missions/export-zip route"
grep -Fq '"/api/missions/preview-static/{repo}/{*rest}"' "$WEB_SERVER" || fail "missing /api/missions/preview-static route"
grep -q "synthesize_plan_and_blueprint" "$MISSIONS_RS" || fail "missions.rs missing concurrent Blueprint + Steel-Thread synthesis"
grep -q "ensure_qa_security_audit_step" "$MISSIONS_RS" || fail "missions.rs missing automatic QA & Security Auditor step (PRODUCT-422)"
grep -q "ensure_l3_design_critic_step" "$MISSIONS_RS"  || fail "missions.rs missing automatic L3 Design Critic pass (EFFECTIVE-358)"
grep -q "resolve_harness_ladder" "$MISSIONS_RS"        || fail "missions.rs missing multi-harness automatic failover ladder (PRODUCT-422)"
grep -q "scan_worktree_for_secrets" "$MISSIONS_RS"     || fail "missions.rs missing secret-leak verification gate (PRODUCT-422)"
grep -q "rollback_project_to_sha" "$MISSIONS_RS"       || fail "missions.rs missing safe checkpoint rollback (PRODUCT-422)"
grep -q "vercel_preview" "$MISSIONS_RS"                || fail "missions.rs missing Vercel preview cloud publish mode"
grep -q "develop_step_in_worktree" "$MISSIONS_RS"      || fail "missions.rs missing parallel worktree brick builder"
ok "all /api/missions Studio, Failover, QA/Security, Rollback, Blueprint & Live Preview routes registered"

grep -q "What do you want to build?" "$COCKPIT_JS" || fail "cockpit.js missing Builder Home headline"
grep -q "Start Building" "$COCKPIT_JS"             || fail "cockpit.js missing 1-click Start Building CTA"
grep -q "Suggest a Build Plan" "$COCKPIT_JS"       || fail "cockpit.js missing Suggest a Build Plan CTA"
grep -q "st-preview-iframe" "$COCKPIT_JS"          || fail "cockpit.js missing Live App Preview iframe"
grep -q "Interactive Blueprint" "$COCKPIT_JS"      || fail "cockpit.js missing ephemeral Blueprint iframe"
grep -q "Create Private GitHub Repo" "$COCKPIT_JS" || fail "cockpit.js missing GitHub repo creation publish option"
grep -q "Deploy Live Preview (Vercel)" "$COCKPIT_JS" || fail "cockpit.js missing Vercel cloud preview publish option"
grep -q "Publish Release" "$COCKPIT_JS"            || fail "cockpit.js missing semver Release publish option"
grep -q "st-team-strip" "$COCKPIT_JS"              || fail "cockpit.js missing Live Autonomous Team Roster strip (PRODUCT-422)"
grep -q "st-ship-brief" "$COCKPIT_JS"              || fail "cockpit.js missing Executive Ship Brief card (PRODUCT-422)"
grep -q "Auto-Fix App Crash" "$COCKPIT_JS"         || fail "cockpit.js missing 1-click Auto-Fix App Crash banner (PRODUCT-422)"
grep -q "Watch team work" "$COCKPIT_JS"            || fail "cockpit.js missing Watch team work live activity drawer (PRODUCT-422)"
grep -q "Confirm Restore?" "$COCKPIT_JS"           || fail "cockpit.js missing inline Checkpoint Restore confirmation (PRODUCT-422)"
grep -q "Run Browser QA" "$COCKPIT_JS"             || fail "cockpit.js missing Browser QA + Screenshots trigger (PRODUCT-423)"
grep -q "Save Secret" "$COCKPIT_JS"                || fail "cockpit.js missing Studio Secrets .env manager (PRODUCT-423)"
grep -q "Wire Feedback Widget" "$COCKPIT_JS"       || fail "cockpit.js missing Holler Post-Launch Feedback loop (PRODUCT-423)"
grep -q "st-mode-ask" "$COCKPIT_JS"                || fail "cockpit.js missing Studio Ask/Build composer mode toggle (PRODUCT-424)"
grep -q "Ask · Read-only" "$COCKPIT_JS"            || fail "cockpit.js missing Read-only CTO Q&A answer card (PRODUCT-424)"
ok "cockpit.js wires Lovable Builder Home, Ask/Build CTO Q&A, Autonomous Team Roster, Ship Brief, Browser QA, Secrets, Holler Feedback, Crash Auto-Fix, Safe Checkpoint Restore, and Publish menu"

node --check "$COCKPIT_JS"
ok "cockpit.js passes node --check"

python3 - "$REPO_ROOT" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
required = {"first_paint", "tokens_contrast", "typography", "interactions", "responsive", "a11y"}
for p in root.glob("**/.chump-design-review.json"):
    if ".git" in p.parts or "node_modules" in p.parts or "target" in p.parts:
        continue
    data = json.loads(p.read_text())
    if data.get("schema") != "chumpos.l3_design_review.v1":
        sys.exit(f"FAIL {p}: unexpected schema {data.get('schema')}")
    crit = data.get("criteria") or {}
    missing = required - set(crit.keys())
    if missing:
        sys.exit(f"FAIL {p}: missing criteria {sorted(missing)}")
    if not data.get("passed") or not all(bool(crit[k]) for k in required):
        sys.exit(f"FAIL {p}: L3 design review did not pass all 6 criteria")
PY
ok "L3 design-review receipt validator green (EFFECTIVE-358)"

echo "[test-product-378-mission-studio] All checks passed."
