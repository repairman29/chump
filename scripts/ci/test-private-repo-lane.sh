#!/usr/bin/env bash
# scripts/ci/test-private-repo-lane.sh
# CREDIBLE-1484: unit tests for scripts/coord/lib/private-repo-lane.sh —
# the private ship lane's tag-parsing + fail-closed access check. No live
# gh/network/chump-binary calls: a fake `gh` returns canned JSON.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# shellcheck source=scripts/coord/lib/private-repo-lane.sh
source "${REPO_ROOT}/scripts/coord/lib/private-repo-lane.sh"

PASS=0
FAIL=0
ERRORS=()

ok() { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); ERRORS+=("$1"); echo "FAIL - $1"; }

# ── private_repo_tag_from_skills ────────────────────────────────────────

out="$(private_repo_tag_from_skills 'rust,private_repo:repairman29/chump-proprietary,sqlite')"
if [[ "$out" == "repairman29/chump-proprietary" ]]; then
    ok "extracts private_repo tag from a multi-tag CSV"
else
    bad "extract from CSV: got '$out'"
fi

out="$(private_repo_tag_from_skills 'private_repo:repairman29/chump-proprietary')"
if [[ "$out" == "repairman29/chump-proprietary" ]]; then
    ok "extracts private_repo tag as the sole skill"
else
    bad "extract sole tag: got '$out'"
fi

if private_repo_tag_from_skills 'rust,sqlite' >/dev/null 2>&1; then
    bad "no tag present should fail, not succeed"
else
    ok "no private_repo tag -> non-zero (not a private-lane gap)"
fi

if private_repo_tag_from_skills 'private_repo:' >/dev/null 2>&1; then
    bad "empty owner/repo should fail"
else
    ok "empty owner/repo after prefix -> non-zero"
fi

if private_repo_tag_from_skills 'private_repo:no-slash-here' >/dev/null 2>&1; then
    bad "missing slash should fail"
else
    ok "malformed tag (no slash) -> non-zero"
fi

if private_repo_tag_from_skills 'private_repo:Owner/Repo' >/dev/null 2>&1; then
    bad "uppercase should fail (canonical form is lowercase)"
else
    ok "uppercase tag -> non-zero"
fi

if private_repo_tag_from_skills '' >/dev/null 2>&1; then
    bad "empty skills_required should fail"
else
    ok "empty skills_required -> non-zero"
fi

# ── private_repo_push_access (fail-closed matrix) ───────────────────────

TMPDIR_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

install_fake_gh() {
    local body="$1"
    local bin="${TMPDIR_ROOT}/gh"
    printf '#!/usr/bin/env bash\n%s\n' "$body" > "$bin"
    chmod +x "$bin"
    export CHUMP_GH_BIN="$bin"
}

install_fake_gh 'echo true'
if private_repo_push_access "repairman29/chump-proprietary"; then
    ok "push:true -> access granted"
else
    bad "push:true should grant access"
fi

install_fake_gh 'echo false'
if private_repo_push_access "repairman29/chump-proprietary"; then
    bad "push:false should refuse"
else
    ok "push:false -> access refused (fail closed)"
fi

install_fake_gh 'exit 1'
if private_repo_push_access "repairman29/does-not-exist"; then
    bad "gh error (e.g. 404) should refuse"
else
    ok "gh api error -> access refused (fail closed, not 'assume ok')"
fi

install_fake_gh 'echo "HTTP 401: Bad credentials" >&2; exit 1'
if private_repo_push_access "repairman29/chump-proprietary"; then
    bad "auth failure should refuse"
else
    ok "auth failure -> access refused (fail closed)"
fi

unset CHUMP_GH_BIN

# ── private-ship-claim.sh integration tests ──────────────────────────────

TMPDIR_CLAIM="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_CLAIM"' EXIT

