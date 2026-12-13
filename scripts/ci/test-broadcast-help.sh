#!/usr/bin/env bash
# test-broadcast-help.sh — INFRA-2144 (gate-change pinning test)
#
# Verifies that broadcast.sh --help and -h print usage to stdout and exit 0.
# Catches mutants: M1 (exit 0→1), M2 (delete --help case), M3 (usage to stderr).

set -euo pipefail

PASS=0
FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BROADCAST_SCRIPT="$REPO_ROOT/scripts/coord/broadcast.sh"

echo "=== INFRA-2144: broadcast.sh --help exit-code pinning ==="
echo

# ── 1. --help flag: exit 0 and stdout contains usage ─────────────────────────
echo "[--help flag]"
out_help=""
exit_code_help=0
out_help=$("$BROADCAST_SCRIPT" --help 2>/dev/null) || exit_code_help=$?

if [[ $exit_code_help -eq 0 ]]; then
    ok "--help exits with code 0"
else
    fail "--help exits with code $exit_code_help (expected 0) — catches M1"
fi

if grep -q "Usage: broadcast.sh" <<<"$out_help"; then
    ok "--help output contains 'Usage: broadcast.sh' on stdout"
else
    fail "--help output missing 'Usage: broadcast.sh' — catches M2 or M3"
fi

# ── 2. -h flag: exit 0 and stdout contains usage ───────────────────────────────
echo "[-h flag]"
out_h=""
exit_code_h=0
out_h=$("$BROADCAST_SCRIPT" -h 2>/dev/null) || exit_code_h=$?

if [[ $exit_code_h -eq 0 ]]; then
    ok "-h exits with code 0"
else
    fail "-h exits with code $exit_code_h (expected 0) — catches M1"
fi

if grep -q "Usage: broadcast.sh" <<<"$out_h"; then
    ok "-h output contains 'Usage: broadcast.sh' on stdout"
else
    fail "-h output missing 'Usage: broadcast.sh' — catches M2 or M3"
fi

# ── 3. --help suppresses role resolution / dead-letter write ───────────────────
echo "[--help does not trigger role resolution]"
tmp_lock_dir="$(mktemp -d)"
tmp_git_repo="$(mktemp -d)"
trap 'rm -rf "$tmp_lock_dir" "$tmp_git_repo"' EXIT

# Initialize a temporary git repo so broadcast.sh resolves MAIN_REPO to our temp dir
(cd "$tmp_git_repo" && git init -q)

export CHUMP_MESSAGING_RUST=0  # Disable Rust pass-through to test bash code path
export CHUMP_NATS_URL=""       # Disable NATS to prevent external side effects

out_help_with_to=""
exit_code_help_with_to=0
(cd "$tmp_git_repo" && out_help_with_to=$("$BROADCAST_SCRIPT" --to "role:curator" --help 2>/dev/null)) || exit_code_help_with_to=$?

if [[ $exit_code_help_with_to -eq 0 ]]; then
    ok "--help with --to role: exits 0 (early exit, no role resolution)"
else
    fail "--help with --to role: exits $exit_code_help_with_to (expected 0 — early exit before role resolution)"
fi

# Check that nothing was written to dead-letter.jsonl
# The script uses MAIN_REPO/.chump-locks, which is now the temp git repo
dead_letter="$tmp_git_repo/.chump-locks/inbox/dead-letter.jsonl"
if [[ ! -f "$dead_letter" ]]; then
    ok "no dead-letter.jsonl written when --help used (early exit confirmed)"
else
    fail "dead-letter.jsonl exists after --help (should exit before role resolution)"
fi

# ── 4. Unknown event still exits 1 (verify we didn't break the error path) ────
echo "[error path: unknown event still exits 1]"
exit_code_bad=0
out_bad=$("$BROADCAST_SCRIPT" "UNKNOWN_EVENT" 2>&1) || exit_code_bad=$?

if [[ $exit_code_bad -eq 1 ]]; then
    ok "unknown event exits with code 1"
else
    fail "unknown event exits with code $exit_code_bad (expected 1)"
fi

if grep -q "Unknown event type" <<<"$out_bad"; then
    ok "unknown event error message present"
else
    fail "unknown event error message missing"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
