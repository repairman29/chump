#!/usr/bin/env bash
# INFRA-2037: chump-commit.sh must emit no "unbound variable" on stderr for
# single-file, multi-file, and gap-ID-mentioning commit messages.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/coord/chump-commit.sh"
fail=0
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git init -q "$T/r" && cd "$T/r" || exit 1
git config user.email t@t; git config user.name t
echo base >base.txt; git add base.txt; git commit -qm base --no-verify

run_case() { # name msg files...
  local name="$1" msg="$2"; shift 2
  local f; for f in "$@"; do echo "$name $RANDOM" >"$f"; done
  local err; err="$(CHUMP_PREFLIGHT_SKIP=1 bash "$SCRIPT" "$@" -m "$msg" 2>&1 >/dev/null)"
  if grep -q "unbound variable" <<<"$err"; then
    echo "FAIL [$name]: unbound variable on stderr:"; grep "unbound variable" <<<"$err"; fail=1
  else echo "ok   [$name]"; fi
}
run_case single "single file" a.txt
run_case multi "multi file" b.txt c.txt
run_case gapid "INFRA-2037 INFRA-1902 mention" d.txt
exit $fail
