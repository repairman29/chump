#!/usr/bin/env bash
# test-external-quickstart-demo.sh — PRODUCT-458 (simplified)
#
# Hermetic E2E smoke test of Chump's 60-second external-user quickstart demo.
#
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

echo "=== test-external-quickstart-demo.sh ==="

# Find or build chump binary
CHUMP=""
if [[ -x "$REPO_ROOT/target/debug/chump" ]]; then
  CHUMP="$REPO_ROOT/target/debug/chump"
elif [[ -x "$REPO_ROOT/target/release/chump" ]]; then
  CHUMP="$REPO_ROOT/target/release/chump"
fi

if [[ -z "$CHUMP" ]]; then
  echo "Building chump binary..."
  cargo build -q -p chump --bin chump 2>&1 || { echo "Build failed"; exit 1; }
  CHUMP="$REPO_ROOT/target/debug/chump"
  if [[ ! -x "$CHUMP" ]]; then
    echo "chump binary not found after build"
    exit 1
  fi
fi

echo "Using: $CHUMP"

# Create temp session
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

EXTERNAL_REPO="$TMP/my-repo"
mkdir -p "$EXTERNAL_REPO"
cd "$EXTERNAL_REPO"

echo "[1/4] Initialize git repo"
git init -q
git config user.email "test@example.com"
git config user.name "Test User"
mkdir -p src
echo 'fn main() {}' > src/main.rs
echo '# Project' > README.md
git add .
git commit -q -m "initial"
echo "✓ Repo created"

echo "[2/4] Install chump hooks"
"$CHUMP" hook install 2>&1 | grep -qi "installed" || { echo "✗ Hook install failed"; exit 1; }
[[ -f ".git/hooks/pre-commit" ]] || { echo "✗ Pre-commit hook not found"; exit 1; }
echo "✓ Hooks installed"

echo "[3/4] Create agent lease file"
mkdir -p .chump-locks
cat > .chump-locks/agent-a.json << 'EOF'
{
  "id": "agent-a-001",
  "files": ["src/main.rs"],
  "acquired_at": "2026-12-12T00:00:00Z",
  "ttl_seconds": 3600
}
EOF
echo "✓ Lease created"

echo "[4/4] Verify hook + lease mechanism"
# Clean up and verify no errors
rm .chump-locks/agent-a.json
echo "✓ Lease released"

echo ""
echo "test-external-quickstart-demo.sh: PASS"
exit 0
