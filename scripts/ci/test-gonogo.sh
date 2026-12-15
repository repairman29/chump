#!/usr/bin/env bash
# scripts/ci/test-gonogo.sh — INFRA-3481: exit codes + bootstrap gate for `chump gonogo`.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CHUMP_BIN="${CHUMP_BIN:-}"
if [[ -z "$CHUMP_BIN" ]]; then
  if [[ -n "${CARGO_TARGET_DIR:-}" && -x "$CARGO_TARGET_DIR/debug/chump" ]]; then CHUMP_BIN="$CARGO_TARGET_DIR/debug/chump"
  elif [[ -x "$REPO_ROOT/target/debug/chump" ]]; then CHUMP_BIN="$REPO_ROOT/target/debug/chump"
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
  # Assert the verdict VALUE (catches parse_verdict dropping the NO-GO-ON-COST branch).
  [[ "$out" == *"\"verdict\":\"$3\""* ]] || { echo "FAIL: $1 verdict value not $3: $out"; FAIL=1; }
}
check GO 0 GO
check NEEDS-NARROWING 0 NEEDS-NARROWING
check NO-GO 1 NO-GO
check NO-GO-ON-COST 1 NO-GO-ON-COST

# Cost axis end to end through evaluate(): a GO verdict whose estimate exceeds the
# tier ceiling (m = $5) must become NO-GO-ON-COST and exit 1. Catches deleting the
# cost_axis call in evaluate() and ignoring CHUMP_GONOGO_COST_ESTIMATE_USD.
cost_check() { # name estimate expected_rc expected_verdict
  local out rc
  out=$(CHUMP_GONOGO_FORCE_VERDICT=GO CHUMP_GONOGO_TIER=m CHUMP_GONOGO_COST_ESTIMATE_USD="$2" \
    "$CHUMP_BIN" gonogo "a vision" --json 2>/dev/null); rc=$?
  if [[ $rc -ne $3 ]]; then echo "FAIL: $1 rc=$rc want $3"; FAIL=1; else echo "PASS: $1"; fi
  [[ "$out" == *"\"verdict\":\"$4\""* ]] || { echo "FAIL: $1 verdict not $4: $out"; FAIL=1; }
}
cost_check cost-over-ceiling 99 1 NO-GO-ON-COST
# Boundary: estimate == ceiling is allowed (catches cost_axis `>` -> `>=`).
cost_check cost-at-ceiling 5 0 GO
cost_check cost-under-ceiling 3 0 GO

# ── Real-judge paths (no FORCE_VERDICT), driven via CHUMP_REAL_BINARY stubs ──
STUBS="$(mktemp -d)"
mkstub() { # name exit_code body
  printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf "%%b" "%s"\nexit %s\n' "$3" "$2" > "$STUBS/$1"
  chmod +x "$STUBS/$1"
}
judge() { # name bin expected_rc expected_verdict [reason_substr] [extra env...]
  local name="$1" bin="$2" want_rc="$3" want_v="$4" want_r="${5:-}"; shift 5 2>/dev/null || shift $#
  local out rc
  out=$(env -u CHUMP_GONOGO_FORCE_VERDICT -u CHUMP_GONOGO_COST_ESTIMATE_USD CHUMP_REAL_BINARY="$bin" CHUMP_GONOGO_TIER=m "$@" \
    "$CHUMP_BIN" gonogo "a vision" --json 2>/dev/null); rc=$?
  if [[ $rc -ne $want_rc ]]; then echo "FAIL: $name rc=$rc want $want_rc: $out"; FAIL=1; else echo "PASS: $name"; fi
  [[ "$out" == *"\"verdict\":\"$want_v\""* ]] || { echo "FAIL: $name verdict not $want_v: $out"; FAIL=1; }
  [[ -z "$want_r" || "$out" == *"$want_r"* ]] || { echo "FAIL: $name reason lacks '$want_r': $out"; FAIL=1; }
}
# B2: judge unavailable -> fail open (GO, exit 0, says so). Catches fail-open -> fail-closed.
judge judge-missing-fails-open /nonexistent/chump-judge 0 GO "failing open"
# B2: judge exits non-zero while printing GO-ish text -> still the fail-open path,
# not a verdict scraped from error output. Catches dropping the status check.
mkstub failing 3 'error: request failed ago\\nVERDICT: NO-GO - scraped\\n'
judge judge-nonzero-exit-fails-open "$STUBS/failing" 0 GO "failing open"
# B1: GO-ish preamble before the VERDICT: NO-GO line must stay NO-GO (exit 1).
mkstub preamble 0 'Going through this carefully, good category.\\nVERDICT: NO-GO - no demand evidence\\nCOST_USD: 1\\n'
judge judge-preamble-no-go "$STUBS/preamble" 1 NO-GO "no demand evidence"
# Cost precedence: CHUMP_GONOGO_COST_ESTIMATE_USD overrides the judge's COST_USD.
mkstub cheap 0 'VERDICT: GO - real demand\\nCOST_USD: 1\\n'
mkstub pricey 0 'VERDICT: GO - real demand\\nCOST_USD: 99\\n'
judge env-cost-overrides-cheap-judge "$STUBS/cheap" 1 NO-GO-ON-COST "" CHUMP_GONOGO_COST_ESTIMATE_USD=99
judge env-cost-overrides-pricey-judge "$STUBS/pricey" 0 GO "" CHUMP_GONOGO_COST_ESTIMATE_USD=1
judge judge-cost-used-without-env "$STUBS/pricey" 1 NO-GO-ON-COST ""
# NaN estimate must not silently pass: falls back to the judge's 99 -> NO-GO-ON-COST.
judge nan-env-cost-ignored "$STUBS/pricey" 1 NO-GO-ON-COST "" CHUMP_GONOGO_COST_ESTIMATE_USD=NaN
rm -rf "$STUBS"

