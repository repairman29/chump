#!/usr/bin/env bash
# EFFECTIVE-358: design-pass spec checker accepts the worked example and rejects
# specs with exactly ONE defect each (pins hex, state, section, token rules and
# the exit-1 checklist / exit-2 usage contract).
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
chk="$root/scripts/design/design-pass-check.sh"
bash "$chk" "$root/docs/design-specs/chump-intake-report.md" >/dev/null
d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT

base() { cat <<'SPEC'
## Layout
Stack of cards.
## Brand tokens
Use var(--color-accent) for emphasis.
## Interaction
States: idle, loading, success, error.
## Heuristic checklist result
All items pass.
SPEC
}

# expect_rc <name> <want-rc> <file>
expect_rc() {
    local rc=0
    bash "$chk" "$3" >/dev/null 2>&1 || rc=$?
    [[ $rc -eq $2 ]] || { echo "FAIL: $1: want exit $2, got $rc"; exit 1; }
}

base > "$d/good.md";                                   expect_rc "valid base spec" 0 "$d/good.md"
{ base; echo 'Button color #ff0000'; } > "$d/hex.md";  expect_rc "hex literal" 1 "$d/hex.md"
{ base; echo 'Button color #abc'; } > "$d/hex3.md";    expect_rc "3-digit hex literal" 1 "$d/hex3.md"
base | sed 's/loading, //' > "$d/state.md";            expect_rc "missing loading state" 1 "$d/state.md"
base | sed 's/idle, //' > "$d/state2.md";              expect_rc "missing idle state" 1 "$d/state2.md"
base | grep -v '^## Interaction' > "$d/sec.md";        expect_rc "missing section" 1 "$d/sec.md"
base | sed 's/--color-accent/the accent/' > "$d/tok.md"; expect_rc "no tokens" 1 "$d/tok.md"
expect_rc "missing file is usage error" 2 "$d/does-not-exist.md"
expect_rc "no args is usage error" 2 ""
echo "ok"
