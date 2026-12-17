#!/usr/bin/env bash
###############################################################
#  MamadGoli Server - VLESS + REALITY (Vision) installer/manager
#  Version 1.0.0  |  no domain needed, works on Ubuntu 20+ / Debian 11+
#
#  ONE-LINE INSTALL (recommended, run as root on your server):
#    bash <(curl -Ls https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh)
#
#  Usage:
#    bash mamadgoli-server.sh install     full installation
#    bash mamadgoli-server.sh add [name]  add a user
#    bash mamadgoli-server.sh remove NAME remove a user
#    bash mamadgoli-server.sh list        list users
#    bash mamadgoli-server.sh config NAME show vless:// links
#    bash mamadgoli-server.sh restart     restart xray service
#    bash mamadgoli-server.sh status      service status
#    bash mamadgoli-server.sh update      update xray-core
#    bash mamadgoli-server.sh uninstall   remove everything
#    bash mamadgoli-server.sh             interactive menu
###############################################################

MG_DIR="/etc/mamadgoli"
MG_SETTINGS="$MG_DIR/settings.json"
MG_USERS="$MG_DIR/users.tsv"
MG_SERVICE="/etc/systemd/system/mamadgoli-xray.service"
XRAY_BIN="/usr/local/bin/xray"
XRAY_CONF="/usr/local/etc/xray/config.json"
XRAY_DIR="/usr/local/etc/xray"
MG_VER="1.0.2"
# official download URL for this script (used to re-exec with sudo when
# the script itself came from a pipe or process substitution)
MG_SELF_URL="https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

msg_ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
msg_err()  { echo -e "${RED}[ERR]${NC} $*" >&2; }
msg_info() { echo -e "${CYAN}[..]${NC} $*"; }

require_root() {
  if [ "$(id -u)" != "0" ]; then
    msg_info "run with sudo..."
    # 1) script arrived via curl pipe / process substitution ($0 is not a
    #    complete readable file) -> re-download as root from the official URL
    if [ -n "$MG_SELF_URL" ] && command_exists curl; then
      exec sudo bash -c "curl -fsSL '$MG_SELF_URL' | bash -s -- $*"
    fi
    # 2) script is a real local file -> just re-exec it
    if [ -f "$0" ]; then
      exec sudo bash "$0" "$@"
    fi
    msg_err "could not re-exec with sudo - run again as root"
    exit 1
  fi
}

command_exists() { command -v "$1" >/dev/null 2>&1; }

arch_of() {
  case "$(uname -m)" in
    x86_64)  echo "64" ;;
    aarch64) echo "arm64-v8a" ;;
    armv7l)  echo "arm32-v7a" ;;
    *)       echo "64" ;;
  esac
}

fetch_ip() {
  local ip=""
  for u in "https://api.ipify.org" "https://ifconfig.me/ip" "https://icanhazip.com"; do
    ip="$(curl -fsS4 --max-time 8 "$u" 2>/dev/null | tr -d '[:space:]')"
    if [ -n "$ip" ]; then echo "$ip"; return 0; fi
  done
  echo ""
}

rand_hex() { openssl rand -hex "$1" 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-$(($1 * 2)); }

gen_uuid() {
  if command_exists uuidgen; then uuidgen | tr 'A-Z' 'a-z';
  elif command_exists cat; then cat /proc/sys/kernel/random/uuid 2>/dev/null || python3 -c "import uuid;print(uuid.uuid4())" 2>/dev/null || echo "$(rand_hex 4)-$(rand_hex 2)-4$(rand_hex 2 | cut -c2-8)-a$(rand_hex 2 | cut -c2-8)-$(rand_hex 6)";
  fi
}

json_get() {
  # json_get file key   (tiny extractor; no jq dependency required)
  python3 - "$1" "$2" <<'PYEOF' 2>/dev/null || sed -n "s/.*\"$3\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$1" | head -1
import json,sys
d=json.load(open(sys.argv[1]))
print(d.get(sys.argv[2],""))
PYEOF
}

json_get_raw() {
  python3 - "$1" "$2" <<'PYEOF' 2>/dev/null || echo ""
import json,sys
d=json.load(open(sys.argv[1]))
print(d.get(sys.argv[2],""))
PYEOF
}

###############################################################
#  users.tsv:  name <TAB> uuid <TAB> flow
###############################################################

user_add() {
  local name="${1:-user$(date +%s | tail -c 5)}"
  name="$(echo "$name" | tr -d ' \t/\\' | cut -c1-32)"
  [ -z "$name" ] && name="user$(date +%s | tail -c 5)"
  touch "$MG_USERS"
  if grep -qP "^${name}\t" "$MG_USERS"; then
    msg_err "user '$name' already exists"
    return 1
  fi
  local uuid="$(gen_uuid)"
  printf '%s\t%s\txtls-rprx-vision\n' "$name" "$uuid" >> "$MG_USERS"
  regenerate && service_restart
  msg_ok "user '$name' added"
  show_config "$name"
}

