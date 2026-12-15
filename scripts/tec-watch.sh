#!/bin/bash
# tec-watch.sh - monitor TEC Guangzhou / IP-guard (OCular) agent traffic to its server
#
# Usage:
#   bash tec-watch.sh                # take ONE sample, append to logs/tec-watch-YYYYMMDD.log
#   bash tec-watch.sh --loop [SEC]   # foreground loop, sample every SEC seconds (default 60)
#   bash tec-watch.sh --summary [LOG]# summarize communication intervals from a log file
#
# What it records per sample:
#   - count of live agent processes
#   - sockets to the IP-guard server (from /etc/.OCular/ServerAddr.ini + DNS of ipgcore.iflytek.com)
#   - per-socket cumulative rxbytes/txbytes (netstat -anv) and per-process bytes (nettop)
#   - deltas vs previous sample -> whether the agent actually exchanged data with the server
#   - mtime/size of /etc/.OCular/data/AppLog.log
#
# No sudo required (netstat/nettop/stat work as a normal user).

set -u

BASE="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$BASE/logs"
mkdir -p "$LOG_DIR"
STATE="${TEC_WATCH_STATE:-$BASE/.last-sample}"
AGENT_RE='OCular|OCularApp'
SERVER_HOST='ipgcore.iflytek.com'

get_server_ips() {
  local ips="" h ip
  if [ -f /etc/.OCular/ServerAddr.ini ]; then
    for h in $(grep '^ServerIP=' /etc/.OCular/ServerAddr.ini 2>/dev/null | cut -d= -f2 | tr ',' ' '); do
      [ -z "$h" ] && continue
      ip=$(python3 -c 'import sys;print(".".join(str(b) for b in bytes.fromhex(sys.argv[1].strip())[::-1]))' "$h" 2>/dev/null)
      [ -n "$ip" ] && ips="$ips $ip"
    done
  fi
  for ip in $(dscacheutil -q host -a name "$SERVER_HOST" 2>/dev/null | awk '/^ip_address:/{print $2}'); do
    case " $ips " in *" $ip "*) ;; *) ips="$ips $ip" ;; esac
  done
  echo $ips
}

sample() {
  local IPS NOW TS PROCS PROC_CNT PID_LIST SOCK NETOUT RX TX PIN POUT SOCK_CNT EST_CNT SRV_PIDS REMOTES
  local DRX=0 DTX=0 DPIN=0 DPOUT=0 ACTIVE=0 SACTIVE=0 INIT=0 DT=0 PREV_TS PREV_RX PREV_TX PREV_IN PREV_OUT
  local LOGSIG APPLOG

  IPS="$(get_server_ips)"
  NOW="$(date +%s)"
  TS="$NOW"
  LOG="${TEC_WATCH_LOG:-$LOG_DIR/tec-watch-$(date +%Y%m%d).log}"

  # 1) live processes
  PROCS="$(pgrep -lf "$AGENT_RE" 2>/dev/null)"
  PROC_CNT="$(printf '%s\n' "$PROCS" | grep -c . )"
  PID_LIST="$(printf '%s\n' "$PROCS" | awk '{print $1}' | paste -sd, - 2>/dev/null)"

  # 2) sockets to server + cumulative byte counters
  SOCK="$(netstat -anv -p tcp 2>/dev/null | awk -v ips="$IPS" '
    BEGIN { n = split(ips, a, " "); for (i = 1; i <= n; i++) want[a[i]] = 1; }
    NR <= 2 { next }
    {
      lip = $4; fip = $5;
      sub(/\.[0-9]+$/, "", lip); sub(/\.[0-9]+$/, "", fip);
      if ((lip in want) || (fip in want)) {
        rc++;
        if ($6 == "ESTABLISHED") est++;
        if ($11 ~ /^[0-9]+$/) { pids[$11] = 1; }
        rx += $7; tx += $8;
        if (rem == "") rem = $11 "|" $4 "|" $5 "|" $6 "|" $7 "|" $8;
      }
    }
    END {
      ps = "";
      for (p in pids) { if (ps == "") ps = p; else ps = ps "," p; }
      printf "SOCK|%d|%d|%s|%d|%d|%s\n", rc + 0, est + 0, ps, rx + 0, tx + 0, rem;
    }')"

  IFS='|' read -r _ SOCK_CNT EST_CNT SRV_PIDS RX TX REMOTES <<EOF
$SOCK
EOF
  [ -z "${SOCK_CNT:-}" ] && SOCK_CNT=0
  [ -z "${EST_CNT:-}" ] && EST_CNT=0
  [ -z "${RX:-}" ] && RX=0
  [ -z "${TX:-}" ] && TX=0

  # 3) per-process cumulative bytes via nettop
  NETOUT="$(nettop -P -L 1 -n -J bytes_in,bytes_out 2>/dev/null | awk -F, '
    BEGIN {
      split("LMonitor LMonitor2 LAgent LAgentUser LSDConfig LSGTransmit LNacConfig LNacAgent OCular LVncMac LVnctransfer LWatchDog LSDHelper LSensitive LOCRHelper LArmMonitor LArmAgent LArmMonitorEx LHttpServer LWMHelper LVpnCheck LWifiCtlHelper Lrdlv3", arr, " ");
      for (i in arr) ag[arr[i]] = 1;
    }
    {
      n = $1; sub(/\.[0-9]+$/, "", n);
      if (n in ag) { bin += $2; bout += $3; }
    }
    END { printf "%d %d\n", bin + 0, bout + 0 }')"
  PIN="$(echo "$NETOUT" | awk '{print $1+0}')"
  POUT="$(echo "$NETOUT" | awk '{print $2+0}')"
  [ -z "${PIN:-}" ] && PIN=0
  [ -z "${POUT:-}" ] && POUT=0

  # 4) agent log signature
  APPLOG="$(stat -f "%m:%z" /etc/.OCular/data/AppLog.log 2>/dev/null || echo "none")"
  LOGSIG="$(echo "$APPLOG" | tr ':' '/')"

  # 5) deltas against previous sample
  if [ -f "$STATE" ]; then
    read -r PREV_TS PREV_RX PREV_TX PREV_IN PREV_OUT < "$STATE" || true
    if [ -n "${PREV_TS:-}" ]; then
      DT=$((NOW - PREV_TS))
      DRX=$((RX - PREV_RX)); [ "$DRX" -lt 0 ] && DRX=0
      DTX=$((TX - PREV_TX)); [ "$DTX" -lt 0 ] && DTX=0
      DPIN=$((PIN - PREV_IN)); [ "$DPIN" -lt 0 ] && DPIN=0
      DPOUT=$((POUT - PREV_OUT)); [ "$DPOUT" -lt 0 ] && DPOUT=0
      if [ "$DRX" -gt 0 ] || [ "$DTX" -gt 0 ]; then SACTIVE=1; fi
      if [ "$DRX" -gt 0 ] || [ "$DTX" -gt 0 ] || [ "$DPIN" -gt 0 ] || [ "$DPOUT" -gt 0 ]; then
        ACTIVE=1
      fi
    else
      INIT=1
    fi
  else
    INIT=1
  fi

  printf '%s %s %s %s %s\n' "$NOW" "$RX" "$TX" "$PIN" "$POUT" > "$STATE"

  local LINE
  LINE="$(date -r "$NOW" '+%Y-%m-%d %H:%M:%S') ts=$TS dt=$DT init=$INIT proc=$PROC_CNT srv_sock=$SOCK_CNT srv_est=$EST_CNT srv_pids=${SRV_PIDS:-none} rx=$RX tx=$TX drx=$DRX dtx=$DTX pin=$PIN pout=$POUT dpin=$DPIN dpout=$DPOUT active=$ACTIVE sactive=$SACTIVE log=$LOGSIG pids=${PID_LIST:-none}"
  printf '%s\n' "$LINE" >> "$LOG"
  printf '%s\n' "$LINE"
}

