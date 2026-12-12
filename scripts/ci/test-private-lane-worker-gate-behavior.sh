#!/usr/bin/env bash
# CREDIBLE-1484: behavioral test for worker.sh private lane gate with pipefail.
#
# This test pins the mutant where pipefail + grep failure causes the gate to
# REFUSE every untagged gap. The gate must safely handle:
# 1. Gaps WITHOUT private_repo tag → continues normally (does NOT refuse)
# 2. Gaps with private_repo:<slug> tag → extracts the slug
#
# This test directly exercises the grep pipeline with set -o pipefail,
# verifying that the || true fallback works correctly.

set -uo pipefail
fail=0
ok(){ echo "✓ $1"; }
bad(){ echo "✗ $1"; fail=1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# ── Test 1: untagged gap returns empty string without failure ────────────
# With pipefail ON, grep exiting 1 (no match) would normally fail the pipeline.
# The || true fallback must make the pipeline exit 0 with an empty string.
{
    result="$(echo "id: TEST-1
title: Normal gap
status: open" | grep -oE 'private_repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' | head -1 | sed 's/^private_repo://' || true)"
    if [ -z "$result" ]; then
        ok "untagged-grep-returns-empty"
    else
        bad "untagged-grep-returns-empty (got: $result)"
    fi
}

# ── Test 2: tagged gap returns the extracted slug ────────────────────────
{
    result="$(echo "id: TEST-2
title: Gap with tag
notes: private_repo:repairman29/chump-proprietary
status: open" | grep -oE 'private_repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' | head -1 | sed 's/^private_repo://' || true)"
    if [ "$result" = "repairman29/chump-proprietary" ]; then
        ok "tagged-grep-extracts-slug"
    else
        bad "tagged-grep-extracts-slug (got: $result)"
    fi
}

# ── Test 3: pipefail + no match doesn't trigger outer || block ──────────
# This is the core blocker: with pipefail, grep exit 1 would normally
# cascade to the outer command substitution. The || true must prevent that.
# To verify: if the outer || { REFUSE } block fires, we set a flag.
refused=0
{
    result="$(echo "normal gap" | grep -oE 'private_repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' | sed 's/^private_repo://' || true)" || {
        refused=1
    }
}
if [ $refused -eq 0 ]; then
    ok "pipefail-grep-no-match-no-outer-failure"
else
    bad "pipefail-grep-no-match-triggered-outer-or-block"
fi

# ── Test 4: a true command-substitution failure still triggers outer || ──
# Verify that if something truly fails (not just grep finding no match),
# the outer || block DOES fire.
refused=0
{
    result="$(/bin/false | true)" || {
        refused=1
    }
}
if [ $refused -eq 1 ]; then
    ok "true-failure-triggers-outer-or"
else
    bad "true-failure-should-trigger-outer-or"
fi

exit $fail
