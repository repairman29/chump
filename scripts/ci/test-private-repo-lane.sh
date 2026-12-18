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

install_fake_gh 'echo null'
if private_repo_push_access "repairman29/chump-proprietary"; then
    bad "push:null (token lacks permission visibility) should refuse"
else
    ok "push:null -> access refused (fail closed, mutant == 'true'→!= 'false' would survive)"
fi

install_fake_gh 'echo'
if private_repo_push_access "repairman29/chump-proprietary"; then
    bad "empty output (malformed response) should refuse"
else
    ok "empty output -> access refused (fail closed, mutant == 'true'→!= 'false' would survive)"
fi

unset CHUMP_GH_BIN

# Clean up first temp dir before moving to the second section
rm -rf "$TMPDIR_ROOT"

# ── private-ship-claim.sh integration tests ──────────────────────────────

TMPDIR_CLAIM="$(mktemp -d)"
# Set up cleanup for the claim temp dir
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

# Test: no push access -> exit 1 (AND it refuses BEFORE attempting clone AND BEFORE claiming lease)
# The push check must refuse with "no push access" message, not exit via
# a failed clone attempt or a leaked lease. We verify by:
# 1. Giving gh a fake that succeeds for clone (so if push guard is deleted, clone would proceed)
# 2. Giving chump a fake that TRACKS if claim was called (so if claim is moved before push check, we detect it)
# 3. Failing the push check api call
# If push check is working, script exits before clone and before claim.
CLAIM_TRACKER="${TMPDIR_CLAIM}/TEST-002-claim-track"
rm -f "$CLAIM_TRACKER"

TEST002_FAKE_CHUMP="$(mktemp)"
cat > "$TEST002_FAKE_CHUMP" << 'FAKEEOF'
#!/usr/bin/env bash
if [[ "$1" == "claim" ]]; then
    echo "CLAIM WAS CALLED" >> "TRACKER_PLACEHOLDER"
    exit 1
fi
echo '{"skills_required": "rust,private_repo:owner/repo,sqlite"}'
FAKEEOF
sed -i "s|TRACKER_PLACEHOLDER|$CLAIM_TRACKER|g" "$TEST002_FAKE_CHUMP"
chmod +x "$TEST002_FAKE_CHUMP"

TEST002_FAKE_GH="$(mktemp)"
cat > "$TEST002_FAKE_GH" << 'FAKEEOF'
#!/usr/bin/env bash
if [[ "$1" == "api" ]]; then
    echo false
    exit 0
elif [[ "$1" == "repo" ]] && [[ "$2" == "clone" ]]; then
    # This should NOT be called if push check is working
    mkdir -p "$4/.git"
    exit 0
fi
exit 1
FAKEEOF
chmod +x "$TEST002_FAKE_GH"

export CHUMP_BIN="$TEST002_FAKE_CHUMP"
export CHUMP_GH_BIN="$TEST002_FAKE_GH"

if OUTPUT="$(bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-002 --role worker 2>&1)"; then
    bad "no push access should cause non-zero exit, got success"
elif grep -q "no push access" <<<"$OUTPUT"; then
    if [[ -f "$CLAIM_TRACKER" ]]; then
        bad "no push access: claim should not be called (mutant survives: move chump claim before push check)"
    else
        ok "no push access -> exit 1 with correct message, claim not called (guard + order pinned)"
    fi
elif grep -q "already exists with origin" <<<"$OUTPUT"; then
    bad "push check should exit before origin guard: got origin guard error instead"
else
    bad "no push access should exit 1 with 'no push access' message"
fi

rm -f "$TEST002_FAKE_CHUMP" "$TEST002_FAKE_GH"

# Test: push check gate actually blocks before clone AND before claiming
# FAKE_GH_TRACK only succeeds for `repo clone`, fails for `api` (exits 1).
# FAKE_CHUMP_TRACK tracks if claim is called.
# If push check is in place, script calls `gh api` first (for push access check),
# which fails, and script exits 1 with "no push access" before attempting clone or claim.
# If push check is deleted (mutant), script skips to `repo clone`, succeeds, then calls claim.
# Test must fail on mutant (push check deleted) → that's the proof the guard works.
# Test must also verify claim is not called on push check failure → that's proof of order.
TMPDIR_TRACK="${TMPDIR_CLAIM}/track"
mkdir -p "$TMPDIR_TRACK"

CLAIM_TRACK_FILE="${TMPDIR_TRACK}/claim-calls"
rm -f "$CLAIM_TRACK_FILE"

FAKE_GH_TRACK="${TMPDIR_TRACK}/gh-push-check-guard"
printf '#!/usr/bin/env bash\nif [[ "$1" == "repo" ]] && [[ "$2" == "clone" ]]; then mkdir -p "$4/.git"; git -C "$4" init >/dev/null 2>&1; git -C "$4" remote add origin "https://github.com/owner/repo.git"; exit 0; fi\nexit 1\n' > "$FAKE_GH_TRACK"
chmod +x "$FAKE_GH_TRACK"

