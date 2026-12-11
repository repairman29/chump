#!/usr/bin/env bash
# test-gap-import-registry-replay.sh — CREDIBLE-1700
# Exercises `chump gap import --from-approvals` and
# `chump gap import --replay-pr-titles` against fixture artifacts: outcomes +
# approved proposals get filed under their outcome, PR-title-derived gaps get
# created with status mapped from PR state, quarantined Mac-local mints are
# skipped, and gap_counters land above the highest ID seen.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHUMP="${CHUMP_BIN:-$(command -v chump || true)}"
[[ -x "$CHUMP" ]] || { echo "SKIP: no chump binary"; exit 0; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export CHUMP_REPO="$TMP"
# RESILIENT-2285: a batphone-shard environment may export
# CHUMP_STORE_API_URL/CHUMP_GAP_API_URL, which routes `gap show`/`gap list`
# at the remote hub instead of this fixture's local state.db. Unset so the
# test is hermetic.
unset CHUMP_STORE_API_URL CHUMP_GAP_API_URL
mkdir -p "$TMP/docs/gaps" "$TMP/.chump-locks"

cat > "$TMP/approvals.json" <<'EOF'
{
  "source": "cuphead-approvals-export-2026-10-29",
  "outcomes": [
    {"id": "FROOGLE", "title": "Froogle spine", "priority": "P1", "definition_of_done": "spine builds"}
  ],
  "proposals": [
    {"domain": "INFRA", "title": "fixture scout proposal", "outcome_id": "FROOGLE",
     "acceptance_criteria": ["does the thing"], "external_repo": "owner/repo", "priority": "P2"}
  ]
}
EOF

out="$(cd "$TMP" && "$CHUMP" gap import --from-approvals approvals.json)"
echo "$out" | grep -q "1 outcome(s) created" || { echo "FAIL: expected 1 outcome created, got: $out"; exit 1; }
echo "$out" | grep -q "1 proposal(s) imported" || { echo "FAIL: expected 1 proposal imported, got: $out"; exit 1; }
echo "ok: approvals artifact replayed ($out)"

new_id="$(cd "$TMP" && "$CHUMP" gap list --json 2>/dev/null | grep -o '"id": *"INFRA-[0-9]*"' | head -1 | grep -o 'INFRA-[0-9]*')"
[[ -n "$new_id" ]] || { echo "FAIL: no INFRA gap filed from approvals artifact"; exit 1; }
notes="$(cd "$TMP" && "$CHUMP" gap show "$new_id" --json 2>/dev/null | grep -o '"notes": *"[^"]*"')"
echo "$notes" | grep -q "replayed-from:cuphead-approvals-export-2026-10-29" || { echo "FAIL: missing replayed-from note on $new_id ($notes)"; exit 1; }
echo "ok: $new_id carries replayed-from note"

cat > "$TMP/pr-titles.json" <<'EOF'
{
  "source": "pr-titles-2026-10-19..29",
  "prs": [
    {"number": 1, "title": "CREDIBLE-1600: merged work", "state": "merged"},
    {"number": 2, "title": "CREDIBLE-1601: still open", "state": "open"},
    {"number": 3, "title": "DOC-165: spine doc", "state": "open"},
    {"number": 4, "title": "RESILIENT-1688: mac-local mint", "state": "merged"}
  ],
  "priority_overrides": {"DOC-165": "P1"},
  "outcome_overrides": {"DOC-165": "FROOGLE"}
}
EOF

out2="$(cd "$TMP" && "$CHUMP" gap import --replay-pr-titles pr-titles.json)"
echo "$out2" | grep -q "3 gap(s) created" || { echo "FAIL: expected 3 gaps created, got: $out2"; exit 1; }
echo "$out2" | grep -q "1 quarantined" || { echo "FAIL: expected 1 quarantined, got: $out2"; exit 1; }
echo "$out2" | grep -q "gap_counters\[CREDIBLE\] -> 1602" || { echo "FAIL: expected CREDIBLE counter at 1602, got: $out2"; exit 1; }
echo "ok: PR-title replay created gaps + bumped counter ($out2)"

(cd "$TMP" && "$CHUMP" gap show RESILIENT-1688 --json >/dev/null 2>&1) && { echo "FAIL: quarantined RESILIENT-1688 must not exist"; exit 1; }
echo "ok: quarantined Mac-local mint RESILIENT-1688 was not imported"

merged_status="$(cd "$TMP" && "$CHUMP" gap show CREDIBLE-1600 --json 2>/dev/null | grep -o '"status": *"[^"]*"')"
echo "$merged_status" | grep -q '"status": *"done"' || { echo "FAIL: merged PR gap should be status=done, got: $merged_status"; exit 1; }
echo "ok: merged PR -> status=done"

open_status="$(cd "$TMP" && "$CHUMP" gap show CREDIBLE-1601 --json 2>/dev/null | grep -o '"status": *"[^"]*"')"
echo "$open_status" | grep -q '"status": *"in_flight"' || { echo "FAIL: open PR gap should be status=in_flight, got: $open_status"; exit 1; }
echo "ok: open PR -> status=in_flight"

doc165_priority="$(cd "$TMP" && "$CHUMP" gap show DOC-165 --json 2>/dev/null | grep -o '"priority": *"[^"]*"')"
echo "$doc165_priority" | grep -q '"priority": *"P1"' || { echo "FAIL: DOC-165 should be P1 per override, got: $doc165_priority"; exit 1; }
echo "ok: DOC-165 priority override applied (P1)"

echo "PASS: gap import registry-replay (CREDIBLE-1700)"
