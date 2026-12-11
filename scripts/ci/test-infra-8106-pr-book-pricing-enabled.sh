#!/usr/bin/env bash
# test-infra-8106-pr-book-pricing-enabled.sh — INFRA-8106
#
# node-converge.sh's _ensure_pr_book_timer() must not just RENDER
# chump-pr-book.{service,timer} / chump-pr-book-settle.{service,timer} —
# it must also enable+start them. A rendered-but-disabled unit is
# indistinguishable from "no organ runs pricing mode" (the exact bug this
# gap fixes): predictions stop flowing into the ledger and --settle never
# has anything fresh to score.
#
# Hermetic: stubs `systemctl` on PATH (no real systemd calls), renders into
# a throwaway unit_dir, never touches the live ~/.config/systemd/user.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
CONVERGE="$REPO_ROOT/scripts/ops/node-converge.sh"
[ -f "$CONVERGE" ] || { echo "FAIL: missing $CONVERGE"; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/chump-pr-book-enable.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS %s\n' "$*"; }
ko() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; }

echo "=== INFRA-8106: pr-book pricing timer is enabled, not just rendered ==="

# ── A. structural: the function enables what it renders ───────────────────
fn="$(sed -n '/^_ensure_pr_book_timer() {/,/^}/p' "$CONVERGE")"
if [ -z "$fn" ]; then
    ko "A _ensure_pr_book_timer() not found in $CONVERGE"
else
    ok "A found _ensure_pr_book_timer()"
fi
if printf '%s' "$fn" | grep -q 'enable --now'; then
    ok "A function invokes enable --now"
else
    ko "A function never calls 'enable --now' (renders but never arms the timer)"
fi
if printf '%s' "$fn" | grep -q 'chump-pr-book-settle.timer' && printf '%s' "$fn" | grep -q 'chump-pr-book.timer'; then
    ok "A both chump-pr-book.timer and chump-pr-book-settle.timer named"
else
    ko "A missing one of the two timer unit names"
fi

if bash -n "$CONVERGE"; then ok "A node-converge.sh still parses"; else ko "A syntax error"; fi

# ── B. functional: stubbed systemctl actually gets the enable call ────────
mkdir -p "$TMP/bin" "$TMP/units"
SYSTEMCTL_LOG="$TMP/systemctl-calls.log"
cat > "$TMP/bin/systemctl" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$SYSTEMCTL_LOG"
exit 0
STUB
chmod +x "$TMP/bin/systemctl"
export PATH="$TMP/bin:$PATH"

# Source only the function body (node-converge.sh is not designed to be
# sourced whole — it runs top-level converge logic on load).
FNFILE="$TMP/fn.sh"
sed -n '/^_ensure_pr_book_timer() {/,/^}/p' "$CONVERGE" > "$FNFILE"

# Simulate production reality: chump-pr-book-settle.{service,timer} are placed
# by the general organ installer (not by this function) and were found
# rendered-but-disabled — the exact state that motivated this gap.
printf '[Unit]\n' > "$TMP/units/chump-pr-book-settle.timer"
printf '[Unit]\n' > "$TMP/units/chump-pr-book-settle.service"

(
    export LOG="$TMP/converge.log"
    export REPO_ROOT
    export NODE_ROLE=hub
    source "$FNFILE"
    _ensure_pr_book_timer "$TMP/units"
)
rc=$?

if [ "$rc" -eq 0 ]; then ok "B function returns 0"; else ko "B function exited $rc"; fi
if [ -f "$TMP/units/chump-pr-book.timer" ] && [ -f "$TMP/units/chump-pr-book-settle.timer" ]; then
    ok "B both timer unit files rendered into throwaway unit_dir"
else
    ko "B rendered unit files missing"
fi
if grep -q 'daemon-reload' "$SYSTEMCTL_LOG" 2>/dev/null; then
    ok "B daemon-reload invoked before enabling"
else
    ko "B no daemon-reload call seen"
fi
if grep -q 'enable --now --no-block chump-pr-book.timer' "$SYSTEMCTL_LOG" 2>/dev/null; then
    ok "B enable --now called for chump-pr-book.timer (pricing)"
else
    ko "B pricing timer never enabled: $(cat "$SYSTEMCTL_LOG" 2>/dev/null)"
fi
if grep -q 'enable --now --no-block chump-pr-book-settle.timer' "$SYSTEMCTL_LOG" 2>/dev/null; then
    ok "B enable --now called for chump-pr-book-settle.timer"
else
    ko "B settle timer never enabled: $(cat "$SYSTEMCTL_LOG" 2>/dev/null)"
fi

printf '\n== %d passed, %d failed ==\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
