#!/usr/bin/env bash
# private-lane.sh — CREDIBLE-1484: private ship lane helpers (fail closed).
#
# A gap tagged `private_repo:<owner>/<repo>` (in skills_required or notes) must
# be worked in a worktree of THAT repo and shipped as a PR THERE. The public
# repo must never receive its branch, gap YAML, or a PR naming the work.
#
#   private_lane_extract_repo <text>   print owner/repo from the tag, or nothing
#   private_lane_resolve <owner/repo>  print local clone dir; exit 3 (refuse)
#                                      when the repo cannot be resolved/accessed
#                                      or equals the public origin. NEVER falls
#                                      back to the public repo.
# Clone lookup order: $CHUMP_PRIVATE_REPO_DIR (test/override),
#   ~/.chump/private/<repo>, $CHUMP_PRIVATE_REPOS_BASE/<repo>.
# Access probe: `git ls-remote origin HEAD` in the clone (override the command
# with CHUMP_PRIVATE_ACCESS_PROBE for tests).

private_lane_extract_repo() {
    printf '%s' "${1:-}" | grep -oE 'private_repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' \
        | head -1 | sed 's/^private_repo://'
}

private_lane_resolve() {
    local slug="${1:-}" name dir public_slug d
    if [[ ! "$slug" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
        echo "private-lane: REFUSE — invalid private repo slug '$slug'" >&2; return 3
    fi
    name="${slug#*/}"
    dir="${CHUMP_PRIVATE_REPO_DIR:-}"
    if [ -z "$dir" ]; then
        for d in "$HOME/.chump/private/$name" "${CHUMP_PRIVATE_REPOS_BASE:-/nonexistent}/$name"; do
            [ -d "$d/.git" ] || [ -f "$d/.git" ] && { dir="$d"; break; }
        done
    fi
    if [ -z "$dir" ] || ! { [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; }; then
        echo "private-lane: REFUSE — no local clone of private repo $slug (looked in ~/.chump/private/$name); refusing to ship publicly" >&2
        return 3
    fi
    local origin
    origin="$(git -C "$dir" remote get-url origin 2>/dev/null || true)"
    case "$origin" in
        *"$slug"|*"$slug.git") ;;
        *) echo "private-lane: REFUSE — clone $dir origin '$origin' does not match $slug" >&2; return 3 ;;
    esac
    public_slug="${CHUMP_PUBLIC_REPO_SLUG:-repairman29/chump}"
    if [ "$slug" = "$public_slug" ]; then
        echo "private-lane: REFUSE — $slug is the public repo" >&2; return 3
    fi
    if [ -n "${CHUMP_PRIVATE_ACCESS_PROBE:-}" ]; then
        eval "$CHUMP_PRIVATE_ACCESS_PROBE" >/dev/null 2>&1 || {
            echo "private-lane: REFUSE — no access to private repo $slug; refusing to ship publicly" >&2; return 3; }
    else
        git -C "$dir" ls-remote origin HEAD >/dev/null 2>&1 || {
            echo "private-lane: REFUSE — no access to private repo $slug; refusing to ship publicly" >&2; return 3; }
    fi
    printf '%s\n' "$dir"
}
