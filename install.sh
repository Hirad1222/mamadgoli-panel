#!/usr/bin/env bash
###############################################################
#  MamadGoli Server - VLESS + REALITY (Vision) installer/manager
#  Version 2.0.0  |  no domain needed, works on Ubuntu 20+ / Debian 11+
#
#  ONE-LINE INSTALL (run as root on your server):
#    bash <(curl -Ls https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh)
#
#  After installation the interactive menu opens automatically.
#  Later, just run:  mamadgoli   (or:  mp  for quick server info)
#
#  Commands:
#    mamadgoli install     full installation (auto-opens menu)
#    mamadgoli menu        interactive menu
#    mamadgoli add NAME    add a user
#    mamadgoli remove NAME remove a user
#    mamadgoli list        list users
#    mamadgoli config NAME show vless:// links + QR
#    mamadgoli info | mp   server info (IP, port, SNI, status)
#    mamadgoli creds       show panel username & password
#    mamadgoli passreset   reset panel password
#    mamadgoli speedtest   server speed test (auto-installs tool)
#    mamadgoli restart     restart xray service
#    mamadgoli status      service status + last logs
#    mamadgoli update      update this script + xray-core
#    mamadgoli uninstall   remove everything
###############################################################

MG_DIR="${MG_DIR:-/etc/mamadgoli}"
MG_SETTINGS="${MG_SETTINGS:-$MG_DIR/settings.json}"
MG_USERS="${MG_USERS:-$MG_DIR/users.tsv}"
MG_SERVICE="${MG_SERVICE:-/etc/systemd/system/mamadgoli-xray.service}"
XRAY_BIN="${XRAY_BIN:-/usr/local/bin/xray}"
XRAY_CONF="${XRAY_CONF:-/usr/local/etc/xray/config.json}"
XRAY_DIR="${XRAY_DIR:-/usr/local/etc/xray}"
MG_VER="2.0.0"
# official download URL for this script (used for sudo re-exec and self-update)
MG_SELF_URL="https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

msg_ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
msg_err()  { echo -e "${RED}[ERR]${NC} $*" >&2; }
msg_info() { echo -e "${CYAN}[..]${NC} $*"; }

command_exists() { command -v "$1" >/dev/null 2>&1; }

require_root() {
  # MG_ALLOW_NON_ROOT=1 -> skip the root check (unprivileged containers or
  # tests where all MG_* paths are overridden to writable locations)
  if [ "${MG_ALLOW_NON_ROOT:-0}" = "1" ]; then return 0; fi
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
  # /proc uuid is always available on Linux; uuidgen/openssl as fallbacks
  if [ -r /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid; return 0; fi
  if command_exists uuidgen; then uuidgen | tr 'A-Z' 'a-z'; return 0; fi
  local a="$(rand_hex 4)" b="$(rand_hex 2)" c="$(rand_hex 2)" d="$(rand_hex 2)" e="$(rand_hex 6)"
  echo "${a:0:8}-${b:0:4}-4${c:0:3}-a${d:0:3}-${e:0:12}"
}

json_get_raw() {
  # json_get_raw file key   (tiny extractor; no jq dependency required)
  python3 - "$1" "$2" <<'PYEOF' 2>/dev/null || echo ""
import json,sys
try:
    d=json.load(open(sys.argv[1]))
    print(d.get(sys.argv[2],""))
except Exception:
    print("")
PYEOF
}

json_set() {
  # json_set file key value  (missing file -> created)
  python3 - "$1" "$2" "$3" <<'PYEOF'
import json,sys,os
p,k,v=sys.argv[1],sys.argv[2],sys.argv[3]
d={}
if os.path.exists(p):
    try: d=json.load(open(p))
    except Exception: d={}
d[k]=v
os.makedirs(os.path.dirname(p),exist_ok=True)
json.dump(d,open(p,"w"),indent=2)
PYEOF
}

###############################################################
#  users.tsv:  name <TAB> uuid <TAB> flow
###############################################################

user_exists() {
  [ -f "$MG_USERS" ] || return 1
  awk -F'\t' -v n="$1" '$1==n{f=1} END{exit f?0:1}' "$MG_USERS"
}

user_add() {
  local name="${1:-user$(date +%s | tail -c 5 | tr -d ' ')}"
  name="$(echo "$name" | tr -d ' \t/\\' | cut -c1-32)"
  [ -z "$name" ] && name="user$(date +%s | tail -c 5 | tr -d ' ')"
  touch "$MG_USERS"
  if user_exists "$name"; then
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
  if ! user_exists "$name"; then
    msg_err "user '$name' not found"; return 1
  fi
  awk -F'\t' -v n="$name" '$1!=n' "$MG_USERS" > "$MG_USERS.tmp" && mv "$MG_USERS.tmp" "$MG_USERS"
  regenerate && service_restart
  msg_ok "user '$name' removed"
}

user_list() {
  if [ ! -s "$MG_USERS" ]; then echo "no users yet - add: mamadgoli add <name>"; return 0; fi
  echo -e "${BOLD}users:${NC}"
  local i=1
  while IFS=$'\t' read -r n u f; do
    [ -z "$n" ] && continue
    echo -e "  $i) ${GREEN}$n${NC}   $u"
    i=$((i+1))
  done < "$MG_USERS"
}

###############################################################
#  xray config generation
###############################################################

regenerate() {
  [ -f "$MG_SETTINGS" ] || { msg_err "not installed - run install first"; return 1; }
  local dest="$(json_get_raw "$MG_SETTINGS" dest)"
  local servername="$(echo "$dest" | sed 's/:[0-9]*$//')"
  local priv="$(json_get_raw "$MG_SETTINGS" privateKey)"
  local sid="$(json_get_raw "$MG_SETTINGS" shortId)"
  local port="$(json_get_raw "$MG_SETTINGS" port)"
  case "$port" in ''|*[!0-9]*) port=443 ;; esac

  local clients=""
  local first=1
  if [ -s "$MG_USERS" ]; then
    while IFS=$'\t' read -r n u f; do
      [ -z "$n" ] && continue
      if [ $first -eq 1 ]; then first=0; else clients="${clients},"; fi
      clients="${clients}{\"id\":\"$u\",\"flow\":\"$f\",\"email\":\"$n\"}"
    done < "$MG_USERS"
  fi

  mkdir -p "$XRAY_DIR" /var/log/mamadgoli 2>/dev/null || true
  cat > "$XRAY_CONF" <<XEOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": ${port},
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
  msg_ok "xray config written ($XRAY_CONF, port $port)"
}

