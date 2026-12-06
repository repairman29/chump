#!/usr/bin/env bash
# test-pick-claim-bin-skew.sh — CREDIBLE-1703
# A stale target/release/chump that rejects --role must be skipped (PATH/cargo
# fallback + kind=chump_bin_skew), and a command failure must be reported as
# claim_cmd_failed, never claim_race_lost.
set -euo pipefail
PASS=0; FAIL=0
pass() { echo "[PASS] $1"; PASS=$((PASS+1)); }
fail() { echo "[FAIL] $1"; FAIL=$((FAIL+1)); }
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/repo/scripts/dispatch" "$TMP/repo/target/release" "$TMP/home/.cargo/bin" "$TMP/locks"
cp "$REPO_ROOT"/scripts/dispatch/_pick_and_claim_gap.py "$REPO_ROOT"/scripts/dispatch/_dep_resolution.py "$TMP/repo/scripts/dispatch/"
# stale binary: rejects --role
cat > "$TMP/repo/target/release/chump" <<'SH'
#!/usr/bin/env bash
echo "chump claim: unknown flag: --role" >&2; exit 2
SH
# good binary on the fallback path
cat > "$TMP/home/.cargo/bin/chump" <<'SH'
#!/usr/bin/env bash
if [[ "$1 $2" == "claim --help" ]]; then echo "usage: chump claim <GAP> --role <ROLE>"; exit 0; fi
exit 0
SH
chmod +x "$TMP/repo/target/release/chump" "$TMP/home/.cargo/bin/chump"
export AMBIENT_JSONL="$TMP/ambient.jsonl"
run_py() { HOME="$TMP/home" env -u CHUMP_BIN python3 -I -c "
import sys; sys.path.insert(0,'$TMP/repo/scripts/dispatch')
import pathlib, _pick_and_claim_gap as m
$1" ; }

b="$(run_py "print(m._resolve_chump_bin())")"
[[ "$b" == "$TMP/home/.cargo/bin/chump" ]] && pass "stale target/release binary skipped, fell back" || fail "resolved $b"
grep -q '"kind":"chump_bin_skew"' "$AMBIENT_JSONL" && pass "chump_bin_skew emitted" || fail "no chump_bin_skew event"

# Force the stale binary via CHUMP_BIN: failure must classify as cmd_failed.
out="$(HOME="$TMP/home" CHUMP_BIN="$TMP/repo/target/release/chump" python3 -I -c "
import sys; sys.path.insert(0,'$TMP/repo/scripts/dispatch')
import pathlib, _pick_and_claim_gap as m
print(m.claim_gap_attempt('INFRA-1','s',pathlib.Path('$TMP/locks')))")"
echo "$out" | grep -q "cmd_failed" && ! echo "$out" | grep -q race_lost \
  && pass "stale-binary failure => cmd_failed, not race_lost" || fail "got $out"

out="$(run_py "print(m.claim_gap_attempt('INFRA-1','s',pathlib.Path('$TMP/locks')))")"
echo "$out" | grep -q "'ok'" && pass "fallback binary claims ok" || fail "got $out"

echo "passed=$PASS failed=$FAIL"; [[ $FAIL -eq 0 ]]
