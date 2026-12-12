#!/usr/bin/env bash
# INFRA-8174: vercel-resolve resolves verified targets, refuses guessed names.
set -uo pipefail
cd "$(dirname "$0")/../.."
fx="$(mktemp)"; trap 'rm -f "$fx"' EXIT
cat > "$fx" <<'J'
{"projects":[
 {"id":"prj_1","name":"cartpilot","link":{"repo":"repairman29/cartpilot"},"targets":{"production":{"alias":["shopolive.xyz","cartpilot.vercel.app"]}}},
 {"id":"prj_2","name":"other","link":{"repo":"repairman29/other"},"targets":{"production":{"alias":["other.dev"]}}}]}
J
export VERCEL_RESOLVE_PROJECTS_JSON="$fx"
fail=0
out="$(scripts/dev/vercel-resolve.sh olive)" || { echo "FAIL: olive nonzero"; fail=1; }
echo "$out" | grep -q '^project: cartpilot$' && echo "$out" | grep -q 'prod_domain: shopolive.xyz' || { echo "FAIL: olive output"; fail=1; }
scripts/dev/vercel-resolve.sh other.dev >/dev/null || { echo "FAIL: exact domain"; fail=1; }
err="$(scripts/dev/vercel-resolve.sh madeupname 2>&1 >/dev/null)"; rc=$?
[ "$rc" = 1 ] && echo "$err" | grep -q 'Resolve procedure' || { echo "FAIL: madeupname rc=$rc"; fail=1; }
[ "$(scripts/dev/vercel-resolve.sh madeupname 2>/dev/null | wc -c)" = 0 ] || { echo "FAIL: echoed guess"; fail=1; }
[ "$fail" = 0 ] && echo "PASS test-vercel-resolve"
exit $fail
