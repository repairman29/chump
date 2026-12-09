#!/usr/bin/env bash
# registry-snapshot.sh — RESILIENT-1902
#
# Daily off-node snapshot of the canonical gap registry (state.db) so a dead
# hub never costs registry rows again:
#   1. sqlite3 .backup of the live state.db -> ~/.chump/snapshots/state-<date>.db
#   2. gzip it, prune local copies to the newest CHUMP_REGISTRY_SNAPSHOT_KEEP
#      (default 14)
#   3. push the gzip blob as a ref-only commit to refs/stash/registry/<date>
#      on origin (no CI — it is not refs/heads/*, see docs/process/STASHED_WORK.md)
#
# scp to a reachable slim node is intentionally deferred to the tailnet gap
# (see gap description) — this script only handles the local-copy + origin
# ref leg.
#
# Usage: scripts/coord/registry-snapshot.sh [--keep N]
#
# Env overrides (mainly for scripts/ci/test-registry-snapshot.sh):
#   CHUMP_REGISTRY_SNAPSHOT_DIR    local snapshot dir (default ~/.chump/snapshots)
#   CHUMP_REGISTRY_SNAPSHOT_DATE   date stamp to use instead of `date -u +%Y-%m-%d`
#   CHUMP_REGISTRY_SNAPSHOT_KEEP   local retention count (default 14)
set -euo pipefail

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=scripts/coord/lib/state-store.sh
source "$SELF_ROOT/scripts/coord/lib/state-store.sh"
# The canonical checkout to snapshot/push from — same precedence as
# state-store.sh's own default root, so a fixture repo (tests) or a linked
# worktree resolves correctly instead of always meaning "where this script
# physically lives".
REPO_ROOT="${CHUMP_REPO:-${CHUMP_HOME:-$PWD}}"

KEEP="${CHUMP_REGISTRY_SNAPSHOT_KEEP:-14}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --keep) KEEP="$2"; shift 2 ;;
        -h|--help)
            echo "usage: registry-snapshot.sh [--keep N]"
            exit 0
            ;;
        *) echo "registry-snapshot: unknown arg: $1" >&2; exit 2 ;;
    esac
done

STATE_DB="$(chump_state_db "$REPO_ROOT")"
if [[ ! -f "$STATE_DB" ]]; then
    echo "registry-snapshot: no state.db at $STATE_DB — nothing to snapshot" >&2
    exit 1
fi

SNAP_DIR="${CHUMP_REGISTRY_SNAPSHOT_DIR:-$HOME/.chump/snapshots}"
mkdir -p "$SNAP_DIR"

DATE="${CHUMP_REGISTRY_SNAPSHOT_DATE:-$(date -u +%Y-%m-%d)}"
RAW="$SNAP_DIR/state-$DATE.db"
GZ="$RAW.gz"

rm -f "$RAW" "$GZ"
sqlite3 "$STATE_DB" ".backup '$RAW'"
gzip -f "$RAW"

ROW_COUNT="$(sqlite3 "$STATE_DB" "SELECT COUNT(*) FROM gaps;" 2>/dev/null || echo "?")"

# Prune local copies, keep the newest $KEEP.
shopt -s nullglob
mapfile -t ALL_SNAPS < <(ls -1t "$SNAP_DIR"/state-*.db.gz 2>/dev/null)
shopt -u nullglob
if (( ${#ALL_SNAPS[@]} > KEEP )); then
    for ((i = KEEP; i < ${#ALL_SNAPS[@]}; i++)); do
        rm -f "${ALL_SNAPS[$i]}"
    done
fi

PUSHED=0
PUSH_DETAIL="no origin remote"
if git -C "$REPO_ROOT" remote get-url origin >/dev/null 2>&1; then
    BLOB="$(git -C "$REPO_ROOT" hash-object -w "$GZ")"
    TREE="$(printf '100644 blob %s\t%s\n' "$BLOB" "state-$DATE.db.gz" | git -C "$REPO_ROOT" mktree)"
    COMMIT="$(git -C "$REPO_ROOT" commit-tree "$TREE" -m "registry snapshot $DATE ($ROW_COUNT gaps)")"
    if git -C "$REPO_ROOT" push origin "$COMMIT:refs/stash/registry/$DATE" 2>/dev/null; then
        PUSHED=1
        PUSH_DETAIL="refs/stash/registry/$DATE"
    else
        PUSH_DETAIL="push to refs/stash/registry/$DATE failed (may already exist today)"
    fi
fi

AMBIENT_EMIT="$SELF_ROOT/scripts/dev/ambient-emit.sh"
if [[ -x "$AMBIENT_EMIT" ]]; then
    # scanner-anchor: "kind":"registry_snapshot_created"
    bash "$AMBIENT_EMIT" registry_snapshot_created \
        date="$DATE" rows="$ROW_COUNT" pushed="$PUSHED" \
        2>/dev/null || true
fi

echo "registry-snapshot: $GZ ($ROW_COUNT gaps) — $PUSH_DETAIL"
