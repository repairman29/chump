#!/usr/bin/env bash
# ZERO-WASTE-164: wire-unwired-tests.sh wires a newly-added unwired scripts/ci test
# with no model call, the census gate then passes, and a second run is a no-op (exit 3).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/wire-fix.XXXXXX")"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok   $*"; }; bad(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }
fx="$T/repo"; gh_dir=".github"
mkdir -p "$fx/scripts/ci/lib" "$fx/$gh_dir/workflows" "$fx/crates/chump-preflight/src" "$fx/docs/observability"
cp "$ROOT/scripts/ci/census.sh" "$fx/scripts/ci/"; cp "$ROOT/scripts/ci/lib/census.py" "$fx/scripts/ci/lib/"
cp "$ROOT/scripts/coord/wire-unwired-tests.sh" "$fx/wire.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/ci/test-a.sh"
printf 'jobs:\n  x:\n    steps:\n      - run: bash scripts/ci/test-a.sh\n' > "$fx/$gh_dir/workflows/ci.yml"
: > "$fx/crates/chump-preflight/src/preflight.rs"
git -C "$fx" init -q -b main
CHUMP_CENSUS_ROOT="$fx" bash "$fx/scripts/ci/census.sh" --no-run --out-dir "$fx/docs/observability" >/dev/null
git -C "$fx" add -A; git -C "$fx" -c user.name=t -c user.email=t@t commit -qm base
git -C "$fx" update-ref refs/remotes/origin/main HEAD
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/ci/test-new-thing.sh"
git -C "$fx" add -A; git -C "$fx" -c user.name=t -c user.email=t@t commit -qm "add test"
bash "$fx/wire.sh" --dir "$fx" --gap ZERO-WASTE-164 --dry-run | grep -q test-new-thing.sh && ok "dry-run names the unwired test" || bad "dry-run"
bash "$fx/wire.sh" --dir "$fx" --gap ZERO-WASTE-164 >/dev/null && ok "fixer exits 0" || bad "fixer failed"
grep -q '^scripts/ci/test-new-thing.sh$' "$fx/scripts/ci/preflight-extra-test-scripts.txt" && ok "wiring line written" || bad "no wiring line"
git -C "$fx" log -1 --format=%s | grep -q '^ZERO-WASTE-164:' && ok "commit carries gap id" || bad "commit subject"
bash "$fx/wire.sh" --dir "$fx" >/dev/null 2>&1 && rc=0 || rc=$?
[[ $rc == 3 ]] && ok "second run is a no-op (exit 3)" || bad "second run rc=$rc"
echo "wire-unwired: pass=$PASS fail=$FAIL"; [[ $FAIL == 0 ]]
