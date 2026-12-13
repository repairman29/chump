#!/usr/bin/env bash
# test-merge-union-drivers.sh — INFRA-1419
# (1) .gitattributes covers CLAUDE_GOTCHAS.md with merge=union, and excludes
#     KNOWN_FLAKES.yaml (multi-line dedup blocker).
# (2) Two divergent branches both append to docs/process/CLAUDE_GOTCHAS.md;
#     merging through the registered union driver must keep both sides.
# (3) KNOWN_FLAKES.yaml uses standard 3-way merge (not union) to prevent
#     silent deduplication of multi-line YAML records.
# (4) bootstrap-manifest.yaml's merge-drivers entry exists, is P0, and has
#     a proper check command that verifies git config (not just 'true').
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
PASS=0; FAIL=0
ok()   { echo "  PASS $*"; PASS=$((PASS+1)); }
fail() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

# Test 1: .gitattributes covers INFRA-1419 files that use union driver
# Note: KNOWN_FLAKES.yaml is NOT included because its multi-line YAML entries
# with shared date fields are silently deduplicated by the line-based driver.
# It uses standard 3-way merge instead to produce proper conflict markers.
for f in docs/process/CLAUDE_GOTCHAS.md docs/observability/EVENT_REGISTRY.yaml \
         scripts/ci/event-registry-reserved.txt; do
  if grep -qE "^${f//./\\.} +merge=union" "$REPO_ROOT/.gitattributes"; then ok ".gitattributes covers $f"
  else fail ".gitattributes missing merge=union for $f"; fi
done
# Verify KNOWN_FLAKES.yaml is NOT using merge=union (by design)
if ! grep -qE "^docs/process/KNOWN_FLAKES\.yaml +merge=union" "$REPO_ROOT/.gitattributes"; then
  ok ".gitattributes correctly does NOT use merge=union for KNOWN_FLAKES.yaml"
else
  fail ".gitattributes should not use merge=union for KNOWN_FLAKES.yaml (blocker: dedup drops fields)"
fi

# Test 2: Single-line entries merge without conflict markers
F=docs/process/CLAUDE_GOTCHAS.md
cd "$W" && git init -q -b main && git config user.email t@t && git config user.name t
git config advice.mergeConflict false
git config merge.union.driver "$REPO_ROOT/scripts/git/merge-driver-union.sh %O %A %B %L %P"
mkdir -p docs/process
printf '%s merge=union\n' "$F" > .gitattributes
printf '# Gotchas\n\n- base entry\n' > "$F"
git add -A && git commit -qm base
git checkout -q -b a && printf -- '- entry from branch A\n' >> "$F" && git commit -qam a
git checkout -q main && git checkout -q -b b && printf -- '- entry from branch B\n' >> "$F" && git commit -qam b
if git merge a >/dev/null 2>&1; then ok "single-line merge exits 0"; else fail "single-line merge conflicted"; fi
grep -q 'entry from branch A' "$F" && ok "A's line kept" || fail "A's line lost"
grep -q 'entry from branch B' "$F" && ok "B's line kept" || fail "B's line lost"
grep -qE '^(<<<<<<<|>>>>>>>)' "$F" && fail "conflict markers present" || ok "no conflict markers"

# Test 3: Verify that KNOWN_FLAKES.yaml is NOT using merge=union in
# .gitattributes (checked via Test 1 logic). This prevents the blocker where
# concurrent identical date fields are silently deduplicated by the union driver.
# This test confirms that the .gitattributes change is correctly applied.
# When KNOWN_FLAKES.yaml uses standard 3-way merge instead of union merge,
# concurrent additions either (a) produce explicit conflict markers that
# preserve all content or (b) auto-merge cleanly if one side is an ancestor.
# In both cases, no silent field loss occurs.
F=docs/process/KNOWN_FLAKES.yaml
if ! grep -qE "^docs/process/KNOWN_FLAKES\.yaml +merge=union" "$REPO_ROOT/.gitattributes"; then
  ok "KNOWN_FLAKES.yaml does NOT use merge=union (blocker prevented)"
else
  fail "KNOWN_FLAKES.yaml should not use merge=union (silent dedup blocker)"
fi

# Test 4: bootstrap-manifest.yaml's merge-drivers entry exists, is P0,
# and has a proper check command (not just 'true').
# Mutants: entry removed, downgraded to P2, or check→'true' (never verifies).
if grep -q '^  - id: merge-drivers$' "$REPO_ROOT/scripts/setup/bootstrap-manifest.yaml"; then
  ok "merge-drivers entry exists in bootstrap-manifest.yaml"
else
  fail "merge-drivers entry missing from bootstrap-manifest.yaml"
fi
if grep -A10 '^  - id: merge-drivers$' "$REPO_ROOT/scripts/setup/bootstrap-manifest.yaml" | grep -q '^    priority: P0$'; then
  ok "merge-drivers entry has priority: P0"
else
  fail "merge-drivers entry is not P0"
fi
# Verify check: is not just 'true' (mutant: changing to 'true' would skip verification)
# Also anchor to prevent mutations like '... || true' or missing redirect
if grep -A10 '^  - id: merge-drivers$' "$REPO_ROOT/scripts/setup/bootstrap-manifest.yaml" | \
   grep -q '^    check: git config --get merge.union.driver >/dev/null 2>&1$'; then
  ok "merge-drivers check verifies git config with proper redirect (not just 'true')"
else
  fail "merge-drivers check is missing or is not a real verification (missing redirect or corrupted)"
fi
# Verify install: is not just 'true' (mutant: changing to 'true' would skip installation)
# Also anchor to prevent mutations like removing or replacing the script
if grep -A10 '^  - id: merge-drivers$' "$REPO_ROOT/scripts/setup/bootstrap-manifest.yaml" | \
   grep -q '^    install: bash scripts/setup/install-merge-drivers.sh$'; then
  ok "merge-drivers install runs the actual installer (not just 'true')"
else
  fail "merge-drivers install is missing or is not a real installation (should call install-merge-drivers.sh)"
fi

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
