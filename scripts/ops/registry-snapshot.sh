#!/usr/bin/env bash
# Rust-Twin: crates/chump-gap-store/src/lib.rs
# registry-snapshot.sh — RESILIENT-1902: daily OFF-NODE snapshot of the canonical
# state.db so a dead hub never costs registry rows again.
#
# scripts/ops/store-backup.sh (RESILIENT-2282) already covers LOCAL + rclone
# offsite backups. This script is the git-native offsite leg: it gzips a
# `.backup` copy of the live store and pushes it to a durable
# `refs/stash/registry/<date>` ref on origin (per docs/process/STASHED_WORK.md)
# — no CI triggered (refs/stash/* is not refs/heads/*) — and, best-effort, scps
# the same blob to another declared node (default: slim) under
# ~/.chump/snapshots/. `chump registry restore --from <path|ref>` reads either
# copy back. Retention: keep the newest CHUMP_REGISTRY_SNAPSHOT_KEEP (14) dated
# refs on origin, pruning older ones.
#
#   registry-snapshot.sh [--no-scp]
#
# Writes a receipt at <state-dir>/snapshots/last-push (mtime + contents =
# last successful push date) so fleet-doctor's registry-snapshot-freshness
# check can tell staleness without a network call.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_ROOT="$(cd "$HERE/../.." && pwd)"
# REPO_ROOT is the git checkout the snapshot is pushed FROM/TO (its origin
# remote receives refs/stash/registry/<date>) — test fixtures override it via
# CHUMP_REPO_ROOT to a throwaway repo. LIB_ROOT (always the real checkout the
# script lives in) is where the shared shell libs are sourced from, so a test
# fixture repo need not carry its own copy of them.
REPO_ROOT="${CHUMP_REPO_ROOT:-$LIB_ROOT}"
# shellcheck source=../coord/lib/state-store.sh
. "$LIB_ROOT/scripts/coord/lib/state-store.sh"
# shellcheck source=../coord/lib/store-guard.sh
. "$LIB_ROOT/scripts/coord/lib/store-guard.sh"

DB="${CHUMP_STATE_DB:-$(chump_state_db "$REPO_ROOT")}"
SNAP_DIR="${CHUMP_REGISTRY_SNAPSHOT_DIR:-$(dirname "$DB")/snapshots}"
KEEP="${CHUMP_REGISTRY_SNAPSHOT_KEEP:-14}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
DATE="${CHUMP_REGISTRY_SNAPSHOT_DATE:-$(date -u +%Y-%m-%d)}"
SLIM_HOST="${CHUMP_REGISTRY_SNAPSHOT_SLIM_HOST:-slim}"
# scanner-anchor: "kind":"registry_snapshot_ok"
# scanner-anchor: "kind":"registry_snapshot_failed"
emit() { mkdir -p "$(dirname "$AMBIENT")"; printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:+,$2}" >>"$AMBIENT"; }

[[ -f "$DB" ]] || { echo "registry-snapshot: no store at $DB" >&2; exit 2; }
mkdir -p "$SNAP_DIR"
store_guard_check "$DB" "$(dirname "$DB")/backups" || { echo "registry-snapshot: refusing to snapshot a collapsed store" >&2; exit 3; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
sqlite3 "$DB" ".backup '$TMP/state.db'" || { echo "registry-snapshot: .backup failed" >&2; exit 1; }
[[ "$(sqlite3 "$TMP/state.db" 'PRAGMA integrity_check;' 2>/dev/null)" == "ok" ]] \
  || { echo "registry-snapshot: integrity_check failed" >&2; exit 1; }
gzip -c "$TMP/state.db" >"$TMP/state.db.gz"
COUNT="$(sqlite3 "$TMP/state.db" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null || echo 0)"

REF="refs/stash/registry/$DATE"
BLOB_SHA="$(git -C "$REPO_ROOT" hash-object -w "$TMP/state.db.gz")" \
  || { echo "registry-snapshot: hash-object failed" >&2; emit registry_snapshot_failed "\"reason\":\"hash-object\""; exit 1; }
TREE_SHA="$(printf '100644 blob %s\tstate.db.gz\n' "$BLOB_SHA" | git -C "$REPO_ROOT" mktree)" \
  || { echo "registry-snapshot: mktree failed" >&2; emit registry_snapshot_failed "\"reason\":\"mktree\""; exit 1; }
COMMIT_SHA="$(git -C "$REPO_ROOT" -c user.name=chump-registry-snapshot -c user.email=chump@fleet.local \
  commit-tree "$TREE_SHA" -m "registry snapshot $DATE (gaps=$COUNT, RESILIENT-1902)")" \
  || { echo "registry-snapshot: commit-tree failed" >&2; emit registry_snapshot_failed "\"reason\":\"commit-tree\""; exit 1; }
git -C "$REPO_ROOT" push --quiet origin "$COMMIT_SHA:$REF" \
  || { echo "registry-snapshot: push to $REF failed" >&2; emit registry_snapshot_failed "\"reason\":\"push\",\"ref\":\"$REF\""; exit 1; }
echo "registry-snapshot: pushed $REF gaps=$COUNT"

# local copy (mirrors the stashed ref in case the hub's disk outlives GitHub
# reachability but not its own filesystem)
cp "$TMP/state.db.gz" "$SNAP_DIR/state-$DATE.db.gz"
printf '%s\n' "$DATE" >"$SNAP_DIR/last-push"

# retention: keep newest $KEEP dated local snapshots + origin refs. The refs
# live only on origin (pushed as <sha>:<ref>, never fetched into a local ref),
# so pruning reads them via ls-remote rather than the local for-each-ref.
ls -1 "$SNAP_DIR"/state-*.db.gz 2>/dev/null | sort -r | tail -n +"$((KEEP + 1))" | while read -r old; do rm -f "$old"; done
git -C "$REPO_ROOT" ls-remote --refs origin 'refs/stash/registry/*' 2>/dev/null \
  | awk '{print $2}' | sort -r | tail -n +"$((KEEP + 1))" \
  | while read -r old_ref; do git -C "$REPO_ROOT" push --quiet origin ":$old_ref" 2>/dev/null || true; done

# best-effort scp to another declared node (tailnet gap INFRA-1904 note in the
# gap description: "once the tailnet gap lands" — until then this is advisory,
# never fatal to the snapshot itself).
if [[ "${1:-}" != "--no-scp" && "${CHUMP_REGISTRY_SNAPSHOT_SCP:-1}" == "1" ]]; then
  if scp -o ConnectTimeout=5 -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
       "$TMP/state.db.gz" "$SLIM_HOST:.chump/snapshots/state-$DATE.db.gz" >/dev/null 2>&1; then
    echo "registry-snapshot: scp to $SLIM_HOST ok"
  else
    echo "registry-snapshot: scp to $SLIM_HOST skipped (unreachable or not configured)" >&2
  fi
fi

emit registry_snapshot_ok "\"ref\":\"$REF\",\"gaps\":$COUNT,\"date\":\"$DATE\""
