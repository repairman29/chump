#!/usr/bin/env bash
# RESILIENT-2334: scripts listed only in scripts/ci/preflight-extra.d/*.txt are
# collected by the preflight reader; legacy+drop-in duplicates run once.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok   $*"; }; bad(){ FAIL=$((FAIL+1)); echo "  FAIL $*"; }
# The real reader is the Rust unit test (merge + dedupe of legacy and drop-ins).
if (cd "$ROOT" && cargo test -q -p chump-preflight extra_test_entries_merges_legacy_and_dropins_deduped >/dev/null 2>&1); then
  ok "preflight reader collects drop-in entries and dedupes against legacy"
else bad "preflight reader unit test failed"; fi
# The census reader sees a drop-in-only wiring.
T="$(mktemp -d "${TMPDIR:-/tmp}/dropin.XXXXXX")"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts/ci/preflight-extra.d" "$T/.github/workflows"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/scripts/ci/test-only-dropin.sh"
printf '# c\nscripts/ci/test-only-dropin.sh\n' > "$T/scripts/ci/preflight-extra.d/X.txt"
out="$(python3 -I -c 'import sys; sys.path.insert(0,sys.argv[1]); import census; print(census.wired_map(sys.argv[2]).get("test-only-dropin.sh"))' "$ROOT/scripts/ci/lib" "$T")"
[[ "$out" == *preflight-extra.d/X.txt* ]] && ok "census sees drop-in-only wiring" || bad "census missed drop-in: $out"
echo "preflight-extra-dropin: pass=$PASS fail=$FAIL"; [[ $FAIL == 0 ]]
