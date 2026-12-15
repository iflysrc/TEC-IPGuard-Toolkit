#!/bin/bash
# uninstall-monitor.sh - remove the tecmon LaunchAgent
set -eu
LABEL="com.tecmon.watch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -f "$PLIST"
echo "removed $LABEL"
