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
grep -q '^scripts/ci/test-new-thing.sh$' "$fx/scripts/ci/preflight-extra.d/ZERO-WASTE-164.txt" && ok "wiring line written to preflight-extra.d/<GAP>.txt" || bad "no wiring line"
git -C "$fx" log -1 --format=%s | grep -q '^ZERO-WASTE-164:' && ok "commit carries gap id" || bad "commit subject"
bash "$fx/wire.sh" --dir "$fx" >/dev/null 2>&1 && rc=0 || rc=$?
[[ $rc == 3 ]] && ok "second run is a no-op (exit 3)" || bad "second run rc=$rc"
# wo-77914: non-empty NEW without --gap on main must fail exit 2 (never default
# silently to ZERO-WASTE-164), while a gap-named branch auto-infers --gap.
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/ci/test-unflagged-thing.sh"
git -C "$fx" add -A; git -C "$fx" -c user.name=t -c user.email=t@t commit -qm "add unflagged test"
bash "$fx/wire.sh" --dir "$fx" >/dev/null 2>"$T/nogap.err" && rc=0 || rc=$?
[[ $rc == 2 ]] && grep -q "ZERO-WASTE-164" "$T/nogap.err" && ok "non-empty NEW without --gap on main exits 2 (kills default-to-ZERO-WASTE-164 mutant)" || bad "missing --gap refusal rc=$rc"
git -C "$fx" checkout -qb chump/infra-9999-infer-test
bash "$fx/wire.sh" --dir "$fx" >/dev/null && grep -q '^scripts/ci/test-unflagged-thing.sh$' "$fx/scripts/ci/preflight-extra.d/INFRA-9999.txt" && ok "gap-named branch auto-infers INFRA-9999.txt" || bad "branch gap inference"
git -C "$fx" checkout -q main
# A census failure AFTER the edit must not commit (review organ defect on #6056):
# add another unwired test, then make the fixture's census fail on its second call.
# The real census is copied with its lib so the first call still classifies.
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/ci/test-second-thing.sh"
git -C "$fx" add -A; git -C "$fx" -c user.name=t -c user.email=t@t commit -qm "add second test"
head_before="$(git -C "$fx" rev-parse HEAD)"; extra_before="$(cat "$fx/scripts/ci/preflight-extra.d/ZERO-WASTE-164.txt")"
mkdir -p "$T/census/lib"; cp "$ROOT/scripts/ci/census.sh" "$T/census/"; cp "$ROOT/scripts/ci/lib/census.py" "$T/census/lib/"
cp "$fx/scripts/ci/census.sh" "$T/census.fixture.sh"
printf '#!/usr/bin/env bash\nn=$(cat "%s/calls" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "%s/calls"\n[[ "$n" -ge 2 ]] && exit 1\nexec bash "%s/census/census.sh" "$@"\n' "$T" "$T" "$T" > "$fx/scripts/ci/census.sh"
rm -f "$T/calls"
bash "$fx/wire.sh" --dir "$fx" --gap ZERO-WASTE-164 >/dev/null 2>"$T/fail.err" && rc=0 || rc=$?
[[ $rc == 2 ]] && ok "census failure after the edit exits 2" || bad "census failure after the edit rc=$rc"
[[ "$(git -C "$fx" rev-parse HEAD)" == "$head_before" ]] && ok "census failure after the edit makes no commit" || bad "committed despite census failure"
[[ "$(cat "$fx/scripts/ci/preflight-extra.d/ZERO-WASTE-164.txt")" == "$extra_before" ]] && ok "wiring list restored after the failed check" || bad "wiring list left edited"
grep -q "after the edit" "$T/fail.err" && ok "the post-edit failure is named on stderr" || bad "post-edit failure not named: $(head -c 160 "$T/fail.err")"
cp "$T/census.fixture.sh" "$fx/scripts/ci/census.sh"; rm -f "$T/calls"
# A census failure BEFORE the edit is also exit 2 (never 3 = "nothing to wire").
printf '#!/usr/bin/env bash\nexit 1\n' > "$fx/scripts/ci/census.sh"
bash "$fx/wire.sh" --dir "$fx" --gap ZERO-WASTE-164 >/dev/null 2>"$T/fail2.err" && rc=0 || rc=$?
[[ $rc == 2 ]] && grep -q "before the edit" "$T/fail2.err" && ok "census failure before the edit exits 2 (not 3) and is named" || bad "census failure before the edit rc=$rc"
cp "$T/census.fixture.sh" "$fx/scripts/ci/census.sh"
# The organ's skip-model-repair rule, lifted verbatim: only exit 0 skips.
ORGAN="$ROOT/scripts/dispatch/review-organ-tick.sh"
skips() { ( eval "$(sed -n '/^fixer_rc_skips_model_repair()/,/^}/p' "$ORGAN")"; fixer_rc_skips_model_repair "$1" ); }
skips 0 && ok "organ: fixer exit 0 skips the model repair" || bad "organ: exit 0 does not skip"
for c in 2 3 4 1; do skips "$c" && bad "organ: fixer exit $c wrongly skips the model repair" || ok "organ: fixer exit $c falls back to the model repair"; done
grep -q 'if fixer_rc_skips_model_repair "$wrc"; then' "$ORGAN" && ok "organ: dispatch_repair consults the pinned rule" || bad "organ: rule not wired into dispatch_repair"
echo "wire-unwired: pass=$PASS fail=$FAIL"; [[ $FAIL == 0 ]]
