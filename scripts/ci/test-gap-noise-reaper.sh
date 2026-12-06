#!/usr/bin/env bash
# test-gap-noise-reaper.sh — RESILIENT-111 regression test (stubbed chump + PR state).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
R="$REPO_ROOT/scripts/ops/gap-noise-reaper.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "  ✗ $*" >&2; exit 1; }
command -v sqlite3 >/dev/null || { echo "skip: no sqlite3"; exit 0; }

sqlite3 "$T/s.db" "CREATE TABLE gaps(id TEXT, title TEXT, status TEXT);
INSERT INTO gaps VALUES
 ('A-1','PR #10 failing CI','open'),
 ('A-2','PR #11 failing CI','open'),
 ('A-3','PR #12 failing CI','open'),
 ('A-4','EFFECTIVE: Wire foo','open'),
 ('A-5','fix worktree cleanup x','open'),
 ('A-6','real work','open'),
 ('A-7','EFFECTIVE: Wire bar','done');"
mkdir -p "$T/bin"
cat >"$T/bin/chump" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$T/chump.calls"
STUB
chmod +x "$T/bin/chump"
cat >"$T/state" <<'STUB'
#!/usr/bin/env bash
case "$1" in 10) echo MERGED;; 11) echo OPEN;; 12) echo CLOSED;; *) echo UNKNOWN;; esac
STUB
chmod +x "$T/state"
export PATH="$T/bin:$PATH" CHUMP_STATE_DB="$T/s.db" NOISE_REAPER_LOG="$T/log.jsonl" \
       NOISE_REAPER_LOCK="$T/lock.d" NOISE_REAPER_PR_STATE_CMD="$T/state"

"$R" --dry-run >/dev/null
[[ ! -f "$T/chump.calls" ]] || fail "dry-run must not call chump"

"$R" >/dev/null
for id in A-1 A-3 A-4 A-5; do
    grep -q "gap close $id --reason superseded" "$T/chump.calls" || fail "$id not closed"
done
for id in A-2 A-6 A-7; do
    ! grep -q "$id" "$T/chump.calls" || fail "$id must not be closed"
done
grep -q '"gap":"A-2".*"skip"' "$T/log.jsonl" || fail "A-2 skip not logged"
grep -q '"action":"closed"' "$T/log.jsonl" || fail "close not logged"

rm -f "$T/chump.calls"
"$R" --max 2 >/dev/null
[[ "$(wc -l <"$T/chump.calls")" -eq 2 ]] || fail "--max bound not honored"
echo "  ✓ gap-noise-reaper OK"
