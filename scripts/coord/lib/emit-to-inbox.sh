# INFRA-1948: emit_to_inbox library
# Shared by broadcast.sh and tests. Any mutations here are caught by test-a2a-schema-validation.sh.
# Dependencies: a2a_schema.sh, discover-flock.sh, and global vars LOCK_DIR, AMBIENT, SESSION_ID, CORR_ID.

_json_escape() {
    local s="$1"
    # Escape backslash and quote for JSON
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

# Concurrent-append safety via flock; max wait 5s before fallback to
# ambient-only with WARN.
#
# META-158 / CHUMP_FLEET_RECV_SIDE_V0: fan-out mode.
# When called with empty recipient AND fanout_event=1 AND CHUMP_FLEET_RECV_SIDE_V0=1:
#   - expand recipient list by globbing .chump-locks/.curator-opus-*.lock files
#   - strip leading dot + .lock suffix to get session_ids
#   - write the JSON event to each curator's inbox
#   - if zero .curator-opus-*.lock files match, print WARN and return 0 (best-effort)
# The --no-fanout flag or CHUMP_NO_FANOUT=1 suppresses this and falls through
# to the current single-recipient behaviour (silent no-op for empty recipient).
emit_to_inbox() {
    local recipient="$1" json="$2" fanout_event="${3:-0}"
    # INFRA-1948: schema-validate before write (non-fanout, named recipient only).
    if [[ -n "$recipient" && "$fanout_event" != "1" ]]; then
        a2a_schema_validate "$json" "$recipient" "$AMBIENT" "broadcast" || return 0
    fi
    # META-158: FEEDBACK fan-out path (feature-flagged, best-effort)
    if [[ -z "$recipient" && "$fanout_event" == "1" \
          && "${CHUMP_FLEET_RECV_SIDE_V0:-0}" == "1" \
          && "${NO_FANOUT:-0}" != "1" ]]; then
        # Expand recipients from live .curator-opus-*.lock sentinel files.
        # Each such file is created by curator-loop harnesses to signal liveness.
        # Session ID = basename with leading dot and .lock suffix stripped.
        local curator_recipients=()
        shopt -s nullglob
        for lf in "$LOCK_DIR"/.curator-opus-*.lock; do
            local session_base
            session_base="$(basename "$lf")"        # e.g. .curator-opus-foo.lock
            session_base="${session_base#.}"         # strip leading dot → curator-opus-foo.lock
            session_base="${session_base%.lock}"     # strip .lock → curator-opus-foo
            curator_recipients+=("$session_base")
        done
        shopt -u nullglob
        if [[ ${#curator_recipients[@]} -eq 0 ]]; then
            printf '[broadcast] WARN: FEEDBACK fan-out found 0 .curator-opus-*.lock files — inbox write skipped (ambient retained)\n' >&2
            # Emit observable event so watchdogs can detect zero-curator condition.
            [[ "${DRY_RUN:-0}" == "1" ]] && return 0
            printf '{"ts":"%s","kind":"feedback_fanout_skipped","reason":"no_curator_locks","session":"%s"}\n' \
                "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SESSION_ID" >> "$AMBIENT" 2>/dev/null || true
            return 0
        fi
        if [[ "${DRY_RUN:-0}" == "1" ]]; then
            printf '[broadcast --dry-run] would fan out to %d inbox(es): %s\n' "${#curator_recipients[@]}" "${curator_recipients[*]}"
            return 0
        fi
        local cr
        for cr in "${curator_recipients[@]}"; do
            emit_to_inbox "$cr" "$json" "0"
        done
        # Emit observable event: fan-out delivered to N curators.
        printf '{"ts":"%s","kind":"feedback_fanout_delivered","recipient_count":%d,"session":"%s"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${#curator_recipients[@]}" "$SESSION_ID" >> "$AMBIENT" 2>/dev/null || true
        return 0
    fi
    [[ -n "$recipient" ]] || return 0
    local inbox_dir="$LOCK_DIR/inbox"
    mkdir -p "$inbox_dir" 2>/dev/null || true
    # Glob recipient: expand against live session leases. A glob is any
    # recipient containing one of [*?[]. Non-glob → single recipient list.
    local recipients=()
    if [[ "$recipient" == *[*?[]* ]]; then
        local pattern="${recipient}"
        # Match against .chump-locks/<session>.json filenames.
        shopt -s nullglob
        local matches=()
        for f in "$LOCK_DIR"/*.json; do
            local base
            base="$(basename "$f" .json)"
            # Skip non-session JSON files (e.g. fleet-state.json).
            [[ "$base" == fleet-state || "$base" == health-* ]] && continue
            # shellcheck disable=SC2053
            if [[ "$base" == $pattern ]]; then
                matches+=("$base")
            fi
        done
        shopt -u nullglob
        recipients=("${matches[@]}")
        if [[ ${#recipients[@]} -eq 0 ]]; then
            printf '[broadcast] WARN: --to %s expanded to 0 live sessions\n' "$recipient" >&2
            return 0
        fi
    else
        recipients=("$recipient")
    fi
    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        local _d
        for _d in "${recipients[@]}"; do
            printf '[broadcast --dry-run] would write to inbox %s/%s.jsonl\n' "$inbox_dir" "$_d"
        done
        return 0
    fi
    local r lock_file
    for r in "${recipients[@]}"; do
        local inbox_file="$inbox_dir/$r.jsonl"
        lock_file="$inbox_dir/.$r.lock"

        if command -v "$FLOCK_BIN" >/dev/null 2>&1; then
            (
                exec 200>"$lock_file"
                if "$FLOCK_BIN" -w 5 200; then
                    printf '%s\n' "$json" >> "$inbox_file"
                else
                    printf '[broadcast] WARN: could not lock inbox %s within 5s; skipping inbox write (ambient retained)\n' "$inbox_file" >&2
                fi
            )
        else
            # No "$FLOCK_BIN" available — best-effort append. Single-machine fleets
            # with one process per session rarely race here.
            printf '%s\n' "$json" >> "$inbox_file"
        fi
        # INFRA-1948: observability — one a2a_msg_sent per inbox write.
        printf '{"ts":"%s","kind":"a2a_msg_sent","to":"%s","sender":"%s","corr_id":"%s"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_json_escape "$r")" "$(_json_escape "${SESSION_ID:-}")" "$(_json_escape "${CORR_ID:-}")" >> "$AMBIENT" 2>/dev/null || true
    done
}
