#!/usr/bin/env bash
# check-new-ci-tests-wired.sh — RESILIENT-2231.
# Refuse a push whose branch ADDS a scripts/ci/test-*.sh that is not wired
# (CI workflow yml, crates/chump-preflight/src/preflight.rs, or
# scripts/ci/preflight-extra-test-scripts.txt). The CREDIBLE-1514 census
# shrink-only gate fails CI for every such PR; catch it locally.
# Usage: check-new-ci-tests-wired.sh [BASE_REF=origin/main]   (CHUMP_CENSUS_ROOT overrides root)
set -euo pipefail
ROOT="${CHUMP_CENSUS_ROOT:-$(git rev-parse --show-toplevel)}"
BASE="${1:-origin/main}"
cd "$ROOT"
added="$(git diff --name-only --diff-filter=A "$BASE"...HEAD -- 'scripts/ci/test-*.sh' 2>/dev/null || true)"
[[ -z "$added" ]] && exit 0
wired="$(python3 -I - "$ROOT" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + "/scripts/ci/lib")
import census
print("\n".join(sorted(census.wired_map(sys.argv[1]))))
PY
)"
rc=0
while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    if ! grep -qxF "$(basename "$f")" <<<"$wired"; then
        echo "UNWIRED new CI test: $f" >&2
        echo "  fix: append '$f' on its own line to scripts/ci/preflight-extra-test-scripts.txt" >&2
        echo "       (or wire it in the CI workflow) — else the CREDIBLE-1514 census-shrink gate fails CI." >&2
        rc=1
    fi
done <<<"$added"
exit $rc
