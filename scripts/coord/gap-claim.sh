#!/usr/bin/env bash
# INFRA-987 / RESILIENT-009: thin wrapper delegating to `chump claim` with
# post-add worktree `.git` pointer verification + repair (`worktree_gitdir_repaired_postadd`).
set -euo pipefail
verify_and_repair_worktree_gitdir() {
    local wt_dir="$1" gap_id="${2:-}" repo_root="${CHUMP_REPO:-$(pwd)}"
    [[ -d "$wt_dir" ]] || return 0
    local want got
    want="$(cd "$wt_dir" && pwd -P)"
    got="$(git -C "$wt_dir" rev-parse --show-toplevel 2>/dev/null || true)"
    [[ -n "$got" ]] && got="$(cd "$got" 2>/dev/null && pwd -P || echo "$got")"
    # Also catch a .git pointer aimed at a sibling's gitdir (back-ref mismatch).
    local ptr_gd back="" backmismatch=0
    ptr_gd="$(sed -n 's/^gitdir: //p' "$wt_dir/.git" 2>/dev/null | head -1)"
    if [[ -n "$ptr_gd" && -f "$ptr_gd/gitdir" ]]; then
        back="$(tr -d '\r\n' < "$ptr_gd/gitdir")"
        [[ "$back" == "$want/.git" || "$back" == "$wt_dir/.git" ]] || backmismatch=1
    fi
    if [[ "$got" != "$want" || "$backmismatch" == 1 ]]; then
        local git_file="$wt_dir/.git" wt_name old_ptr="" expected_gitdir
        wt_name="$(basename "$wt_dir")"
        expected_gitdir="$repo_root/.git/worktrees/$wt_name"
        [[ -f "$git_file" ]] && old_ptr="$(tr -d '\r\n' < "$git_file" || true)"
        mkdir -p "$expected_gitdir" 2>/dev/null || true
        printf 'gitdir: %s\n' "$expected_gitdir" > "$git_file"
        printf '%s/.git\n' "$wt_dir" > "$expected_gitdir/gitdir"
        printf '../..\n' > "$expected_gitdir/commondir"
        git -C "$repo_root" worktree repair "$wt_dir" >/dev/null 2>&1 || true
        local amb="${CHUMP_AMBIENT_LOG:-$repo_root/.chump-locks/ambient.jsonl}"
        mkdir -p "$(dirname "$amb")" 2>/dev/null || true
        # scanner-anchor: "kind":"worktree_gitdir_repaired_postadd"
        printf '{"ts":"%s","kind":"worktree_gitdir_repaired_postadd","worktree":"%s","path":"%s","expected_toplevel":"%s","observed_toplevel":"%s","gap_id":"%s","repaired_from":"%s","repaired_to":"gitdir: %s"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$wt_dir" "$wt_dir" "$want" "$got" "$gap_id" "$old_ptr" "$expected_gitdir" >> "$amb" 2>/dev/null || true
    fi
    got="$(git -C "$wt_dir" rev-parse --show-toplevel 2>/dev/null || true)"
    [[ -n "$got" && "$(cd "$got" && pwd -P)" == "$want" ]]
}
if [[ "${1:-}" == "--verify-gitdir" ]]; then
    shift; verify_and_repair_worktree_gitdir "$@"; exit $?
fi
[[ "${BASH_SOURCE[0]}" == "$0" ]] && exec chump claim "$@"
