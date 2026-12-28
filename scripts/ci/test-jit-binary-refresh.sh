#!/usr/bin/env bash
# test-jit-binary-refresh.sh — INFRA-1977 (H8) structural regression test.
#
# Verifies the JIT binary-refresh mechanism is wired into the staleness
# gate at src/version.rs:fail_if_stale_for_destructive:
#   - trigger_or_check_binary_refresh function exists
#   - reads/writes .chump/binary-refresh-state.json marker
#   - emits binary_refresh_started/completed/failed ambient events
#   - CHUMP_DISABLE_JIT_BINARY_REFRESH=1 escape hatch present
#   - in-flight rebuilds older than 10min are treated as stuck (reap-retry)
#   - failed rebuilds younger than 60s respected (no thrash)
#   - "Recently completed" branch tells operator to retry from fresh shell
#   - All 3 new event kinds are in EVENT_REGISTRY.yaml
#
# Cases 1-10 are structural. Case 11 runs the real refresh script against a
# fixture repo with a stub cargo and checks which commit ends up installed.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

fail() { echo "[FAIL] $1" >&2; exit 1; }
pass() { echo "[PASS] $1"; }

SRC="src/version.rs"
REG="docs/observability/EVENT_REGISTRY.yaml"

# ---- 1. JIT refresh function exists ----
grep -q 'fn trigger_or_check_binary_refresh' "$SRC" \
    || fail "missing trigger_or_check_binary_refresh"
pass "trigger_or_check_binary_refresh present"

# ---- 2. State-file marker path ----
grep -q 'binary-refresh-state.json' "$SRC" \
    || fail "missing .chump/binary-refresh-state.json marker"
pass ".chump/binary-refresh-state.json marker path present"

# ---- 3. Background rebuild spawn ----
grep -q 'fn spawn_background_rebuild' "$SRC" \
    || fail "missing spawn_background_rebuild"
grep -q 'scripts/ops/refresh-chump-binary.sh' "$SRC" \
    || fail "background rebuild does not call scripts/ops/refresh-chump-binary.sh"
# holler-fp:47da31aa791cfb85: `cargo install --path <caller's checkout>` let any
# feature worktree overwrite the shared binary.
if grep -q 'cargo install --path' "$SRC"; then
    fail "src/version.rs installs the shared binary from the caller's checkout"
fi
pass "spawn_background_rebuild delegates to the origin/main refresh script"

# ---- 4. Three new event kinds emitted ----
grep -q 'binary_refresh_started' "$SRC" \
    || fail "missing binary_refresh_started emit"
grep -q 'binary_refresh_completed' "$SRC" \
    || fail "missing binary_refresh_completed emit"
grep -q 'binary_refresh_failed' "$SRC" \
    || fail "missing binary_refresh_failed emit"
pass "all 3 event kinds emitted from src/version.rs"

# ---- 5. Escape hatch CHUMP_DISABLE_JIT_BINARY_REFRESH ----
grep -q 'CHUMP_DISABLE_JIT_BINARY_REFRESH' "$SRC" \
    || fail "missing CHUMP_DISABLE_JIT_BINARY_REFRESH escape hatch"
pass "CHUMP_DISABLE_JIT_BINARY_REFRESH escape hatch present"

# ---- 6. In-flight stuck-rebuild detection (>600s = 10min reap) ----
grep -qE '600|10[[:space:]]*\*[[:space:]]*60' "$SRC" \
    || fail "missing 10-minute stuck-rebuild reap threshold"
pass "stuck-rebuild reap (>10min) logic present"

# ---- 7. Failed-rebuild thrash protection (<60s no-retry) ----
if grep -B5 -A15 'BinaryRefreshState::Failed' "$SRC" | grep -qE 'age < 60|< 60_'; then
    pass "failed-rebuild thrash protection (60s) present"
else
    fail "missing 60s thrash protection on failed rebuilds"
fi

# ---- 8. RecentlyCompleted branch with operator hint ----
grep -q 'RecentlyCompleted' "$SRC" \
    || fail "missing RecentlyCompleted refresh state"
grep -q 'fresh invocation' "$SRC" \
    || fail "missing operator hint about fresh shell invocation"
pass "RecentlyCompleted branch with operator hint present"

# ---- 9. All 3 new kinds registered in EVENT_REGISTRY.yaml ----
for kind in binary_refresh_started binary_refresh_completed binary_refresh_failed; do
    grep -q "kind: $kind" "$REG" \
        || fail "EVENT_REGISTRY.yaml missing kind: $kind"
done
pass "EVENT_REGISTRY.yaml has all 3 new kinds"

# ---- 10. Override message preserved (still mentions CHUMP_ALLOW_STALE_DESTRUCTIVE) ----
grep -q 'CHUMP_ALLOW_STALE_DESTRUCTIVE=1' "$SRC" \
    || fail "missing CHUMP_ALLOW_STALE_DESTRUCTIVE escape hatch reference"
pass "operator override path preserved"

# ---- 11. Refresh installs origin/main, whatever is checked out ----
FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CARGO_TARGET_DIR
export HOME="$FIX/home" CHUMP_CARGO_TARGET="$FIX/target" TMPDIR="$FIX" CHUMP_GIT_IDENTITY_CHECK=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t.t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t.t
mkdir -p "$HOME/.cargo/bin" "$FIX/stub"
BIN="$HOME/.cargo/bin/chump"

