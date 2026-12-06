#!/usr/bin/env bash
# test-fleet-doctor-mcp-spawn.sh — RESILIENT-1605 AC3
# check_mcp_spawn must go RED when an enabled MCP server's command is missing
# or its env targets the retired helsinki host; GREEN otherwise.
set -uo pipefail
ROOT="$(git rev-parse --show-toplevel)"
fail() { echo "FAIL: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1090
source "$ROOT/scripts/coord/fleet-doctor-strict.sh"

cat > "$T/ok.json" <<J
{"mcpServers":{"a":{"command":"true","env":{},"enabled":true},
 "off":{"command":"/nonexistent/x","enabled":false}}}
J
CHUMP_MCP_CONFIG="$T/ok.json" check_mcp_spawn
[[ "${STATUSES[-1]}" == pass ]] || fail "healthy config should pass: ${DETAILS[-1]}"

cat > "$T/missing.json" <<J
{"mcpServers":{"almanac":{"command":"\$HOME/nope/almanac-mcp","enabled":true}}}
J
CHUMP_MCP_CONFIG="$T/missing.json" check_mcp_spawn
[[ "${STATUSES[-1]}" == fail ]] || fail "missing binary should fail"
[[ "${DETAILS[-1]}" == *almanac* ]] || fail "detail should name server"

cat > "$T/ip.json" <<J
{"mcpServers":{"a":{"command":"true","env":{"ALMANAC_EMBED_URL":"http://100.101.188.30:11434"},"enabled":true}}}
J
CHUMP_MCP_CONFIG="$T/ip.json" check_mcp_spawn
[[ "${STATUSES[-1]}" == fail ]] || fail "retired host should fail"

grep -q 100.101.188.30 "$ROOT/chump-mcp.json" && fail "chump-mcp.json still has retired IP"
echo "PASS: mcp-spawn check"
