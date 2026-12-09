#!/usr/bin/env bash
# INFRA-8174: vercel-resolve resolves verified targets and refuses guessed names.
set -euo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/fx.json" <<'J'
{"projects":[{"id":"prj_1","name":"cartpilot","link":{"org":"repairman29","repo":"cartpilot"}},
             {"id":"prj_2","name":"holler","link":{"org":"repairman29","repo":"holler"}}],
 "domains":{"prj_1":["shopolive.xyz","cartpilot.vercel.app"],"prj_2":["holler.example"]}}
J
export VERCEL_RESOLVE_FIXTURE="$T/fx.json" VERCEL_RESOLVE_REGISTRY="$T/none.json"
R=scripts/dev/vercel-resolve.sh
out=$($R olive) || { echo "FAIL: olive should resolve"; exit 1; }
grep -q 'cartpilot/shopolive.xyz' <<<"$out" || { echo "FAIL: got $out"; exit 1; }
$R repairman29/holler | grep -q 'holler/holler.example' || { echo "FAIL: repo slug"; exit 1; }
if err=$($R madeupname 2>&1 >/dev/null); then echo "FAIL: madeupname must exit non-zero"; exit 1; fi
grep -q 'Resolve procedure' <<<"$err" || { echo "FAIL: no resolve steps"; exit 1; }
echo "PASS test-vercel-resolve"
