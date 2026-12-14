#!/usr/bin/env bash
# INFRA-2146: broadcast.sh warns on shell-mangled dollar amounts; single-quoted passes silently.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
B="$REPO_ROOT/scripts/coord/broadcast.sh"

# Blocker 1 (INFRA-8203): Isolate from live fleet — create temp git repo and point LOCK_DIR there
TEMP_REPO="$(mktemp -d)"
trap 'rm -rf "$TEMP_REPO"' EXIT
cd "$TEMP_REPO"
git init -q
git config user.email "test@example.com"
git config user.name "Test"

# Blocker 2 (INFRA-1998): Unset Rust hand-off so the check runs
unset CHUMP_MESSAGING_RUST

# Blocker 3 (INFRA-8203): Strip chump-coord from PATH to avoid NATS pollution
PATH="$(echo "$PATH" | tr ':' '\n' | grep -v chump-coord | tr '\n' ':')"

# Test: mangled input MUST warn and exit 0
bad_exit=0
set +e; bad_msg="$(bash "$B" WARN "cost: $0.32" 2>&1)"; bad_exit=$?; set -e
[[ $bad_exit -eq 0 ]] || { echo "FAIL: mangled input exited $bad_exit (should exit 0)"; exit 1; }
grep -q 'mangled dollar amount' <<<"$bad_msg" || { echo "FAIL: no warning on mangled input"; exit 1; }

# Test: single-quoted input must NOT warn and exit 0
good_exit=0
set +e; good_msg="$(bash "$B" WARN 'cost: $0.32 vs $2.20' 2>&1)"; good_exit=$?; set -e
[[ $good_exit -eq 0 ]] || { echo "FAIL: good input exited $good_exit (should exit 0)"; exit 1; }
! grep -q 'mangled dollar amount' <<<"$good_msg" || { echo "FAIL: false positive on single-quoted"; exit 1; }

echo "PASS"
