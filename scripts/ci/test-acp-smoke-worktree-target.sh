#!/usr/bin/env bash
# RESILIENT-243: acp gates must find the chump binary in the shared cargo
# target dir when <repo>/target does not exist and CARGO_TARGET_DIR is unset.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/shared/debug"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/shared/debug/chump"; chmod +x "$T/shared/debug/chump"
for s in test-acp-smoke.sh test-acp-real-clients.sh; do
  # Extract only binary discovery: run with a stub that exits after the "using" line.
  out="$(env -u CARGO_TARGET_DIR -u CHUMP_BIN CHUMP_CARGO_TARGET="$T/shared" \
    bash -c 'trap "" EXIT; bash -x "$1" 2>&1 | head -200 || true' _ "$ROOT/scripts/ci/$s" || true)"
  if grep -q "no chump binary found" <<<"$out"; then
    echo "FAIL: $s did not resolve shared target dir"; exit 1
  fi
done
echo "PASS: acp gates resolve shared cargo target dir"
