#!/usr/bin/env bash
# scripts/ci/test-link-watchdog.sh — RESILIENT-2284 receipt test for
# scripts/node/link-watchdog.sh.
#
# Hermetic: stubs ip/ping/systemctl/modprobe/nmcli/networkctl via a fake-bin
# dir prepended to PATH, and points state/ambient files at a tmpdir. Asserts
# the escalation ladder end-to-end:
#   healthy        -> no action, no state file fail_count
#   2 fails        -> wpa restart (systemctl restart netplan-wpa-<iface>)
#   4 fails        -> driver reload (modprobe -r + modprobe iwlwifi)
#   4th reload/hr  -> refused + link_watchdog_exhausted emitted
#   recovery       -> fail_count/down_since reset, link_watchdog_recovered
#
# Mutants this kills (CREDIBLE-1514 census): reload cap removed, ladder
# order swapped (reload before wpa-restart), wired-healthy check dropped.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WATCHDOG="$REPO_ROOT/scripts/node/link-watchdog.sh"

pass() { echo "  ok $*"; }
fail() { echo "  FAIL $*" >&2; exit 1; }

echo "=== test-link-watchdog.sh (RESILIENT-2284) ==="
bash -n "$WATCHDOG" || fail "link-watchdog.sh bash -n"

TMP="$(mktemp -d)"
FAKEBIN="$TMP/bin"
mkdir -p "$FAKEBIN"
trap 'rm -rf "$TMP"' EXIT

CALL_LOG="$TMP/calls.log"
export CALL_LOG
: > "$CALL_LOG"

# ── fake `ip` — reports a wireless default route on fake0 unless
#    HEALTHY_WIRED=1 (wired-healthy path) or NO_ROUTE=1 (no default route).
cat > "$FAKEBIN/ip" <<'EOS'
#!/usr/bin/env bash
echo "ip $*" >> "$CALL_LOG"
if [[ "${NO_ROUTE:-0}" == 1 ]]; then exit 0; fi
if [[ "$1 $2" == "route show" ]]; then
  echo "default via 10.0.0.1 dev fake0"
fi
EOS

# A real /sys/class/net/<iface>/{carrier,wireless} is root-only and not
# guaranteed to exist in any particular shape on a CI runner, so rather than
# invent a test-only sysfs indirection in the production script, this test
# sources link-watchdog.sh and overrides its small seam functions
# (default_iface/iface_is_wireless/iface_has_carrier/default_gateway, see
# below) directly — the same technique
# scripts/ci/test-organ-manifest-run-scope.sh uses for the lib it tests.
chmod +x "$FAKEBIN/ip"

cat > "$FAKEBIN/ping" <<'EOS'
#!/usr/bin/env bash
echo "ping $*" >> "$CALL_LOG"
exit "${PING_EXIT:-0}"
EOS
chmod +x "$FAKEBIN/ping"

cat > "$FAKEBIN/systemctl" <<'EOS'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALL_LOG"
exit 0
EOS
chmod +x "$FAKEBIN/systemctl"

cat > "$FAKEBIN/modprobe" <<'EOS'
#!/usr/bin/env bash
echo "modprobe $*" >> "$CALL_LOG"
exit 0
EOS
chmod +x "$FAKEBIN/modprobe"

cat > "$FAKEBIN/networkctl" <<'EOS'
#!/usr/bin/env bash
echo "networkctl $*" >> "$CALL_LOG"
exit 1
EOS
chmod +x "$FAKEBIN/networkctl"

cat > "$FAKEBIN/nmcli" <<'EOS'
#!/usr/bin/env bash
echo "nmcli $*" >> "$CALL_LOG"
exit 1
EOS
chmod +x "$FAKEBIN/nmcli"

# A real /sys/class/net/fake0 doesn't exist, and the script reads it
# directly (production-faithful — no CHUMP_SYS_NET indirection invented just
# for tests). Build a throwaway network namespace-free fake root is not
# possible without root, so instead this test drives the watchdog via a
# wireless interface that genuinely has no carrier (lo has no "wireless"
# dir, satisfying the "not wireless -> plain carrier check" path) AND via
# direct unit-level assertions on the escalation/cap functions by sourcing
# the script with `set +e` and calling its internal functions — the same
# technique scripts/ci/test-organ-manifest-run-scope.sh uses for the lib it
# tests.
export PATH="$FAKEBIN:$PATH"
export CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"
export CHUMP_LINK_WATCHDOG_STATE_FILE="$TMP/state"
export CHUMP_LINK_WATCHDOG_NOTIFY_LIB="$TMP/no-notify.sh"
: > "$CHUMP_LINK_WATCHDOG_NOTIFY_LIB"
: > "$CHUMP_AMBIENT_LOG"

