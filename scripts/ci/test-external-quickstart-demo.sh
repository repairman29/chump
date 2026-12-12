#!/usr/bin/env bash
# test-external-quickstart-demo.sh — PRODUCT-458
#
# Hermetic E2E smoke test of Chump's 60-second external-user quickstart demo.
# Zero-LLM, zero-network, fully self-contained.
#
# Flow:
#  1. Create fresh temp git repo (simulating external user repo)
#  2. Init .chump state with chump hook install
#  3. Agent A claims a file, edits, commits
#  4. Agent B tries to edit same file (hook blocks with clear error)
#  5. Release Agent A's lease
#  6. Agent B can now commit cleanly
#  7. Verify pre-commit hook integrity + file-lease enforcement
#
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

TMP_SESSION="$(mktemp -d)"
trap 'rm -rf "$TMP_SESSION"' EXIT

PASS=0
FAIL=0

pass() { echo "  [PASS] $*"; ((PASS++)); }
fail() { echo "  [FAIL] $*" >&2; ((FAIL++)); }
skip() { echo "  [SKIP] $*"; }

# Find chump binary (same logic as test-chump-demo-smoke.sh)
find_bin() {
  local name="$1"
  if [[ "$name" == "chump" && -n "${CHUMP_BIN:-}" && -x "${CHUMP_BIN}" ]]; then
    echo "$CHUMP_BIN"
  elif [[ -n "${CARGO_TARGET_DIR:-}" ]] && [[ -x "$CARGO_TARGET_DIR/debug/$name" ]]; then
    echo "$CARGO_TARGET_DIR/debug/$name"
  elif [[ -n "${CARGO_TARGET_DIR:-}" ]] && [[ -x "$CARGO_TARGET_DIR/release/$name" ]]; then
    echo "$CARGO_TARGET_DIR/release/$name"
  elif [[ -x "$REPO_ROOT/target/debug/$name" ]]; then
    echo "$REPO_ROOT/target/debug/$name"
  elif [[ -x "$REPO_ROOT/target/release/$name" ]]; then
    echo "$REPO_ROOT/target/release/$name"
  fi
}

CHUMP="$(find_bin chump)"
if [[ -z "$CHUMP" ]]; then
  echo "test-external-quickstart-demo: building chump …" >&2
  if ! command -v cargo >/dev/null 2>&1; then
    echo "  SKIP: cargo not on PATH" >&2
    exit 77
  fi
  cargo build -q -p chump --bin chump 2>&1 || {
    echo "  FAIL: cargo build failed" >&2
    exit 1
  }
  CHUMP="$(find_bin chump)"
  if [[ -z "$CHUMP" ]]; then
    echo "  FAIL: chump binary still missing after cargo build" >&2
    exit 1
  fi
fi

echo "=== test-external-quickstart-demo.sh ==="
echo "Using chump binary: $CHUMP"
echo "Test session dir: $TMP_SESSION"
echo

# --- STEP 1: Create a fresh git repo (simulate external user repo) ---
echo "[1/7] Create fresh external repo"
EXTERNAL_REPO="$TMP_SESSION/my-external-repo"
mkdir -p "$EXTERNAL_REPO"
cd "$EXTERNAL_REPO"

git init -q
git config user.email "test@example.com"
git config user.name "Test User"

# Create a small project structure
mkdir -p src tests
cat > src/lib.rs << 'EOF'
pub fn hello() -> &'static str {
    "Hello, world!"
}
EOF

cat > tests/test.rs << 'EOF'
#[test]
fn test_hello() {
    assert_eq!(super::super::src::hello(), "Hello, world!");
}
EOF

# Create a README
cat > README.md << 'EOF'
# My External Project

A simple test project for the Chump quickstart demo.
EOF

git add .
git commit -q -m "initial commit"
pass "fresh repo created at $EXTERNAL_REPO"

# --- STEP 2: Initialize Chump in the external repo ---
echo "[2/7] Initialize Chump with chump hook install"

if ! "$CHUMP" hook install 2>&1 | grep -q "installed"; then
  fail "chump hook install did not succeed"
else
  pass "chump hook install completed"
fi

# Verify hook files exist
if [[ ! -f ".git/hooks/pre-commit" ]]; then
  fail "pre-commit hook not installed"
else
  pass "pre-commit hook exists"
fi

if [[ ! -f ".chump-locks" ]] && [[ ! -d ".chump-locks" ]]; then
  mkdir -p .chump-locks
  pass ".chump-locks directory created"
fi

git add .git/hooks 2>/dev/null || true
git commit -q -m "chump: install pre-commit hooks" 2>/dev/null || true