init_settings() {
  mkdir -p "$MG_DIR"
  if [ -f "$MG_SETTINGS" ]; then return 0; fi
  local dest="www.microsoft.com:443"
  local priv pub sid port
  local pair
  pair="$("$XRAY_BIN" x25519 2>/dev/null)"
  priv="$(echo "$pair" | awk '/Private key/{print $3}')"
  pub="$(echo "$pair" | awk '/Public key/{print $3}')"
  if [ -z "$priv" ] || [ -z "$pub" ]; then
    msg_err "cannot generate REALITY keys (xray not ready)"; return 1
  fi
  sid="$(rand_hex 8)"
  port="$(pick_port 443)"
  cat > "$MG_SETTINGS" <<SEOF
{
  "dest": "$dest",
  "privateKey": "$priv",
  "publicKey": "$pub",
  "shortId": "$sid",
  "port": $port,
  "adminUser": "admin",
  "adminPass": "$(rand_hex 8)"
}
SEOF
  chmod 600 "$MG_SETTINGS"
  msg_ok "settings created ($MG_SETTINGS)"
}

###############################################################
#  port / dependencies / speed test
###############################################################

pick_port() {
  # first free port among 443,2053,2083,2087,2096 (REALITY-friendly)
  local want="$1" p
  for p in 443 2053 2083 2087 2096; do
    if port_free "$p"; then echo "$p"; return 0; fi
  done
  echo "$want"   # nothing free detected (no ss/netstat?) -> caller decides
}

port_free() {
  local p="$1"
  if command_exists ss; then
    ! ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}\$"
  elif command_exists netstat; then
    ! netstat -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${p}\$"
  else
    return 0   # cannot check -> assume free
  fi
}

ensure_pkg() {
  # ensure_pkg <binary> <apt-name> [dnf/yum-name]  - auto-install if missing
  local bin="$1" aptname="$2" rpmname="${3:-$2}"
  if command_exists "$bin"; then return 0; fi
  msg_info "auto-installing missing tool: $aptname"
  if command_exists apt-get; then
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq "$aptname" >/dev/null 2>&1 || true
  elif command_exists dnf; then
    dnf install -y -q "$rpmname" >/dev/null 2>&1 || true
  elif command_exists yum; then
    yum install -y -q "$rpmname" >/dev/null 2>&1 || true
  fi
  if command_exists "$bin"; then return 0; fi
  # pip fallback for python tools
  if command_exists pip3; then
    pip3 install -q "$aptname" >/dev/null 2>&1 || true
    command_exists "$bin" && return 0
  fi
  return 1
}