summary() {
  local file="$1"
  if [ -z "$file" ]; then
    file="$LOG_DIR/tec-watch-$(date +%Y%m%d).log"
  fi
  if [ ! -f "$file" ]; then
    echo "log not found: $file"; exit 1
  fi
  echo "Summary of $file"
  awk '
    function tok(line, key,   i, n, kv, k, v) {
      n = split(line, arr, " ");
      for (i = 1; i <= n; i++) {
        k = arr[i]; sub(/=.*/, "", k);
        if (k == key) { v = arr[i]; sub(/^[^=]*=/, "", v); return v; }
      }
      return "";
    }
    /ts=/ {
      ts = tok($0, "ts") + 0;
      hms = $2;
      drx = tok($0, "drx") + 0;
      dtx = tok($0, "dtx") + 0;
      act = tok($0, "active") + 0;
      sact = ((drx + dtx) > 0) ? 1 : 0;
      proc = tok($0, "proc");
      sock = tok($0, "srv_sock");
      n++;
      if (first_ts == 0) first_ts = ts; last_ts = ts;
      if (first_str == "") first_str = $1 " " $2;
      last_str = $1 " " $2;
      if (sact == 1) {
        a++; sumrx += drx; sumtx += dtx;
        if (prev != 0) {
          gap = ts - prev; g++; sumgap += gap;
          if (g == 1 || gap < mingap) mingap = gap;
          if (gap > maxgap) maxgap = gap;
          if (gap > 90) silent++;
          lastgaps = (lastgaps == "" ? gap : lastgaps "," gap);
          if (g <= 40) printf "  comm #%-3d %s  gap=%ss  srv_drx=%d srv_dtx=%d\n", g, hms, gap, drx, dtx;
        } else {
          printf "  comm #1   %s  (first)  srv_drx=%d srv_dtx=%d\n", hms, drx, dtx;
        }
        prev = ts;
      }
    }
    END {
      printf "\nSamples: %d   window: %s .. %s\n", n, (first_str == "" ? "-" : first_str), (last_str == "" ? "-" : last_str);
      printf "Samples with traffic: %d\n", a;
      if (g > 0) {
        printf "Observed intervals between traffic events (n=%d): min=%ss avg=%.1fs max=%ss\n", g, mingap, sumgap / g, maxgap;
        printf "Intervals >90s (silent during sampling): %d\n", silent;
        printf "Recent gaps (s): %s\n", lastgaps;
      } else {
        printf "Not enough traffic events to compute intervals yet.\n";
      }
      printf "Total server-socket delta: rx=%d bytes tx=%d bytes\n", sumrx, sumtx;
      printf "Note: sampling resolution is limited by the sample interval (60s for the LaunchAgent).\n";
    }' "$file"
}

case "${1:-}" in
  --summary)
    summary "${2:-}"
    ;;
  --loop)
    INTERVAL="${2:-60}"
    echo "Loop sampling every ${INTERVAL}s, Ctrl-C to stop. Log: $LOG_DIR/tec-watch-$(date +%Y%m%d).log"
    trap 'echo; echo "stopped"; exit 0' INT TERM
    while true; do
      sample
      sleep "$INTERVAL"
    done
    ;;
  *)
    sample
    ;;
esac
