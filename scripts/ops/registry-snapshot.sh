#!/usr/bin/env bash
# registry-snapshot.sh — RESILIENT-1902: daily off-node snapshot of the
# canonical state.db, independent of the rclone/Drive offsite path
# (scripts/ops/store-backup.sh, RESILIENT-2282). Takes a sqlite .backup,
# gzips it, and pushes it as a bare commit to refs/stash/registry/<date> on
# origin (no CI — see docs/process/STASHED_WORK.md for the ref convention).
# Pair: scripts/ops/registry-restore-drill.sh proves the newest push is
# fetchable + restorable; src/registry_cli.rs (`chump registry restore`)
# rebuilds a hub from it.
#
#   registry-snapshot.sh [--keep N]   default keep: 14 local dated snapshots
#
# Refuses to snapshot a collapsed store (reuses store-guard.sh, RESILIENT-2282).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CHUMP_REPO_ROOT:-$(cd "$HERE/../.." && pwd)}"
# shellcheck source=../coord/lib/state-store.sh
. "$REPO_ROOT/scripts/coord/lib/state-store.sh"
# shellcheck source=../coord/lib/store-guard.sh
. "$REPO_ROOT/scripts/coord/lib/store-guard.sh"

# The git checkout to push the snapshot ref from/to (defaults to REPO_ROOT;
# tests point this at a throwaway fixture clone while REPO_ROOT stays the
# real checkout so the lib sources above still resolve).
GIT_ROOT="${CHUMP_REGISTRY_GIT_ROOT:-$REPO_ROOT}"

DB="${CHUMP_STATE_DB:-$(chump_state_db "$REPO_ROOT")}"
SDIR="${CHUMP_REGISTRY_SNAPSHOT_DIR:-$(dirname "$DB")/registry-snapshots}"
KEEP="${CHUMP_REGISTRY_SNAPSHOT_KEEP:-14}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
DATE="${CHUMP_REGISTRY_SNAPSHOT_DATE:-$(date -u +%Y-%m-%d)}"
REMOTE="${CHUMP_REGISTRY_SNAPSHOT_REMOTE:-origin}"
# scanner-anchor: "kind":"registry_snapshot_ok"
# scanner-anchor: "kind":"registry_snapshot_failed"
emit() { mkdir -p "$(dirname "$AMBIENT")"; printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:+,$2}" >>"$AMBIENT"; }

[[ -f "$DB" ]] || { echo "registry-snapshot: no store at $DB" >&2; exit 2; }
mkdir -p "$SDIR"
store_guard_check "$DB" "$(dirname "$DB")/backups" || { echo "registry-snapshot: refusing to snapshot a collapsed store" >&2; exit 3; }

RAW="$SDIR/state-$DATE.db"
GZ="$RAW.gz"
rm -f "$RAW.tmp" "$GZ"
sqlite3 "$DB" ".backup '$RAW.tmp'" || { echo "registry-snapshot: .backup failed" >&2; rm -f "$RAW.tmp"; exit 1; }
[[ "$(sqlite3 "$RAW.tmp" 'PRAGMA integrity_check;' 2>/dev/null)" == "ok" ]] || { echo "registry-snapshot: integrity_check failed" >&2; rm -f "$RAW.tmp"; exit 1; }
mv -f "$RAW.tmp" "$RAW"
COUNT="$(sqlite3 "$RAW" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null || echo 0)"
gzip -kf "$RAW"

REF="refs/stash/registry/$DATE"
BLOB="$(git -C "$GIT_ROOT" hash-object -w "$GZ")" || { echo "registry-snapshot: hash-object failed" >&2; emit registry_snapshot_failed "\"step\":\"hash-object\""; exit 1; }
TREE="$(printf '100644 blob %s\tstate.db.gz\n' "$BLOB" | git -C "$GIT_ROOT" mktree)" || { echo "registry-snapshot: mktree failed" >&2; emit registry_snapshot_failed "\"step\":\"mktree\""; exit 1; }
COMMIT="$(git -C "$GIT_ROOT" commit-tree "$TREE" -m "registry snapshot $DATE (gaps=$COUNT, RESILIENT-1902)")" || { echo "registry-snapshot: commit-tree failed" >&2; emit registry_snapshot_failed "\"step\":\"commit-tree\""; exit 1; }
if ! git -C "$GIT_ROOT" push "$REMOTE" "$COMMIT:$REF"; then
  echo "registry-snapshot: push of $REF to $REMOTE failed" >&2
  emit registry_snapshot_failed "\"step\":\"push\",\"ref\":\"$REF\""
  exit 4
fi
echo "registry-snapshot: pushed $REF (gaps=$COUNT) from $GZ"

# retention: keep newest $KEEP local dated snapshots (remote refs/stash/* age out via orphan-branch-sweeper conventions)
ls -1 "$SDIR"/state-*.db 2>/dev/null | sort -r | tail -n +"$((KEEP + 1))" | while read -r old; do rm -f "$old" "$old.gz"; done

emit registry_snapshot_ok "\"ref\":\"$REF\",\"gaps\":$COUNT,\"file\":\"$GZ\""
