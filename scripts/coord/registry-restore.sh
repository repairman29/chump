#!/usr/bin/env bash
# registry-restore.sh — RESILIENT-1902
#
# Seed a hub's canonical gap registry (state.db) from an off-node snapshot
# written by scripts/coord/registry-snapshot.sh — either a local .db.gz path
# or a refs/stash/registry/<date> ref on origin.
#
# Usage:
#   scripts/coord/registry-restore.sh --from <path.db.gz|refs/stash/registry/<date>> [--into <path>]
set -euo pipefail

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=scripts/coord/lib/state-store.sh
source "$SELF_ROOT/scripts/coord/lib/state-store.sh"
# The canonical checkout to fetch/restore into — same precedence as
# state-store.sh's own default root (fixture repos in tests, linked worktrees
# in prod resolve correctly instead of always meaning "where this script
# physically lives").
REPO_ROOT="${CHUMP_REPO:-${CHUMP_HOME:-$PWD}}"

FROM=""
INTO=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --from) FROM="$2"; shift 2 ;;
        --into) INTO="$2"; shift 2 ;;
        -h|--help)
            echo "usage: registry-restore.sh --from <path.db.gz|refs/stash/registry/<date>> [--into <path>]"
            exit 0
            ;;
        *) echo "registry-restore: unknown arg: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$FROM" ]]; then
    echo "usage: registry-restore.sh --from <path.db.gz|refs/stash/registry/<date>> [--into <path>]" >&2
    exit 2
fi

INTO="${INTO:-$(chump_state_db "$REPO_ROOT")}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
GZ="$TMP/state.db.gz"

case "$FROM" in
    refs/stash/registry/*)
        DATE="${FROM##*/}"
        git -C "$REPO_ROOT" fetch origin "+$FROM:refs/stash/registry/$DATE" --quiet \
            || { echo "registry-restore: could not fetch $FROM from origin" >&2; exit 1; }
        git -C "$REPO_ROOT" show "refs/stash/registry/$DATE:state-$DATE.db.gz" > "$GZ" 2>/dev/null \
            || { echo "registry-restore: $FROM did not contain state-$DATE.db.gz" >&2; exit 1; }
        ;;
    *.gz)
        [[ -f "$FROM" ]] || { echo "registry-restore: no such file: $FROM" >&2; exit 1; }
        cp "$FROM" "$GZ"
        ;;
    *)
        echo "registry-restore: --from must be a *.db.gz path or refs/stash/registry/<date>, got: $FROM" >&2
        exit 2
        ;;
esac

RAW="$TMP/state.db"
gunzip -c "$GZ" > "$RAW"

CHECK="$(sqlite3 "$RAW" "PRAGMA integrity_check;" 2>/dev/null || true)"
if [[ "$CHECK" != "ok" ]]; then
    echo "registry-restore: integrity check failed on restored db (from $FROM): $CHECK" >&2
    exit 1
fi

ROW_COUNT="$(sqlite3 "$RAW" "SELECT COUNT(*) FROM gaps;" 2>/dev/null || echo "?")"

mkdir -p "$(dirname "$INTO")"
if [[ -f "$INTO" ]]; then
    cp "$INTO" "$INTO.pre-restore-$(date -u +%Y%m%dT%H%M%SZ)"
fi
cp "$RAW" "$INTO"

AMBIENT_EMIT="$SELF_ROOT/scripts/dev/ambient-emit.sh"
if [[ -x "$AMBIENT_EMIT" ]]; then
    # scanner-anchor: "kind":"registry_snapshot_restored"
    bash "$AMBIENT_EMIT" registry_snapshot_restored \
        source="$FROM" rows="$ROW_COUNT" into="$INTO" \
        2>/dev/null || true
fi

echo "registry-restore: restored $ROW_COUNT gaps into $INTO (source: $FROM)"
