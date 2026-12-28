#!/usr/bin/env bash
# scripts/ops/refresh-chump-binary.sh — INFRA-1065
#
# Auto-rebuild ~/.cargo/bin/chump when origin/main has gap-store-affecting
# commits ahead of the installed binary's baked SHA. Removes the daily
# friction of needing CHUMP_ALLOW_STALE_DESTRUCTIVE=1 on every `chump gap ship
# --update-yaml` call (observed 8+ times today during fleet activity).
#
# ONE BUILD SOURCE (holler-fp:47da31aa791cfb85): the binary is always built from
# a detached worktree pinned at origin/main, never from whatever the main
# checkout happens to have checked out. The old `cargo install --path .` decided
# "stale" against origin/main but built the local HEAD, so a checkout that was
# behind (or on a feature branch) replaced a current binary with an older one.
# `chump kpi report` then flapped 26 -> 0 -> 21 in a day with no code change.
# The JIT refresh in src/version.rs calls this script instead of building the
# caller's worktree, so both writers of ~/.cargo/bin/chump agree.
#
# Decision, comparing the installed binary's baked SHA with origin/main:
#   - on main, no Rust source commits behind   -> fresh, no-op
#   - on main, behind                          -> rebuild from origin/main
#   - not on main (feature branch / unknown)   -> rebuild from origin/main,
#     unless `git fetch` failed: our origin/main may then be the older side
#   - installed path is a symlink              -> another deploy authority
#     (e.g. node-refresh-chump.sh) owns it; never overwrite, exit 4
#
# Designed for launchd (com.chump.binary-refresh.plist, hourly) and on-demand
# operator use. Idempotent — exits 0 + emits no event if binary is fresh.
#
# Usage:
#   scripts/ops/refresh-chump-binary.sh           # apply if stale (default)
#   scripts/ops/refresh-chump-binary.sh --check   # report only, don't rebuild
#   scripts/ops/refresh-chump-binary.sh --force   # rebuild unconditionally
#
# Exit: 0 fresh/refreshed; 3 stale (--check); 4 owned by another deploy
#       authority; 75 another refresh is running; other = build/install failure
#
# Ambient emits:
#   kind=chump_binary_refreshed   on successful rebuild
#   kind=chump_binary_refresh_failed   on build, verify or install failure

set -uo pipefail

# The JIT refresh can be spawned from inside a git hook; an inherited GIT_DIR
# would point every git call below (and build.rs) at the caller's worktree.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/resolve-main-worktree.sh
source "$SCRIPT_DIR/../lib/resolve-main-worktree.sh"
REPO="$(resolve_main_worktree "$0")"
LOCK_DIR="$REPO/.chump-locks"
AMB="$LOCK_DIR/ambient.jsonl"

MODE="apply"
case "${1:-}" in
    --check) MODE="check" ;;
    --force) MODE="force" ;;
    "") ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
esac

cd "$REPO" || { echo "cannot cd to $REPO" >&2; exit 1; }

# PRODUCT-169: this cron previously left CARGO_TARGET_DIR unset, so it built
# into whatever .cargo/config.toml's [build] target-dir happened to resolve
# to (typically $REPO/target) while fleet workers (scripts/dispatch/worker.sh,
# INFRA-1933) build into the shared ~/.cargo/chump-shared-target. Two
# directories meant every crate compiled twice into every cache. Mirror
# worker.sh's resolution so the cron and interactive sessions share one
# build cache.
if [[ -z "${CARGO_TARGET_DIR:-}" ]]; then
    # ZERO-WASTE-134: the one shared resolver.
    # shellcheck source=../ci/lib/resolve-cargo-target-dir.sh
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/../ci/lib/resolve-cargo-target-dir.sh"
    export CARGO_TARGET_DIR="$(chump_cargo_target_dir)"
    mkdir -p "$CARGO_TARGET_DIR" 2>/dev/null || true
    printf '{"ts":"%s","kind":"cargo_target_dir_shared","source":"refresh-chump-binary.sh","target_dir":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$CARGO_TARGET_DIR" \
        >> "$AMB" 2>/dev/null || true
fi

# Pull latest so the staleness check sees committed-but-unfetched commits too.
FETCH_OK=1
git fetch origin main --quiet 2>/dev/null || FETCH_OK=0

MAIN_SHA="$(git rev-parse --verify --quiet 'origin/main^{commit}')" || {
    echo "refresh-chump-binary: cannot resolve origin/main in $REPO" >&2
    exit 1
}

CHUMP_BIN="${CHUMP_BIN:-$HOME/.cargo/bin/chump}"

# "chump 0.1.1 (78339bcfc450 built 2026-05-13)" -> 78339bcfc450
baked_sha_of() {
    "$1" --version 2>/dev/null | sed -nE 's/.*\(([0-9a-f]{7,40}) built.*/\1/p' | head -1
}

if [[ -L "$CHUMP_BIN" ]]; then
    echo "refresh-chump-binary: $CHUMP_BIN is a symlink to $(readlink "$CHUMP_BIN"), owned by another deploy authority; not overwriting"
    exit 4
fi

BAKED_SHA=""
COMMITS_AHEAD=0
REASON=""
if [[ ! -x "$CHUMP_BIN" ]]; then
    REASON="not_installed"
    if [[ "$MODE" == "check" ]]; then
        echo "refresh-chump-binary: no binary at $CHUMP_BIN (--check mode: would install)"
        exit 0
    fi
