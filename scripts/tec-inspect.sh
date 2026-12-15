#!/bin/bash
# tec-inspect.sh - one-shot inspection of TEC Guangzhou / IP-guard (OCular) agent on macOS
# Usage: bash tec-inspect.sh
# Output: stdout + reports/tec-report-<timestamp>.txt
# Notes: no sudo required for most sections; optional sudo sections are skipped when unavailable.

set -u

BASE="$(cd "$(dirname "$0")/.." && pwd)"
REPORT_DIR="$BASE/reports"
mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/tec-report-$(date +%Y%m%d-%H%M%S).txt"

AGENT_REGEX='OCular|OCularApp'
SVC_RE='teclink|tec\.|ocular'
SERVER_HOST='ipgcore.iflytek.com'

exec > >(tee "$REPORT") 2>&1
trap 'printf "\n[i] Report saved to: %s\n" "$REPORT"' EXIT

line() { printf '\n========== %s ==========\n' "$1"; }

printf 'TEC / IP-guard agent inspection\n'
printf 'Time  : %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
printf 'Host  : %s  user=%s  uid=%s\n' "$(hostname)" "$(id -un)" "$(id -u)"
printf 'macOS : %s (%s)\n' "$(sw_vers -productVersion 2>/dev/null)" "$(uname -m)"

line "1. Package receipt and binaries"
pkgutil --pkg-info com.tec.pkg.agent 2>&1 | sed 's/^/  /'
for p in /usr/local/.OCular /usr/local/OCularApp /usr/local/.TecAgentStaple; do
  if [ -e "$p" ]; then echo "  present: $p"; else echo "  absent : $p"; fi
done
if [ -d /usr/local/.OCular/OCular.app ]; then
  codesign -dv /usr/local/.OCular/OCular.app 2>&1 | grep -E 'Identifier|TeamIdentifier|Timestamp' | sed 's/^/  /'
fi

line "2. launchd - system domain"
launchctl print system 2>/dev/null | grep -iE "$SVC_RE" | sed 's/^/  /'
echo "--- print-disabled system ---"
launchctl print-disabled system 2>/dev/null | grep -iE "$SVC_RE" | sed 's/^/  /'
for svc in com.teclink.LMonitor com.teclink.LArmMonitor; do
  echo "--- print system/$svc (head 25) ---"
  launchctl print "system/$svc" 2>&1 | head -25 | sed 's/^/  /'
done

line "3. launchd - user gui domain"
UID_NUM="$(id -u)"
launchctl print "gui/$UID_NUM" 2>/dev/null | grep -iE "$SVC_RE" | sed 's/^/  /'
echo "--- print-disabled gui ---"
launchctl print-disabled "gui/$UID_NUM" 2>/dev/null | grep -iE "$SVC_RE" | sed 's/^/  /'
for svc in com.TEC.LSDHelper com.teclink.LSDHelper com.teclink.agentuser.peruser com.teclink.agentuser.prelogin; do
  printf '  gui/%s: ' "$svc"
  launchctl print "gui/$UID_NUM/$svc" 2>&1 | head -1
done

line "4. Launch plists on disk"
ls -la /Library/LaunchDaemons /Library/LaunchAgents "$HOME/Library/LaunchAgents" 2>/dev/null \
  | grep -iE 'teclink|tec\.|ocular' | sed 's/^/  /'
for f in /Library/LaunchDaemons/com.teclink.*.plist /Library/LaunchAgents/com.teclink.*.plist /Library/LaunchAgents/com.TEC.*.plist; do
  [ -f "$f" ] || continue
  echo "--- $f"
  plutil -p "$f" 2>/dev/null | sed 's/^/  /'
done

line "5. Background Task Management (Login Items and Extensions)"
if command -v sfltool >/dev/null 2>&1; then
  sfltool dumpbtm 2>/dev/null | grep -iB4 -A12 'TEC Guangzhou\|teclink\|OCular' | sed 's/^/  /'