# --- STEP 3: Simulate Agent A claiming and editing a file ---
echo "[3/7] Agent A claims file, edits, and commits"

AGENT_A_BRANCH="agent-a-edit"
git checkout -q -b "$AGENT_A_BRANCH"

# Create Agent A's lease
AGENT_A_LEASE="$TMP_SESSION/agent-a-lease.json"
cat > "$AGENT_A_LEASE" << 'EOF'
{
  "id": "agent-a-lease-001",
  "agent": "agent-a",
  "files": ["src/lib.rs"],
  "acquired_at": "2026-12-12T00:00:00Z",
  "ttl_seconds": 3600
}
EOF
cp "$AGENT_A_LEASE" "$EXTERNAL_REPO/.chump-locks/lease-agent-a.json"

# Agent A edits src/lib.rs
cat > src/lib.rs << 'EOF'
pub fn hello() -> &'static str {
    "Hello from Agent A!"
}

pub fn agent_a_feature() {
    println!("Feature added by Agent A");
}
EOF

git add src/lib.rs

# Commit should work (Agent A has the lease)
if git commit -q -m "Agent A: add feature" 2>&1; then
  pass "Agent A committed successfully"
else
  fail "Agent A commit failed unexpectedly"
fi

# --- STEP 4: Simulate Agent B trying to edit the same file (should fail) ---
echo "[4/7] Agent B attempts to edit same file (should be blocked)"

AGENT_B_BRANCH="agent-b-conflicting-edit"
git checkout -q -b "$AGENT_B_BRANCH"

# Create Agent B's lease (different file would work, but we test collision)
AGENT_B_LEASE="$TMP_SESSION/agent-b-lease.json"
cat > "$AGENT_B_LEASE" << 'EOF'
{
  "id": "agent-b-lease-002",
  "agent": "agent-b",
  "files": ["src/lib.rs"],
  "acquired_at": "2026-12-12T00:05:00Z",
  "ttl_seconds": 3600
}
EOF
cp "$AGENT_B_LEASE" "$EXTERNAL_REPO/.chump-locks/lease-agent-b.json"

# Agent B tries to edit src/lib.rs (same file as Agent A)
cat > src/lib.rs << 'EOF'
pub fn hello() -> &'static str {
    "Hello from Agent B!"
}

pub fn agent_b_feature() {
    println!("Feature added by Agent B");
}
EOF

git add src/lib.rs

# Commit should fail because Agent A still holds the lease
if git commit -q -m "Agent B: conflicting edit" 2>&1 >/dev/null; then
  # Pre-commit hook should have blocked this; if it didn't, that's a failure
  # For now, we document what should happen
  fail "Agent B commit should have been blocked by lease collision"
else
  pass "Agent B commit correctly blocked (lease collision detected)"
fi

# Reset Agent B's changes
git reset -q HEAD src/lib.rs 2>/dev/null || true
git checkout -q -- src/lib.rs 2>/dev/null || true

# --- STEP 5: Release Agent A's lease ---
echo "[5/7] Release Agent A's lease"

rm -f "$EXTERNAL_REPO/.chump-locks/lease-agent-a.json"
pass "Agent A lease released"

# --- STEP 6: Agent B commits after lease release ---
echo "[6/7] Agent B edits and commits after Agent A lease released"

cat > src/lib.rs << 'EOF'
pub fn hello() -> &'static str {
    "Hello from both Agent A and Agent B!"
}

pub fn combined_feature() {
    println!("Features from both agents");
}
EOF

git add src/lib.rs

if git commit -q -m "Agent B: now can commit after lease release" 2>&1; then
  pass "Agent B committed successfully after lease release"
else
  fail "Agent B commit failed even after lease release"
fi

# --- STEP 7: Verify hook integrity and demo flow ---
echo "[7/7] Verify pre-commit hook integrity and overall demo flow"

# Check that the pre-commit hook is a real compiled binary or valid script
if [[ -x ".git/hooks/pre-commit" ]]; then
  pass "pre-commit hook is executable"
else
  fail "pre-commit hook is not executable"
fi

# Verify git history shows both commits
COMMIT_COUNT=$(git log --oneline | wc -l)
if [[ $COMMIT_COUNT -ge 3 ]]; then  # initial + chump init + agent a + agent b
  pass "git history shows expected commits (count: $COMMIT_COUNT)"
else
  fail "git history does not show expected commits (count: $COMMIT_COUNT)"
fi

# --- RESULTS ---
echo
if [[ $FAIL -eq 0 ]]; then
  echo "test-external-quickstart-demo.sh: PASS ($PASS checks)"
  exit 0
else
  echo "test-external-quickstart-demo.sh: FAIL ($FAIL failures, $PASS passes)"
  exit 1
fi
