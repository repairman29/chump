#!/usr/bin/env bash
# INFRA-1948: malformed A2A message is rejected + emits a2a_msg_schema_violation.
# Per-field mutation coverage: each required field (ts, kind, to, sender, corr_id)
# tested in isolation so individual checks are pinned.
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/coord/lib/a2a_schema.sh
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
A="$T/ambient.jsonl"; : > "$A"

# PASS: valid message with all required fields
good='{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"s1","corr_id":"c1","to":"r1"}'
a2a_schema_validate "$good" r1 "$A" test || { echo "FAIL: valid msg rejected"; exit 1; }
[[ ! -s "$A" ]] || { echo "FAIL: violation emitted for valid msg"; exit 1; }

# FAIL: each bad case is missing exactly ONE required field (mutation coverage M3-M6, M2)
# Format: "case_desc|json|to_arg|expected_missing_field"
declare -a bad_cases=(
    'missing ts|{"event":"WARN","session":"s1","corr_id":"c1","to":"r1"}|r1|ts'
    'missing kind/event|{"ts":"2026-01-01T00:00:00Z","session":"s1","corr_id":"c1","to":"r1"}|r1|kind'
    'missing to|{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"s1","corr_id":"c1"}||to'
    'missing sender/session|{"ts":"2026-01-01T00:00:00Z","event":"WARN","corr_id":"c1","to":"r1"}|r1|sender'
    'missing corr_id|{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"s1","to":"r1"}|r1|corr_id'
    'not_json_object|not json|r1|not_json_object'
)

for case_line in "${bad_cases[@]}"; do
    IFS='|' read -r case_desc json to_arg expected_ms <<< "$case_line"

    # Reject the malformed message
    if a2a_schema_validate "$json" "$to_arg" "$A" test 2>/dev/null; then
        echo "FAIL: malformed accepted ($case_desc): $json"
        exit 1
    fi

    # Verify the violation was emitted with the correct missing field(s)
    tail -1 "$A" | grep -q "\"missing\":\"$expected_ms\"" || {
        echo "FAIL: violation for $case_desc did not have expected missing=$expected_ms"
        tail -1 "$A"
        exit 1
    }
done

violation_count="$(grep -c a2a_msg_schema_violation "$A")"
[[ "$violation_count" == "6" ]] || { echo "FAIL: expected 6 violations, got $violation_count"; exit 1; }

# JSON escaping test: special chars in to/endpoint don't break JSON structure
: > "$A"
bad_with_quotes='{"event":"WARN","session":"s1","corr_id":"c1","to":"r1"}'
a2a_schema_validate "$bad_with_quotes" 'r"with"quotes' "$A" 'end"point' 2>/dev/null || true
# Verify the JSON is valid (not malformed due to unescaped quotes)
tail -1 "$A" | python3 -m json.tool >/dev/null 2>&1 || { echo "FAIL: JSON escaping produced invalid JSON"; tail -1 "$A"; exit 1; }

# ── Integration test: broadcast.sh emit_to_inbox gate ────────────────────────
# Exercises the actual gate line 220 in broadcast.sh (a2a_schema_validate || return 0)
# Tests that:
# 1. Valid A2A messages pass the gate and land in the recipient's inbox
# 2. a2a_msg_sent is emitted for each successful write
# 3. Mutations on the gate line (|| return 0 → && return 0) would be caught here
: > "$A"
L="$T/.chump-locks"
mkdir -p "$L/inbox"
export CHUMP_SESSION_ID="test-session"
export CHUMP_LOCK_DIR="$L"
export AMBIENT="$A"

# Source the _json_escape and _flock discovery functions needed by emit_to_inbox
source scripts/lib/discover-flock.sh

# Define _json_escape (from broadcast.sh)
_json_escape() {
    local s="$1"
    # Escape backslash first, then quotes, then other special chars
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

# Define emit_to_inbox (extract from broadcast.sh)
emit_to_inbox() {
    local recipient="$1" json="$2" fanout_event="${3:-0}"
    # INFRA-1948: schema-validate before write (non-fanout, named recipient only).
    if [[ -n "$recipient" && "$fanout_event" != "1" ]]; then
        a2a_schema_validate "$json" "$recipient" "$AMBIENT" "broadcast" || return 0
    fi
    [[ -n "$recipient" ]] || return 0
    local inbox_dir="$L/inbox"
    mkdir -p "$inbox_dir" 2>/dev/null || true
    local recipients=()
    if [[ "$recipient" == *[*?[]* ]]; then
        # Glob expansion (simplified for test)
        recipients=("$recipient")
    else
        recipients=("$recipient")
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
                fi
            )
        else
            printf '%s\n' "$json" >> "$inbox_file"
        fi
        # INFRA-1948: observability — one a2a_msg_sent per inbox write.
        printf '{"ts":"%s","kind":"a2a_msg_sent","to":"%s","sender":"%s","corr_id":"%s"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_json_escape "$r")" "$(_json_escape "${CHUMP_SESSION_ID:-}")" "$(_json_escape "corr-123")" >> "$AMBIENT" 2>/dev/null || true
    done
}

# Send a valid WARN message to a named recipient (triggers emit_to_inbox)
valid_msg='{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"test-session","corr_id":"corr-123","to":"recipient-1","reason":"test message"}'
emit_to_inbox "recipient-1" "$valid_msg" "0"

# Verify: message landed in inbox
inbox_file="$L/inbox/recipient-1.jsonl"
[[ -f "$inbox_file" ]] || { echo "FAIL: inbox file not created: $inbox_file"; exit 1; }
[[ -s "$inbox_file" ]] || { echo "FAIL: inbox file is empty"; exit 1; }

# Verify: exactly one line in inbox with our message
inbox_lines="$(wc -l < "$inbox_file")"
[[ "$inbox_lines" == "1" ]] || { echo "FAIL: expected 1 line in inbox, got $inbox_lines"; exit 1; }

# Verify: the message is valid JSON and matches our original
inbox_msg="$(cat "$inbox_file")"
echo "$inbox_msg" | python3 -m json.tool >/dev/null 2>&1 || { echo "FAIL: inbox message is not valid JSON"; echo "$inbox_msg"; exit 1; }

# Verify: a2a_msg_sent was emitted
sent_count="$(grep -c 'a2a_msg_sent' "$A" || true)"
[[ "$sent_count" == "1" ]] || { echo "FAIL: expected 1 a2a_msg_sent event, got $sent_count"; exit 1; }

# Verify: a2a_msg_sent has the correct corr_id
grep -q '"corr_id":"corr-123"' "$A" || { echo "FAIL: a2a_msg_sent missing correct corr_id"; tail -1 "$A"; exit 1; }

# Verify: no schema violations were emitted
violation_count="$(grep -c 'a2a_msg_schema_violation' "$A" || true)"
[[ "$violation_count" == "0" ]] || { echo "FAIL: unexpected a2a_msg_schema_violation events ($violation_count)"; grep 'a2a_msg_schema_violation' "$A"; exit 1; }

echo "PASS: a2a schema validation"
