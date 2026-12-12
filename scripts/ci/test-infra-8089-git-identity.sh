#!/usr/bin/env bash
# INFRA-8089: node-converge must reset non-noreply local user.email overrides,
# including external-repo clones (where fleet-hostname emails are also rejected),
# and node-install must set the global noreply identity.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
NR="204632470+repairman29@users.noreply.github.com"

grep -q "git config --global user.email" "$ROOT/scripts/setup/chump-node-install.sh" \
  || fail "node-install does not set global user.email"

mkdir -p "$TMP/home/.chump/external/o/r/clone" "$TMP/repo"
git init -q "$TMP/home/.chump/external/o/r/clone"
git init -q "$TMP/repo"
git -C "$TMP/home/.chump/external/o/r/clone" config --local user.email "sprocket@cuphead.chump.fleet"
git -C "$TMP/repo" config --local user.email "private-leak@gmail.com"

(
  export HOME="$TMP/home" CHUMP_NODE_REPO="$TMP/repo" CHUMP_NODE_CONVERGE_LOGDIR="$TMP/logs" NODE_AMBIENT="$TMP/amb.jsonl"
  # shellcheck disable=SC1090,SC1091
  source "$ROOT/scripts/ops/node-converge.sh"
  _converge_git_noreply_identity "$TMP/repo"
) > "$TMP/out" 2>&1 || fail "check failed: $(cat "$TMP/out")"

[[ "$(HOME="$TMP/home" git config --global user.email)" == "$NR" ]] || fail "global email not noreply"
[[ "$(git -C "$TMP/repo" config --local user.email)" == "$NR" ]] || fail "local override not reset"
[[ "$(git -C "$TMP/home/.chump/external/o/r/clone" config --local user.email)" == "$NR" ]] || fail "external clone override not reset"
grep -q 'reset non-noreply' "$TMP/out" || fail "override not reported"
echo "PASS: INFRA-8089 git identity enforcement"
