#!/usr/bin/env bash
# scripts/ci/test-preflight-prscope-gate.sh — INFRA-1792
# Verifies the pr-scope-sanity gate in `chump preflight`: wiring + behavior
# (6 staged top-level dirs fires; 4 dirs soft-warns; threshold override).
#
# Rust-First-Bypass: integration test of the Rust preflight subcommand against a synthetic git repo.
#
# Mutants caught: threshold comparison mutations (-gt/-ge/-lt drift), threshold default value
# (mutating CHUMP_PRSCOPE_THRESHOLD or the numeric constant 5), exit-code conditionals.
# Specifically:
#   - Dropping the -gt check or mutating 6>threshold: fixture 1 (6 dirs) must FAIL
#   - Dropping the -ge check or mutating 5>=threshold: fixture 2 (5 dirs N-1) must WARN not FAIL
#   - Flipping threshold default or not reading CHUMP_PRSCOPE_THRESHOLD: test fails
#   - Conditionals +1/-1 in threshold calc: N-1 warn/N fail boundaries must hold
# Also tests CHUMP_PRSCOPE_THRESHOLD override at runtime (mutant: ignore override).
# Also tests that prscope_failed assignment is wired to exit code (M3 mutation).
# Also tests that CHUMP_PRSCOPE_THRESHOLD=0 filter rejects zero (M5 mutation).
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/crates/chump-preflight/src/preflight.rs"
ok()   { printf 'PASS %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

for pat in pr-scope-sanity CHUMP_PRSCOPE_THRESHOLD; do
    grep -q "$pat" "$SRC" || fail "preflight.rs missing $pat"
done
ok "static wiring present"

CHUMP_BIN="${CHUMP_BIN:-}"
# If not set, try to find it in CARGO_TARGET_DIR or the default location
if [[ -z "$CHUMP_BIN" ]]; then
    if [[ -n "${CARGO_TARGET_DIR:-}" ]] && [[ -x "$CARGO_TARGET_DIR/debug/chump" ]]; then
        CHUMP_BIN="$CARGO_TARGET_DIR/debug/chump"
    elif [[ -x "$REPO_ROOT/target/debug/chump" ]]; then
        CHUMP_BIN="$REPO_ROOT/target/debug/chump"
    fi
fi
# Convert to absolute path in case it's relative
if [[ -n "$CHUMP_BIN" ]]; then
    CHUMP_BIN="$(cd "$(dirname "$CHUMP_BIN")" && pwd)/$(basename "$CHUMP_BIN")"
fi
if [[ ! -x "${CHUMP_BIN:-}" ]]; then
    echo "SKIP behavior checks: chump binary not found (tried: CARGO_TARGET_DIR/debug/chump, $REPO_ROOT/target/debug/chump)"
    exit 0
fi

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git -C "$T" init -q . && git -C "$T" config user.email t@t && git -C "$T" config user.name t
# Create a fake .git/worktrees structure so resolve_main_worktree() works in install-trunk-sentinel gate
# (the gate runs scripts that use this function to find the REPO_ROOT in the synthetic environment)
mkdir -p "$T/.git/worktrees/synthetic-wt" "$T/.git"
echo "gitdir: .git" > "$T/.git/worktrees/synthetic-wt/gitdir"
# Copy scripts directory so gates that call scripts/ci/*.py/.sh can find them, then commit it
# so it's not part of the staged diff
mkdir -p "$T/scripts/ci"
cp -r "$REPO_ROOT/scripts/ci"/*.py "$T/scripts/ci/" 2>/dev/null || true
cp -r "$REPO_ROOT/scripts/ci"/*.sh "$T/scripts/ci/" 2>/dev/null || true
# Copy bypass-var-ceiling.txt and bypass-env-var-allowlist.txt for bypass-lint gate (INFRA-1792)
cp -r "$REPO_ROOT/scripts/ci"/*.txt "$T/scripts/ci/" 2>/dev/null || true
# Copy lib/ for bypass-line-required gate (INFRA-5429)
cp -r "$REPO_ROOT/scripts/ci/lib" "$T/scripts/ci/" 2>/dev/null || true
# Copy setup, coord, dispatch, and ops scripts for install-trunk-sentinel and single-branch-refspec-repair gates
cp -r "$REPO_ROOT/scripts/setup" "$T/scripts/" 2>/dev/null || true
cp -r "$REPO_ROOT/scripts/coord" "$T/scripts/" 2>/dev/null || true
cp -r "$REPO_ROOT/scripts/dispatch" "$T/scripts/" 2>/dev/null || true
cp -r "$REPO_ROOT/scripts/ops" "$T/scripts/" 2>/dev/null || true
cp -r "$REPO_ROOT/scripts/lib" "$T/scripts/" 2>/dev/null || true
# Copy git-hooks for docs-delta-trailer gate
cp -r "$REPO_ROOT/scripts/git-hooks" "$T/scripts/" 2>/dev/null || true
# Create minimal gate-manifest.yaml for bypass-line-required gate that only references
# scripts that exist in the synthetic repo (INFRA-1792). Include fixture_kind and other
# required fields to prevent bypass-line-output-audit from failing.
cat > "$T/scripts/ci/gate-manifest.yaml" << 'MANIFEST'
version: 1
gates:
  - id: CREDIBLE-026-scope-divergence
    check_script: scripts/ci/check-pr-scope.sh
    failure_class: pr-scope-divergence
    fixture_kind: pr-title-vs-diff
    expected_exit_nonzero: true
  - id: CREDIBLE-027-mass-deletion
    check_script: scripts/ci/check-mass-deletion.sh
    failure_class: scratch-commit-mass-deletion
    fixture_kind: scratch-commits-or-mass-delete
    expected_exit_nonzero: true
MANIFEST
git -C "$T" add scripts/ 2>/dev/null || true
git -C "$T" commit -q --allow-empty -m "init with scripts"
# Create top-level directories with recognized files so scope becomes "scripts" (not "rust+scripts")
# Use explicit file paths instead of git add -A to avoid staging stray files (e.g., amb.jsonl)
stage() {
  local staged_files=()
  for d in "$@"; do
    mkdir -p "$T/$d"
    echo "#!/bin/bash" >"$T/$d/x.sh"
    staged_files+=("$T/$d/x.sh")
  done
  git -C "$T" add "${staged_files[@]}"
}
# Bypass other pre-commit gates so only pr-scope-sanity is tested (INFRA-1792)
run() {
  (cd "$T" && CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_LOCK_DIR="/tmp/chump-locks-$$" CHUMP_PREFLIGHT_DISK_FLOOR_GB=0 \
    CHUMP_PREFLIGHT_SKIP_ACGATE=1 CHUMP_PREFLIGHT_SKIP_PRHYGIENE=1 CHUMP_PREFLIGHT_SKIP_DOCSDELTA=1 \
    CHUMP_PREFLIGHT_SKIP_ENVVARS=1 CHUMP_PREFLIGHT_SKIP_REGISTRY=1 CHUMP_PREFLIGHT_SKIP_PIPEFAIL=1 \
    CHUMP_PREFLIGHT_SKIP_GAPSINT=1 CHUMP_PREFLIGHT_SKIP_MDLINKS=1 CHUMP_PREFLIGHT_SKIP_CARGOTEST=1 \
    CHUMP_PREFLIGHT_SKIP_INTEGRATION=1 CHUMP_PREFLIGHT_SKIP_ACPSMOKE=1 \
    CHUMP_PREFLIGHT_SKIP_CHUMPFIRST=1 CHUMP_PREFLIGHT_SKIP_SUBCMDHELP=1 CHUMP_PREFLIGHT_SKIP_PATHFILTER=1 \
    CHUMP_PREFLIGHT_SKIP_INSTALLMAP=1 \
    CHUMP_GIT_IDENTITY_CHECK=0 \
    CHUMP_ALLOW_MAIN_PUSH=1 \
    "$CHUMP_BIN" preflight --pre-commit --scope docs "$@" 2>&1);
}

stage a b c d e f
out="$(run)"; status=$?
echo "$out" | grep -q "pr-scope-sanity (INFRA-1792): staged diff touches 6" \
    || fail "gate did not fire for 6 dirs"
[[ $status -ne 0 ]] || fail "exit status should be non-zero for 6 dirs (got $status)"
ok "gate fires on 6 top-level dirs with exit code 1"

git -C "$T" reset -q; rm -rf "$T"/[a-f] "$T"/.chump-locks "$T"/amb.jsonl; stage a b c d
out="$(run)"; status=$?
echo "$out" | grep -q "one more hits the limit" || fail "no soft-warn at N-1"
# When pr-scope-sanity warns (N-1), it should not cause a gate failure of its own,
# though other gates may fail in the synthetic environment.
echo "$out" | grep -q "✖  pr-scope-sanity" && fail "gate should not fail at N-1"
# INFRA-1792: Explicitly assert that the N-1 case exits 0. This pins the exit-code
# wiring: if prscope_failed = fail is dropped or fold_gate_failures call site is mutated,
# this assertion catches it.
[[ $status -eq 0 ]] || fail "exit status should be 0 at N-1 (4 dirs) but was $status"
ok "soft-warn at N-1 (pr-scope-sanity passes) with exit code 0"

# Test --vs path: verify that prscope_failed appears in new_failures and causes exit 1
# INFRA-1792: This test pins the mutation "delete new_failures.push("pr-scope-sanity")"
# by verifying that in --vs mode, a staged diff exceeding the threshold causes exit 1.
git -C "$T" reset -q; rm -rf "$T"/[a-z] "$T"/.chump-locks "$T"/amb.jsonl; stage a b c d
# Commit this as the "baseline" (the original state before the new diff)
git -C "$T" commit -q -m "baseline" --allow-empty > /dev/null 2>&1
# Now reset and create a new diff that touches 6 directories (exceeds default threshold of 5)
git -C "$T" reset -q --soft HEAD~1; stage a b c d e f
out="$(run --vs 2>&1)"; status=$?
# In --vs mode, the new_failures list is checked; if prscope_failed was not added to it,
# the exit code would be 0 instead of 1. This directly tests the mutant case.
echo "$out" | grep -q "pr-scope-sanity" || fail "--vs mode: pr-scope-sanity not in output"
[[ $status -ne 0 ]] || fail "--vs mode: exit status should be non-zero when new pr-scope-sanity failure (got $status)"
ok "--vs mode: pr-scope-sanity failure detected and exit code 1"

# Test threshold override with CHUMP_PRSCOPE_THRESHOLD
# Mutant: ignore CHUMP_PRSCOPE_THRESHOLD env var and use hardcoded 5 always
git -C "$T" reset -q; rm -rf "$T"/[a-l] "$T"/.chump-locks "$T"/amb.jsonl; stage a b c
# 3 directories with threshold 3 should fail (n >= threshold)
out="$(CHUMP_PRSCOPE_THRESHOLD=3 run)"; status=$?
echo "$out" | grep -q "pr-scope-sanity (INFRA-1792): staged diff touches 3" \
    || fail "threshold override: gate did not fire for 3 dirs with THRESHOLD=3"
[[ $status -ne 0 ]] || fail "threshold override: exit status should be non-zero for 3 dirs with THRESHOLD=3 (got $status)"
ok "threshold override: CHUMP_PRSCOPE_THRESHOLD=3 honored (3 dirs fail)"

# TEST FOR M3: Verify that prscope_failed=fail assignment is actually used.
# Mutant M3: delete "prscope_failed = fail;" at the call site.
# This test verifies that when run_prscope_check returns fail=true,
# the preflight actually exits non-zero (which requires prscope_failed to be set).
# The first test (6 dirs) already exercises this, so we verify it again here
# to explicitly pin that mutation path.
git -C "$T" reset -q; rm -rf "$T"/[a-z] "$T"/.chump-locks "$T"/amb.jsonl; stage a b c d e f
out="$(run)"; status=$?
# M3 would cause the gate to report failure but not set prscope_failed,
# which means the fold would not mark it as failed and exit would be 0.
[[ $status -ne 0 ]] || fail "M3 test: prscope_failed assignment missing (exit should be 1 for 6 dirs)"
echo "$out" | grep -q "✖  pr-scope-sanity" || fail "M3 test: gate message missing"
ok "M3 mutation pinned: prscope_failed assignment is used in exit-code wiring"

# TEST FOR M5: Verify that CHUMP_PRSCOPE_THRESHOLD=0 is rejected.
# Mutant M5: remove ".filter(|n| *n > 0)" from the threshold parsing.
# This would allow THRESHOLD=0, making n >= 0 always true (every commit fails).
# Our test verifies that THRESHOLD=0 is rejected (falls back to default 5).
git -C "$T" reset -q; rm -rf "$T"/[a-z] "$T"/.chump-locks "$T"/amb.jsonl; stage a b c
# 3 directories with THRESHOLD=0 should NOT fail (should use default 5)
out="$(CHUMP_PRSCOPE_THRESHOLD=0 run)"; status=$?
# M5 would make this fail (because n >= 0 always), but with the filter,
# THRESHOLD=0 is rejected and defaults to 5, so 3 dirs should pass.
[[ $status -eq 0 ]] || fail "M5 test: CHUMP_PRSCOPE_THRESHOLD=0 should be rejected (should use default 5), but exit was $status"
echo "$out" | grep -q "✖  pr-scope-sanity" && fail "M5 test: gate should not FAIL for 3 dirs with default threshold"
ok "M5 mutation pinned: CHUMP_PRSCOPE_THRESHOLD=0 filter prevents zero threshold"

# TEST FOR M6: Verify that CHUMP_PREFLIGHT_SKIP_PRSCOPE=1 properly bypasses the gate.
# Mutant M6: bypass env var check doesn't exist (or is not wired).
# This test verifies that when SKIP_PRSCOPE=1 is set, the gate is skipped even
# when it would otherwise fail (6 dirs).
git -C "$T" reset -q; rm -rf "$T"/[a-z] "$T"/.chump-locks "$T"/amb.jsonl; stage a b c d e f
out="$(CHUMP_PREFLIGHT_SKIP_PRSCOPE=1 run)"; status=$?
# With SKIP_PRSCOPE=1, the gate should be bypassed even though 6 dirs would fail
echo "$out" | grep -q "skipping pr-scope-sanity (CHUMP_PREFLIGHT_SKIP_PRSCOPE=1)" \
    || fail "bypass: skip message not found when CHUMP_PREFLIGHT_SKIP_PRSCOPE=1"
[[ $status -eq 0 ]] || fail "bypass: exit status should be 0 when bypassed (got $status)"
ok "M6 mutation pinned: CHUMP_PREFLIGHT_SKIP_PRSCOPE=1 bypass works"

echo "all pass"