user_del() {
  local name="$1"
  [ -z "$name" ] && { msg_err "usage: remove NAME"; return 1; }
  if [ ! -f "$MG_USERS" ] || ! grep -qP "^${name}\t" "$MG_USERS"; then
    msg_err "user '$name' not found"; return 1
  fi
  grep -vP "^${name}\t" "$MG_USERS" > "$MG_USERS.tmp" && mv "$MG_USERS.tmp" "$MG_USERS"
  regenerate && service_restart
  msg_ok "user '$name' removed"
}

user_list() {
  if [ ! -s "$MG_USERS" ]; then echo "no users yet - add: mamadgoli add <name>"; return 0; fi
  echo -e "${BOLD}users:${NC}"
  local i=1
  while IFS=$'\t' read -r n u f; do
    echo -e "  $i) ${GREEN}$n${NC}   $u"
    i=$((i+1))
  done < "$MG_USERS"
}

###############################################################
#  xray config generation
###############################################################

regenerate() {
  local dest="$(json_get_raw "$MG_SETTINGS" dest)"
  local servername="$(echo "$dest" | sed 's/:[0-9]*$//')"
  local priv="$(json_get_raw "$MG_SETTINGS" privateKey)"
  local sid="$(json_get_raw "$MG_SETTINGS" shortId)"

  local clients=""
  local first=1
  while IFS=$'\t' read -r n u f; do
    [ -z "$n" ] && continue
    if [ $first -eq 1 ]; then first=0; else clients="${clients},"; fi
    clients="${clients}{\"id\":\"$u\",\"flow\":\"$f\",\"email\":\"$n\"}"
  done < "$MG_USERS"

  mkdir -p "$XRAY_DIR" /var/log/mamadgoli
  cat > "$XRAY_CONF" <<XEOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [$clients],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$dest",
          "xver": 0,
          "serverNames": ["$servername"],
          "privateKey": "$priv",
          "shortIds": ["$sid"]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": false
      }
    }
  ],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      { "type": "field", "ip": ["geoip:private"], "outboundTag": "block" }
    ]
  }
}
XEOF
  chmod 640 "$XRAY_CONF"
  msg_ok "xray config written ($XRAY_CONF)"
}

x25519_gen() {
  # generate REALITY keypair via xray binary; fallback to openssl-derived pair
  if [ -x "$XRAY_BIN" ]; then
    "$XRAY_BIN" x25519 | awk '/Private key/{print $3}' /dev/stdin
    return 0
  fi
  echo ""
}

init_settings() {
  mkdir -p "$MG_DIR"
  if [ -f "$MG_SETTINGS" ]; then return 0; fi
  local dest="www.microsoft.com:443"
  local priv pub sid
  local pair
  pair="$("$XRAY_BIN" x25519 2>/dev/null)"
  priv="$(echo "$pair" | awk '/Private key/{print $3}')"
  pub="$(echo "$pair" | awk '/Public key/{print $3}')"
  if [ -z "$priv" ] || [ -z "$pub" ]; then
    # xray missing: install first, then retry (handled by caller)
    msg_err "cannot generate REALITY keys (xray not ready)"; return 1
  fi
  sid="$(rand_hex 8)"
  cat > "$MG_SETTINGS" <<SEOF
{
  "dest": "$dest",
  "privateKey": "$priv",
  "publicKey": "$pub",
  "shortId": "$sid",
  "port": 443
}
SEOF
  chmod 600 "$MG_SETTINGS"
  msg_ok "settings created ($MG_SETTINGS)"
}

###############################################################
#  service management
###############################################################

service_install() {
  cat > "$MG_SERVICE" <<UEOF
[Unit]
Description=MamadGoli Xray Service (VLESS+REALITY)
After=network.target nss-lookup.target

[Service]
User=root
ExecStart=$XRAY_BIN run -c $XRAY_CONF
Restart=on-failure
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UEOF
  systemctl daemon-reload
  systemctl enable mamadgoli-xray >/dev/null 2>&1
}

service_restart() { systemctl restart mamadgoli-xray 2>/dev/null && msg_ok "service restarted" || msg_err "restart failed (is it installed?)"; }
service_status()  { systemctl status mamadgoli-xray --no-pager -l 2>/dev/null | head -12 || msg_err "service not installed"; }

