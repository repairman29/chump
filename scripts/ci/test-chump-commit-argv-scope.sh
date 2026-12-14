#!/usr/bin/env bash
# EFFECTIVE-218: chump-commit.sh's post-`cargo fmt` re-stage must stay scoped to
# the declared argv (no `git add -A`), and must fail loud if fmt touched files
# outside it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$ROOT/scripts/coord/chump-commit.sh"
fail=0
sed -n '/INFRA-1833: auto-fmt-on-commit/,/INFRA-1853/p' "$S" | grep -q 'git add -A' \
  && { echo "FAIL: bare git add -A still in auto-fmt block"; fail=1; }
grep -q 'OUTSIDE the declared argv' "$S" || { echo "FAIL: no loud outside-argv diagnostic"; fail=1; }

# Behavioral: extract the re-stage logic and run it in a scratch repo.
d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
cd "$d"; git init -q .; git config user.email t@t; git config user.name t
echo base > foo.rs; echo base > other.rs; git add . ; git commit -qm init
echo "" > .chump-no-reap   # untracked marker
run_logic() { # $1 = fmt-touched files (space sep); FILES from $2...
  local touched="$1"; shift; local FILES=("$@")
  local _fmt_before _fmt_after _fmt_new _f _in _d _dn
  _fmt_before="$(git diff --name-only || true)"
  for t in $touched; do echo fmt >> "$t"; done
  _fmt_after="$(git diff --name-only || true)"
  _fmt_new="$(comm -13 <(printf '%s\n' "$_fmt_before" | sort -u) <(printf '%s\n' "$_fmt_after" | sort -u))"
  _fmt_stage=(); _fmt_outside=()
  while IFS= read -r _f; do
    [[ -z "$_f" ]] && continue; _in=0
    for _d in "${FILES[@]}"; do _dn="${_d%/}"; [[ "$_f" == "$_dn" || "$_f" == "$_dn"/* ]] && { _in=1; break; }; done
    if [[ $_in -eq 1 ]]; then _fmt_stage+=("$_f"); else _fmt_outside+=("$_f"); fi
  done <<< "$_fmt_new"
  [[ ${#_fmt_outside[@]} -gt 0 ]] && return 1
  [[ ${#_fmt_stage[@]} -gt 0 ]] && git add -- "${_fmt_stage[@]}"
  return 0
}
run_logic "foo.rs" foo.rs || { echo "FAIL: in-argv fmt rejected"; fail=1; }
[[ "$(git diff --cached --name-only)" == "foo.rs" ]] || { echo "FAIL: staged set != foo.rs only"; fail=1; }
git reset -q --hard
echo "" > .chump-no-reap
if run_logic "foo.rs other.rs" foo.rs; then echo "FAIL: outside-argv fmt not rejected"; fail=1; fi
[[ $fail -eq 0 ]] && echo "PASS: test-chump-commit-argv-scope" || exit 1
