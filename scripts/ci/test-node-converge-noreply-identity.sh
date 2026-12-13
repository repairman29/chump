#!/usr/bin/env bash
# INFRA-8089: node-converge must reset a non-noreply local user.email
# (checkout + external clone) and set the global identity to noreply.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
NR="204632470+repairman29@users.noreply.github.com"
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export CHUMP_EXTERNAL_ROOT="$TMP/ext"
co="$TMP/checkout"; ext="$TMP/ext/o/r/clone"
for d in "$co" "$ext"; do git init -q "$d"; done
git -C "$co" config user.email real@example.com
git -C "$ext" config user.email sprocket@cuphead.chump.fleet
fail(){ echo "FAIL $*"; exit 1; }
# shellcheck disable=SC1091
source "$ROOT/scripts/ops/node-converge.sh" 2>/dev/null
declare -F _converge_git_noreply_identity >/dev/null || fail "function not sourceable"
LOG="$TMP/log"; NODE_AMBIENT="$TMP/amb"; REPO_ROOT="$TMP/none"
_converge_git_noreply_identity "$co" >/dev/null 2>&1
[ "$(git config --global user.email)" = "$NR" ] || fail "global not noreply"
[ "$(git -C "$co" config --local user.email)" = "$NR" ] || fail "checkout override not reset"
[ "$(git -C "$ext" config --local user.email)" = "$NR" ] || fail "external clone fleet email not reset"
grep -q identity_residue_swept "$LOG" || fail "no report emitted"
echo "PASS node-converge noreply identity"
