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

echo
echo "── private-repo-lane: ${PASS} passed, ${FAIL} failed ──"
if [[ ${FAIL} -gt 0 ]]; then
    printf 'FAILED: %s\n' "${ERRORS[@]}" >&2
    exit 1
fi
exit 0