# Usage error: no vision -> exit 2.
"$CHUMP_BIN" gonogo --json >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && echo "PASS: usage-exit-2" || { echo "FAIL: usage rc=$rc want 2"; FAIL=1; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
msg=$(CHUMP_GONOGO_FORCE_VERDICT=NO-GO "$CHUMP_BIN" bootstrap "x" --dir "$TMP/a" --skip-arch-decision --no-umbrella-gap 2>&1); rc=$?
[[ $rc -ne 0 ]] || { echo "FAIL: bootstrap NO-GO should exit non-zero"; FAIL=1; }
[[ ! -e "$TMP/a/.git" && ! -e "$TMP/a/Cargo.toml" ]] || { echo "FAIL: scaffolded despite NO-GO"; FAIL=1; }
[[ "$msg" == *"forced verdict"* ]] || { echo "FAIL: reason not printed"; FAIL=1; }
# Bootstrap refuses on cost too (evaluate() cost axis at the bootstrap call site).
CHUMP_GONOGO_FORCE_VERDICT=GO CHUMP_GONOGO_COST_ESTIMATE_USD=99 "$CHUMP_BIN" bootstrap "x" --dir "$TMP/c" --skip-arch-decision --no-umbrella-gap >/dev/null 2>&1; rc=$?
[[ $rc -ne 0 ]] || { echo "FAIL: bootstrap over-cost should exit non-zero"; FAIL=1; }
[[ ! -e "$TMP/c/.git" && ! -e "$TMP/c/Cargo.toml" ]] || { echo "FAIL: scaffolded despite NO-GO-ON-COST"; FAIL=1; }
CHUMP_GONOGO_SKIP=1 CHUMP_GONOGO_FORCE_VERDICT=NO-GO "$CHUMP_BIN" bootstrap "x" --dir "$TMP/b" --skip-arch-decision --no-umbrella-gap >/dev/null 2>&1
[[ -d "$TMP/b/.git" && -f "$TMP/b/Cargo.toml" ]] || { echo "FAIL: SKIP=1 did not scaffold"; FAIL=1; }
# Only SKIP=1 bypasses: SKIP=0 must still refuse (catches `== "1"` -> is_ok()).
CHUMP_GONOGO_SKIP=0 CHUMP_GONOGO_FORCE_VERDICT=NO-GO "$CHUMP_BIN" bootstrap "x" --dir "$TMP/d" --skip-arch-decision --no-umbrella-gap >/dev/null 2>&1; rc=$?
[[ $rc -ne 0 && ! -e "$TMP/d/Cargo.toml" ]] || { echo "FAIL: SKIP=0 bypassed the gate"; FAIL=1; }
[[ $FAIL -eq 0 ]] && echo "ALL PASS" || exit 1
