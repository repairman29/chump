#!/usr/bin/env bash
# scripts/ci/test-scoreboard-dark-watcher-install.sh — INFRA-8108 AC4
#
# scoreboard-dark-watcher.sh + its functional test shipped in #5711 but had
# no installer and no REQUIRED_DAEMONS entry, so the watcher never actually
# ran on any host -- the exact "scoreboard went blind and nobody noticed"
# failure INFRA-8108 was filed to catch. This proves the installer exists,
# is syntactically clean, and is registered so chump-fleet-bootstrap.sh will
# actually install it.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

WATCHER="$REPO_ROOT/scripts/coord/scoreboard-dark-watcher.sh"
INSTALLER="$REPO_ROOT/scripts/setup/install-scoreboard-dark-watcher-launchd.sh"
BOOTSTRAP="$REPO_ROOT/scripts/setup/chump-fleet-bootstrap.sh"

pass() { echo "  ✓ $*"; }
fail() { echo "  ✗ $*" >&2; exit 1; }

echo "=== test-scoreboard-dark-watcher-install.sh (INFRA-8108 AC4) ==="

[[ -f "$WATCHER" ]] || fail "watcher script missing: $WATCHER"
[[ -x "$WATCHER" ]] || fail "watcher script not executable: $WATCHER"
bash -n "$WATCHER" || fail "watcher bash -n failed"
pass "watcher script present, executable, syntax clean"

[[ -f "$INSTALLER" ]] || fail "installer missing: $INSTALLER"
[[ -x "$INSTALLER" ]] || fail "installer not executable: $INSTALLER"
bash -n "$INSTALLER" || fail "installer bash -n failed"
grep -q "scoreboard-dark-watcher.sh" "$INSTALLER" \
    || fail "installer does not reference scoreboard-dark-watcher.sh"
pass "installer present, executable, syntax clean, references watcher script"

[[ -f "$BOOTSTRAP" ]] || fail "bootstrap script missing: $BOOTSTRAP"
grep -qF "com.chump.scoreboard-dark-watcher|scripts/setup/install-scoreboard-dark-watcher-launchd.sh" "$BOOTSTRAP" \
    || fail "scoreboard-dark-watcher not registered in REQUIRED_DAEMONS -- will never auto-install"
pass "scoreboard-dark-watcher registered in REQUIRED_DAEMONS"

echo "=== all scoreboard-dark-watcher install tests passed ==="
