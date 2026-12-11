#!/usr/bin/env bash
# test-curator-p0-demotion.sh — INFRA-978, inverted by CREDIBLE-1721
#
# CREDIBLE-1721 retired the curator's oldest-P0 demotion: Decision 1 now
# REPORTS the P0 count and never mutates priority. This smoke test runs the
# curator with a stubbed `chump` that reports P0=6 (over the reference
# budget of 5) and asserts that `chump gap set` is NEVER called and no
# p0_demotion mutation is recorded.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CURATOR="$REPO_ROOT/scripts/coord/opus-curator.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok: $*"; }

[[ -f "$CURATOR" ]] || fail "missing $CURATOR"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
LOCK_DIR="$TMP/.chump-locks"
mkdir -p "$LOCK_DIR"
AMB="$LOCK_DIR/ambient.jsonl"
FS="$LOCK_DIR/fleet-state.json"
echo '{}' > "$FS"

# Build a shim `chump` that returns canned audit + gap-list output.
SHIM_DIR="$TMP/bin"
mkdir -p "$SHIM_DIR"
cat > "$SHIM_DIR/chump" <<'SHIM'
#!/usr/bin/env bash
case "$1" in
  gap)
    case "$2" in
      audit-priorities)
        # Always say P0=6 (over budget) so the curator triggers demotion.
        echo '{"p0_count":6,"vague_pickable":0}'
        ;;
      list)
        # Six P0s with different created_at values; oldest is INFRA-OLDEST.
        cat <<'EOF'
[
  {"id":"INFRA-OLDEST","priority":"P0","status":"open","created_at":1700000000,"title":"oldest P0"},
  {"id":"INFRA-MID-A","priority":"P0","status":"open","created_at":1750000000,"title":"mid P0 a"},
  {"id":"INFRA-MID-B","priority":"P0","status":"open","created_at":1760000000,"title":"mid P0 b"},
  {"id":"INFRA-MID-C","priority":"P0","status":"open","created_at":1770000000,"title":"mid P0 c"},
  {"id":"INFRA-MID-D","priority":"P0","status":"open","created_at":1775000000,"title":"mid P0 d"},
  {"id":"INFRA-NEW","priority":"P0","status":"open","created_at":1778000000,"title":"newest P0"},
  {"id":"INFRA-P1","priority":"P1","status":"open","created_at":1700000000,"title":"P1 (should not be demoted)"}
]
EOF
        ;;
      set)
        # Record the demotion to a sentinel file the test will inspect.
        echo "DEMOTED: $3 $4 $5" >> "$CHUMP_TEST_DEMOTION_LOG"
        exit 0
        ;;
      *) echo '{}' ;;
    esac
    ;;
  health|waste-tally) exit 0 ;;
  *) echo "shim: unknown args: $*" >&2; exit 99 ;;
esac
SHIM
chmod +x "$SHIM_DIR/chump"

DEMOTION_LOG="$TMP/demotion.log"
> "$DEMOTION_LOG"

# Run the curator's Decision 1 block. The shell script reads various env
# vars and writes to AMBIENT, so we point those at our TMP.
RUN_OUTPUT=$(env \
  PATH="$SHIM_DIR:$PATH" \
  CHUMP_AMBIENT_LOG="$AMB" \
  CHUMP_FLEET_STATE="$FS" \
  CHUMP_TEST_DEMOTION_LOG="$DEMOTION_LOG" \
  REPO_ROOT="$REPO_ROOT" \
  bash "$CURATOR" --once --dry-run 2>&1 || true)

echo "$RUN_OUTPUT" | grep -q "Decision 1:" || fail "curator did not run Decision 1 (output: $RUN_OUTPUT)"
ok "Decision 1 reached (dry-run)"
echo "$RUN_OUTPUT" | grep -q "Decision 1: P0 count 6 .*report only" \
  || fail "Decision 1 should report P0 count only; got: $(echo "$RUN_OUTPUT" | grep 'Decision 1:')"
ok "Decision 1 reports P0 count (report only)"

# Real (non-dry) run: the curator must NOT call `chump gap set`.
: > "$AMB"; > "$DEMOTION_LOG"
RUN_OUTPUT=$(env \
  PATH="$SHIM_DIR:$PATH" \
  CHUMP_AMBIENT_LOG="$AMB" \
  CHUMP_FLEET_STATE="$FS" \
  CHUMP_TEST_DEMOTION_LOG="$DEMOTION_LOG" \
  REPO_ROOT="$REPO_ROOT" \
  bash "$CURATOR" --once 2>&1 || true)

echo "$RUN_OUTPUT" | grep -q "Decision 1:" || fail "curator did not run Decision 1 on real run"
[[ ! -s "$DEMOTION_LOG" ]] \
  || fail "chump gap set was called (priority mutation); log: $(cat "$DEMOTION_LOG")"
ok "real run: no chump gap set priority mutation"

! grep -q '"decision_type":"p0_demotion"' "$AMB" 2>/dev/null \
  || fail "p0_demotion decision emitted; demotion is retired (CREDIBLE-1721)"
ok "real run: no p0_demotion decision event"

echo
echo "=== test-curator-p0-demotion.sh PASSED ==="