speed_test() {
  if ! ensure_pkg speedtest-cli speedtest-cli speedtest-cli; then
    msg_err "could not auto-install speedtest-cli - install manually: apt install speedtest-cli"
    return 1
  fi
  msg_info "running speed test (takes ~30s)..."
  echo -e "${BOLD}--- server speed ---${NC}"
  if command_exists speedtest-cli; then
    speedtest-cli --simple 2>/dev/null || msg_err "speed test failed"
  elif command_exists speedtest; then
    speedtest --simple 2>/dev/null || speedtest --accept-license --accept-gdpr 2>/dev/null || msg_err "speed test failed"
  else
    msg_err "speedtest binary not found after install"
  fi
}

###############################################################
#  panel credentials
###############################################################

show_creds() {
  [ -f "$MG_SETTINGS" ] || { msg_err "not installed - run install first"; return 1; }
  local u="$(json_get_raw "$MG_SETTINGS" adminUser)"
  local p="$(json_get_raw "$MG_SETTINGS" adminPass)"
  [ -z "$u" ] && u="admin"
  [ -z "$p" ] && p="(not set)"
  echo -e "${BOLD}panel credentials:${NC}"
  echo -e "  username: ${GREEN}$u${NC}"
  echo -e "  password: ${GREEN}$p${NC}"
}

reset_pass() {
  [ -f "$MG_SETTINGS" ] || { msg_err "not installed - run install first"; return 1; }
  local np="$(rand_hex 8)"
  [ -z "$np" ] && np="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  json_set "$MG_SETTINGS" adminPass "$np"
  msg_ok "panel password reset"
  show_creds
}

###############################################################
#  server info  (the "mp" tool)
###############################################################

show_info() {
  [ -f "$MG_SETTINGS" ] || { msg_err "not installed - run install first"; return 1; }
  local ip="$(json_get_raw "$MG_SETTINGS" serverIp)"
  [ -z "$ip" ] && { ip="$(fetch_ip)"; [ -n "$ip" ] && json_set "$MG_SETTINGS" serverIp "$ip"; }
  [ -z "$ip" ] && ip="(unknown)"
  local port="$(json_get_raw "$MG_SETTINGS" port)"
  case "$port" in ''|*[!0-9]*) port=443 ;; esac
  local dest="$(json_get_raw "$MG_SETTINGS" dest)"
  local st="inactive"; systemctl is-active --quiet mamadgoli-xray 2>/dev/null && st="running"
  local xv="(not installed)"; [ -x "$XRAY_BIN" ] && xv="$("$XRAY_BIN" version 2>/dev/null | head -1 | awk '{print $2}')"
  local nu=0; [ -s "$MG_USERS" ] && nu="$(grep -c . "$MG_USERS")"
  echo -e "${BOLD}${CYAN}=== MamadGoli server info ===${NC}"
  echo -e "  IP address   : ${GREEN}$ip${NC}"
  echo -e "  port         : ${GREEN}$port${NC}  (tcp)"
  echo -e "  protocol     : VLESS + REALITY (Vision)"
  echo -e "  SNI (dest)   : $dest"
  echo -e "  service      : $st"
  echo -e "  xray         : $xv"
  echo -e "  users        : $nu"
  echo -e "  quick link   : vless://<uuid>@${ip}:${port}  (full links: mamadgoli config)"
}

