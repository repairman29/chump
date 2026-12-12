#!/usr/bin/env bash
# test-picker-chump-bin-skew.sh — CREDIBLE-1703
#
# Root cause: _resolve_chump_bin() returned script_repo/target/release/chump
# whenever it existed on disk, with no check that it actually matched the
# checkout. On closetjunky that binary was 13 days stale and rejected
# --role — every `chump claim` call failed, and try_claim_gap() discarded
# stderr and counted the failure as claim_race_lost, so the worker logged a
# 100% race-loss rate for 16h with zero lease files present and nobody could
# tell "dead binary" apart from genuine lease contention.
#
# This test proves two things:
#   1. _resolve_chump_bin skips a stale candidate (one that rejects --role),
#      emits kind=chump_bin_skew, and falls through to a fresh PATH binary —
#      so the claim succeeds normally (claim_race_lost stays at 0).
#   2. When `chump claim` itself fails with a non-lease-conflict error (the
#      "unknown flag" case, simulating a stale binary invoked directly), the
#      picker attributes it to exclusion_reasons.claim_cmd_failed, NOT
#      claim_race_lost.

set -euo pipefail
PASS=0; FAIL=0
pass() { echo "[PASS] $1"; PASS=$((PASS+1)); }
fail() { echo "[FAIL] $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

AC='the gap is fixed and tested'

# ── Shared fixture: a fake checkout so _resolve_chump_bin's script_repo
# (parents[2] of the copied _pick_and_claim_gap.py) is fully under our
# control, plus a real .git so the commit-ancestor check has something to
# run against. ───────────────────────────────────────────────────────────
FAKE_REPO="$TMP/fakerepo"
mkdir -p "$FAKE_REPO/scripts/dispatch" "$FAKE_REPO/target/release" "$FAKE_REPO/.chump-locks"
cp "$REPO_ROOT/scripts/dispatch/_pick_and_claim_gap.py" "$FAKE_REPO/scripts/dispatch/_pick_and_claim_gap.py"
cp "$REPO_ROOT/scripts/dispatch/_dep_resolution.py" "$FAKE_REPO/scripts/dispatch/_dep_resolution.py"
PICKER="$FAKE_REPO/scripts/dispatch/_pick_and_claim_gap.py"

git -C "$FAKE_REPO" init -q -b main
git -C "$FAKE_REPO" -c user.email=t@t.t -c user.name=t commit -q --allow-empty -m "init"

# A fake stale binary: answers --version and claim --help WITHOUT --role
# (the INFRA-5486-era signature), and if actually invoked for `claim`,
# fails with an "unknown flag" usage error — never a lease conflict.
STALE_BIN="$FAKE_REPO/target/release/chump"
cat > "$STALE_BIN" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "chump 0.1.0 (deadbeefcafe built 2020-01-01)"
    exit 0
fi
if [[ "${1:-}" == "claim" && "${2:-}" == "--help" ]]; then
    echo "Usage: chump claim <GAP-ID> [--paths CSV] [--session ID]"
    exit 0
fi
echo "unknown flag: --role" >&2
exit 2
EOF
chmod +x "$STALE_BIN"

# A fresh fallback binary on PATH: supports --role everywhere and actually
# "claims" by writing a lease marker, exit 0.
GOOD_BIN_DIR="$TMP/goodbin"
mkdir -p "$GOOD_BIN_DIR"
cat > "$GOOD_BIN_DIR/chump" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "chump 9.9.9 (cafebabe0000 built 2030-01-01)"
    exit 0
fi
if [[ "${1:-}" == "claim" && "${2:-}" == "--help" ]]; then
    echo "Usage: chump claim <GAP-ID> --role ROLE [--paths CSV] [--session ID] [--lease-only]"
    exit 0
fi
if [[ "${1:-}" == "claim" ]]; then
    echo "claimed"
    exit 0
fi
exit 1
EOF
chmod +x "$GOOD_BIN_DIR/chump"

cat > "$TMP/gaps.json" <<JSON
[
  {"id":"INFRA-500","status":"open","priority":"P1","effort":"s","domain":"INFRA","depends_on":"[]","acceptance_criteria":"$AC"}
]
JSON

# ── Scenario 1: _resolve_chump_bin skips the stale target/release/chump,
# emits chump_bin_skew, falls through to PATH — the claim SUCCEEDS via the
# good binary. claim_race_lost must stay at 0 (no stderr dump at all, since
# a non-empty cycle never prints the exclusion_reasons JSON). ──────────────
out1="$TMP/out1"; err1="$TMP/err1"
PATH="$GOOD_BIN_DIR:$PATH" \
GAP_JSON_FILE="$TMP/gaps.json" \
CHUMP_LOCK_DIR="$FAKE_REPO/.chump-locks" \
CHUMP_REPO="$FAKE_REPO" REPO_ROOT="$FAKE_REPO" \
AMBIENT_JSONL="$FAKE_REPO/.chump-locks/ambient.jsonl" \
CHUMP_SESSION_ID="test-session-$$" \
CHUMP_REBALANCE=0 \
WORKER_INDEX=1 WORKER_ID=1 \
FLEET_PRIORITY_FILTER="P1" FLEET_DOMAIN_FILTER="INFRA" FLEET_EFFORT_FILTER="xs,s,m" \
  python3 "$PICKER" >"$out1" 2>"$err1" || true

if grep -q "^INFRA-500$" "$out1"; then
    pass "claim succeeds via PATH fallback after skipping the stale binary"
else
    fail "expected INFRA-500 claimed via PATH fallback, got stdout='$(cat "$out1")' stderr='$(cat "$err1")'"
fi

if grep -q '"kind":"chump_bin_skew"' "$FAKE_REPO/.chump-locks/ambient.jsonl" \
   && grep -q '"reason":"role_flag_missing"' "$FAKE_REPO/.chump-locks/ambient.jsonl"; then
    pass "kind=chump_bin_skew emitted naming the stale candidate (reason=role_flag_missing)"
else
    fail "chump_bin_skew not emitted as expected: $(cat "$FAKE_REPO/.chump-locks/ambient.jsonl" 2>/dev/null)"
fi

if ! grep -q "claim_race_lost" "$err1"; then
    pass "claim_race_lost stays at 0 (fallback claim succeeded cleanly)"
else
    fail "claim_race_lost should not appear when the fallback binary succeeds: $(cat "$err1")"
fi

# ── Scenario 2: force CHUMP_BIN to the stale binary directly (as if a
# worker had no PATH fallback either) so try_claim_gap() actually invokes
# the "unknown flag" failure. Must land in claim_cmd_failed, not
# claim_race_lost. ──────────────────────────────────────────────────────────
rm -f "$FAKE_REPO/.chump-locks/ambient.jsonl"
out2="$TMP/out2"; err2="$TMP/err2"
CHUMP_BIN="$STALE_BIN" \
GAP_JSON_FILE="$TMP/gaps.json" \
CHUMP_LOCK_DIR="$FAKE_REPO/.chump-locks" \
CHUMP_REPO="$FAKE_REPO" REPO_ROOT="$FAKE_REPO" \
AMBIENT_JSONL="$FAKE_REPO/.chump-locks/ambient.jsonl" \
CHUMP_SESSION_ID="test-session-$$" \
CHUMP_REBALANCE=0 \
WORKER_INDEX=1 WORKER_ID=1 \
FLEET_PRIORITY_FILTER="P1" FLEET_DOMAIN_FILTER="INFRA" FLEET_EFFORT_FILTER="xs,s,m" \
  python3 "$PICKER" >"$out2" 2>"$err2" || true

if [[ -z "$(cat "$out2")" ]]; then
    pass "no gap claimed (the only candidate's claim attempt failed)"
else
    fail "expected no pick, got '$(cat "$out2")'"
fi

if grep -q '"claim_cmd_failed": 1' "$err2"; then
    pass "exclusion_reasons.claim_cmd_failed counted for the 'unknown flag' failure"
else
    fail "claim_cmd_failed not counted as expected: $(cat "$err2")"
fi

if ! grep -q '"claim_race_lost"' "$err2"; then
    pass "claim_race_lost stays at 0 — the cmd failure is not misclassified as a race loss"
else
    fail "claim_race_lost should not be incremented for a non-lease-conflict failure: $(cat "$err2")"
fi

if grep -q "claim_cmd_failed\[INFRA-500\]: unknown flag: --role" "$err2"; then
    pass "last stderr line from the failed chump claim is logged once"
else
    fail "expected the last stderr line to be logged: $(cat "$err2")"
fi

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
