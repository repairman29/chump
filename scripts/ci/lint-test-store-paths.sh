#!/usr/bin/env bash
# RESILIENT-2283 AC3: any scripts/ci/test-*.sh that runs sqlite3 or rm against
# a state.db / .chump store path must target $TMP/$D/$SBX scratch, never a
# bare or $HOME-rooted canonical path. Usage: lint-test-store-paths.sh [files…]
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
files=("$@"); [[ ${#files[@]} -gt 0 ]] || mapfile -t files < <(ls scripts/ci/test-*.sh)
rc=0
for f in "${files[@]}"; do
  while IFS= read -r l; do
    ln="${l%%:*}"; txt="${l#*:}"
    [[ "$txt" =~ ^[[:space:]]*# ]] && continue
    [[ "$txt" =~ lint-ok ]] && continue
    [[ "$txt" =~ (sqlite3|rm[[:space:]]+-?[a-z]*[[:space:]]) ]] || continue
    [[ "$txt" =~ (\$HOME|~/|/home/|\$REPO_ROOT|\$\{REPO_ROOT|chump_state_db|\$CANON) ]] || continue
    [[ "$txt" =~ (\$TMP|\$\{TMP|\$D/|\$\{D\}|\$SBX|\$\{SBX|\$\{?CHUMP_STATE_DB|\$tmp|\$WORK|mktemp) ]] && continue
    echo "lint: $f:$ln touches a store path outside \$TMP: $txt" >&2; rc=1
  done < <(grep -nE '(sqlite3|rm[[:space:]]).*(state\.db|\.chump/)' "$f")
done
exit $rc