firewall_open() {
  if command_exists ufw && ufw status 2>/dev/null | grep -qi "active"; then
    ufw allow 443/tcp >/dev/null 2>&1 && msg_ok "ufw: port 443 opened"
  elif command_exists firewall-cmd && firewall-cmd --state 2>/dev/null | grep -qi running; then
    firewall-cmd --permanent --add-port=443/tcp >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 && msg_ok "firewalld: port 443 opened"
  else
    iptables -C INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 443 -j ACCEPT 2>/dev/null && msg_ok "iptables: port 443 opened"
  fi
}

bbr_on() {
  if sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | grep -q bbr; then
    msg_ok "BBR already enabled"; return 0
  fi
  {
    echo "net.core.default_qdisc=fq"
    echo "net.ipv4.tcp_congestion_control=bbr"
  } > /etc/sysctl.d/99-mamadgoli.conf
  sysctl -p /etc/sysctl.d/99-mamadgoli.conf >/dev/null 2>&1
  sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | grep -q bbr && msg_ok "BBR enabled" || msg_info "BBR could not be enabled on this kernel"
}

###############################################################
#  manager command (/usr/local/bin/mamadgoli)
###############################################################

self_install() {
  local tgt="/usr/local/bin/mamadgoli"
  if [ -f "$0" ]; then
    cp -f "$0" "$tgt" 2>/dev/null && chmod +x "$tgt" && msg_ok "manager command installed: mamadgoli" && return 0
  fi
  if [ -n "$MG_SELF_URL" ] && command_exists curl; then
    curl -fsSL --max-time 60 "$MG_SELF_URL" -o "$tgt" 2>/dev/null && chmod +x "$tgt" && msg_ok "manager command installed: mamadgoli" && return 0
  fi
  msg_info "could not install mamadgoli command - re-download the script to manage the server"
}

###############################################################
#  install / update / uninstall
###############################################################

do_install() {
  require_root "$@"
  echo -e "${BOLD}${CYAN}MamadGoli Server installer v$MG_VER${NC}"
  msg_info "installing dependencies (curl, unzip, openssl, python3)"
  if command_exists apt-get; then
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq curl unzip openssl python3 ca-certificates >/dev/null 2>&1 || true
  elif command_exists dnf; then
    dnf install -y -q curl unzip openssl python3 ca-certificates >/dev/null 2>&1 || true
  elif command_exists yum; then
    yum install -y -q curl unzip openssl python3 ca-certificates >/dev/null 2>&1 || true
  fi
  for c in curl unzip openssl; do command_exists "$c" || { msg_err "missing: $c"; return 1; }; done

  msg_info "downloading xray-core"
  local a="$(arch_of)"
  local url="https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${a}.zip"
  curl -fsSL --max-time 120 "$url" -o /tmp/mg-xray.zip || { msg_err "download failed: $url"; return 1; }
  unzip -o -q /tmp/mg-xray.zip xray -d /tmp/mg-xray >/dev/null 2>&1 || { msg_err "unzip failed"; return 1; }
  install -m 755 /tmp/mg-xray/xray "$XRAY_BIN"
  rm -rf /tmp/mg-xray /tmp/mg-xray.zip
  msg_ok "xray installed: $("$XRAY_BIN" version | head -1 | awk '{print $2}')"

  msg_info "generating REALITY keys"
  init_settings || return 1

  msg_info "installing systemd service"
  service_install

  msg_info "writing config"
  regenerate

  msg_info "opening firewall (443/tcp)"
  firewall_open

  msg_info "enabling BBR"
  bbr_on

  if [ ! -s "$MG_USERS" ]; then
    touch "$MG_USERS"
    local uuid="$(gen_uuid)"
    printf 'main\t%s\txtls-rprx-vision\n' "$uuid" >> "$MG_USERS"
    msg_ok "first user 'main' created"
  fi
  regenerate
  service_restart
  systemctl is-active --quiet mamadgoli-xray && msg_ok "service is running" || { msg_err "service failed to start - check: journalctl -u mamadgoli-xray -n 20"; return 1; }

  self_install

  echo ""
  echo -e "${GREEN}${BOLD}installation complete${NC}"
  user_list
  echo ""
  show_config all
}

do_update() {
  require_root "$@"
  msg_info "updating xray-core"
  local a="$(arch_of)"
  curl -fsSL --max-time 120 "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${a}.zip" -o /tmp/mg-xray.zip && \
    unzip -o -q /tmp/mg-xray.zip xray -d /tmp/mg-xray && install -m 755 /tmp/mg-xray/xray "$XRAY_BIN" && rm -rf /tmp/mg-xray /tmp/mg-xray.zip
  service_restart
  msg_ok "xray version: $("$XRAY_BIN" version | head -1 | awk '{print $2}')"
}

