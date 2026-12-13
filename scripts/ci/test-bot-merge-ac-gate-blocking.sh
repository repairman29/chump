#!/usr/bin/env bash
# CREDIBLE-1409: bot-merge.sh AC-coverage gate must be BLOCKING by default and
# run BEFORE `chump gap ship` in the auto-close loop.
set -euo pipefail
cd "$(dirname "$0")/../.."
F=scripts/coord/bot-merge.sh
fail() { echo "FAIL: $*" >&2; exit 1; }

# Default for the advisory knob must be "false" (blocking by default).
grep -q 'CHUMP_AC_GATE_ADVISORY:-false}" != "true"' "$F" || fail "advisory default is not false"
# Gate must call the checker and hold the close on a miss.
grep -q 'chump pr ac-coverage "\$TARGET_PR"' "$F" || fail "ac-coverage checker not invoked"
grep -q 'CREDIBLE-1409/PEER-VERI-08\] BLOCKING' "$F" || fail "blocking message missing"

# Ordering: blocking pre-check line must precede the `chump gap ship` call.
pre=$(grep -n 'CREDIBLE-1409/PEER-VERI-08\] BLOCKING' "$F" | head -1 | cut -d: -f1)
ship=$(grep -n 'chump gap ship "\$_gid"' "$F" | head -1 | cut -d: -f1)
[[ -n "$pre" && -n "$ship" && "$pre" -lt "$ship" ]] || fail "gate does not precede gap ship ($pre vs $ship)"
# The miss path must `continue` (skip the ship), not fall through.
sed -n "${pre},$((pre+10))p" "$F" | grep -q '^ *continue' || fail "miss path does not skip close"
echo "PASS: AC-coverage gate is blocking and precedes gap ship"
