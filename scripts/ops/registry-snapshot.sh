#!/usr/bin/env bash
# Rust-Twin: n/a (pure git/sqlite glue, no Rust caller)
# registry-snapshot.sh — RESILIENT-1902: daily off-node snapshot of the
# canonical state.db, distributed via a git ref on origin (works on any node
# that can reach GitHub, no rclone/Drive creds, no tailnet required) so a
# dead hub never costs registry rows again.
#
#   registry-snapshot.sh [--no-push] [--no-slim]
#
# Steps:
#   1. sqlite3 .backup of the live state.db + integrity_check (refuses a
#      collapsed store via the RESILIENT-2282 store-guard).
#   2. gzip it to <state-dir>/snapshots/state-<date>.db.gz, keep newest
#      CHUMP_REGISTRY_SNAPSHOT_KEEP (default 14) locally.
#   3. push an orphan git commit containing just that one blob to
#      refs/stash/registry/<date> on origin — NOT refs/heads/*, so it never
#      triggers `on: push` CI (see docs/process/STASHED_WORK.md).
#   4. best-effort scp to CHUMP_REGISTRY_SLIM_HOST:~/.chump/snapshots/ (skipped
#      silently when unset/unreachable — the git ref is the durable copy).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${CHUMP_REPO_ROOT:-$(cd "$HERE/../.." && pwd)}"
# shellcheck source=../coord/lib/state-store.sh
. "$REPO_ROOT/scripts/coord/lib/state-store.sh"
# shellcheck source=../coord/lib/store-guard.sh
. "$REPO_ROOT/scripts/coord/lib/store-guard.sh"

# The git repo whose `origin` receives the refs/stash/registry/<date> push.
# Defaults to REPO_ROOT but overridable so tests can point it at a throwaway
# fixture repo without disturbing library resolution (which always wants the
# real chump checkout for scripts/coord/lib/*).
GIT_ROOT="${CHUMP_REGISTRY_GIT_ROOT:-$REPO_ROOT}"

DB="${CHUMP_STATE_DB:-$(chump_state_db "$REPO_ROOT")}"
SDIR="${CHUMP_REGISTRY_SNAPSHOT_DIR:-$(dirname "$DB")/snapshots}"
KEEP="${CHUMP_REGISTRY_SNAPSHOT_KEEP:-14}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
DATE="${CHUMP_REGISTRY_SNAPSHOT_DATE:-$(date -u +%Y%m%d)}"
PUSH=1
SLIM=1
for a in "$@"; do
  case "$a" in
    --no-push) PUSH=0 ;;
    --no-slim) SLIM=0 ;;
  esac
done

# scanner-anchor: "kind":"registry_snapshot_ok"
# scanner-anchor: "kind":"registry_snapshot_push_failed"
emit() { mkdir -p "$(dirname "$AMBIENT")"; printf '{"ts":"%s","kind":"%s"%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:+,$2}" >>"$AMBIENT"; }

[[ -f "$DB" ]] || { echo "registry-snapshot: no store at $DB" >&2; exit 2; }
mkdir -p "$SDIR"
store_guard_check "$DB" "$(dirname "$DB")/backups" || { echo "registry-snapshot: refusing to snapshot a collapsed store" >&2; exit 3; }

TMP="$SDIR/state-$DATE.db.tmp"
OUT_GZ="$SDIR/state-$DATE.db.gz"
rm -f "$TMP" "$OUT_GZ.tmp"
sqlite3 "$DB" ".backup '$TMP'" || { echo "registry-snapshot: .backup failed" >&2; rm -f "$TMP"; exit 1; }
[[ "$(sqlite3 "$TMP" 'PRAGMA integrity_check;' 2>/dev/null)" == "ok" ]] || { echo "registry-snapshot: integrity_check failed" >&2; rm -f "$TMP"; exit 1; }
COUNT="$(sqlite3 "$TMP" 'SELECT COUNT(*) FROM gaps;' 2>/dev/null || echo 0)"
gzip -c "$TMP" >"$OUT_GZ.tmp" && mv -f "$OUT_GZ.tmp" "$OUT_GZ"
rm -f "$TMP"
echo "registry-snapshot: wrote $OUT_GZ gaps=$COUNT"

# retention: keep newest $KEEP dated local snapshots
ls -1 "$SDIR"/state-[0-9]*.db.gz 2>/dev/null | sort -r | tail -n +"$((KEEP + 1))" | while read -r old; do rm -f "$old"; done

if [[ "$PUSH" == "1" ]]; then
  REF="refs/stash/registry/$DATE"
  BLOB="$(git -C "$GIT_ROOT" hash-object -w "$OUT_GZ")" || { echo "registry-snapshot: hash-object failed" >&2; emit registry_snapshot_push_failed "\"ref\":\"$REF\""; exit 4; }
  TREE_IDX="$(mktemp)"
  GIT_INDEX_FILE="$TREE_IDX" git -C "$GIT_ROOT" read-tree --empty
  GIT_INDEX_FILE="$TREE_IDX" git -C "$GIT_ROOT" update-index --add --cacheinfo 100644,"$BLOB","state-$DATE.db.gz"
  TREE="$(GIT_INDEX_FILE="$TREE_IDX" git -C "$GIT_ROOT" write-tree)"
  rm -f "$TREE_IDX"
  COMMIT="$(git -C "$GIT_ROOT" commit-tree "$TREE" -m "registry snapshot $DATE (gaps=$COUNT, RESILIENT-1902)")" || { echo "registry-snapshot: commit-tree failed" >&2; emit registry_snapshot_push_failed "\"ref\":\"$REF\""; exit 4; }
  if git -C "$GIT_ROOT" push origin "$COMMIT:$REF" --quiet 2>&1; then
    echo "registry-snapshot: pushed $REF ($COMMIT)"
    emit registry_snapshot_ok "\"ref\":\"$REF\",\"sha\":\"$COMMIT\",\"gaps\":$COUNT,\"file\":\"$OUT_GZ\""
  else
    echo "registry-snapshot: PUSH FAILED to $REF" >&2
    emit registry_snapshot_push_failed "\"ref\":\"$REF\""
    exit 4
  fi
fi

if [[ "$SLIM" == "1" && -n "${CHUMP_REGISTRY_SLIM_HOST:-}" ]]; then
  scp -o ConnectTimeout=5 -o BatchMode=yes "$OUT_GZ" "${CHUMP_REGISTRY_SLIM_HOST}:~/.chump/snapshots/" >/dev/null 2>&1 \
    && echo "registry-snapshot: copied to ${CHUMP_REGISTRY_SLIM_HOST}" \
    || echo "registry-snapshot: slim copy skipped (unreachable or unset)"
fi
