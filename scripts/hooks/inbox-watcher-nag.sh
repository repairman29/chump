#!/usr/bin/env bash
# scripts/hooks/inbox-watcher-nag.sh — INFRA-1941
#
# SessionStart phase-2 hook: ~60s after session start, nag if a curator-* session
# has no real-time inbox watcher (tail -F .chump-locks/inbox/<session-id>.jsonl).
# See docs/process/INBOX_WATCHER_PATTERN.md.
#
# Usage: inbox-watcher-nag.sh            # detaches into background, returns at once
#        inbox-watcher-nag.sh --foreground   # run inline (tests)
# Env: CHUMP_SESSION_ID / CLAUDE_SESSION_ID, CHUMP_INBOX_NAG_DELAY_S (default 60),
#      CHUMP_INBOX_WATCHER_OPTOUT=1, CHUMP_INBOX_NAG_DEBOUNCE_S (default 300),
#      CHUMP_AMBIENT_LOG, CHUMP_LOCK_DIR, CHUMP_INBOX_NAG_NO_BROADCAST=1.
# Always exits 0.
set -uo pipefail

REPO_ROOT="${CHUMP_REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
LOCK_DIR="${CHUMP_LOCK_DIR:-$REPO_ROOT/.chump-locks}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$LOCK_DIR/ambient.jsonl}"
SID="${CHUMP_SESSION_ID:-${CLAUDE_SESSION_ID:-}}"
DELAY="${CHUMP_INBOX_NAG_DELAY_S:-60}"
DEBOUNCE="${CHUMP_INBOX_NAG_DEBOUNCE_S:-300}"

[[ -z "$SID" ]] && exit 0
case "$SID" in curator-*) ;; *) exit 0 ;; esac

if [[ "${1:-}" != "--foreground" ]]; then
    nohup "$0" --foreground >/dev/null 2>&1 &
    exit 0
fi

mkdir -p "$LOCK_DIR" 2>/dev/null || true
emit() { printf '%s\n' "$1" >> "$AMBIENT" 2>/dev/null || true; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

START=$(date +%s)
if [[ "${CHUMP_INBOX_WATCHER_OPTOUT:-0}" == "1" ]]; then
    # scanner-anchor: "kind":"inbox_watcher_opted_out"
    emit "{\"ts\":\"$(now)\",\"kind\":\"inbox_watcher_opted_out\",\"session_id\":\"$SID\"}"
    exit 0
fi

sleep "$DELAY"

# Watcher present? (tail -F / inotifywait on this session's inbox file)
if pgrep -af "(tail|inotifywait|fswatch).*inbox/${SID}\.jsonl" 2>/dev/null \
    | grep -v "inbox-watcher-nag" | grep -q .; then
    exit 0
fi

# Debounce per session-id
STAMP="$LOCK_DIR/.inbox-watcher-nag-$SID"
if [[ -f "$STAMP" ]]; then
    last=$(cat "$STAMP" 2>/dev/null || echo 0)
    [[ "$last" =~ ^[0-9]+$ ]] || last=0
    (( $(date +%s) - last < DEBOUNCE )) && exit 0
fi
date +%s > "$STAMP" 2>/dev/null || true

ROLE="${SID#curator-}"; ROLE="${ROLE#opus-}"; ROLE="${ROLE%%-20*}"
AGE=$(( $(date +%s) - START ))
# scanner-anchor: "kind":"inbox_watcher_missing"
emit "{\"ts\":\"$(now)\",\"kind\":\"inbox_watcher_missing\",\"session_id\":\"$SID\",\"curator_role\":\"$ROLE\",\"age_s\":$AGE}"

if [[ "${CHUMP_INBOX_NAG_NO_BROADCAST:-0}" != "1" && -x "$REPO_ROOT/scripts/coord/broadcast.sh" ]]; then
    "$REPO_ROOT/scripts/coord/broadcast.sh" --to 'operator-*' WARN \
        "$SID session missing real-time inbox watcher; arm Monitor per docs/process/INBOX_WATCHER_PATTERN.md" \
        >/dev/null 2>&1 || true
fi
exit 0
