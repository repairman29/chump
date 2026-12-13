#!/usr/bin/env bash
# test-merge-union-drivers.sh — INFRA-1419
# Two divergent branches both append to docs/process/CLAUDE_GOTCHAS.md; merging
# through the registered union driver must keep both sides, no conflict markers.
# Also asserts .gitattributes covers the four INFRA-1419 files.
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
PASS=0; FAIL=0
ok()   { echo "  PASS $*"; PASS=$((PASS+1)); }
fail() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

for f in docs/process/CLAUDE_GOTCHAS.md docs/observability/EVENT_REGISTRY.yaml \
         scripts/ci/event-registry-reserved.txt docs/process/KNOWN_FLAKES.yaml; do
  if grep -qE "^${f//./\\.} +merge=union" "$REPO_ROOT/.gitattributes"; then ok ".gitattributes covers $f"
  else fail ".gitattributes missing merge=union for $f"; fi
done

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
if git merge a >/dev/null 2>&1; then ok "merge exits 0"; else fail "merge conflicted"; fi
grep -q 'entry from branch A' "$F" && ok "A's line kept" || fail "A's line lost"
grep -q 'entry from branch B' "$F" && ok "B's line kept" || fail "B's line lost"
grep -qE '^(<<<<<<<|>>>>>>>)' "$F" && fail "conflict markers present" || ok "no conflict markers"
echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
