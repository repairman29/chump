#!/usr/bin/env bash
# scripts/lib/worker-bin-verify.sh — INFRA-8051 (port of RESILIENT-408 gate).
#
# Post-install verification that the `chump` a fleet worker's PATH resolves is
# the SAME build as the freshly installed target binary. Installing to
# CHUMP_NODE_BIN is not enough: an earlier-on-PATH chump can be stale.
#
# Requires caller-provided: TARGET_BIN, emit(), log(). Optional: CHUMP_WORKER_BIN.

resolve_worker_bin() {
    if [[ -n "${CHUMP_WORKER_BIN:-}" ]]; then printf '%s' "$CHUMP_WORKER_BIN"; return 0; fi
    if [[ -x "$HOME/.cargo/bin/chump" ]]; then printf '%s' "$HOME/.cargo/bin/chump"; return 0; fi
    local on_path; on_path="$(command -v chump 2>/dev/null || true)"
    if [[ -n "$on_path" ]]; then printf '%s' "$on_path"; return 0; fi
    printf '%s' "$TARGET_BIN"
}

_wbv_sha() {
    "$1" --version 2>/dev/null | grep -oE '\(([a-f0-9]+) built' | head -1 | sed 's/[( ]//g;s/built//'
}

# verify_worker_path_binary — returns 0 if worker-PATH binary matches TARGET_BIN's
# build sha (or is the same file); emits worker_binary_sha_mismatch and returns 1 otherwise.
verify_worker_path_binary() {
    local worker_bin target_sha worker_sha
    worker_bin="$(resolve_worker_bin)"
    if [[ ! -x "$worker_bin" ]]; then return 0; fi
    if [[ "$(readlink -f "$worker_bin" 2>/dev/null)" == "$(readlink -f "$TARGET_BIN" 2>/dev/null)" ]]; then
        return 0
    fi
    target_sha="$(_wbv_sha "$TARGET_BIN")"
    worker_sha="$(_wbv_sha "$worker_bin")"
    if [[ -n "$target_sha" && -n "$worker_sha" \
          && ( "$worker_sha" == "$target_sha"* || "$target_sha" == "$worker_sha"* ) ]]; then
        log "worker-PATH binary $worker_bin matches installed sha $target_sha"
        return 0
    fi
    log "FAIL: worker-PATH binary $worker_bin sha=${worker_sha:-unknown} != installed $TARGET_BIN sha=${target_sha:-unknown}"
    emit binary_auto_deploy_failed "\"reason\":\"worker_binary_sha_mismatch\",\"worker_bin\":\"$worker_bin\",\"worker_sha\":\"${worker_sha:-unknown}\",\"installed_bin\":\"$TARGET_BIN\",\"installed_sha\":\"${target_sha:-unknown}\""
    return 1
}
