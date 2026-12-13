#!/usr/bin/env bash
# INFRA-7757: user-scope rewrite strips User=/Group= and swaps WantedBy to default.target.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/ops/lib/organ-unit-install-lib.sh
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
printf '[Service]\nExecStart=/bin/true\n[Install]\nWantedBy=multi-user.target\n' > "$t/a.service"
organ_unit_host_rewrite "$t/a.service" "$t/u.service" me "$t/home" 0 "$t/home/repo" user
grep -q '^WantedBy=default.target' "$t/u.service" || { echo FAIL wantedby; exit 1; }
! grep -qE '^(User|Group)=' "$t/u.service" || { echo FAIL user; exit 1; }
organ_unit_host_rewrite "$t/a.service" "$t/s.service" me "$t/home" 0 "$t/home/repo" system
grep -q '^WantedBy=multi-user.target' "$t/s.service" || { echo FAIL system; exit 1; }
echo PASS
