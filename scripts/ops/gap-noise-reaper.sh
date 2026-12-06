#!/usr/bin/env bash
# gap-noise-reaper.sh — RESILIENT-111
#
# Durable (launchd, no Claude session) drain of auto-filer-noise gaps.
# Closes via `chump gap close --reason superseded` (RESILIENT-119); never
# `chump gap ship` (INFRA-1392 proof-of-merge blocks no-PR gaps).
#
# Targets (status=open only):
#   1. title LIKE 'PR #%failing%'  where PR #N is MERGED/CLOSED (cache-first
#      verify; SKIP if still OPEN or state unknown)
#   2. title LIKE 'EFFECTIVE: Wire%' (already-wired auto-filer)
#   3. title LIKE '%worktree cleanup%' (transient)
#
# Bounded (<= --max, default 50/run), single-instance (flock/mkdir lock),
# every close logged to a jsonl (reversible: `chump gap set <ID> --status open`).
#
# Usage: gap-noise-reaper.sh [--dry-run] [--max N]
# Env:   CHUMP_STATE_DB, NOISE_REAPER_LOG, NOISE_REAPER_PR_STATE_CMD (test hook:
#        prints OPEN|MERGED|CLOSED for a PR number given as $1).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DB="${CHUMP_STATE_DB:-$REPO_ROOT/.chump/state.db}"
LOG="${NOISE_REAPER_LOG:-$HOME/.chump/gap-noise-reaper.jsonl}"
LOCK="${NOISE_REAPER_LOCK:-/tmp/chump-gap-noise-reaper.lock.d}"
MAX=50
DRY=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY=1; shift ;;
        --max) MAX="$2"; shift 2 ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

[[ -f "$DB" ]] || { echo "[gap-noise-reaper] state.db missing at $DB" >&2; exit 2; }
command -v sqlite3 >/dev/null || { echo "sqlite3 required" >&2; exit 2; }
command -v chump >/dev/null || { echo "chump binary required" >&2; exit 2; }
mkdir -p "$(dirname "$LOG")"

# single-instance
if ! mkdir "$LOCK" 2>/dev/null; then
    echo "[gap-noise-reaper] another run holds $LOCK — exiting"
    exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

pr_state() {
    local n="$1" out
    if [[ -n "${NOISE_REAPER_PR_STATE_CMD:-}" ]]; then
        $NOISE_REAPER_PR_STATE_CMD "$n"; return
    fi
    # cache-first, REST fallback (inside cache_lookup_pr)
    if [[ -f "$REPO_ROOT/scripts/coord/lib/github_cache.sh" ]]; then
        # shellcheck disable=SC1091
        source "$REPO_ROOT/scripts/coord/lib/github_cache.sh" 2>/dev/null || true
        if declare -F cache_lookup_pr >/dev/null; then
            out="$(cache_lookup_pr "$n" 2>/dev/null | tail -1 | \
                jq -r 'if .merged==true or .merged_at!=null then "MERGED" elif .state=="closed" then "CLOSED" elif .state=="open" then "OPEN" else "UNKNOWN" end' 2>/dev/null)"
            [[ -n "$out" ]] && { echo "$out"; return; }
        fi
    fi
    echo UNKNOWN
}

closed=0; skipped=0
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { printf '{"ts":"%s","gap":"%s","class":"%s","action":"%s","detail":"%s"}\n' "$(now)" "$1" "$2" "$3" "$4" >>"$LOG"; }

# id<TAB>title, candidates only (over-select a little; verify below)
CANDS="$(sqlite3 -separator $'\t' "$DB" "SELECT id, replace(title, char(9), ' ') FROM gaps WHERE status='open' AND (title LIKE 'PR #%failing%' OR title LIKE 'EFFECTIVE: Wire%' OR title LIKE '%worktree cleanup%') ORDER BY id;")"

while IFS=$'\t' read -r id title; do
    [[ -z "$id" ]] && continue
    [[ $closed -ge $MAX ]] && break
    class=""; detail=""
    if [[ "$title" =~ ^PR\ \#([0-9]+).*failing ]]; then
        class="pr-failing"; n="${BASH_REMATCH[1]}"
        st="$(pr_state "$n")"
        case "$st" in
            MERGED|CLOSED) detail="PR #$n $st" ;;
            *) log "$id" "$class" "skip" "PR #$n $st"; skipped=$((skipped+1)); continue ;;
        esac
    elif [[ "$title" == "EFFECTIVE: Wire"* ]]; then
        class="wire-x"; detail="auto-filer wire gap"
    elif [[ "$title" == *"worktree cleanup"* ]]; then
        class="worktree-cleanup"; detail="transient"
    else
        continue
    fi
    if [[ $DRY -eq 1 ]]; then
        echo "[dry-run] would close $id ($class: $detail)"
        closed=$((closed+1)); continue
    fi
    if chump gap close "$id" --reason superseded >/dev/null 2>&1; then
        log "$id" "$class" "closed" "$detail"; closed=$((closed+1))
    else
        log "$id" "$class" "close_failed" "$detail"; skipped=$((skipped+1))
    fi
done <<<"$CANDS"

echo "[gap-noise-reaper] closed=$closed skipped=$skipped max=$MAX dry=$DRY"
