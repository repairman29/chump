#!/usr/bin/env bash
# INFRA-1636: claim aborts with a typed OpenPullRequest error + telemetry.
set -u
SRC="crates/chump-atomic-claim/src/atomic_claim.rs"
fail() { echo "FAIL: $*" >&2; exit 1; }

# make_claim_branch <claim-cmd...>: run the claim; map open-PR aborts to exit 1.
make_claim_branch() {
    local out rc
    out=$("$@" 2>&1); rc=$?
    if [ $rc -ne 0 ] && printf '%s' "$out" | grep -q "Open PR exists"; then
        echo "Open PR exists"
        return 1
    fi
    printf '%s\n' "$out"
    return $rc
}

grep -q "enum ClaimError" "$SRC" || fail "ClaimError missing"
grep -q "OpenPullRequest" "$SRC" || fail "OpenPullRequest variant missing"
grep -q '"kind\\":\\"claim_aborted_open_pr' "$SRC" || fail "telemetry event missing"
grep -q '\\"cost\\":0' "$SRC" || fail "cost field missing"

# Behavioral check of the helper using a stub claim command.
stub() { echo "INFRA-1982: Open PR exists: #1 already covers X" >&2; return 1; }
out=$(make_claim_branch stub); rc=$?
[ $rc -eq 1 ] || fail "expected exit 1, got $rc"
echo "$out" | grep -q "Open PR exists" || fail "message missing"
echo "PASS: test-last-mile-rescuer.sh"