save_server_ip() {
  local ip="$(fetch_ip)"
  if [ -n "$ip" ] && [ -f "$MG_SETTINGS" ]; then
    json_set "$MG_SETTINGS" serverIp "$ip"
    msg_ok "server IP detected: $ip"
  fi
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

service_status() {
  systemctl status mamadgoli-xray --no-pager -l 2>/dev/null | head -12 || msg_err "service not installed"
}

service_logs() {
  echo -e "${BOLD}last 15 log lines:${NC}"
  journalctl -u mamadgoli-xray -n 15 --no-pager 2>/dev/null || msg_err "journal unavailable"
}

firewall_open() {
  local port="${1:-443}"
  if command_exists ufw && ufw status 2>/dev/null | grep -qi "active"; then
    ufw allow "$port"/tcp >/dev/null 2>&1 && msg_ok "ufw: port $port opened"
  elif command_exists firewall-cmd && firewall-cmd --state 2>/dev/null | grep -qi running; then
    firewall-cmd --permanent --add-port="$port"/tcp >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 && msg_ok "firewalld: port $port opened"
  else
    if command_exists iptables; then
      if iptables -C INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null; then
        msg_ok "iptables: port $port already open"
      elif iptables -I INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null; then
        msg_ok "iptables: port $port opened"
      else
        msg_info "could not modify iptables (check hosting firewall)"
      fi
    fi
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
#  install / update / uninstall
###############################################################

self_install() {
  local tgt="/usr/local/bin/mamadgoli"
  if [ -f "$0" ]; then
    cp -f "$0" "$tgt" 2>/dev/null && chmod +x "$tgt" && msg_ok "manager command installed: mamadgoli" && { printf '#!/usr/bin/env bash\nexec /usr/local/bin/mamadgoli info\n' > /usr/local/bin/mp; chmod +x /usr/local/bin/mp; msg_ok "quick info command installed: mp"; return 0; }
  fi
  if [ -n "$MG_SELF_URL" ] && command_exists curl; then
    curl -fsSL --max-time 60 "$MG_SELF_URL" -o "$tgt" 2>/dev/null && chmod +x "$tgt" && msg_ok "manager command installed: mamadgoli" && { printf '#!/usr/bin/env bash\nexec /usr/local/bin/mamadgoli info\n' > /usr/local/bin/mp; chmod +x /usr/local/bin/mp; msg_ok "quick info command installed: mp"; return 0; }
  fi
  msg_info "could not install mamadgoli command - re-download the script to manage the server"
}

xray_install() {
  local a="$(arch_of)"
  local url="https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${a}.zip"
  curl -fsSL --max-time 120 "$url" -o /tmp/mg-xray.zip || { msg_err "download failed: $url"; return 1; }
  unzip -o -q /tmp/mg-xray.zip xray -d /tmp/mg-xray >/dev/null 2>&1 || { msg_err "unzip failed"; return 1; }
  install -m 755 /tmp/mg-xray/xray "$XRAY_BIN"
  rm -rf /tmp/mg-xray /tmp/mg-xray.zip
  msg_ok "xray installed: $("$XRAY_BIN" version 2>/dev/null | head -1 | awk '{print $2}')"
}

do_install() {
  require_root "$@"
  echo -e "${BOLD}${CYAN}MamadGoli Server installer v$MG_VER${NC}"
  msg_info "auto-installing dependencies (curl, unzip, openssl, python3, qrencode)"
  local miss=0 pk bin pkg
  for pk in "curl:curl" "unzip:unzip" "openssl:openssl" "python3:python3"; do
    bin="${pk%%:*}"; pkg="${pk##*:}"
    ensure_pkg "$bin" "$pkg" "$pkg" >/dev/null 2>&1 || true
    command_exists "$bin" || { msg_err "missing tool: $bin (install manually)"; miss=1; }
  done
  ensure_pkg qrencode qrencode qrencode >/dev/null 2>&1 || true   # optional: QR in terminal
  [ $miss -eq 1 ] && return 1

  msg_info "downloading xray-core"
  xray_install || return 1

  msg_info "generating REALITY keys"
  init_settings || return 1

  msg_info "installing systemd service"
  service_install

  msg_info "writing config"
  regenerate

  local port="$(json_get_raw "$MG_SETTINGS" port)"
  case "$port" in ''|*[!0-9]*) port=443 ;; esac
  msg_info "opening firewall (port $port/tcp)"
  firewall_open "$port"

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

  save_server_ip
  self_install

  echo ""
  echo -e "${GREEN}${BOLD}installation complete${NC}"
  show_info
  echo ""
  show_creds
  echo ""
  show_config all
  # auto-open the menu when running interactively
  if [ -t 0 ]; then
    echo ""
    msg_info "opening management menu..."
    sleep 1
    menu
  fi
}

do_update() {
  require_root "$@"
  msg_info "updating MamadGoli script (self-update from GitHub)"
  local tmp="/tmp/mg-selfupdate.$$"
  if curl -fsSL --max-time 60 "$MG_SELF_URL" -o "$tmp" 2>/dev/null && grep -q "MamadGoli Server" "$tmp"; then
    local nv="$(grep -m1 '^MG_VER=' "$tmp" | cut -d'"' -f2)"
    local tgt="/usr/local/bin/mamadgoli"
    [ -f "$0" ] && [ "$0" != "bash" ] && tgt="$0"
    install -m 755 "$tmp" "$tgt"
    rm -f "$tmp"
    msg_ok "script updated: $MG_VER -> ${nv:-latest}"
  else
    msg_err "self-update download failed (script kept as-is)"
  fi
  msg_info "updating xray-core"
  xray_install || true
  service_restart
  msg_ok "update done - run 'mamadgoli' again to use the new version"
}

do_uninstall() {
  require_root "$@"
  echo -e "${YELLOW}removing MamadGoli Server...${NC}"
  systemctl stop mamadgoli-xray 2>/dev/null || true
  systemctl disable mamadgoli-xray 2>/dev/null || true
  rm -f "$MG_SERVICE"; systemctl daemon-reload 2>/dev/null || true
  rm -rf "$MG_DIR" "$XRAY_DIR"
  rm -f /etc/sysctl.d/99-mamadgoli.conf
  rm -f "$XRAY_BIN" /usr/local/bin/mamadgoli /usr/local/bin/mp
  msg_ok "removed (xray binary, configs and service)"
}

###############################################################
#  config display
###############################################################

show_config() {
  local want="${1:-all}"
  [ -f "$MG_SETTINGS" ] || { msg_err "not installed - run install first"; return 1; }
  local ip="$(json_get_raw "$MG_SETTINGS" serverIp)"
  [ -z "$ip" ] && { ip="$(fetch_ip)"; [ -n "$ip" ] && json_set "$MG_SETTINGS" serverIp "$ip"; }
  [ -z "$ip" ] && ip="SERVER_IP"
  local port="$(json_get_raw "$MG_SETTINGS" port)"
  case "$port" in ''|*[!0-9]*) port=443 ;; esac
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
}

