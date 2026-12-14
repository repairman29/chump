#!/usr/bin/env bash
# EFFECTIVE-358: design-pass spec checker accepts the worked example, rejects bad specs.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
chk="$root/scripts/design/design-pass-check.sh"
bash "$chk" "$root/docs/design-specs/chump-intake-report.md"
t="$(mktemp)"; trap 'rm -f "$t"' EXIT
printf '## Layout\nbutton color #ff0000\n' > "$t"
if bash "$chk" "$t" >/dev/null; then echo "FAIL: bad spec accepted"; exit 1; fi
echo "ok"
