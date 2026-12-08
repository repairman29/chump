#!/usr/bin/env bash
# RESILIENT-2284: receipt for scripts/node/link-watchdog.sh — stubs ip/ping/systemctl/modprobe/
# networkctl and asserts the ladder, the reload cap, recovery reset, wired-healthy.
# Usage: test-...sh [path-to-watchdog]  (mutation harness passes a mutated copy)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WD="${1:-$ROOT/scripts/node/link-watchdog.sh}"
if [ "${1:-}" = "--mutants" ]; then
  M=$(mktemp -d); trap 'rm -rf "$M"' EXIT; SRC="$ROOT/scripts/node/link-watchdog.sh"; bad=0
  mut(){ # name sed-expr
    sed -E "$2" "$SRC" > "$M/m.sh"; cmp -s "$SRC" "$M/m.sh" && { echo "MUTANT $1: no-op sed"; bad=1; return; }
    if bash "$0" "$M/m.sh" >/dev/null 2>&1; then echo "MUTANT $1 SURVIVED"; bad=1; else echo "mutant $1 killed"; fi; }
  mut cap-removed 's/if \(\( n >= MAX_RELOADS \)\); then/if false; then/'
  mut ladder-swapped 's/\(\( fails >= 4 \)\) && \(\( \(fails - 4\) % 4 == 0 \)\)/(( fails >= 2 )) \&\& (( (fails - 2) % 4 == 0 ))/'
  mut wired-check-dropped 's/\[\[ -n "\$dd" \]\] && ! is_wireless "\$dd" && carrier "\$dd"/false/'
  exit $bad
fi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/sys/wlan0/wireless" "$T/sys/enp3s0"
CALLS="$T/calls"; : > "$CALLS"
stub(){ printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\n%s\n' "$1" "$CALLS" "${2:-exit 0}" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
stub systemctl 'case "$1" in is-active) exit 3;; esac; exit 0'
stub modprobe; stub networkctl; printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/logger"; chmod +x "$T/bin/logger"
cat > "$T/bin/ip" <<'S'
#!/usr/bin/env bash
case "$(cat "$STUB_DEFDEV" 2>/dev/null)" in
  wlan0) echo "default via 10.0.0.1 dev wlan0 proto dhcp";;
  enp3s0) echo "default via 10.0.0.1 dev enp3s0";;
esac
S
chmod +x "$T/bin/ip"
cat > "$T/bin/ping" <<'S'
#!/usr/bin/env bash
echo "ping $*" >> "$STUB_CALLS"; [ -f "$STUB_PINGOK" ]
S
chmod +x "$T/bin/ping"
export STUB_CALLS="$CALLS" STUB_DEFDEV="$T/defdev" STUB_PINGOK="$T/pingok"
export PATH="$T/bin:$PATH" LINK_WATCHDOG_SYSFS="$T/sys" LINK_WATCHDOG_STATE_DIR="$T/state" \
  LINK_WATCHDOG_SLEEP=0 LINK_WATCHDOG_NOTIFY=0 CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_REPO_ROOT="$T"
mkdir -p "$T/state"
FAILN=0; fail(){ echo "FAIL: $*"; FAILN=$((FAILN+1)); }
down(){ echo 0 > "$T/sys/wlan0/carrier"; echo 0 > "$T/sys/enp3s0/carrier"; echo wlan0 > "$T/defdev"; rm -f "$T/pingok"; }
up(){ echo 1 > "$T/sys/wlan0/carrier"; echo 0 > "$T/sys/enp3s0/carrier"; echo wlan0 > "$T/defdev"; : > "$T/pingok"; }
cnt(){ grep -c "^$1" "$CALLS" || true; }
run(){ bash "$WD" "$@" >/dev/null 2>&1; }
reset(){ : > "$CALLS"; rm -rf "$T/state"; mkdir -p "$T/state"; : > "$T/ambient.jsonl"; }

# 1 healthy wifi -> no action
reset; up; run; run
[ "$(cnt wpa)" = 0 ] && [ "$(cnt modprobe)" = 0 ] || fail "healthy: action taken"

# 2 wired healthy while wifi dead -> no action
reset; down; echo 1 > "$T/sys/enp3s0/carrier"; echo enp3s0 > "$T/defdev"; run; run; run; run
[ "$(cnt systemctl)" = 0 ] && [ "$(cnt modprobe)" = 0 ] || fail "wired-healthy treated as down"

# 3 ladder: fail1 nothing; fail2 wpa restart only; fail4 driver reload then wpa
reset; down; run
[ "$(cnt 'systemctl restart')" = 0 ] || fail "1 fail acted"
run
[ "$(cnt 'systemctl restart netplan-wpa-wlan0')" = 1 ] && [ "$(cnt modprobe)" = 0 ] || fail "2 fails: expected wpa restart only"
run; run
[ "$(cnt 'modprobe -r iwlmvm iwlwifi')" = 1 ] || fail "4 fails: expected driver reload"
# order: modprobe -r before the wpa restart that follows it
l_mod=$(grep -n 'modprobe -r' "$CALLS" | head -1 | cut -d: -f1); l_wpa=$(grep -n 'systemctl restart' "$CALLS" | tail -1 | cut -d: -f1)
[ "$l_mod" -lt "$l_wpa" ] || fail "ladder order: reload must precede final wpa restart"

# 4 cap: reloads at fails 4,8,12 allowed; 16 refused; exhausted emitted once
for _ in $(seq 5 16); do run; done
[ "$(cnt 'modprobe -r')" = 3 ] || fail "cap: expected exactly 3 reloads, got $(cnt 'modprobe -r')"
[ "$(grep -c link_watchdog_exhausted "$T/ambient.jsonl")" = 1 ] || fail "exhausted event not emitted exactly once"
for _ in $(seq 17 24); do run; done
[ "$(cnt 'modprobe -r')" = 3 ] || fail "cap: reload happened past cap"
[ "$(grep -c link_watchdog_exhausted "$T/ambient.jsonl")" = 1 ] || fail "exhausted re-emitted in same outage"

# 5 recovery resets counters + emits event
up; run
[ "$(cat "$T/state/fails")" = 0 ] || fail "recovery did not reset fails"
grep -q link_watchdog_recovered "$T/ambient.jsonl" || fail "no recovered event"

# 6 --check / --dry-run change nothing
reset; down; : > "$CALLS"; bash "$WD" --check >/dev/null 2>&1 && fail "--check exit 0 while down"
bash "$WD" --dry-run >/dev/null 2>&1; bash "$WD" --dry-run >/dev/null 2>&1
[ "$(cnt systemctl)" = 0 ] || fail "--dry-run executed systemctl"

[ "$FAILN" = 0 ] || exit 1
[ -n "${1:-}" ] || bash "$0" --mutants || exit 1
echo "PASS: test-resilient-2284-link-watchdog"