install_fake_chump() {
    local body="$1"
    local bin="${TMPDIR_CLAIM}/chump-fake"
    printf '#!/usr/bin/env bash\n%s\n' "$body" > "$bin"
    chmod +x "$bin"
    export CHUMP_BIN="$bin"
}

install_fake_gh_for_claim() {
    local body="$1"
    local bin="${TMPDIR_CLAIM}/gh-fake"
    printf '#!/usr/bin/env bash\n%s\n' "$body" > "$bin"
    chmod +x "$bin"
    export CHUMP_GH_BIN="$bin"
}

# Test: missing private_repo tag -> exit 1
install_fake_chump 'echo "{\"skills_required\": \"rust,sqlite\"}"'
install_fake_gh_for_claim 'echo true'
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-001 --role worker >/dev/null 2>&1; then
    bad "missing private_repo tag should exit 1"
else
    ok "missing private_repo tag -> exit 1 (fail closed)"
fi

# Test: no push access -> exit 1
install_fake_chump 'echo "{\"skills_required\": \"rust,private_repo:owner/repo,sqlite\"}"'
install_fake_gh_for_claim 'echo false'
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-002 --role worker >/dev/null 2>&1; then
    bad "no push access should exit 1"
else
    ok "no push access -> exit 1 (fail closed)"
fi

# Test: gh api error (e.g., 404) -> exit 1
install_fake_chump 'echo "{\"skills_required\": \"private_repo:owner/not-found\"}"'
install_fake_gh_for_claim 'exit 1'
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-003 --role worker >/dev/null 2>&1; then
    bad "gh error should exit 1"
else
    ok "gh api error (404) -> exit 1 (fail closed)"
fi

# Test: chump claim fails -> exit 1
install_fake_chump 'if [[ "$1" == "claim" ]]; then exit 1; fi; echo "{\"skills_required\": \"private_repo:owner/repo\"}"'
install_fake_gh_for_claim 'echo true'
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-004 --role worker >/dev/null 2>&1; then
    bad "lease claim failure should exit 1"
else
    ok "lease claim fails (chump claim error) -> exit 1"
fi

# Test: reused folder with wrong origin -> exit 1
REUSE_DIR="${TMPDIR_CLAIM}/repo-test-005"
mkdir -p "$REUSE_DIR/.git"
git -C "$REUSE_DIR" init >/dev/null 2>&1
git -C "$REUSE_DIR" remote add origin https://github.com/owner/wrong-repo.git
install_fake_chump 'echo "{\"skills_required\": \"private_repo:owner/repo\"}"'
install_fake_gh_for_claim 'echo true'
export CHUMP_PRIVATE_WORKTREE_BASE="${TMPDIR_CLAIM}"
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-005 --role worker >/dev/null 2>&1; then
    bad "reused folder with wrong origin should exit 1"
else
    ok "reused folder with different origin -> exit 1 (fail closed)"
fi
unset CHUMP_PRIVATE_WORKTREE_BASE

# Test: bad usage -> exit 2
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" >/dev/null 2>&1; then
    bad "missing gap ID should exit 2"
else
    EXIT_CODE=$?
    if [[ $EXIT_CODE -eq 2 ]]; then
        ok "missing gap ID -> exit 2"
    else
        bad "missing gap ID should exit 2, got exit $EXIT_CODE"
    fi
fi

if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-006 --invalid-flag >/dev/null 2>&1; then
    bad "unknown flag should exit 2"
else
    EXIT_CODE=$?
    if [[ $EXIT_CODE -eq 2 ]]; then
        ok "unknown flag -> exit 2"
    else
        bad "unknown flag should exit 2, got exit $EXIT_CODE"
    fi
fi

unset CHUMP_BIN
unset CHUMP_GH_BIN

echo
echo "── private-repo-lane: ${PASS} passed, ${FAIL} failed ──"
if [[ ${FAIL} -gt 0 ]]; then
    printf 'FAILED: %s\n' "${ERRORS[@]}" >&2
    exit 1
fi
exit 0
