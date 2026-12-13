#!/usr/bin/env bash
# test-merge-union-drivers.sh — INFRA-1419
# (1) Two divergent branches both append to docs/process/CLAUDE_GOTCHAS.md;
#     merging through the registered union driver must keep both sides.
# (2) Multi-line YAML records (KNOWN_FLAKES.yaml) must preserve all fields
#     across a merge even when both branches add entries with the same date.
# (3) bootstrap-manifest.yaml's merge-drivers entry must be P0 (mutant catch:
#     if removed or downgraded, the manifest validation test fails).
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
PASS=0; FAIL=0
ok()   { echo "  PASS $*"; PASS=$((PASS+1)); }
fail() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

# Test 1: .gitattributes covers all INFRA-1419 files
for f in docs/process/CLAUDE_GOTCHAS.md docs/observability/EVENT_REGISTRY.yaml \
         scripts/ci/event-registry-reserved.txt docs/process/KNOWN_FLAKES.yaml; do
  if grep -qE "^${f//./\\.} +merge=union" "$REPO_ROOT/.gitattributes"; then ok ".gitattributes covers $f"
  else fail ".gitattributes missing merge=union for $f"; fi
done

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

# Test 3: Multi-line YAML records (KNOWN_FLAKES.yaml) preserve all fields
# when both branches add entries with the same added: date.
F=docs/process/KNOWN_FLAKES.yaml
rm -rf "$W/.git"
cd "$W" && git init -q -b main && git config user.email t@t && git config user.name t
git config advice.mergeConflict false
git config merge.union.driver "$REPO_ROOT/scripts/git/merge-driver-union.sh %O %A %B %L %P"
mkdir -p docs/process
printf '%s merge=union\n' "$F" > .gitattributes
cat > "$F" <<'BASEYAML'
schema_version: 1
last_audit: "2026-05-15"
flakes:
  - test: base::test
    reason: "base flake"
    tracking_gap: INFRA-0
    added: "2026-05-15"
    last_observed: "2026-05-15"
    max_reruns: 1
BASEYAML
git add -A && git commit -qm base
git checkout -q -b a
cat >> "$F" <<'FLAKEA'
  - test: branch_a::test
    reason: "flake from branch A"
    tracking_gap: INFRA-123
    added: "2026-12-13"
    last_observed: "2026-12-13"
    max_reruns: 1
FLAKEA
git commit -qam "add A flake"
git checkout -q main && git checkout -q -b b
cat >> "$F" <<'FLAKEB'
  - test: branch_b::test
    reason: "flake from branch B"
    tracking_gap: INFRA-456
    added: "2026-12-13"
    last_observed: "2026-12-13"
    max_reruns: 1
FLAKEB
git commit -qam "add B flake"
if git merge a >/dev/null 2>&1; then ok "multi-record YAML merge exits 0"; else fail "multi-record YAML merge conflicted"; fi
# Verify no conflict markers
if grep -qE '^(<<<<<<<|>>>>>>>)' "$F"; then fail "conflict markers in merged YAML"; else ok "no conflict markers in merged YAML"; fi
# Verify all test names and their tracking gaps are present
if grep -q 'test: branch_a::test' "$F"; then ok "branch A's test entry preserved"
else fail "branch A's test entry lost"; fi
if grep -q 'test: branch_b::test' "$F"; then ok "branch B's test entry preserved"
else fail "branch B's test entry lost"; fi
# Verify tracking_gap lines: should have 3 (base, A, B)
tracking_gap_count=$(grep -c 'tracking_gap:' "$F" || true)
if [[ "$tracking_gap_count" -eq 3 ]]; then ok "all 3 'tracking_gap:' lines preserved"
else fail "expected 3 'tracking_gap:' lines but found $tracking_gap_count"; fi
# Key test: verify branch A's tracking_gap follows its test entry
if grep -A5 'test: branch_a::test' "$F" | grep -q 'tracking_gap: INFRA-123'; then
  ok "branch A's tracking_gap field preserved after its test entry"
else fail "branch A's tracking_gap field lost or misplaced"; fi
# Key test: verify branch B's tracking_gap follows its test entry
if grep -A5 'test: branch_b::test' "$F" | grep -q 'tracking_gap: INFRA-456'; then
  ok "branch B's tracking_gap field preserved after its test entry"
else fail "branch B's tracking_gap field lost or misplaced"; fi

# Test 4: bootstrap-manifest.yaml's merge-drivers entry exists and is P0
# (mutant: if entry is removed or downgraded to P2, this fails).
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

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