FAKE_CHUMP_TRACK="${TMPDIR_TRACK}/chump-claim-tracker"
cat > "$FAKE_CHUMP_TRACK" << 'FAKEEOF'
#!/usr/bin/env bash
if [[ "$1" == "claim" ]]; then
    echo "CLAIM_CALLED" >> "CLAIMFILE_PLACEHOLDER"
    exit 1
fi
echo '{"skills_required": "private_repo:owner/repo"}'
FAKEEOF
sed -i "s|CLAIMFILE_PLACEHOLDER|$CLAIM_TRACK_FILE|g" "$FAKE_CHUMP_TRACK"
chmod +x "$FAKE_CHUMP_TRACK"

export CHUMP_BIN="$FAKE_CHUMP_TRACK"
export CHUMP_GH_BIN="$FAKE_GH_TRACK"
export CHUMP_PRIVATE_WORKTREE_BASE="$TMPDIR_TRACK"

# Capture exit code WITHOUT || true, so we can detect if push check is deleted (mutant survives)
OUTPUT="$(bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-006 --role worker 2>&1)" || EXIT_CODE=$?
if [[ -z "${EXIT_CODE:-}" ]]; then
    EXIT_CODE=0
fi

if [[ $EXIT_CODE -ne 0 ]] && grep -q "no push access" <<<"$OUTPUT"; then
    if [[ -f "$CLAIM_TRACK_FILE" ]]; then
        bad "push check test: claim should not be called on push failure (mutant survives: move chump claim before push check)"
    else
        ok "push check: guard blocks before clone and before claim (fake gh fails for api, claim not called)"
    fi
elif [[ $EXIT_CODE -eq 0 ]]; then
    bad "push check test: script exited 0 (mutant survives — if push check deleted, this would succeed)"
else
    bad "push check test: script exited $EXIT_CODE without 'no push access' message"
fi

unset CHUMP_GH_BIN
unset CHUMP_PRIVATE_WORKTREE_BASE

# Test: gh api error (e.g., 404) -> exit 1
install_fake_chump 'echo "{\"skills_required\": \"private_repo:owner/not-found\"}"'
install_fake_gh_for_claim 'exit 1'
if bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-003 --role worker >/dev/null 2>&1; then
    bad "gh error should exit 1"
else
    ok "gh api error (404) -> exit 1 (fail closed)"
fi

# Test: chump claim fails -> exit 1 (and clone succeeded first)
# The fake gh must create a real git repo for clone, so the ONLY failure point is the lease claim.
# Without this, clone fails before lease claim is checked, and the test passes whether or not the check exists.
CLAIM_FAIL_DIR="${TMPDIR_CLAIM}/repo-test-004"
install_fake_chump 'if [[ "$1" == "claim" ]]; then exit 1; fi; echo "{\"skills_required\": \"private_repo:owner/repo\"}"'
install_fake_gh_for_claim 'if [[ "$1" == "repo" ]] && [[ "$2" == "clone" ]]; then mkdir -p "$4/.git"; git -C "$4" init >/dev/null 2>&1; git -C "$4" remote add origin "https://github.com/owner/repo.git"; exit 0; fi; echo true'
export CHUMP_PRIVATE_WORKTREE_BASE="${TMPDIR_CLAIM}"

CLAIM_OUTPUT="$(bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-004 --role worker 2>&1)" || CLAIM_EXIT=$?
if [[ -z "${CLAIM_EXIT:-}" ]]; then
    CLAIM_EXIT=0
fi
if [[ $CLAIM_EXIT -eq 0 ]]; then
    bad "lease claim failure should exit 1"
elif grep -q "canonical lease claim failed" <<<"$CLAIM_OUTPUT"; then
    ok "lease claim fails (chump claim error) -> exit 1 with correct message (guard pinned)"
else
    bad "lease claim failure: script exited $CLAIM_EXIT but missing 'canonical lease claim failed' message"
fi

unset CHUMP_PRIVATE_WORKTREE_BASE

# Test: reused folder with wrong origin -> exit 1 (BEFORE fetch, not via fetch failure)
# Verify the origin guard check catches mismatched origins. The error message
# should mention "already exists with origin", confirming the guard ran.
REUSE_DIR="${TMPDIR_CLAIM}/repo-test-005"
mkdir -p "$REUSE_DIR/.git"
git -C "$REUSE_DIR" init >/dev/null 2>&1
git -C "$REUSE_DIR" remote add origin https://github.com/owner/wrong-repo.git

install_fake_chump 'echo "{\"skills_required\": \"private_repo:owner/repo\"}"'
install_fake_gh_for_claim 'echo true'
export CHUMP_PRIVATE_WORKTREE_BASE="${TMPDIR_CLAIM}"

FETCH_OUTPUT="$(bash "${REPO_ROOT}/scripts/coord/private-ship-claim.sh" TEST-005 --role worker 2>&1 || true)"
if grep -q "already exists with origin" <<<"$FETCH_OUTPUT"; then
    ok "reused folder with different origin -> exit 1 (origin guard blocks)"
else
    bad "origin guard should refuse with 'already exists with origin' message"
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
