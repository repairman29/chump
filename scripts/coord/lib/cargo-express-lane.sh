#!/usr/bin/env bash
# RESILIENT-2253: shared cargo express-lane classifier + per-node cargo-heavy lock.
#
#   chump_diff_needs_cargo            reads changed paths on stdin; exit 0 if any
#                                     path can change a cargo gate's result
#                                     (Rust source, cargo manifest/lockfile,
#                                     workspace-hack, rust-toolchain), else 1.
#   chump_cargo_node_lock_acquire L   take the per-node cargo-heavy lock (flock),
#                                     logging a reason when it must wait.
#   chump_cargo_node_lock_release
#
# Source this file; it defines functions only.

chump_diff_needs_cargo() {
    local f
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in
            *.rs|Cargo.toml|Cargo.lock|*/Cargo.toml|*/Cargo.lock|workspace-hack/*|*/workspace-hack/*|rust-toolchain|rust-toolchain.toml|.cargo/*|clippy.toml|.clippy.toml|build.rs|*/build.rs)
                return 0 ;;
        esac
    done
    return 1
}

_CHUMP_CARGO_NODE_LOCK_FD=""
chump_cargo_node_lock_acquire() {
    local label="${1:-cargo}" lockfile="${CHUMP_CARGO_NODE_LOCK:-${TMPDIR:-/tmp}/chump-cargo-node-$(id -u).lock}"
    [[ -n "$_CHUMP_CARGO_NODE_LOCK_FD" ]] && return 0
    command -v flock >/dev/null 2>&1 || return 0
    local fd
    { exec {fd}>>"$lockfile"; } 2>/dev/null || return 0
    if ! flock -n "$fd" 2>/dev/null; then
        echo "[cargo-node-lock] RESILIENT-2253: '${label}' waiting — another cargo-heavy phase holds ${lockfile} (one at a time per node)" >&2
        if ! flock -w "${CHUMP_CARGO_NODE_LOCK_WAIT_S:-1200}" "$fd" 2>/dev/null; then
            echo "[cargo-node-lock] wait timed out for '${label}' — proceeding without lock" >&2
            exec {fd}>&-
            return 0
        fi
        echo "[cargo-node-lock] '${label}' acquired node lock after waiting" >&2
    fi
    _CHUMP_CARGO_NODE_LOCK_FD="$fd"
    return 0
}

chump_cargo_node_lock_release() {
    if [[ -n "$_CHUMP_CARGO_NODE_LOCK_FD" ]]; then
        exec {_CHUMP_CARGO_NODE_LOCK_FD}>&-
        _CHUMP_CARGO_NODE_LOCK_FD=""
    fi
    return 0
}
