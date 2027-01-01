#!/usr/bin/env bash
# test-fleet-doctor-launchagent-plists.sh — m-5a6b743b [holler-fp:a053222cf0d3031c]
#
# fleet-doctor-strict.sh's check_launchagent_plists() must go RED for an installed
# plist that is empty, unparseable, missing its program or not loaded, and stay
# green for loaded and deliberately disabled jobs. install-discord-gateway.sh must
# never leave a truncated plist behind, nor exit 0 when launchd refused the job.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DOCTOR="$ROOT/scripts/coord/fleet-doctor-strict.sh"
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "${T:?}"' EXIT
AGENTS="$T/agents"; mkdir -p "$AGENTS" "$T/bin"
export FAKE="$T/fake"; mkdir -p "$FAKE"; : > "$FAKE/loaded"; : > "$FAKE/disabled"

# Fake launchctl: state comes from files, every call is logged.
cat > "$T/bin/launchctl" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
case "$1" in
    list) printf 'PID\tStatus\tLabel\n'; while read -r l; do printf -- '-\t0\t%s\n' "$l"; done < "$FAKE/loaded" ;;
    print-disabled) while read -r l; do printf '\t"%s" => disabled\n' "$l"; done < "$FAKE/disabled" ;;
    bootstrap) [[ ! -e "$FAKE/refuse" ]] ;;
    *) exit 1 ;;
esac
SH
chmod +x "$T/bin/launchctl"
export PATH="$T/bin:$PATH" CHUMP_LAUNCH_AGENTS_DIR="$AGENTS"

plist() { # <label> <arg>...
    local label="$1" a; shift
    { echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><!-- run with --flag --><dict>'
      echo "<key>Label</key><string>$label</string><key>ProgramArguments</key><array>"
      for a in "$@"; do echo "<string>$a</string>"; done
      echo '</array></dict></plist>'; } > "$AGENTS/$label.plist"
}

export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1090
source "$DOCTOR"
set +e
expect() { # <status|none> <description> [detail substring]
    CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=()
    check_launchagent_plists
    [[ "${STATUSES[0]:-none}" == "$1" ]] || fail "$2: want $1, got ${STATUSES[0]:-none}: ${DETAILS[0]:-}"
    [[ "${DETAILS[0]:-}" == *"${3:-}"* ]] || fail "$2: detail lacks '$3': ${DETAILS[0]:-}"
    [[ "${DETAILS[0]:-}${REMEDIES[0]:-}" != *\'* ]] || fail "$2: apostrophe breaks --json"
    pass "$2"
}
red() { # <label> <reason>
    expect fail "$2 goes RED and names the label" "$AGENTS: $1($2)"
    rm "${AGENTS:?}/${1:?}.plist"
}

expect none "no chump plists: nothing registered"

touch "$T/job.sh"
plist com.chump.healthy /bin/bash "$T/job.sh"
plist com.chump.inline /bin/bash -lc "/nope/not-a-path --flag"
plist dev.chump.parked /bin/bash "$T/job.sh"
printf '%s\n' com.chump.healthy com.chump.inline > "$FAKE/loaded"
echo dev.chump.parked > "$FAKE/disabled"
: > "$AGENTS/com.other.vendor.plist"
expect pass "loaded, shell -c, '--' in a comment, and parked jobs are healthy" "3 chump LaunchAgent"

: > "$AGENTS/ai.chump.discord-gateway.plist"
echo ai.chump.discord-gateway >> "$FAKE/disabled"   # parking does not excuse an empty file
red ai.chump.discord-gateway empty
echo '<plist><dict>' > "$AGENTS/com.chump.torn.plist"
red com.chump.torn unparseable
echo com.chump.gone >> "$FAKE/loaded"
plist com.chump.gone /bin/bash "$T/deleted.sh"
red com.chump.gone program-missing
plist dev.chump.idle /bin/bash "$T/job.sh"
red dev.chump.idle not-loaded
expect pass "green again once the bad plists are gone"

grep -vE '^(list|print-disabled|print)( |$)' "$FAKE/calls" && fail "check is not read-only"
pass "check only reads launchd state"
grep -qx 'check_launchagent_plists' "$DOCTOR" || fail "check is never invoked"
grep -qE "'\\^?\\(com\\|dev\\)" "$DOCTOR" && fail "an exit-code scan still skips ai.chump.*"
pass "check is invoked, and both exit-code scans cover ai.chump.*"

# launchd accepts the plists we ship, so none may read as unparseable.
AGENTS="$T/shipped"; mkdir "$AGENTS"; CHUMP_LAUNCH_AGENTS_DIR="$AGENTS"
cp "$ROOT"/launchd/*.chump.*.plist "$AGENTS/"
CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=()
check_launchagent_plists
[[ "${DETAILS[0]:-}" == *chump* && "${DETAILS[0]}" != *unparseable* ]] \
    || fail "shipped plist misread: ${DETAILS[0]:-none}"
pass "every plist in launchd/ parses"

# ── install-discord-gateway.sh ──────────────────────────────────────────────
export HOME="$T/home"
LIVE="$HOME/Library/LaunchAgents/ai.chump.discord-gateway.plist"
mkdir -p "$(dirname "$LIVE")"
printf '#!/bin/sh\necho "  --discord"\n' > "$T/bin/chump"; chmod +x "$T/bin/chump"
install_gateway() {
    DISCORD_TOKEN=x CHUMP_READY_DM_USER_ID=1 CHUMP_BIN="$T/bin/chump" \
        bash "$ROOT/scripts/setup/install-discord-gateway.sh" --no-build > "$T/out" 2>&1
}
live_untouched() {
    [[ "$(< "$LIVE")" == previous ]] || fail "$1: live plist changed"
    [[ "$(ls "$(dirname "$LIVE")")" == "$(basename "$LIVE")" ]] || fail "$1: temp file left behind"
    grep -q "was left as it was" "$T/out" || fail "$1: wrong failure: $(< "$T/out")"
    pass "$1"
}

install_gateway || fail "clean install failed: $(< "$T/out")"
python3 -c 'import plistlib,sys; plistlib.load(open(sys.argv[1],"rb"))' "$LIVE" || fail "installed plist invalid"
pass "installer: clean install writes a valid plist"

echo previous > "$LIVE"
# Shadow cat with one that stops part-way through the plist, as on a full disk.
printf '#!/bin/sh\nhead -c 40\nexit 1\n' > "$T/bin/cat"; chmod +x "$T/bin/cat"
install_gateway && fail "write failure exited 0"
live_untouched "installer: failed write exits non-zero, live plist untouched"

printf '#!/bin/sh\nhead -c 40\n' > "$T/bin/cat"
install_gateway && fail "truncated plist accepted"
live_untouched "installer: truncated plist is rejected, live plist untouched"
rm "$T/bin/cat"

touch "$FAKE/refuse"
install_gateway && fail "bootstrap failure exited 0"
grep -q "NOT LOADED" "$T/out" || fail "bootstrap failure not explained: $(< "$T/out")"
pass "installer: refused bootstrap exits non-zero"

echo "ALL TESTS PASSED (test-fleet-doctor-launchagent-plists.sh)"
