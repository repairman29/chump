#!/usr/bin/env bash
# INFRA-9552: fail when live code/scripts name a retired model id.
# Registry: scripts/ci/retired-models.txt. Historical paths (docs/, eval, ab-harness,
# *.jsonl, book/) are ignored; legacy test fixtures go in retired-models-allowlist.txt.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
fail=0
allow=scripts/ci/retired-models-allowlist.txt
while IFS='|' read -r id retired repl; do
  [[ -z "$id" || "$id" == \#* ]] && continue
  while IFS= read -r hit; do
    f=${hit%%:*}
    if [[ -f $allow ]] && grep -qxF "$f" <(grep -v '^#' "$allow"); then continue; fi
    echo "RETIRED MODEL $id (retired $retired, use $repl): $hit"
    fail=1
  done < <(git grep -nF "$id" -- crates src scripts .github launchd \
    ':!scripts/ab-harness' ':!*.jsonl' ':!*.md' ':!scripts/ci/retired-models*.txt' \
    ':!scripts/ci/test-no-retired-models.sh' || true)
done < scripts/ci/retired-models.txt
exit $fail
