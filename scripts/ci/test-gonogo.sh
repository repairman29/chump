#!/usr/bin/env bash
# scripts/ci/test-gonogo.sh — INFRA-3481: exit codes + bootstrap gate for `chump gonogo`.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CHUMP_BIN="${CHUMP_BIN:-}"
if [[ -z "$CHUMP_BIN" ]]; then
  if [[ -x "$REPO_ROOT/target/debug/chump" ]]; then CHUMP_BIN="$REPO_ROOT/target/debug/chump"
  elif command -v chump >/dev/null; then CHUMP_BIN="$(command -v chump)"
  else echo "SKIP: chump binary not found"; exit 0; fi
fi
FAIL=0
check() { # name expected_rc verdict
  local out rc
  out=$(CHUMP_GONOGO_FORCE_VERDICT="$3" "$CHUMP_BIN" gonogo "a vision" --json 2>/dev/null); rc=$?
  if [[ $rc -ne $2 ]]; then echo "FAIL: $1 rc=$rc want $2"; FAIL=1; else echo "PASS: $1"; fi
  for k in verdict reason cost_estimate_usd tier_ceiling_usd; do
    [[ "$out" == *"\"$k\""* ]] || { echo "FAIL: $1 missing key $k"; FAIL=1; }
  done
}
check GO 0 GO
check NEEDS-NARROWING 0 NEEDS-NARROWING
check NO-GO 1 NO-GO
check NO-GO-ON-COST 1 NO-GO-ON-COST

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
msg=$(CHUMP_GONOGO_FORCE_VERDICT=NO-GO "$CHUMP_BIN" bootstrap "x" --dir "$TMP/a" --skip-arch-decision 2>&1); rc=$?
[[ $rc -ne 0 ]] || { echo "FAIL: bootstrap NO-GO should exit non-zero"; FAIL=1; }
[[ ! -e "$TMP/a/.git" && ! -e "$TMP/a/Cargo.toml" ]] || { echo "FAIL: scaffolded despite NO-GO"; FAIL=1; }
[[ "$msg" == *"forced verdict"* ]] || { echo "FAIL: reason not printed"; FAIL=1; }
CHUMP_GONOGO_SKIP=1 CHUMP_GONOGO_FORCE_VERDICT=NO-GO "$CHUMP_BIN" bootstrap "x" --dir "$TMP/b" --skip-arch-decision --no-umbrella-gap >/dev/null 2>&1
[[ -d "$TMP/b/.git" && -f "$TMP/b/Cargo.toml" ]] || { echo "FAIL: SKIP=1 did not scaffold"; FAIL=1; }
[[ $FAIL -eq 0 ]] && echo "ALL PASS" || exit 1
