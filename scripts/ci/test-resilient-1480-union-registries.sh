#!/usr/bin/env bash
# RESILIENT-1480 AC1: two branches appending to the same registry files rebase without conflict.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
for f in scripts/ci/env-vars-internal.txt scripts/ci/event-registry-reserved.txt scripts/ops/organ-manifest.txt; do
  grep -qE "^${f//./\\.}[[:space:]]+merge=union" "$ROOT/.gitattributes" || { echo "FAIL: $f lacks merge=union"; exit 1; }
done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main; git config user.email t@t; git config user.name t
cp "$ROOT/.gitattributes" .
# union is a built-in git driver unless overridden in config; none is registered here.
mkdir -p scripts/ci scripts/ops
for f in scripts/ci/env-vars-internal.txt scripts/ci/event-registry-reserved.txt scripts/ops/organ-manifest.txt; do printf 'a\nb\n' > "$f"; done
git add -A; git commit -qm base
for b in one two; do
  git checkout -q -b $b main
  for f in scripts/ci/env-vars-internal.txt scripts/ci/event-registry-reserved.txt scripts/ops/organ-manifest.txt; do echo "new-$b" >> "$f"; done
  git commit -qam $b
done
git checkout -q one
git merge -q two -m merge >/dev/null || { echo "FAIL: conflict"; exit 1; }
grep -q new-two scripts/ops/organ-manifest.txt && grep -q new-one scripts/ops/organ-manifest.txt
echo PASS