###############################################################
#  interactive menu
###############################################################

menu() {
  while true; do
    echo ""
    echo -e "${BOLD}${CYAN}=== MamadGoli Server v$MG_VER ===${NC}"
    echo "  1)  add user"
    echo "  2)  remove user"
    echo "  3)  user list"
    echo "  4)  show configs + QR"
    echo "  5)  server info - IP, port, status (mp)"
    echo "  6)  show panel username & password"
    echo "  7)  reset panel password"
    echo "  8)  speed test (auto-install)"
    echo "  9)  restart service"
    echo "  10) service status + logs"
    echo "  11) update (script + xray-core)"
    echo "  12) uninstall"
    echo "  0)  exit"
    read -r -p "choice: " ch
    case "$ch" in
      1) read -r -p "username: " un; user_add "$un" ;;
      2) user_list; read -r -p "username to remove: " un; user_del "$un" ;;
      3) user_list ;;
      4) show_config all ;;
      5) show_info ;;
      6) show_creds ;;
      7) reset_pass ;;
      8) speed_test ;;
      9) service_restart ;;
      10) service_status; echo ""; service_logs ;;
      11) do_update ;;
      12) read -r -p "really uninstall? (y/N): " yn; [ "$yn" = "y" ] && { do_uninstall; return 0; } ;;
      0) return 0 ;;
      *) msg_err "invalid choice" ;;
    esac
  done
}

# when the file is sourced (tests / library use), do not run the CLI dispatch
if [ "${BASH_SOURCE[0]:-}" != "$0" ]; then
  MG_SOURCED=1
else
  case "${1:-menu}" in
    install)   do_install "$@" ;;
    menu)      require_root "$@"; [ -f "$MG_SETTINGS" ] || { echo "not installed - run: bash $0 install"; exit 1; }; save_server_ip; menu ;;
    add)       require_root "$@"; [ -f "$MG_SETTINGS" ] || { echo "not installed - run: bash $0 install"; exit 1; }; user_add "$2" ;;
    remove)    require_root "$@"; user_del "$2" ;;
    list)      user_list ;;
    config)    show_config "${2:-all}" ;;
    info|mp)   show_info ;;
    creds)     show_creds ;;
    passreset) require_root "$@"; reset_pass ;;
    speedtest) speed_test ;;
    restart)   require_root "$@"; service_restart ;;
    status)    service_status ;;
    logs)      service_logs ;;
    update)    do_update "$@" ;;
    uninstall) do_uninstall "$@" ;;
    *)         echo "unknown command: $1"; echo "usage: mamadgoli install|menu|add|remove|list|config|info|creds|passreset|speedtest|restart|status|logs|update|uninstall"; exit 1 ;;
  esac
fi