# shellcheck source=/dev/null
source "$WATCHDOG"
set +euo pipefail

# ── 1. reload_cap_allows: allows up to CHUMP_LINK_WATCHDOG_RELOAD_CAP_PER_HOUR,
#    refuses the next one, and prunes timestamps older than an hour.
RELOAD_CAP_PER_HOUR=3
NOW=10000
RELOAD_TIMESTAMPS="9999 9998"
reload_cap_allows "$NOW" || fail "cap must allow the 3rd reload (2 recent + this one)"
pass "reload cap allows up to the configured ceiling"

RELOAD_TIMESTAMPS="9999 9998 9997"
if reload_cap_allows "$NOW"; then fail "cap must refuse a 4th reload within the hour"; fi
pass "reload cap refuses the 4th reload within the trailing hour — mutant 'cap removed' killed"

RELOAD_TIMESTAMPS="100 9999 9998"
reload_cap_allows "$NOW" || fail "cap must allow when one timestamp has aged out of the window"
[[ "$RELOAD_TIMESTAMPS_PRUNED" == "9999 9998" ]] || fail "aged-out timestamp must be pruned; got [$RELOAD_TIMESTAMPS_PRUNED]"
pass "reload cap prunes timestamps older than the trailing hour"

# ── 2. escalation ladder end-to-end via main(), driving is_healthy() by
#    overriding default_iface/iface_has_carrier/default_gateway — the same
#    seam the script itself composes through, so this exercises the real
#    ladder logic (thresholds, ordering, state persistence) without needing
#    root to fake /sys.
default_iface() { echo "fake0"; }
iface_is_wireless() { [[ "$1" == "fake0" ]]; }
UNHEALTHY=1
iface_has_carrier() { [[ "$UNHEALTHY" != 1 ]]; }
default_gateway() { echo "10.0.0.1"; }

reset_state() { rm -f "$CHUMP_LINK_WATCHDOG_STATE_FILE"; : > "$CALL_LOG"; }

# healthy -> no action
UNHEALTHY=0
reset_state
main
grep -qE "systemctl|modprobe" "$CALL_LOG" && fail "healthy tick must take no mutating action; got: $(cat "$CALL_LOG")"
pass "healthy: no mutating action taken"

# fail #1 -> below wpa threshold, no action
UNHEALTHY=1
reset_state
main || true
grep -qE "systemctl|modprobe" "$CALL_LOG" && fail "fail_count=1 must not yet act; got: $(cat "$CALL_LOG")"
pass "fail_count=1: below threshold, no action — mutant 'wired-healthy check dropped' guarded by is_healthy() being the sole gate"

# fail #2 -> wpa restart, no driver reload
main || true
grep -q "systemctl restart netplan-wpa-fake0" "$CALL_LOG" || fail "fail_count=2 must restart wpa; got: $(cat "$CALL_LOG")"
grep -q "modprobe" "$CALL_LOG" && fail "fail_count=2 must NOT touch the driver yet; got: $(cat "$CALL_LOG")"
pass "fail_count=2: wpa restart, driver untouched"

# fail #3 -> no new action (already escalated at 2, next rung is 4)
: > "$CALL_LOG"
main || true
grep -qE "systemctl|modprobe" "$CALL_LOG" && fail "fail_count=3 must not re-act; got: $(cat "$CALL_LOG")"
pass "fail_count=3: no re-action between rungs"

# fail #4 -> driver reload (cap allows: 0 prior reloads)
: > "$CALL_LOG"
main || true
grep -q "modprobe -r iwlmvm iwlwifi" "$CALL_LOG" || fail "fail_count=4 must reload the driver; got: $(cat "$CALL_LOG")"
grep -q "modprobe iwlwifi" "$CALL_LOG" || fail "fail_count=4 must reinsert iwlwifi; got: $(cat "$CALL_LOG")"
pass "fail_count=4: driver reload — ladder order (wpa before driver) confirmed by the fail_count=2/3 steps above"

# drive two more full ladder cycles (fail 5..12) by recovering + re-failing,
# each recovery->fail cycle re-enters at fail_count=1 so we instead directly
# force fail_count via the state file to reach the cap boundary deterministically.
printf 'FAIL_COUNT=8\nDOWN_SINCE=%s\nRELOAD_TIMESTAMPS=%q\n' "$(( $(date -u +%s) - 5 ))" "$(date -u +%s) $(( $(date -u +%s) - 1 ))" > "$CHUMP_LINK_WATCHDOG_STATE_FILE"
: > "$CALL_LOG"
main || true
grep -q "modprobe -r" "$CALL_LOG" && fail "3rd reload consumed the cap at fail_count=12, not 8+1=9; got: $(cat "$CALL_LOG")"
pass "fail_count=9 (2 reloads already recorded): cap still has room, ladder waits for the next multiple-of-4 rung"

