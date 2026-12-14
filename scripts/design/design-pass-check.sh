#!/usr/bin/env bash
# scripts/design/design-pass-check.sh — EFFECTIVE-358: validate a design-pass
# UI/brand/interaction spec (docs/design-pass/spec.md Outputs) before the
# implement stage consumes it. Mechanical half of the heuristic checklist in
# docs/design-pass-stage.md.
# USAGE: design-pass-check.sh <spec.md>   EXIT 0 ok, 1 checklist failure, 2 usage
set -euo pipefail
f="${1:-}"
[[ -f "$f" ]] || { echo "usage: $0 <spec.md>" >&2; exit 2; }
fail=0
for sec in "Layout" "Brand tokens" "Interaction" "Heuristic checklist"; do
    grep -qiE "^##+ +$sec" "$f" || { echo "FAIL: missing section: $sec"; fail=1; }
done
if grep -qE '#[0-9a-fA-F]{3,8}\b' <(grep -v '^```' "$f" | sed -E 's/&#[0-9]+;//g'); then
    echo "FAIL: raw hex color literal (use a canonical token)"; fail=1
fi
for st in idle loading success error; do
    grep -qi "$st" "$f" || { echo "FAIL: interaction state not defined: $st"; fail=1; }
done
grep -qiE 'empty|error|loading' "$f" || { echo "FAIL: no non-happy-path state"; fail=1; }
grep -qE -- '--[a-z][a-z-]*' "$f" || { echo "FAIL: no canonical tokens referenced"; fail=1; }
[[ $fail -eq 0 ]] && echo "design-pass-check: OK ($f)"
exit $fail
