#!/usr/bin/env bash
# test-link-watchdog.sh — RESILIENT-2284 receipt for scripts/node/link-watchdog.sh.
# Stubs ip/ping/systemctl/modprobe/networkctl/logger; asserts the escalation ladder,
# the reload cap, recovery reset, and the wired-healthy check.
# Mutants (LW_MUTANT=cap|order|wired) run against a mutated copy and must FAIL this test.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/../node/link-watchdog.sh"
[[ -n "${LW_MUTANT:-}" ]] && SRC="$LW_MUTANT_SRC"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/net/wlp4s0/wireless" "$W/net/enp3s0" "$W/state"
CALLS="$W/calls"; : > "$CALLS"
stub() { printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\n%s\n' "$1" "$CALLS" "${2:-exit 0}" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
cat > "$W/bin/ip" <<IP
#!/usr/bin/env bash
cat "$W/route" 2>/dev/null
IP
chmod +x "$W/bin/ip"
stub ping 'exit $(cat '"$W"'/ping_rc 2>/dev/null || echo 0)'
stub systemctl; stub modprobe; stub networkctl
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/bin/logger"; chmod +x "$W/bin/logger"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/events"\n' "$W" > "$W/emit.sh"
export PATH="$W/bin:$PATH" LW_IFACE=wlp4s0 LW_WIRED=enp3s0 LW_STATE_DIR="$W/state" LW_SYS_NET="$W/net" LW_SLEEP=true LW_EMIT="$W/emit.sh" LW_NOW=1000000
echo 1 > "$W/net/wlp4s0/carrier"; echo 0 > "$W/net/enp3s0/carrier"
route_wifi() { echo "default via 10.0.0.1 dev wlp4s0" > "$W/route"; }
run() { bash "$SRC" "$@" >/dev/null 2>&1; }
fail=0; ok() { echo "ok - $1"; }; bad() { echo "FAIL - $1"; fail=1; }
count() { grep -c "$1" "$CALLS" 2>/dev/null || true; }

# 1 healthy -> no action
route_wifi; echo 0 > "$W/ping_rc"; run
[[ "$(count 'systemctl restart')$(count modprobe)" == "00" ]] && ok healthy-noaction || bad healthy-noaction
# 2 two fails -> wpa restart, no reload
echo 1 > "$W/ping_rc"; run; run
[[ "$(count 'systemctl restart')" -ge 1 && "$(count modprobe)" == 0 ]] && ok two-fails-wpa || bad two-fails-wpa
# 3 four fails -> driver reload, after wpa restart in ladder order
run; run
[[ "$(count 'modprobe -r')" == 1 ]] && ok four-fails-reload || bad four-fails-reload
first_sys=$(grep -n 'systemctl restart' "$CALLS" | head -1 | cut -d: -f1); first_mod=$(grep -n 'modprobe -r' "$CALLS" | head -1 | cut -d: -f1)
[[ -n "$first_sys" && -n "$first_mod" && $first_sys -lt $first_mod ]] && ok ladder-order || bad ladder-order
# 4 cap: reloads 2,3 allowed, 4th refused + exhausted event once
for i in 1 2 3 4; do run; done   # fails 5..8 -> reload #2
for i in 1 2 3 4; do run; done   # 9..12 -> reload #3
for i in 1 2 3 4; do run; done   # 13..16 -> refused
[[ "$(count 'modprobe -r')" == 3 ]] && ok cap-3-reloads || bad "cap-3-reloads ($(count 'modprobe -r'))"
[[ "$(grep -c link_watchdog_exhausted "$W/events" 2>/dev/null || true)" == 1 ]] && ok exhausted-event || bad exhausted-event
# 5 recovery resets counters + emits recovered
echo 0 > "$W/ping_rc"; run
[[ "$(cat "$W/state/fails")" == 0 ]] && grep -q link_watchdog_recovered "$W/events" && ok recovery-reset || bad recovery-reset
# 6 wired healthy: wifi dead but wired default route -> no action
: > "$CALLS"; echo 1 > "$W/net/enp3s0/carrier"; echo "default via 10.0.0.1 dev enp3s0" > "$W/route"
echo 1 > "$W/ping_rc"; echo 0 > "$W/net/wlp4s0/carrier"; run; run; run; run
[[ ! -s "$CALLS" ]] && ok wired-healthy || bad wired-healthy
# 7 --check changes nothing
run --check; run --dry-run; [[ ! -s "$CALLS" ]] && ok check-dry-noop || bad check-dry-noop
exit $fail
