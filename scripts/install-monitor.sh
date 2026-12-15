#!/bin/bash
# install-monitor.sh - install a user LaunchAgent that runs tec-watch.sh every 60 seconds
# Usage: bash install-monitor.sh
# Does NOT need sudo (writes to ~/Library/LaunchAgents and gui/$(id -u) domain).

set -eu
BASE="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="com.tecmon.watch"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"
mkdir -p "$HOME/Library/LaunchAgents" "$BASE/logs"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$BASE/scripts/tec-watch.sh</string>
  </array>
  <key>StartInterval</key>
  <integer>60</integer>
  <key>RunAtLoad</key>
  <true/>
  <key>Nice</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>$BASE/logs/launchd.out.log</string>
  <key>StandardErrorPath</key>
  <string>$BASE/logs/launchd.err.log</string>
</dict>
</plist>
EOF

plutil -lint "$PLIST"
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
if launchctl bootstrap "gui/$UID_NUM" "$PLIST" 2>/dev/null; then
  launchctl enable "gui/$UID_NUM/$LABEL" 2>/dev/null || true
  echo "installed and started: $PLIST"
  launchctl print "gui/$UID_NUM/$LABEL" 2>/dev/null | head -12 || true
else
  echo "plist written to: $PLIST"
  echo "bootstrap failed in this environment (sandbox). Please run this script from Terminal, or:"
  echo "  launchctl bootstrap gui/$(id -u) \"$PLIST\""
  exit 1
fi