else
    BAKED_SHA="$(baked_sha_of "$CHUMP_BIN")"
    if [[ -z "$BAKED_SHA" ]]; then
        echo "refresh-chump-binary: baked SHA unknown — skipping staleness check"
        [[ "$MODE" == "force" ]] || exit 0
    elif git merge-base --is-ancestor "$BAKED_SHA" "$MAIN_SHA" 2>/dev/null; then
        # Any Rust source counts, not just the gap store: a kpi-only fix must
        # reach the installed binary too.
        COMMITS_AHEAD="$(git rev-list --count "$BAKED_SHA..$MAIN_SHA" -- \
            src crates build.rs Cargo.toml Cargo.lock 2>/dev/null || echo 0)"
        [[ "$COMMITS_AHEAD" -gt 0 ]] && REASON="behind_main"
    elif [[ "$FETCH_OK" -eq 1 ]]; then
        REASON="not_on_main"
    else
        echo "refresh-chump-binary: baked=$BAKED_SHA is not in local origin/main and fetch failed — cannot tell which is newer, leaving it alone"
        [[ "$MODE" == "force" ]] || exit 0
    fi
fi
[[ "$MODE" == "force" ]] && REASON="${REASON:-forced}"

if [[ -z "$REASON" ]]; then
    echo "refresh-chump-binary: fresh (baked=$BAKED_SHA, 0 source commits behind origin/main)"
    exit 0
fi

if [[ "$MODE" == "check" ]]; then
    echo "refresh-chump-binary: STALE (baked=$BAKED_SHA, reason=$REASON, $COMMITS_AHEAD commits ahead). Run without --check to rebuild."
    exit 3
fi

mkdir -p "$LOCK_DIR" "$(dirname "$CHUMP_BIN")" 2>/dev/null || true

# One refresh at a time: the hourly cron and JIT callers share the build
# worktree and the install path.
RUN_LOCK="$LOCK_DIR/binary-refresh.lock.d"
if ! mkdir "$RUN_LOCK" 2>/dev/null; then
    holder="$(cat "$RUN_LOCK/pid" 2>/dev/null || true)"
    if [[ -z "$holder" ]] || kill -0 "$holder" 2>/dev/null; then
        # No pid yet = the holder is between mkdir and write, unless it is old.
        if [[ -n "$holder" || -z "$(find "$RUN_LOCK" -maxdepth 0 -mmin +5 2>/dev/null)" ]]; then
            echo "refresh-chump-binary: another refresh is running (pid=${holder:-unknown})"
            exit 75
        fi
    fi
    rm -rf "$RUN_LOCK"
    mkdir "$RUN_LOCK" 2>/dev/null || { echo "refresh-chump-binary: lost lock race"; exit 75; }
fi
echo "$$" > "$RUN_LOCK/pid"

# Fixed path keeps cargo's path-keyed fingerprints warm between runs.
BUILD_WT="${CHUMP_BINARY_REFRESH_WORKTREE:-${TMPDIR:-/tmp}/chump-binary-refresh-main}"
drop_build_worktree() {
    git -C "$REPO" worktree remove --force "$BUILD_WT" >/dev/null 2>&1 || true
}
trap 'drop_build_worktree; rm -rf "$RUN_LOCK"' EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

START_EPOCH="$(date +%s)"
fail() {  # rc message
    echo "refresh-chump-binary: FAILED: $2 (rc=$1)" >&2
    printf '{"ts":"%s","kind":"chump_binary_refresh_failed","baked_sha":"%s","commits_ahead":%s,"elapsed_s":%d,"rc":%d,"reason":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$BAKED_SHA" "$COMMITS_AHEAD" "$(( $(date +%s) - START_EPOCH ))" "$1" "$2" \
        >> "$AMB" 2>/dev/null || true
    exit "$1"
}

echo "refresh-chump-binary: rebuilding from origin/main ${MAIN_SHA:0:12} (baked=${BAKED_SHA:-none}, reason=$REASON, $COMMITS_AHEAD commits ahead)…"
drop_build_worktree
git worktree prune >/dev/null 2>&1 || true
git worktree add --detach --force "$BUILD_WT" "$MAIN_SHA" >/dev/null 2>&1 \
    || fail 1 "cannot create build worktree at $BUILD_WT"
touch "$BUILD_WT/.chump-no-reap" 2>/dev/null || true  # RESILIENT-107

(cd "$BUILD_WT" && cargo build --release --bin chump --quiet) 2>&1 || fail $? "cargo build failed"

BUILT="$CARGO_TARGET_DIR/release/chump"
NEW_SHA="$(baked_sha_of "$BUILT")"
# Refuse to install anything that is not the commit we set out to build.
[[ -n "$NEW_SHA" && "$MAIN_SHA" == "$NEW_SHA"* ]] \
    || fail 1 "built binary reports sha '${NEW_SHA:-none}', expected ${MAIN_SHA:0:12}"

# RESILIENT-198: an unsigned copy makes macOS syspolicyd rescan on every exec.
if [[ "$(uname)" == "Darwin" ]] && command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$BUILT" 2>/dev/null || echo "refresh-chump-binary: WARN codesign failed" >&2
fi
CHUMP_BINARY_SWAP_AMBIENT="$AMB" bash "$SCRIPT_DIR/atomic-binary-swap.sh" "$BUILT" "$CHUMP_BIN" \
    || fail 1 "atomic install to $CHUMP_BIN failed"

ELAPSED=$(( $(date +%s) - START_EPOCH ))
echo "refresh-chump-binary: ${BAKED_SHA:-none} -> $NEW_SHA in ${ELAPSED}s"
printf '{"ts":"%s","kind":"chump_binary_refreshed","baked_sha_before":"%s","baked_sha_after":"%s","reason":"%s","commits_ahead":%s,"elapsed_s":%d}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$BAKED_SHA" "$NEW_SHA" "$REASON" "$COMMITS_AHEAD" "$ELAPSED" \
    >> "$AMB" 2>/dev/null || true