do_uninstall() {
  require_root "$@"
  echo -e "${YELLOW}removing MamadGoli Server...${NC}"
  systemctl stop mamadgoli-xray 2>/dev/null || true
  systemctl disable mamadgoli-xray 2>/dev/null || true
  rm -f "$MG_SERVICE"; systemctl daemon-reload 2>/dev/null || true
  rm -rf "$MG_DIR" "$XRAY_DIR"
  rm -f /etc/sysctl.d/99-mamadgoli.conf
  rm -f "$XRAY_BIN" /usr/local/bin/mamadgoli
  msg_ok "removed (xray binary, configs and service)"
}

###############################################################
#  config display
###############################################################

show_config() {
  local want="${1:-all}"
  [ -f "$MG_SETTINGS" ] || { msg_err "not installed - run install first"; return 1; }
  local ip="$(json_get_raw "$MG_SETTINGS" serverIp)"
  [ -z "$ip" ] && ip="$(fetch_ip)"
  local port="$(json_get_raw "$MG_SETTINGS" port)"
  [ -z "$port" ] && port=443
  local dest="$(json_get_raw "$MG_SETTINGS" dest)"
  local sni="$(echo "$dest" | sed 's/:[0-9]*$//')"
  local pbk="$(json_get_raw "$MG_SETTINGS" publicKey)"
  local sid="$(json_get_raw "$MG_SETTINGS" shortId)"
  [ -s "$MG_USERS" ] || { echo "no users yet"; return 0; }
  echo -e "${BOLD}${CYAN}MamadGoli Server configs (VLESS+REALITY)${NC}"
  while IFS=$'\t' read -r n u f; do
    [ -z "$n" ] && continue
    if [ "$want" != "all" ] && [ "$want" != "$n" ]; then continue; fi
    local link="vless://${u}@${ip}:${port}?encryption=none&security=reality&sni=${sni}&fp=chrome&pbk=${pbk}&sid=${sid}&type=tcp&flow=${f}#MamadGoli-${n}"
    echo ""
    echo -e "${GREEN}$n${NC}:"
    echo "$link"
    if command_exists qrencode; then
      echo -e "${YELLOW}QR (scan in v2rayNG/Hiddify/Nekoray):${NC}"
      qrencode -t ANSIUTF8 "$link" 2>/dev/null || qrencode -t UTF8 "$link" 2>/dev/null || true
    fi
  done < "$MG_USERS"
  echo ""
  echo -e "${YELLOW}tip:${NC} import the link in v2rayNG / Hiddify / Nekoray / v2rayN"
  echo -e "you can also copy this link to your phone app manually."
}

save_server_ip() {
  local ip="$(fetch_ip)"
  if [ -n "$ip" ] && [ -f "$MG_SETTINGS" ]; then
    python3 - "$MG_SETTINGS" "$ip" <<'PYEOF' 2>/dev/null || return 0
import json,sys
p,ip=sys.argv[1],sys.argv[2]
d=json.load(open(p)); d["serverIp"]=ip; json.dump(d,open(p,"w"),indent=2)
PYEOF
    msg_ok "server IP detected: $ip"
  fi
}

###############################################################
#  interactive menu
###############################################################

menu() {
  while true; do
    echo ""
    echo -e "${BOLD}${CYAN}=== MamadGoli Server v$MG_VER ===${NC}"
    echo "  1) add user"
    echo "  2) remove user"
    echo "  3) user list"
    echo "  4) show configs"
    echo "  5) restart service"
    echo "  6) service status"
    echo "  7) update xray-core"
    echo "  8) uninstall"
    echo "  0) exit"
    read -r -p "choice: " ch
    case "$ch" in
      1) read -r -p "username: " un; user_add "$un" ;;
      2) user_list; read -r -p "username to remove: " un; user_del "$un" ;;
      3) user_list ;;
      4) show_config all ;;
      5) service_restart ;;
      6) service_status ;;
      7) do_update ;;
      8) read -r -p "really uninstall? (y/N): " yn; [ "$yn" = "y" ] && do_uninstall && return 0 ;;
      0) return 0 ;;
      *) msg_err "invalid choice" ;;
    esac
  done
}

case "${1:-menu}" in
  install)  do_install "$@" ;;
  add)      require_root "$@"; [ -f "$MG_SETTINGS" ] || { echo "not installed - run: bash $0 install"; exit 1; }; user_add "$2" ;;
  remove)   require_root "$@"; user_del "$2" ;;
  list)     user_list ;;
  config)   show_config "${2:-all}" ;;
  restart)  require_root "$@"; service_restart ;;
  status)   service_status ;;
  update)   do_update "$@" ;;
  uninstall) do_uninstall "$@" ;;
  menu)     require_root "$@"; [ -f "$MG_SETTINGS" ] || { echo "not installed - run: bash $0 install"; exit 1; }; save_server_ip; menu ;;
  *)        echo "unknown command: $1"; echo "usage: bash mamadgoli-server.sh install|add|remove|list|config|restart|status|update|uninstall"; exit 1 ;;
esac