# Stub cargo: "builds" a chump that reports the HEAD of the directory it ran in.
cat > "$FIX/stub/cargo" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == build ]] || { echo "stub cargo: unexpected '$1'" >&2; exit 9; }
[[ -z "${STUB_CARGO_FAIL:-}" ]] || exit 7
sha="${STUB_CARGO_SHA:-$(git rev-parse --short=12 HEAD)}"
mkdir -p "$CARGO_TARGET_DIR/release"
printf '#!/bin/sh\necho "chump 1.0.0 (%s built 2026-01-01)"\n' "$sha" > "$CARGO_TARGET_DIR/release/chump"
chmod +x "$CARGO_TARGET_DIR/release/chump"
STUB
chmod +x "$FIX/stub/cargo"
export PATH="$FIX/stub:$PATH"

R="$FIX/repo"
git init -q --bare "$FIX/origin.git"
git init -q -b main "$R"
mkdir -p "$R/scripts/ops" "$R/scripts/lib" "$R/scripts/ci/lib" "$R/src" "$R/crates/kpi"
cp scripts/ops/refresh-chump-binary.sh scripts/ops/atomic-binary-swap.sh "$R/scripts/ops/"
cp scripts/lib/resolve-main-worktree.sh "$R/scripts/lib/"
cp scripts/ci/lib/resolve-cargo-target-dir.sh "$R/scripts/ci/lib/"
echo ".chump-locks/" > "$R/.gitignore"
g() { git -C "$R" "$@"; }
c() { echo "$RANDOM$RANDOM" >> "$R/$1"; g add -A; g commit -q -m "edit $1"; g rev-parse --short=12 HEAD; }
g remote add origin "$FIX/origin.git"
OLD="$(c src/main.rs)"
KPI="$(c crates/kpi/lib.rs)"
g push -q origin main
installed() { "$BIN" --version | sed -E 's/.*\(([0-9a-f]+) .*/\1/'; }
install_fake() { printf '#!/bin/sh\necho "chump 1.0.0 (%s built 2026-01-01)"\n' "$1" > "$BIN"; chmod +x "$BIN"; }
refresh() { RC=0; OUT="$(bash "$R/scripts/ops/refresh-chump-binary.sh" "$@" 2>&1)" || RC=$?; }
expect() {  # label rc sha
    [[ "$RC" == "$2" && "$(installed)" == "$3" ]] \
        || fail "$1: rc=$RC (want $2) installed=$(installed) (want $3): $OUT"
    pass "$1"
}

# The reported bug: main checkout lags origin/main; old code built the checkout.
g checkout -q --detach "$OLD"
install_fake "$OLD"
refresh; expect "lagging checkout still installs origin/main (kpi-only change)" 0 "$KPI"
refresh; expect "second run is a no-op" 0 "$KPI"
[[ "$OUT" == *fresh* ]] || fail "second run rebuilt: $OUT"
refresh --force; expect "--force from a lagging checkout does not downgrade" 0 "$KPI"

g checkout -q -b feature "$KPI"
FEAT="$(c src/main.rs)"
refresh; expect "feature-branch checkout does not leak into the shared binary" 0 "$KPI"
install_fake "$FEAT"
refresh --check; expect "off-main binary is reported stale" 3 "$FEAT"
refresh; expect "off-main binary is replaced by origin/main" 0 "$KPI"

install_fake "$FEAT"
g remote set-url origin "$FIX/nowhere.git"
refresh; expect "fetch failure: ambiguous binary left alone" 0 "$FEAT"
g remote set-url origin "$FIX/origin.git"

install_fake "$OLD"
export STUB_CARGO_FAIL=1
refresh; expect "build failure keeps the previous binary" 7 "$OLD"
unset STUB_CARGO_FAIL
export STUB_CARGO_SHA="$OLD"
refresh; expect "build reporting the wrong commit is refused" 1 "$OLD"
unset STUB_CARGO_SHA

mkdir "$R/.chump-locks/binary-refresh.lock.d"
echo $$ > "$R/.chump-locks/binary-refresh.lock.d/pid"
refresh; expect "concurrent refresh is refused" 75 "$OLD"
echo 99999999 > "$R/.chump-locks/binary-refresh.lock.d/pid"
refresh; expect "dead holder's lock is reclaimed" 0 "$KPI"

mv "$BIN" "$FIX/managed-chump"; ln -s "$FIX/managed-chump" "$BIN"
refresh --force; expect "symlink owned by another deploy authority is not replaced" 4 "$KPI"
[[ -L "$BIN" ]] || fail "symlink was replaced"
rm "$BIN"
refresh; expect "first install builds origin/main" 0 "$KPI"

[[ "$(g worktree list | wc -l)" -eq 1 ]] || fail "build worktree leaked"
while IFS= read -r line; do
    python3 -c 'import json,sys; json.loads(sys.argv[1])' "$line" || fail "bad ambient line: $line"
done < "$R/.chump-locks/ambient.jsonl"
pass "ambient lines are valid JSON, no worktree leaked"

echo
echo "[OK] all 11 INFRA-1977 cases passed"
