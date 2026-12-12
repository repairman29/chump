#!/usr/bin/env bash
# CREDIBLE-1484: private lane resolver fails closed.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/scripts/dispatch/lib/private-lane.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "ok - $1"; }; bad(){ echo "FAIL - $1"; fail=1; }
export HOME="$T/home"; mkdir -p "$HOME"

[ "$(private_lane_extract_repo 'x private_repo:repairman29/chump-proprietary y')" = "repairman29/chump-proprietary" ] \
  && ok extract || bad extract
[ -z "$(private_lane_extract_repo 'external_repo:a/b')" ] && ok extract-none || bad extract-none

# no clone -> refuse
private_lane_resolve repairman29/chump-proprietary 2>"$T/e"; rc=$?
[ $rc -eq 3 ] && grep -q "REFUSE" "$T/e" && ok refuse-no-clone || bad refuse-no-clone

# clone with matching origin + working probe -> resolves
d="$HOME/.chump/private/chump-proprietary"; git init -q "$d"
git -C "$d" remote add origin git@github.com:repairman29/chump-proprietary.git
CHUMP_PRIVATE_ACCESS_PROBE=true out="$(private_lane_resolve repairman29/chump-proprietary)"; rc=$?
[ $rc -eq 0 ] && [ "$out" = "$d" ] && ok resolve || bad resolve

# no access -> refuse
CHUMP_PRIVATE_ACCESS_PROBE=false private_lane_resolve repairman29/chump-proprietary 2>"$T/e"; rc=$?
[ $rc -eq 3 ] && grep -q "no access" "$T/e" && ok refuse-no-access || bad refuse-no-access

# origin mismatch -> refuse
git -C "$d" remote set-url origin git@github.com:repairman29/chump.git
CHUMP_PRIVATE_ACCESS_PROBE=true private_lane_resolve repairman29/chump-proprietary 2>/dev/null; [ $? -eq 3 ] && ok refuse-mismatch || bad refuse-mismatch

# public slug -> refuse (must have clone with matching origin to test the public-repo check, not the no-clone check)
d_public="$HOME/.chump/private/chump"; git init -q "$d_public"
git -C "$d_public" remote add origin git@github.com:repairman29/chump.git
CHUMP_PRIVATE_ACCESS_PROBE=true private_lane_resolve repairman29/chump 2>"$T/e"; rc=$?
[ $rc -eq 3 ] && grep -q "is the public repo" "$T/e" && ok refuse-public || bad refuse-public
exit $fail
