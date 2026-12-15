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

# Stub worktree-prune.sh: records whether it was called with --execute and
# always reports a fixed "pruned: 3 worktree(s)" summary line, matching the
# real script's output shape without touching real worktrees.
STUB="$T/worktree-prune-stub.sh"
CALL_LOG="$T/calls.log"
cat > "$STUB" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$CALL_LOG"
echo "── worktree pruning ──"
echo
echo "── summary ──"
echo "  pruned:  3 worktree(s)"
echo "  kept:    1 worktree(s) (open PR or WIP)"
EOF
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
out1="$(run_tick)"
python3 - "$out1" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["worktree_prune_count"] == 3, d
assert d["worktree_prune_executed"] is False, d
PY
grep -qv -- '--execute' "$CALL_LOG" || { echo "FAIL: --execute passed on a non-apply tick"; exit 1; }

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
grep -q -- '--execute' "$CALL_LOG" || { echo "FAIL: --execute not passed on an apply tick"; exit 1; }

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
grep -qv -- '--execute' "$CALL_LOG" || { echo "FAIL: --execute passed on --apply --dry-run"; exit 1; }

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
