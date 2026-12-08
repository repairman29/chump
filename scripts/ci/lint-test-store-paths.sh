#!/usr/bin/env bash
# scripts/ci/lint-test-store-paths.sh — RESILIENT-2283 AC3.
# Fails any scripts/ci/test-*.sh line that rm's / sqlite3's / creates a store
# (state.db) path not under $TMP/$D/$SANDBOX-style scratch variables.
# Usage: lint-test-store-paths.sh [files...]   (default: scripts/ci/test-*.sh)
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
files=("$@"); [[ ${#files[@]} -gt 0 ]] || files=(scripts/ci/test-*.sh)
bad=0
# Flag a mutating op (rm / sqlite3 / touch / redirect) whose target is a LITERAL
# canonical hub store ($HOME/chump/.chump, ~/chump/.chump, /home/*/chump/.chump,
# /Users/*/chump/.chump) or a chump_state_db resolver result. Fixture paths under
# $TMP/$D/$FAKE_REPO are fine and not matched.
PAT='(rm[[:space:]]+(-[a-zA-Z]+[[:space:]]+)*|sqlite3[[:space:]]+|touch[[:space:]]+|>[[:space:]]*)[^|;&]*((\$HOME|\$\{HOME\}|~|/home/[^/ ]+|/Users/[^/ ]+)/chump/\.chump|chump_state_db)'
for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    while IFS= read -r hit; do
        line="${hit#*:}"
        case "$line" in *"# store-lint-ok"*) continue ;; esac
        echo "store-lint: $f:${hit%%:*} mutates the canonical store path: $line" >&2
        bad=1
    done < <(grep -nE "$PAT" "$f" | grep -vE '^[0-9]+:[[:space:]]*#')
done
exit $bad
