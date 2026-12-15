#!/usr/bin/env bash
# install-scoreboard-dark-watcher-launchd.sh — INFRA-8108 AC4
#
# Installs scripts/coord/scoreboard-dark-watcher.sh on a cadence (launchd
# agent on macOS, cron job on Linux) so it actually self-alarms instead of
# sitting on disk, callable-but-never-called. Mirrors
# install-inventory-rebuild-cadence.sh (RESILIENT-220).
#
# Root cause this closes: the watcher script + its CI test shipped in #5711
# but no installer and no REQUIRED_DAEMONS entry existed, so the scoreboard
# could go dark for days on every host without anything noticing — the exact
# failure mode INFRA-8108 was filed to catch.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd))"
DAEMON_SCRIPT="$REPO_ROOT/scripts/coord/scoreboard-dark-watcher.sh"
INTERVAL_MIN="${CHUMP_SCOREBOARD_DARK_CADENCE_MIN:-60}"

[[ -f "$DAEMON_SCRIPT" ]] || { echo "ERROR: $DAEMON_SCRIPT not found" >&2; exit 1; }
chmod +x "$DAEMON_SCRIPT" 2>/dev/null || true

if [[ "$(uname)" == "Darwin" ]]; then
    LABEL="com.chump.scoreboard-dark-watcher"
    PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.chump/logs"
    cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>${DAEMON_SCRIPT}</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${REPO_ROOT}</string>
    <key>StartInterval</key>
    <integer>$((INTERVAL_MIN * 60))</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>StandardOutPath</key>
    <string>${HOME}/.chump/logs/scoreboard-dark-watcher.out</string>
    <key>StandardErrorPath</key>
    <string>${HOME}/.chump/logs/scoreboard-dark-watcher.err</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/usr/local/bin:/usr/bin:/bin</string>
        <key>CHUMP_AMBIENT_PATH</key>
        <string>${REPO_ROOT}/.chump-locks/ambient.jsonl</string>
    </dict>
</dict>
</plist>
PLISTEOF
    launchctl unload "$PLIST" 2>/dev/null || true
    launchctl load -w "$PLIST"
    echo "[install-scoreboard-dark-watcher] launchd agent loaded: ${LABEL} (every ${INTERVAL_MIN}m)"
else
    CRON_LINE="*/${INTERVAL_MIN} * * * * cd $REPO_ROOT && CHUMP_AMBIENT_PATH=$REPO_ROOT/.chump-locks/ambient.jsonl bash scripts/coord/scoreboard-dark-watcher.sh >> $REPO_ROOT/.chump-locks/scoreboard-dark-watcher.log 2>&1"
    ( crontab -l 2>/dev/null | grep -v 'scoreboard-dark-watcher.sh'; echo "$CRON_LINE" ) | crontab -
    echo "[install-scoreboard-dark-watcher] cron job installed (every ${INTERVAL_MIN}m)"
fi
