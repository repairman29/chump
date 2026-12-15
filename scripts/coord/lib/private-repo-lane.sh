#!/usr/bin/env bash
# scripts/coord/lib/private-repo-lane.sh — CREDIBLE-1484: private ship lane primitives.
#
# A gap whose work must stay private (chump-proprietary, chump-registry, ...)
# carries a `private_repo:<owner>/<repo>` tag in its `skills_required` field
# (same convention as the existing `external_repo:<owner>/<repo>` tag —
# lowercase, single colon, slash separator). These two functions are the
# entire contract:
#
#   private_repo_tag_from_skills <skills_required_csv>
#       -> prints "<owner>/<repo>" on stdout, empty + exit 1 if no tag/malformed
#
#   private_repo_push_access <owner>/<repo>
#       -> exit 0 if the authenticated `gh` identity has push access,
#          exit 1 otherwise (missing repo, no auth, read-only token, network
#          error — all fail CLOSED, same exit code, no distinction. A caller
#          that cannot tell "repo is gone" from "I have no token" must treat
#          both as "refuse", never as "fall back to the public repo").
#
# Sourced by scripts/coord/private-ship-claim.sh and
# scripts/ci/test-private-repo-lane.sh. Kept dependency-free (no state.db,
# no network beyond the one `gh api` call) so it is trivially unit-testable.

private_repo_tag_from_skills() {
    local skills="${1:-}"
    local tag rest
    # skills_required is a comma-separated tag list; find the first segment
    # that starts with "private_repo:".
    tag="$(printf '%s' "$skills" | tr ',' '\n' | grep -m1 '^private_repo:' || true)"
    if [[ -z "$tag" ]]; then
        return 1
    fi
    rest="${tag#private_repo:}"
    if [[ -z "$rest" ]]; then
        return 1
    fi
    # Exactly one slash, non-empty owner and repo, all-lowercase (mirrors
    # validate_external_repo_tag in crates/chump-handoff/src/external_repo_schema.rs).
    if [[ "$rest" != */* ]] || [[ "$rest" == */ ]] || [[ "$rest" == /* ]]; then
        return 1
    fi
    if [[ "${rest//[a-z0-9._\/-]/}" != "" ]]; then
        return 1
    fi
    printf '%s\n' "$rest"
    return 0
}

private_repo_push_access() {
    local repo="${1:?Usage: private_repo_push_access <owner>/<repo>}"
    local gh_bin="${CHUMP_GH_BIN:-gh}"
    local out
    out="$("$gh_bin" api "repos/${repo}" --jq '.permissions.push' 2>/dev/null)" || return 1
    [[ "$out" == "true" ]]
}
