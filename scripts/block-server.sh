#!/bin/bash
# block-server.sh - block outbound traffic from this Mac to the IP-guard server (Plan A: pf)
#
# Usage (must run as root):
#   sudo bash block-server.sh install     # create pf anchor, enable pf, block server IPs, persist via LaunchDaemon
#   sudo bash block-server.sh status      # show pf status, rules and live connections to the server
#   sudo bash block-server.sh uninstall   # full rollback: remove LaunchDaemon, restore pf.conf, delete anchor, flush
#
# Blocked targets: 10.0.24.49 (ipgcore.iflytek.com), 117.48.148.119 (backup ServerMultiIP)
# No process matching: pf blocks ALL apps contacting these two IPs (all ports/protos outbound).
# Reversible: original pf.conf is backed up to /etc/pf.conf.ipgblock.bak on first install.

set -u

ANCHOR_DIR="/etc/pf.anchors"
ANCHOR="$ANCHOR_DIR/com.user.ipgblock"
PF="/etc/pf.conf"
BAK="/etc/pf.conf.ipgblock.bak"
META="/etc/pf.anchors/.com.user.ipgblock.meta"
LABEL="com.user.ipgblock"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
SERVER_IPS="10.0.24.49 117.48.148.119"
SERVER_HOST="ipgcore.iflytek.com"

if [ "$(id -u)" -ne 0 ]; then
  echo "[!] must run as root. Use: sudo bash $0 ${1:-install}"
  exit 1
fi

say()  { printf '%s\n' "$*"; }
ok()   { printf '[ok] %s\n' "$*"; }
warn() { printf '[warn] %s\n' "$*"; }
die()  { printf '[error] %s\n' "$*" >&2; exit 1; }

pf_enabled() {
  pfctl -s info 2>/dev/null | grep -q 'Status: Enabled'
}

