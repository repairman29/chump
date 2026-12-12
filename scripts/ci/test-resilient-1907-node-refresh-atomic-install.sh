#!/usr/bin/env bash
# test-resilient-1907-node-refresh-atomic-install.sh — RESILIENT-1907 AC3
#
# node-refresh-chump.sh must install chump AND chumpd by tempfile+rename,
# never cp-over-busy: a cp-in-place write into a binary a live process still
# has open can hand that process a truncated/half-written executable (or fail
# outright with "text file busy"), which is exactly how a worker.sh refresh
# cycle could end up racing a live chumpd mid-fork-bomb-recovery. This
# extracts the REAL _install_binary / _install_chumpd_binary (+ their
# _converge_stale_* dependencies) from the source script — no reimplementation
# to drift from it — and asserts:
#   1. a process holding the OLD binary file open survives the install
#      untouched (rename semantics, not in-place write)
#   2. the installed path's content is the NEW build afterward
#   3. chump and chumpd, installed back-to-back in one refresh run, land
#      within the same wall-clock second (same deploy, same "date")
set -uo pipefail

PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO_ROOT/scripts/ops/node-refresh-chump.sh"

echo "=== RESILIENT-1907 node-refresh atomic install (rename, never cp-over-busy) ==="

[[ -f "$SRC" ]] || { fail "missing $SRC"; echo "=== Results: 0 passed, 1 failed ==="; exit 1; }

FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT

# Extract the real functions under test (+ their direct dependencies) verbatim
# from the source script, so this test exercises the shipped logic rather
# than a copy that can silently drift from it.
FUNCS="$FIX/funcs.sh"
awk '
    /^_install_binary\(\)/,/^}/ { print }
    /^_install_chumpd_binary\(\)/,/^}/ { print }
    /^_converge_stale_binaries\(\)/,/^}/ { print }
    /^_converge_stale_chumpd_binaries\(\)/,/^}/ { print }
' "$SRC" > "$FUNCS"

for fn in _install_binary _install_chumpd_binary _converge_stale_binaries _converge_stale_chumpd_binaries; do
    if grep -q "^$fn()" "$FUNCS"; then ok "extracted $fn"; else fail "could not extract $fn from $SRC"; fi
done

LOG="$FIX/refresh.log"
log() { :; }
emit() { :; }
TARGET_BIN="$FIX/bin/chump"
TARGET_CHUMPD_BIN="$FIX/bin/chumpd"
CHUMP_NODE_CONVERGE_BINS=0
mkdir -p "$FIX/bin"
# shellcheck disable=SC1090
source "$FUNCS"

# ── Part 1: never cp-over-busy ───────────────────────────────────────────
OLD_SRC="$FIX/old-chump-build"
cat > "$OLD_SRC" <<'EOF'
#!/usr/bin/env bash
trap 'exit 0' TERM
for _ in $(seq 1 300); do sleep 0.1; done
EOF
chmod +x "$OLD_SRC"
cp "$OLD_SRC" "$TARGET_BIN"
chmod +x "$TARGET_BIN"

"$TARGET_BIN" &
BUSY_PID=$!
sleep 0.3
if ! kill -0 "$BUSY_PID" 2>/dev/null; then
    fail "fixture setup: busy-holder process did not start"
else
    ok "busy-holder process is running against the OLD binary"
fi

NEW_SRC="$FIX/new-chump-build"
printf '#!/usr/bin/env bash\necho new-chump-build\n' > "$NEW_SRC"
chmod +x "$NEW_SRC"

if _install_binary "$NEW_SRC"; then
    ok "_install_binary succeeded while the old binary was held open"
else
    fail "_install_binary failed against a busy target (cp-over-busy regression)"
fi

if kill -0 "$BUSY_PID" 2>/dev/null; then
    ok "busy-holder process survived the install untouched (rename, not in-place write)"
else
    fail "busy-holder process died during install"
fi
kill "$BUSY_PID" 2>/dev/null || true
wait "$BUSY_PID" 2>/dev/null || true

installed_body="$(cat "$TARGET_BIN" 2>/dev/null)"
if [[ "$installed_body" == "$(cat "$NEW_SRC")" ]]; then
    ok "installed path now serves the NEW build content"
else
    fail "installed path does not match the new build"
fi

# ── Part 2: chump + chumpd installed in one run land on the same date ───
NEW_CHUMPD_SRC="$FIX/new-chumpd-build"
printf '#!/usr/bin/env bash\necho new-chumpd-build\n' > "$NEW_CHUMPD_SRC"
chmod +x "$NEW_CHUMPD_SRC"

if _install_chumpd_binary "$NEW_CHUMPD_SRC"; then
    ok "_install_chumpd_binary succeeded"
else
    fail "_install_chumpd_binary failed"
fi

chump_mtime="$(stat -c %Y "$TARGET_BIN" 2>/dev/null || stat -f %m "$TARGET_BIN" 2>/dev/null)"
chumpd_mtime="$(stat -c %Y "$TARGET_CHUMPD_BIN" 2>/dev/null || stat -f %m "$TARGET_CHUMPD_BIN" 2>/dev/null)"
if [[ -n "$chump_mtime" && -n "$chumpd_mtime" ]]; then
    diff=$(( chumpd_mtime - chump_mtime ))
    [[ "$diff" -lt 0 ]] && diff=$(( -diff ))
    if [[ "$diff" -le 2 ]]; then
        ok "chump and chumpd installed dates match within ${diff}s"
    else
        fail "chump and chumpd install dates differ by ${diff}s (expected same refresh run)"
    fi
else
    fail "could not stat installed binaries' mtimes"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