else
  echo "  sfltool not available"
fi

line "6. Running processes (PID / PPID / user / start)"
ps -axo pid,ppid,user,stat,lstart,command 2>/dev/null | grep -iE "$AGENT_REGEX" | grep -v 'grep -iE' | sed 's/^/  /'
echo "--- pgrep ---"
pgrep -lf "$AGENT_REGEX" 2>/dev/null | sed 's/^/  /'

line "7. Network: config, DNS and sockets to server"
if [ -f /etc/.OCular/ServerAddr.ini ]; then
  echo "--- /etc/.OCular/ServerAddr.ini ---"
  sed 's/^/  /' /etc/.OCular/ServerAddr.ini
  echo "--- decoded IPs (hex is little-endian) ---"
  grep '^ServerIP=' /etc/.OCular/ServerAddr.ini 2>/dev/null | cut -d= -f2 | tr ',' '\n' | while read -r h; do
    [ -n "$h" ] && python3 -c 'import sys;h=sys.argv[1].strip();print("  "+h+" -> "+".".join(str(b) for b in bytes.fromhex(h)[::-1]))' "$h" 2>/dev/null
  done
fi
echo "--- DNS $SERVER_HOST ---"
dscacheutil -q host -a name "$SERVER_HOST" 2>/dev/null | sed 's/^/  /'
echo "--- sockets to server IPs (netstat -anv -p tcp) ---"
netstat -anv -p tcp 2>/dev/null | awk '
  NR <= 2 { next }
  {
    lip=$4; fip=$5; sub(/\.[0-9]+$/, "", lip); sub(/\.[0-9]+$/, "", fip);
    if (lip=="10.0.24.49" || fip=="10.0.24.49" || lip=="117.48.148.119" || fip=="117.48.148.119")
      printf "  pid=%s local=%s remote=%s state=%s rxbytes=%s txbytes=%s\n", $11, $4, $5, $6, $7, $8;
  }'
echo "--- lsof (needs root, may be empty) ---"
lsof -nP -iTCP 2>/dev/null | grep -iE "$AGENT_REGEX" | sed 's/^/  /' || true

line "8. Agent logs under /etc/.OCular (mtime / size)"
for f in /etc/.OCular/Agent.xml /etc/.OCular/ServerAddr.ini /etc/.OCular/LastConnectBack.xml /etc/.OCular/SDCfg_run.xml \
         /etc/.OCular/data/AppLog.log /etc/.OCular/data/BasicLog.log /etc/.OCular/data/PolicyLog.log; do
  [ -f "$f" ] && stat -f "  %Sm  %z bytes  %N" -t "%Y-%m-%d %H:%M:%S" "$f"
done

line "9. System extensions and kernel extensions"
systemextensionsctl list 2>&1 | sed 's/^/  /'
echo "--- loaded kexts matching LSDEfs/tec ---"
kmutil showloaded 2>/dev/null | grep -iE 'LSDEfs|teclink|tec' | sed 's/^/  /' || true
echo "--- Finder extension (pluginkit) ---"
pluginkit -m -v 2>/dev/null | grep -iE 'teclink|LSDHelper|FinderSync' | sed 's/^/  /' || true

line "10. TCC privacy grants (needs sudo; skipped if no non-interactive sudo)"
if sudo -n true 2>/dev/null; then
  sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
    "select service,client,auth_value from access where client like '%tec%' or client like '%OCular%' or client like '%teclink%';" 2>&1 | sed 's/^/  /'
  sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" \
    "select service,client,auth_value from access where client like '%tec%' or client like '%OCular%' or client like '%teclink%';" 2>&1 | sed 's/^/  /'
else
  echo "  skipped (no passwordless sudo). Run manually with sudo if needed:"
  echo "  sudo sqlite3 '/Library/Application Support/com.apple.TCC/TCC.db' \"select service,client,auth_value from access where client like '%teclink%' or client like '%tec%';\""
fi

line "End of report"
