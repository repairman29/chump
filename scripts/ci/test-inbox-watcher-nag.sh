#!/usr/bin/env bash
# INFRA-1941 smoke test for scripts/hooks/inbox-watcher-nag.sh
set -uo pipefail
HOOK="$(cd "$(dirname "$0")/../.." && pwd)/scripts/hooks/inbox-watcher-nag.sh"
T=$(mktemp -d); trap 'rm -rf "$T"; [[ -n "${WP:-}" ]] && kill "$WP" 2>/dev/null' EXIT
export CHUMP_LOCK_DIR="$T" CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_INBOX_NAG_DELAY_S=1 CHUMP_INBOX_NAG_NO_BROADCAST=1
fail=0; chk() { [[ "$2" == "$3" ]] || { echo "FAIL: $1 (got $2, want $3)"; fail=1; }; }
cnt() { grep -c "\"kind\":\"$1\".*$2" "$T/ambient.jsonl" 2>/dev/null || true; }
: > "$T/ambient.jsonl"

# 1. no watcher -> nag; second run debounced
export CHUMP_SESSION_ID=curator-opus-smoke-nowatch
bash "$HOOK" --foreground; bash "$HOOK" --foreground
chk "nag emitted once (debounced)" "$(cnt inbox_watcher_missing nowatch)" 1

# 2. watcher armed -> silent
export CHUMP_SESSION_ID=curator-opus-smoke-watch
mkdir -p "$T/inbox"; touch "$T/inbox/$CHUMP_SESSION_ID.jsonl"
tail -F -n 0 "$T/inbox/$CHUMP_SESSION_ID.jsonl" >/dev/null 2>&1 & WP=$!
sleep 0.3
bash "$HOOK" --foreground
chk "silent with watcher" "$(cnt inbox_watcher_missing smoke-watch)" 0
kill "$WP" 2>/dev/null; WP=

# 3. opt-out -> audit only
export CHUMP_SESSION_ID=curator-opus-smoke-optout CHUMP_INBOX_WATCHER_OPTOUT=1
bash "$HOOK" --foreground
chk "opt-out audit" "$(cnt inbox_watcher_opted_out optout)" 1
chk "opt-out no nag" "$(cnt inbox_watcher_missing optout)" 0

# 4. non-curator -> nothing
export CHUMP_SESSION_ID=worker-1 CHUMP_INBOX_WATCHER_OPTOUT=0
bash "$HOOK" --foreground
chk "non-curator silent" "$(cnt inbox_watcher_missing worker-1)" 0

[[ $fail == 0 ]] && echo "PASS: inbox-watcher-nag" || exit 1
