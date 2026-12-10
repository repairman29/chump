#!/usr/bin/env bash
# RESILIENT-2332: diff-line mutant runner kills mutants a covering test catches,
# reports SURVIVED where the test is blind, and fails closed with no covering test.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="$REPO_ROOT/scripts/dispatch/diff-line-mutants.sh"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }
command -v git >/dev/null || { echo "SKIP: git"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$T" && git init -q . && git config user.email t@t && git config user.name t
mkdir -p scripts/ci
printf '#!/usr/bin/env bash\nx=1\n' > scripts/gate.sh
git add -A && git commit -qm base
cat > scripts/gate.sh <<'G'
#!/usr/bin/env bash
x=1
if [ "$1" -eq 5 ]; then echo five; fi
if [ "$1" -gt 100 ]; then :; fi
G
cat > scripts/ci/test-gate.sh <<'G'
#!/usr/bin/env bash
# covers gate.sh: only the -eq 5 branch is checked
[[ "$(bash scripts/gate.sh 5)" == "five" ]] || exit 1
[[ -z "$(bash scripts/gate.sh 4)" ]] || exit 1
G
out="$("$RUNNER" --root "$T" --base HEAD --file scripts/gate.sh)"; rc=$?
echo "$out"
[[ $rc -eq 0 ]] && ok "runner exits 0 with mutants" || bad "rc=$rc"
grep -q 'gate.sh:3 -eq->-ne KILLED' <<<"$out" && ok "covered line mutant KILLED" || bad "eq mutant not killed"
grep -q 'gate.sh:4 -gt->-le SURVIVED' <<<"$out" && ok "uncovered line mutant SURVIVED" || bad "gt mutant not survived"
rm scripts/ci/test-gate.sh
out="$("$RUNNER" --root "$T" --base HEAD --file scripts/gate.sh 2>/dev/null)"; rc=$?
[[ -z "$out" && $rc -ne 0 ]] && ok "no covering test -> fail closed" || bad "expected fail closed (rc=$rc)"
echo "pass=$PASS fail=$FAIL"; [[ $FAIL -eq 0 ]]
