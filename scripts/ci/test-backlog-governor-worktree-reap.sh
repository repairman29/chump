#!/usr/bin/env bash
# INFRA-9787: smoke test for the resident worktree-reaper fold-in on
# scripts/coord/backlog-governor.sh (2026-10-15 operator note). Verifies the
# governor invokes a worktree-prune binary, reports the count in its tick
# JSON, only passes --execute when actually applying, and can be disabled.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

LOCKS="$T/.chump-locks"
DB="$LOCKS/state.db"
AMBIENT="$LOCKS/ambient.jsonl"
mkdir -p "$LOCKS"
sqlite3 "$DB" "CREATE TABLE gaps (id TEXT, status TEXT, priority TEXT, created_at TEXT, updated_at TEXT);"

# Stub worktree-prune.sh: behaves like the real script (exits 2 on unknown
# args), records all calls, and reports a fixed "pruned: 3 worktree(s)"
# summary line, matching the real script's output shape without touching
# real worktrees.
STUB="$T/worktree-prune-stub.sh"
CALL_LOG="$T/calls.log"
cat > "$STUB" <<'STUB_EOF'
#!/usr/bin/env bash
# Only log if arguments were passed.
if [[ $# -gt 0 ]]; then
  printf '%s\n' "$@" >> "CALL_LOG_PATH"
fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        --execute|--keep-merged) ;;
        -h|--help) exit 0 ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
    shift
done
echo "── worktree pruning ──"
echo
echo "── summary ──"
echo "  pruned:  3 worktree(s)"
echo "  kept:    1 worktree(s) (open PR or WIP)"
STUB_EOF
sed -i "s|CALL_LOG_PATH|$CALL_LOG|g" "$STUB"
chmod +x "$STUB"

run_tick() {
  env -u CHUMP_STORE_API_URL \
    REPO_ROOT="$ROOT" \
    CHUMP_LOCKS_DIR="$LOCKS" \
    CHUMP_STATE_DB="$DB" \
    CHUMP_AMBIENT_LOG="$AMBIENT" \
    CHUMP_WORKTREE_PRUNE_BIN="$STUB" \
    "$@" \
    bash "$ROOT/scripts/coord/backlog-governor.sh" "${EXTRA_ARGS[@]:-}"
}

# 1. Dry (no --apply): count is reported but --execute must NOT be passed.
EXTRA_ARGS=()
: > "$CALL_LOG"
out1="$(run_tick)"
python3 - "$out1" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["worktree_prune_count"] == 3, d
assert d["worktree_prune_executed"] is False, d
PY
# Call log should be empty (no arguments passed to stub) on a dry tick.
[[ ! -s "$CALL_LOG" ]] || { echo "FAIL: unexpected arguments passed on dry tick: $(cat "$CALL_LOG")"; exit 1; }

# 2. --apply: --execute must be passed and executed flag flips true.
: > "$CALL_LOG"
EXTRA_ARGS=(--apply)
out2="$(run_tick)"
python3 - "$out2" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["worktree_prune_count"] == 3, d
assert d["worktree_prune_executed"] is True, d
PY
# Call log should contain exactly "--execute" on an apply tick.
grep -q "^--execute\$" "$CALL_LOG" || { echo "FAIL: --execute not passed on an apply tick"; cat "$CALL_LOG"; exit 1; }

# 3. --apply --dry-run: count is reported but --execute must NOT be passed.
: > "$CALL_LOG"
EXTRA_ARGS=(--apply --dry-run)
out3="$(run_tick)"
python3 - "$out3" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["worktree_prune_count"] == 3, d
assert d["worktree_prune_executed"] is False, d
PY
# Call log should be empty (no arguments passed to stub) on --apply --dry-run.
[[ ! -s "$CALL_LOG" ]] || { echo "FAIL: unexpected arguments passed on --apply --dry-run: $(cat "$CALL_LOG")"; exit 1; }

# 4. Disabled via env: stub must not be invoked at all.
: > "$CALL_LOG"
EXTRA_ARGS=(--apply)
out4="$(CHUMP_BACKLOG_GOVERNOR_WORKTREE_REAP=0 run_tick)"
python3 - "$out4" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["worktree_prune_count"] == 0, d
assert d["worktree_prune_executed"] is False, d
PY
[[ -s "$CALL_LOG" ]] && { echo "FAIL: stub invoked despite CHUMP_BACKLOG_GOVERNOR_WORKTREE_REAP=0"; exit 1; }

echo "PASS: backlog-governor resident worktree-reaper fold-in"
