#!/usr/bin/env bash
# test-fleet-doctor-mcp-spawn.sh — RESILIENT-1605
# check_mcp_servers_spawn: RED when an enabled MCP server cannot spawn or the
# config carries the retired helsinki host; GREEN otherwise.
set -uo pipefail
ROOT="$(git rev-parse --show-toplevel)"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1091
source "$ROOT/scripts/coord/fleet-doctor-strict.sh"
last() { printf '%s' "${STATUSES[-1]:-}"; }

printf '#!/bin/sh\nexit 0\n' > "$T/fake-mcp"; chmod +x "$T/fake-mcp"

cat > "$T/ok.json" <<J
{"mcpServers":{"a":{"command":"$T/fake-mcp","env":{"ALMANAC_EMBED_URL":"http://closetjunky:11434"}},
 "off":{"command":"/nonexistent/x","enabled":false}}}
J
CHUMP_MCP_CONFIG="$T/ok.json" check_mcp_servers_spawn
[[ "$(last)" == pass ]] && pass "resolvable + disabled-missing → pass" || fail "expected pass, got $(last)"

cat > "$T/missing.json" <<J
{"mcpServers":{"almanac":{"command":"\$HOME/nope/almanac-mcp","enabled":true}}}
J
CHUMP_MCP_CONFIG="$T/missing.json" check_mcp_servers_spawn
[[ "$(last)" == fail ]] && pass "missing enabled binary → fail" || fail "expected fail, got $(last)"

cat > "$T/helsinki.json" <<J
{"mcpServers":{"a":{"command":"$T/fake-mcp","env":{"ALMANAC_EMBED_URL":"http://100.101.188.30:11434"}}}}
J
CHUMP_MCP_CONFIG="$T/helsinki.json" check_mcp_servers_spawn
[[ "$(last)" == fail ]] && pass "retired helsinki host → fail" || fail "expected fail, got $(last)"
echo "ALL PASS"
