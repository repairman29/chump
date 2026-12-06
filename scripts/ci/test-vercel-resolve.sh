#!/usr/bin/env bash
# test-vercel-resolve.sh — INFRA-8174: vercel-resolve must resolve known targets
# and refuse (non-zero + resolve steps) to echo back unverifiable names.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
R="$ROOT/scripts/ops/vercel-resolve.sh"
export CHUMP_VERCEL_RESOLVE_OFFLINE=1 VERCEL_TOKEN=
fail=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fail=1; }

out="$(bash "$R" --json olive 2>/dev/null)"; rc=$?
[[ $rc -eq 0 ]] && [[ "$(jq -r .project_name <<<"$out")" == cartpilot ]] \
  && [[ "$(jq -r .prod_domain <<<"$out")" == shopolive.xyz ]] \
  && ok "olive -> cartpilot / shopolive.xyz" || bad "olive resolve (rc=$rc out=$out)"

out="$(bash "$R" https://www.shopolive.xyz/ 2>/dev/null)"; rc=$?
[[ $rc -eq 0 && "$(jq -r .project_name <<<"$out")" == cartpilot ]] \
  && ok "domain URL normalizes" || bad "domain resolve"

err="$(bash "$R" madeupname 2>&1 >/tmp/vr-out.$$)"; rc=$?
[[ $rc -ne 0 && ! -s /tmp/vr-out.$$ ]] && grep -q "Resolution instructions" <<<"$err" \
  && ok "madeupname exits non-zero with resolve steps, no stdout" || bad "madeupname (rc=$rc)"
rm -f /tmp/vr-out.$$

bash "$R" >/dev/null 2>&1 && bad "missing arg should fail" || ok "missing arg fails"
exit $fail
