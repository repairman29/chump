#!/usr/bin/env bash
# test-install-link-watchdog.sh — RESILIENT-2284
#
# Receipt test for scripts/setup/install-link-watchdog.sh's wireless-only
# install gate (flagged by review as untested on prior attempts at this
# gap): a wired default route must no-op (no sudo/systemctl/mv calls), a
# wireless one must proceed, and --dry-run must take no real action even on
# a wireless route.
#
# Mutants this guards against: the wireless check inverted or dropped
# (would install a reload-capable root timer on a wired node, or skip the
# real wifi hub); --dry-run ignored (would mutate /etc/systemd/system for
# real during a dry run).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
INSTALLER="$REPO_ROOT/scripts/setup/install-link-watchdog.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok: $*"; }

[[ -f "$INSTALLER" ]] || fail "missing $INSTALLER"
chmod +x "$INSTALLER"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SHIM_DIR="$TMP/bin"
mkdir -p "$SHIM_DIR"
ACTIONS_LOG="$TMP/actions.log"
HOME_OVERRIDE="$TMP/home"
mkdir -p "$HOME_OVERRIDE"

# ip shim: default route dev driven by $IFACE_FILE contents.
IFACE_FILE="$TMP/iface"
cat > "$SHIM_DIR/ip" <<SHIM
#!/usr/bin/env bash
if [[ "\$*" == *"route show default"* ]]; then
    echo "default via 10.0.0.1 dev \$(cat "$IFACE_FILE") proto dhcp metric 600"
fi
SHIM
chmod +x "$SHIM_DIR/ip"

cat > "$SHIM_DIR/systemctl" <<SHIM
#!/usr/bin/env bash
echo "systemctl \$*" >> "$ACTIONS_LOG"
[[ "\$*" == *"list-unit-files"* ]] && exit 0
exit 0
SHIM
chmod +x "$SHIM_DIR/systemctl"

cat > "$SHIM_DIR/sudo" <<SHIM
#!/usr/bin/env bash
echo "sudo \$*" >> "$ACTIONS_LOG"
# emulate 'sudo mv src dest' / 'sudo systemctl ...' well enough to not error
if [[ "\$1" == "mv" ]]; then shift; mv "\$@"; exit 0; fi
if [[ "\$1" == "systemctl" ]]; then shift; systemctl "\$@" >/dev/null 2>&1 || true; exit 0; fi
exit 0
SHIM
chmod +x "$SHIM_DIR/sudo"

run_installer() {
    echo "wlan0" > "$IFACE_FILE"
    [[ "${1:-}" == "wired" ]] && echo "eth0" > "$IFACE_FILE"
    : > "$ACTIONS_LOG"
    HOME="$HOME_OVERRIDE" PATH="$SHIM_DIR:$PATH" CHUMP_LINK_WATCHDOG_FORCE_WIRELESS_IFACE="wlan0" \
        bash "$INSTALLER" "${@:2}" >"$TMP/out.log" 2>&1
}

# ── Test 1: wired default route -> no-op, no sudo/systemctl calls ─────────
run_installer wired
grep -q "not wireless" "$TMP/out.log" || fail "wired case did not report not-wireless: $(cat "$TMP/out.log")"
[[ -s "$ACTIONS_LOG" ]] && fail "wired case performed actions: $(cat "$ACTIONS_LOG")"
ok "wired default route -> no-op"

# ── Test 2: wireless default route -> installs for real (sudo mv + enable) ─
run_installer wireless
grep -q "sudo mv" "$ACTIONS_LOG" || fail "wireless case did not render/install units: $(cat "$ACTIONS_LOG")"
grep -q "enable --now wifi-link-watchdog.timer" "$ACTIONS_LOG" || fail "wireless case did not enable the timer: $(cat "$ACTIONS_LOG")"
ok "wireless default route -> installs unit + enables timer"

# ── Test 3: wireless + --dry-run -> no sudo/systemctl/mv calls at all ─────
run_installer wireless --dry-run
[[ -s "$ACTIONS_LOG" ]] && fail "--dry-run performed a real action: $(cat "$ACTIONS_LOG")"
grep -q "DRY-RUN" "$TMP/out.log" || fail "--dry-run did not report its plan: $(cat "$TMP/out.log")"
ok "wireless + --dry-run -> reports plan, takes no action"

echo "PASS: test-install-link-watchdog.sh"