kill_states() {
  # NOTE: "pfctl -k HOST" kills states ORIGINATING from HOST. For outbound
  # connections we need "-k <local-ip> -k <server-ip>" (kill between the pair).
  local ip iface src l
  for ip in $SERVER_IPS; do
    iface=$(route -n get "$ip" 2>/dev/null | awk '/interface:/{print $2}')
    src=""
    [ -n "$iface" ] && src=$(ipconfig getifaddr "$iface" 2>/dev/null)
    [ -n "$src" ] && pfctl -k "$src" -k "$ip" >/dev/null 2>&1 || true
    # also kill using the local address of any live socket to this IP
    for l in $(netstat -anv -p tcp 2>/dev/null | awk -v target="$ip" '
        NR > 2 { f=$5; sub(/\.[0-9]+$/, "", f);
                 if (f == target) { loc=$4; sub(/\.[0-9]+$/, "", loc); print loc } }' | sort -u); do
      pfctl -k "$l" -k "$ip" >/dev/null 2>&1 || true
    done
  done
  ok "killed existing states for: $SERVER_IPS"
}

show_status() {
  say "== files =="
  for f in "$ANCHOR" "$BAK" "$META" "$PLIST"; do
    if [ -e "$f" ]; then ls -l "$f"; else say "absent: $f"; fi
  done
  say
  say "== pf status =="
  pfctl -s info 2>/dev/null | grep -E 'Status:' || true
  say "== ipg rules =="
  say "-- main ruleset reference --"
  pfctl -sr 2>/dev/null | grep -iE 'ipgblock|ipg_servers' || say "(none)"
  say "-- rules inside anchor com.user.ipgblock --"
  pfctl -a com.user.ipgblock -sr 2>/dev/null || say "(none)"
  say "-- table ipg_servers --"
  pfctl -a com.user.ipgblock -t ipg_servers -T show 2>/dev/null || say "(none)"
  say "-- block counters --"
  pfctl -a com.user.ipgblock -vsr 2>/dev/null | grep -E 'block drop|State' || say "(no counters yet)"
  say "== anchor reference in /etc/pf.conf =="
  grep -n 'ipgblock' "$PF" 2>/dev/null || say "(none)"
  say "== DNS $SERVER_HOST =="
  dscacheutil -q host -a name "$SERVER_HOST" 2>/dev/null | grep ip_address || say "(no answer)"
  say "== live sockets to server IPs =="
  netstat -anv -p tcp 2>/dev/null | awk '
    NR <= 2 { next }
    {
      fip=$5; sub(/\.[0-9]+$/, "", fip);
      lip=$4; sub(/\.[0-9]+$/, "", lip);
      if (fip=="10.0.24.49" || fip=="117.48.148.119" || lip=="10.0.24.49" || lip=="117.48.148.119")
        printf "  pid=%s local=%s remote=%s state=%s\n", $11, $4, $5, $6;
    }' || true
  say "== lsof =="
  lsof -nP -i @10.0.24.49 -i @117.48.148.119 2>/dev/null || say "(no connection)"
}

do_install() {
  mkdir -p "$ANCHOR_DIR"

  # 1) remember whether pf was originally disabled (for rollback decision)
  if [ ! -f "$META" ]; then
    if pf_enabled; then echo "orig=enabled" > "$META"; else echo "orig=disabled" > "$META"; fi
  fi

  # 2) backup pf.conf once (keep the pre-toolkit original)
  if [ ! -f "$BAK" ]; then
    cp -p "$PF" "$BAK" || die "cannot backup $PF"
    ok "backed up $PF -> $BAK"
  else
    ok "backup already exists: $BAK"
  fi

  # 3) anchor rule file
  cat > "$ANCHOR" <<'EOF'
table <ipg_servers> persist { 10.0.24.49, 117.48.148.119 }
block drop out quick proto { tcp udp icmp } from any to <ipg_servers>
EOF
  chmod 644 "$ANCHOR"
  ok "wrote $ANCHOR"

  # 4) hook anchor into pf.conf (idempotent)
  if ! grep -q 'com.user.ipgblock' "$PF"; then
    printf '\nanchor "com.user.ipgblock"\nload anchor "com.user.ipgblock" from "/etc/pf.anchors/com.user.ipgblock"\n' >> "$PF"
    ok "appended anchor reference to $PF"
  else
    ok "anchor reference already present in $PF"
  fi

  # 5) syntax check; restore backup on failure
  if ! pfctl -n -f "$PF" >/dev/null 2>&1; then
    warn "pfctl syntax check failed, restoring $BAK"
    cp -p "$BAK" "$PF"
    rm -f "$ANCHOR"
    die "invalid pf.conf; install aborted"
  fi
  ok "pfctl syntax check passed"

  # 6) enable pf and load rules
  pfctl -E >/dev/null 2>&1 || true
  pfctl -f "$PF" || die "pfctl -f $PF failed"
  ok "pf enabled and rules loaded"

  # 7) kill existing established connections to the server
  kill_states

  # 8) LaunchDaemon for persistence across reboot
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>/sbin/pfctl -E; /sbin/pfctl -f /etc/pf.conf</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict></plist>
EOF
  chown root:wheel "$PLIST"
  chmod 644 "$PLIST"
  launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true
  if launchctl bootstrap system "$PLIST" >/dev/null 2>&1; then
    ok "persistent LaunchDaemon installed: $PLIST"
  else
    warn "could not bootstrap $LABEL (rules are active now but may not persist after reboot)"
  fi

  say
  say "================ STATUS ================"
  show_status
  say "========================================"
  say "Rollback: sudo bash $0 uninstall"
}

do_uninstall() {
  local orig="disabled"

  # 1) remove LaunchDaemon
  launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true
  rm -f "$PLIST"
  ok "removed LaunchDaemon $LABEL"

  # 2) read original pf state saved at install
  if [ -f "$META" ]; then
    orig="$(sed -n 's/^orig=//p' "$META" | head -1)"
  fi

  # 3) restore pf.conf from backup
  if [ -f "$BAK" ]; then
    cp -p "$BAK" "$PF" || die "cannot restore $PF"
    ok "restored $PF from $BAK"
    rm -f "$BAK"
  else
    # fallback: strip our lines
    if [ -f "$PF" ]; then
      python3 - "$PF" <<'PY'
import sys
p=sys.argv[1]
s=open(p).read()
lines=s.splitlines(True)
out=[]
skip_next=False
for ln in lines:
    if skip_next:
        skip_next=False
        if 'com.user.ipgblock' in ln:
            continue
    if 'anchor "com.user.ipgblock"' in ln:
        skip_next=True
        continue
    if 'load anchor "com.user.ipgblock"' in ln:
        continue
    out.append(ln)
open(p,'w').write(''.join(out))
PY
      ok "removed ipgblock lines from $PF (no backup found)"
    fi
  fi

  # 4) delete anchor file and meta
  rm -f "$ANCHOR" "$META"
  ok "removed $ANCHOR"

  # 5) reload pf.conf and flush states
  pfctl -f "$PF" >/dev/null 2>&1 || warn "pfctl -f $PF failed"
  ok "pf.conf reloaded"

  # 6) restore pf enabled state (if it was disabled before install, disable again)
  if [ "$orig" = "disabled" ]; then
    pfctl -d >/dev/null 2>&1 || true
    ok "pf disabled again (matches pre-install state)"
  else
    pfctl -E >/dev/null 2>&1 || true
    ok "pf left enabled (matches pre-install state)"
  fi

  say
  say "== verify =="
  if pfctl -sr 2>/dev/null | grep -qi ipg_servers; then
    warn "ipg_servers rule still present in active ruleset:"
    pfctl -sr | grep -i ipg_servers
  else
    ok "no ipg_servers rule in active ruleset"
  fi
  say "rollback complete; run 'sudo bash $0 status' to inspect"
}

show_status_wrapper() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "[!] status uses root-only pfctl/lsof output; run with sudo for full view"
  fi
  show_status
}

cmd="${1:-status}"
case "$cmd" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  status)    show_status_wrapper ;;
  -h|--help|help)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  *)
    echo "unknown command: $cmd"
    echo "usage: sudo bash $0 install|status|uninstall"
    exit 1
    ;;
esac