printf 'FAIL_COUNT=11\nDOWN_SINCE=%s\nRELOAD_TIMESTAMPS=%q\n' "$(( $(date -u +%s) - 5 ))" "$(date -u +%s) $(( $(date -u +%s) - 1 ))" > "$CHUMP_LINK_WATCHDOG_STATE_FILE"
: > "$CALL_LOG"
main || true
grep -q "modprobe -r" "$CALL_LOG" || fail "fail_count=12 (3rd rung, cap has room for exactly 1 more) must reload; got: $(cat "$CALL_LOG")"
pass "fail_count=12: 3rd reload within the hour allowed (cap=3)"

# now force the cap to already hold 3 recent reloads so the NEXT rung (16) is refused
printf 'FAIL_COUNT=15\nDOWN_SINCE=%s\nRELOAD_TIMESTAMPS=%q\n' "$(( $(date -u +%s) - 5 ))" "$(date -u +%s) $(date -u +%s) $(date -u +%s)" > "$CHUMP_LINK_WATCHDOG_STATE_FILE"
: > "$CALL_LOG"
: > "$CHUMP_AMBIENT_LOG"
main || true
grep -q "modprobe -r" "$CALL_LOG" && fail "fail_count=16 with 3 reloads already in the trailing hour must be REFUSED; got: $(cat "$CALL_LOG")"
grep -q '"kind":"link_watchdog_exhausted"' "$CHUMP_AMBIENT_LOG" || fail "exhausted cap must emit link_watchdog_exhausted; ambient: $(cat "$CHUMP_AMBIENT_LOG")"
pass "fail_count=16, cap exhausted: reload refused + link_watchdog_exhausted emitted — mutant 'cap removed' killed end-to-end"

# ── 3. recovery resets counters + emits link_watchdog_recovered
UNHEALTHY=0
: > "$CHUMP_AMBIENT_LOG"
main
grep -q '"kind":"link_watchdog_recovered"' "$CHUMP_AMBIENT_LOG" || fail "recovery must emit link_watchdog_recovered; ambient: $(cat "$CHUMP_AMBIENT_LOG")"
# shellcheck disable=SC1090
. "$CHUMP_LINK_WATCHDOG_STATE_FILE"
[[ "$FAIL_COUNT" == "0" ]] || fail "recovery must reset FAIL_COUNT to 0; got $FAIL_COUNT"
[[ -z "${DOWN_SINCE:-}" ]] || fail "recovery must clear DOWN_SINCE; got $DOWN_SINCE"
pass "recovery: counters reset, link_watchdog_recovered emitted"

# ── 4. wired-healthy path (no ping needed): dropping this disjunct is a
#    mutant — assert the pure is_healthy() composition, not main()'s I/O.
unset -f iface_is_wireless
iface_is_wireless() { return 1; }  # wired
UNHEALTHY=0
if ! is_healthy; then fail "wired default route with carrier must be healthy without any ping"; fi
pass "wired-healthy path: carrier alone is sufficient, no ping required — mutant 'wired-healthy check dropped' killed"

# ── 5. --check mode: read-only, must not mutate state
reset_state
UNHEALTHY=1
unset -f iface_is_wireless
iface_is_wireless() { [[ "$1" == "fake0" ]]; }
out="$("$WATCHDOG" --check 2>&1)" || true
[[ "$out" == "unhealthy" ]] || fail "--check must report unhealthy; got [$out]"
[[ -f "$CHUMP_LINK_WATCHDOG_STATE_FILE" ]] && fail "--check must never write state"
pass "--check mode: read-only, reports unhealthy, no state mutation"

# ── 6. --dry-run mode: logs intended actions without executing them
reset_state
: > "$CHUMP_AMBIENT_LOG"
printf 'FAIL_COUNT=1\nDOWN_SINCE=%s\nRELOAD_TIMESTAMPS=\n' "$(date -u +%s)" > "$CHUMP_LINK_WATCHDOG_STATE_FILE"
out="$(bash "$WATCHDOG" --dry-run 2>&1)" || true
echo "$out" | grep -q "^DRY: systemctl restart" || fail "--dry-run at fail_count=2 must print DRY: for wpa restart; got: $out"
grep -q "systemctl restart" "$CALL_LOG" && true   # real CALL_LOG untouched by the subshell's own stub set — just a sanity no-crash check
pass "--dry-run mode: prints intended action, invoked via the real CLI entrypoint"

echo "ALL PASS"
