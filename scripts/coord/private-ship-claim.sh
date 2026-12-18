#!/usr/bin/env bash
# scripts/coord/private-ship-claim.sh — CREDIBLE-1484: private ship lane.
#
# Entry point for a gap tagged `private_repo:<owner>/<repo>` in
# skills_required. The public repairman29/chump worktree is NEVER the ship
# target for this gap: this script claims the lease in the normal canonical
# registry (bookkeeping only, via `chump claim --lease-only` — no worktree
# is created in the chump repo), then clones/updates a SEPARATE worktree of
# the PRIVATE target repo whose own `origin` remote IS that repo. From that
# point on, the existing `scripts/coord/bot-merge.sh` works UNMODIFIED: it
# pushes to "origin" and `gh pr create` infers the repo from the cwd's
# remote, so the PR lands in the private repo, never in chump.
#
# FAIL CLOSED (AC3): if the tag is missing/malformed, or the caller lacks
# push access to the named repo (no token, read-only deploy key, repo
# renamed/deleted, network error — all collapsed to one outcome), this
# script refuses the gap with a non-zero exit and a clear message. It never
# falls back to claiming/working the gap against the public repo.
#
# Usage:
#   private-ship-claim.sh <GAP-ID> [--role ROLE] [--session ID]
#
# On success prints the private worktree path + branch + the exact
# bot-merge invocation to run next, and exits 0.
#
# Docs: docs/process/PRIVATE_SHIP_LANE.md
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=scripts/coord/lib/private-repo-lane.sh
source "${SCRIPT_DIR}/lib/private-repo-lane.sh"

GAP_ID="${1:-}"
if [[ -z "$GAP_ID" || "$GAP_ID" == -* ]]; then
    echo "Usage: private-ship-claim.sh <GAP-ID> [--role ROLE] [--session ID]" >&2
    exit 2
fi
shift

ROLE="worker"
SESSION_ID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --role) ROLE="$2"; shift 2 ;;
        --session) SESSION_ID="$2"; shift 2 ;;
        *) echo "private-ship-claim: unknown arg: $1" >&2; exit 2 ;;
    esac
done

CHUMP_BIN="${CHUMP_BIN:-chump}"
CHUMP_GH_BIN="${CHUMP_GH_BIN:-gh}"

cd "$REPO_ROOT"

SKILLS="$("$CHUMP_BIN" gap show "$GAP_ID" --json 2>/dev/null | jq -r '.skills_required // empty' 2>/dev/null || true)"

TARGET_REPO=""
if ! TARGET_REPO="$(private_repo_tag_from_skills "$SKILLS")"; then
    echo "private-ship-claim: $GAP_ID has no well-formed private_repo:<owner>/<repo> tag in skills_required (got: '${SKILLS}'). Not a private-lane gap — refusing (fail closed)." >&2
    exit 1
fi

echo "[private-ship-claim] $GAP_ID -> private_repo:$TARGET_REPO"

if ! private_repo_push_access "$TARGET_REPO"; then
    echo "private-ship-claim: no push access to '$TARGET_REPO' (missing repo, unauthenticated gh, read-only token, or network error). Refusing $GAP_ID — NOT falling back to the public repo." >&2
    exit 1
fi

PRIVATE_BASE="${CHUMP_PRIVATE_WORKTREE_BASE:-/tmp}"
REPO_NAME="${TARGET_REPO##*/}"
GAP_LOWER="$(printf '%s' "$GAP_ID" | tr '[:upper:]' '[:lower:]')"
PRIVATE_DIR="${PRIVATE_BASE}/${REPO_NAME}-${GAP_LOWER}"
BRANCH="chump/${GAP_LOWER}-private"

# Validate/setup private worktree BEFORE claiming the lease. If any step
# fails, we exit 1 without polluting state.db with a failed claim.
if [[ -d "$PRIVATE_DIR/.git" ]]; then
    # INFRA-779-style guard: the worktree's own origin must still be the
    # named private repo. A directory reused across gaps/repos is a fail-
    # closed condition, not a "just push anyway" condition.
    existing_origin="$(git -C "$PRIVATE_DIR" remote get-url origin 2>/dev/null | sed -E 's#.*[:/]([^/]+/[^/.]+)(\.git)?$#\1#')"
    if [[ "$existing_origin" != "$TARGET_REPO" ]]; then
        echo "private-ship-claim: $PRIVATE_DIR already exists with origin '$existing_origin' != '$TARGET_REPO'. Refusing to reuse it." >&2
        exit 1
    fi
    git -C "$PRIVATE_DIR" fetch origin main --quiet
else
    "$CHUMP_GH_BIN" repo clone "$TARGET_REPO" "$PRIVATE_DIR" -- --quiet
fi

# All validation passed. Now claim the canonical lease in state.db.
# lease-only: no worktree is created inside the chump repo for this gap.
LEASE_ARGS=("$GAP_ID" --role "$ROLE" --lease-only)
if [[ -n "$SESSION_ID" ]]; then
    LEASE_ARGS+=(--session "$SESSION_ID")
fi
if ! "$CHUMP_BIN" claim "${LEASE_ARGS[@]}"; then
    echo "private-ship-claim: canonical lease claim failed for $GAP_ID — refusing (no private worktree created)." >&2
    exit 1
fi

git -C "$PRIVATE_DIR" checkout -B "$BRANCH" "origin/main" --quiet

cat <<EOF
[private-ship-claim] $GAP_ID claimed for private repo $TARGET_REPO
  worktree : $PRIVATE_DIR
  branch   : $BRANCH

Work in that worktree, then ship with (origin there is $TARGET_REPO, so
bot-merge opens the PR in $TARGET_REPO, never in the public chump repo):
  cd "$PRIVATE_DIR"
  bash "$REPO_ROOT/scripts/coord/bot-merge.sh" --gap $GAP_ID --auto-merge
EOF
