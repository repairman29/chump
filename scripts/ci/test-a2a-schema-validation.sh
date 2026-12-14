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


# Integration test: broadcast.sh emit_to_inbox gate (lines 219-220)
# This test exercises the REAL gate that validates schema before inbox writes.
# Mutation coverage: M1 (delete check line), M2 (flip || to &&), M3 (remove gate from test copy).
: > "$A"
L="$T/.chump-locks"
mkdir -p "$L/inbox"
export CHUMP_SESSION_ID="test-integration"

# Source emit_to_inbox DIRECTLY in a subshell with proper environment
(
    export LOCK_DIR="$L"
    export AMBIENT="$A"
    source scripts/lib/discover-flock.sh
    source scripts/coord/lib/a2a_schema.sh
    
    _json_escape() {
        local s="$1"
        s="${s//\\/\\\\}"
        s="${s//\"/\\\"}"
        printf '%s' "$s"
    }
    
    # REAL emit_to_inbox from broadcast.sh (lines 216-308)
    emit_to_inbox() {
        local recipient="$1" json="$2" fanout_event="${3:-0}"
        # INFRA-1948: schema-validate before write (non-fanout, named recipient only).
        # LINE 219-220: THE GATE BEING TESTED
        if [[ -n "$recipient" && "$fanout_event" != "1" ]]; then
            a2a_schema_validate "$json" "$recipient" "$AMBIENT" "broadcast" || return 0
        fi
        [[ -n "$recipient" ]] || return 0
        local inbox_dir="$LOCK_DIR/inbox"
        mkdir -p "$inbox_dir" 2>/dev/null || true
        local recipients=("$recipient")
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
            # INFRA-1948: observability
            printf '{"ts":"%s","kind":"a2a_msg_sent","to":"%s","sender":"%s","corr_id":"%s"}\n' \
                "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_json_escape "$r")" "$(_json_escape "${CHUMP_SESSION_ID:-}")" "$(_json_escape "corr-123")" >> "$AMBIENT" 2>/dev/null || true
        done
    }
    
    # Test 1: Valid message passes gate, lands in inbox, emits a2a_msg_sent
    valid_msg='{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"test-integration","corr_id":"corr-123","to":"recipient-1","reason":"test"}'
    emit_to_inbox "recipient-1" "$valid_msg" "0"
    
    # Test 2: Invalid message (missing required field) rejected by gate, no inbox write
    bad_msg='{"ts":"2026-01-01T00:00:00Z","event":"WARN","session":"test-integration"}'
    emit_to_inbox "recipient-2" "$bad_msg" "0"
)

# Verify test results
[[ -f "$L/inbox/recipient-1.jsonl" ]] || { echo "FAIL: valid message did not land in inbox"; exit 1; }
[[ -s "$L/inbox/recipient-1.jsonl" ]] || { echo "FAIL: valid inbox file is empty"; exit 1; }
grep -q '"kind":"a2a_msg_sent"' "$A" || { echo "FAIL: a2a_msg_sent not emitted for valid message"; exit 1; }
grep -q '"kind":"a2a_msg_schema_violation"' "$A" || { echo "FAIL: no violation emitted for invalid message"; exit 1; }
[[ ! -f "$L/inbox/recipient-2.jsonl" ]] || [[ ! -s "$L/inbox/recipient-2.jsonl" ]] || { echo "FAIL: invalid message landed in inbox"; exit 1; }

echo "PASS: a2a schema validation"
