#!/usr/bin/env bash
# INFRA-9738: unit re-render/install seds must survive replacement values that
# contain the sed delimiter, & or backslash ("unknown option to `s'").
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0

# 1) the escape + sed pair must handle a hostile repo_root / home.
repo_root='/tmp/a|b&c#d'; home_dir='/home/x|y'
_nc_rr="$(printf '%s' "$repo_root" | sed -e 's/[\\&|]/\\&/g')"
_nc_hd="$(printf '%s' "$home_dir" | sed -e 's/[\\&|]/\\&/g')"
out="$(printf '%s\n' 'R=__REPO_ROOT__ H=__HOME__' | sed -e "s|__REPO_ROOT__|${_nc_rr}|g" -e "s|__HOME__|${_nc_hd}|g")"
[[ "$out" == 'R=/tmp/a|b&c#d H=/home/x|y' ]] || { echo "FAIL escape: $out"; fail=1; }

# 2) the shipped scripts must carry the escaping (fails without the fix).
grep -q '_nc_rr' "$ROOT/scripts/ops/node-converge.sh" || { echo "FAIL node-converge.sh unescaped sed"; fail=1; }
grep -q '_ou_esc' "$ROOT/scripts/ops/lib/organ-unit-install-lib.sh" || { echo "FAIL organ-unit-install-lib.sh unescaped sed"; fail=1; }
if grep -q 's|__REPO_ROOT__|\$repo_root|g' "$ROOT/scripts/ops/node-converge.sh"; then
  echo "FAIL raw interpolation remains"; fail=1
fi
bash -n "$ROOT/scripts/ops/node-converge.sh" && bash -n "$ROOT/scripts/ops/lib/organ-unit-install-lib.sh" || fail=1
[[ $fail -eq 0 ]] && echo "PASS"
exit $fail
