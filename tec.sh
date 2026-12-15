#!/bin/bash
# tec.sh - unified entry for TEC / IP-guard agent toolkit
# Usage: ./tec.sh <command> [args]
#   inspect            one-shot full inspection (saves report)
#   watch              take one traffic sample
#   loop [seconds]     foreground sampling loop (default 60)
#   summary [logfile]  summarize communication intervals
#   logs               follow today's watch log
#   install            install/refresh the 60s LaunchAgent
#   uninstall          remove the LaunchAgent
#   status             show LaunchAgent status + latest sample

set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
S="$ROOT/scripts"
UID_NUM="$(id -u)"
LABEL="com.tecmon.watch"

usage() {
  sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
}

cmd="${1:-help}"
shift || true

case "$cmd" in
  inspect)
    exec bash "$S/tec-inspect.sh"
    ;;
  watch)
    exec bash "$S/tec-watch.sh"
    ;;
  loop)
    # allow: ./tec.sh loop            -> 60s
    #        ./tec.sh loop 5          -> 5s
    if [ "${1:-}" = "5" ] || [ "${1:-}" = "--5s" ]; then
      export TEC_WATCH_LOG="${TEC_WATCH_LOG:-$ROOT/logs/tec-watch-5s-$(date +%Y%m%d).log}"
      export TEC_WATCH_STATE="${TEC_WATCH_STATE:-$ROOT/.last-sample-5s}"
      exec bash "$S/tec-watch.sh" --loop 5
    fi
    exec bash "$S/tec-watch.sh" --loop "${1:-60}"
    ;;
  summary)
    exec bash "$S/tec-watch.sh" --summary "${1:-}"
    ;;
  logs)
    L="$ROOT/logs/tec-watch-$(date +%Y%m%d).log"
    [ -f "$L" ] || { echo "no log yet: $L"; exit 0; }
    exec tail -f "$L"
    ;;
  report)
    ls -t "$ROOT/reports"/tec-report-*.txt 2>/dev/null | head -1
    ;;
  install)
    exec bash "$S/install-monitor.sh"
    ;;  uninstall)
    exec bash "$S/uninstall-monitor.sh"
    ;;
  block)
    exec sudo bash "$S/block-server.sh" "${1:-status}"
    ;;
  status)
    echo "== LaunchAgent =="
    launchctl print "gui/$UID_NUM/$LABEL" 2>/dev/null | head -14 || echo "not loaded"
    echo "== latest sample =="
    L="$ROOT/logs/tec-watch-$(date +%Y%m%d).log"
    [ -f "$L" ] && tail -1 "$L" || echo "no log yet"
    ;;
  help|-h|--help)
    usage
    ;;
  *)
    echo "unknown command: $cmd"
    echo
    usage
    exit 1
    ;;
esac
