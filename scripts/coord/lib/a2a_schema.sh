#!/usr/bin/env bash
# INFRA-1948 (INFRA-1862 slice E): A2A message schema validation.
# a2a_schema_validate <json> <to> <ambient-file> <endpoint>
#   Required: ts, kind|event, to (arg fallback), sender|session, corr_id.
#   Returns 0 if valid; returns 1 and emits kind=a2a_msg_schema_violation if not.

_json_escape() {
    local s="$1"
    # Escape backslash and quote for JSON
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

a2a_schema_validate() {
    local json="$1" to="${2:-}" ambient="${3:-}" endpoint="${4:-unknown}" missing
    missing="$(printf '%s' "$json" | python3 -c '
import json, sys
to = sys.argv[1]
try:
    m = json.loads(sys.stdin.read())
    if not isinstance(m, dict):
        raise ValueError
except Exception:
    print("not_json_object"); sys.exit(0)
miss = []
if not m.get("ts"): miss.append("ts")
if not (m.get("kind") or m.get("event")): miss.append("kind")
if not (m.get("to") or to): miss.append("to")
if not (m.get("sender") or m.get("session")): miss.append("sender")
if not m.get("corr_id"): miss.append("corr_id")
print(",".join(miss))
' "$to" 2>/dev/null)" || missing=""
    [[ -z "$missing" ]] && return 0
    if [[ -n "$ambient" ]]; then
        printf '{"ts":"%s","kind":"a2a_msg_schema_violation","missing":"%s","to":"%s","endpoint":"%s"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_json_escape "$missing")" "$(_json_escape "$to")" "$(_json_escape "$endpoint")" >> "$ambient" 2>/dev/null || true
    fi
    printf '[a2a_schema] rejected message to=%s missing=%s\n' "$to" "$missing" >&2
    return 1
}
