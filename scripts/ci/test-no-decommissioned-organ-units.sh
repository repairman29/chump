#!/usr/bin/env bash
# RESILIENT-1600: no decommissioned/retired organ may ship a unit file or an
# `enabled` manifest line. Decommissioned != removed.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
M=scripts/ops/organ-manifest.txt
DECOM="chump-merge-serializer"
rc=0
for n in $DECOM; do
  grep -Eq "^retired[[:space:]]+${n}\.timer" "$M" || { echo "FAIL: $n not declared retired in manifest"; rc=1; }
  if grep -Eq "^enabled[[:space:]]+${n}\." "$M"; then echo "FAIL: $n enabled in manifest"; rc=1; fi
  if ls scripts/dispatch/${n}.* launchd/*${n}* 2>/dev/null | grep -q .; then echo "FAIL: shipped unit file for $n"; rc=1; fi
  if grep -rn "${n}" scripts/setup/chump-node-install.sh | grep -Ev '^\S+:\s*[0-9]*:?\s*#' | grep -q .; then echo "FAIL: node installer references $n"; rc=1; fi
done
[[ $rc == 0 ]] && echo "PASS: test-no-decommissioned-organ-units"
exit $rc
