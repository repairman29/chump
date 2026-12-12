#!/usr/bin/env bash
# test-external-quickstart-demo.sh
#
# Hermetic E2E smoke test of Chump's external-repo quickstart flow:
#   1. Initialize a fresh git repository (simulating an external user repo)
#   2. Install portable git hooks via `chump hook install`
#   3. Create an active agent-A lease on src/main.rs under .chump-locks/
#   4. Verify the installed pre-commit hook:
#      - allows agent-A (lease holder) to commit src/main.rs
#      - blocks agent-B (conflicting session) from committing src/main.rs
#      - allows agent-B to commit once agent-A releases the lease
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
export REPO_ROOT

echo "=== test-external-quickstart-demo.sh ==="

# Discover built chump binary via the canonical helper (CREDIBLE-1528).
# shellcheck source=scripts/ci/lib/discover-chump-bin.sh
source "${SCRIPT_DIR}/lib/discover-chump-bin.sh"
echo "Using: $CHUMP_BIN"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAKE_HOME="${TMP}/home"
EXTERNAL_REPO="${TMP}/my-repo"
mkdir -p "${FAKE_HOME}" "${EXTERNAL_REPO}"

# Isolate git config + HOME so `chump hook install` writes only to this temp
# repo's .git/hooks/ and never touches the host user's global core.hooksPath.
export HOME="${FAKE_HOME}"
export GIT_CONFIG_GLOBAL="${FAKE_HOME}/.gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export PATH="$(dirname "$CHUMP_BIN"):${PATH}"

cd "$EXTERNAL_REPO"

echo "[1/4] Initialize git repo"
git init -q
git config --local core.hooksPath .git/hooks
git config --local user.email "test@example.com"
git config --local user.name "Test User"
mkdir -p src
printf 'fn main() {}\n' > src/main.rs
printf '# Project\n' > README.md
git add .
git commit -q -m "initial"
echo "PASS: repo initialized"

echo "[2/4] Install chump hooks"
INSTALL_OUT="${TMP}/install.out"
if ! "$CHUMP_BIN" hook install --repo "$EXTERNAL_REPO" >"$INSTALL_OUT" 2>&1; then
    echo "FAIL: chump hook install exited non-zero:" >&2
    cat "$INSTALL_OUT" >&2
    exit 1
fi
if ! grep -qi "installed" "$INSTALL_OUT"; then
    echo "FAIL: expected 'installed' in chump hook install output:" >&2
    cat "$INSTALL_OUT" >&2
    exit 1
fi
if [[ ! -x "${EXTERNAL_REPO}/.git/hooks/pre-commit" ]]; then
    echo "FAIL: executable .git/hooks/pre-commit not created" >&2
    exit 1
fi
echo "PASS: hooks installed"

echo "[3/4] Create agent-A lease on src/main.rs"
mkdir -p .chump-locks
NOW_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat > .chump-locks/agent-a-001.json <<EOF
{
  "session_id": "agent-a-001",
  "paths": ["src/main.rs"],
  "taken_at": "${NOW_ISO}",
  "expires_at": "2099-01-01T00:00:00Z",
  "heartbeat_at": "${NOW_ISO}",
  "purpose": "quickstart E2E smoke test",
  "worktree": "${EXTERNAL_REPO}"
}
EOF
echo "PASS: lease created"

echo "[4/4] Verify installed pre-commit hook enforces lease"
# 4a: Lease holder (agent-a-001) can commit to src/main.rs.
printf '// agent-a edit\n' >> src/main.rs
git add src/main.rs
OWNER_OUT="${TMP}/owner-commit.out"
if ! CHUMP_SESSION_ID="agent-a-001" CHUMP_RUSTFMT_CHECK=0 git commit -q -m "agent-a edit" >"$OWNER_OUT" 2>&1; then
    echo "FAIL: lease owner (agent-a-001) was unexpectedly blocked:" >&2
    cat "$OWNER_OUT" >&2
    exit 1
fi
echo "PASS: lease holder commit allowed"

# 4b: Conflicting session (agent-b-002) is blocked from committing src/main.rs.
printf '// agent-b conflicting edit\n' >> src/main.rs
git add src/main.rs
CONFLICT_OUT="${TMP}/conflict-commit.out"
if CHUMP_SESSION_ID="agent-b-002" CHUMP_RUSTFMT_CHECK=0 git commit -q -m "agent-b conflict" >"$CONFLICT_OUT" 2>&1; then
    echo "FAIL: conflicting session (agent-b-002) was NOT blocked by pre-commit hook" >&2
    exit 1
fi
if ! grep -qiE "lease|conflict|agent-a-001" "$CONFLICT_OUT"; then
    echo "FAIL: pre-commit failed without lease-conflict diagnostic:" >&2
    cat "$CONFLICT_OUT" >&2
    exit 1
fi
echo "PASS: conflicting session commit blocked"

# 4c: Releasing agent-A's lease lets agent-B commit cleanly.
rm -f .chump-locks/agent-a-001.json
AFTER_OUT="${TMP}/after-release.out"
if ! CHUMP_SESSION_ID="agent-b-002" CHUMP_RUSTFMT_CHECK=0 git commit -q -m "agent-b after release" >"$AFTER_OUT" 2>&1; then
    echo "FAIL: agent-b commit still blocked after lease release:" >&2
    cat "$AFTER_OUT" >&2
    exit 1
fi
echo "PASS: commit allowed after lease release"

echo ""
echo "test-external-quickstart-demo.sh: PASS"
exit 0
