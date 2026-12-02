#!/usr/bin/env bash
# =============================================================================
# proxy-setup.sh - all-in-one proxy server setup (Ubuntu 22.04/24.04/26.04, Debian 12/13)
#
#   1) Xray (main)       VLESS + REALITY / TLS (own domain) / Cloudflare CDN + ECH
#                        selectable: SNI, security, VLESS Encryption, network (raw/XHTTP)
#   2) Hysteria2 (backup) QUIC, optional Salamander obfuscation + port hopping
#   +  Server tuning     optional IPv6 disable, CAKE speed cap (default 27mbit), BBR
#   +  WARP outbound     send some/all server egress through Cloudflare WARP
#
# Every profile exports: vless/hysteria2 link, QR code (PNG + terminal),
# Clash Meta (mihomo) YAML, sing-box JSON (where the protocol is supported) and
# an Xray client JSON. An all-in-one Clash/sing-box profile with automatic
# fallback between every enabled profile is also generated.
#
# Usage (as root):
#   bash proxy-setup.sh            interactive menu (arrow keys / w s / numbers, Enter)
#   bash proxy-setup.sh update     update OS packages + Xray/Hysteria/Caddy
#   bash proxy-setup.sh show       print every saved client config + QR
#   bash proxy-setup.sh backup     save settings to /root/proxy-setup-backup-*.tar.gz
#   bash proxy-setup.sh restore F  restore settings from F and reinstall everything
#
# Settings live in /etc/proxy-setup, client files in /root/proxy-configs.
# Credentials are KEPT between runs (choose "Regenerate keys" to rotate them),
# so after a server rebuild + restore your clients only need the new IP
# (or nothing at all for the Cloudflare CDN profile - just update the DNS A record).
# =============================================================================

set -o pipefail
umask 022

SCRIPT_VERSION="2.0"
STATE=/etc/proxy-setup
OUT=/root/proxy-configs
XCONF=/usr/local/etc/xray/config.json
SITE_DIR=/var/www/proxy-site
CADDYFILE=/etc/caddy/Caddyfile
HY_DIR=/etc/hysteria
HY_CONF=$HY_DIR/config.yaml
WARPDIR=$STATE/warp
ECH_DEFAULT="cloudflare-ech.com+https://dns.alidns.com/dns-query"
# Cloudflare-hosted "optimized" entry domains (from 3x-setup). Used as extra entry points.
CDN_ALT_ADDRS="www.shopify.com time.is japan.com pubs.acs.org"
CF_HTTPS_PORTS="8443 2053 2083 2087 2096"
FINGERPRINTS="chrome firefox safari edge ios android random"

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a NEEDRESTART_SUSPEND=1

# ----------------------------------------------------------------------------- ui
if [ -t 1 ]; then
  C_0=$'\e[0m'; C_B=$'\e[1;36m'; C_Y=$'\e[1;33m'; C_R=$'\e[1;31m'; C_G=$'\e[1;32m'
  C_M=$'\e[1;35m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'; C_BOX=$'\e[38;5;240m'
  C_SEL=$'\e[1;30;46m'
else
  C_0=; C_B=; C_Y=; C_R=; C_G=; C_M=; C_BOLD=; C_DIM=; C_BOX=; C_SEL=
fi
trap 'printf "\e[?25h"' EXIT

say()  { printf '%s▸%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '%s✔%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s▲%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()  { printf '%s✖%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
pause() {
  if [ -t 0 ]; then
    echo
    printf '%s────────────────────────────────────────────────────────%s\n' "$C_BOX" "$C_0"
    printf '%s  Press any key to continue...%s' "$C_DIM" "$C_0"
    IFS= read -rsn1 _; echo
  fi
}

_repeat() { local c=$1 n=$2 s=""; [ "$n" -le 0 ] && return; printf -v s '%*s' "$n" ''; printf '%s' "${s// /$c}"; }

_dot() { # _dot 1|0 label
  if [ "$1" = 1 ]; then printf '%s●%s %s' "$C_G" "$C_0" "$2"
  else printf '%s○%s %s%s%s' "$C_DIM" "$C_0" "$C_DIM" "$2" "$C_0"; fi
}

draw_banner() {
  local bw=$1 ip=${SERVER_IP:-$(get_ip)} u
  u=$(user_count 2>/dev/null || echo 1)
  local d_lbl="direct" c_lbl="cdn" h_lbl="hy2" w_lbl="warp" t_lbl="tune"
  [ "${D_ENABLED:-0}" = 1 ] && d_lbl="direct:${D_SECURITY}/$(d_net)"
  [ "${C_ENABLED:-0}" = 1 ] && c_lbl="cdn:${C_MODE:-origin}"
  [ "${H_ENABLED:-0}" = 1 ] && h_lbl="hy2:${H_PORT}"
  [ "${W_ENABLED:-0}" = 1 ] && w_lbl="warp:${W_MODE}"
  [ "${T_APPLIED:-0}" = 1 ] && t_lbl="cap:${T_BW}"

  local p1="  proxy-setup v${SCRIPT_VERSION}   IP: ${ip}   Users: ${u}"
  local p2="  ● ${d_lbl}   ● ${c_lbl}   ● ${h_lbl}   ● ${w_lbl}   ● ${t_lbl}"
  local pad1=$(( bw - 2 - ${#p1} )); [ $pad1 -lt 0 ] && pad1=0
  local pad2=$(( bw - 2 - ${#p2} )); [ $pad2 -lt 0 ] && pad2=0

  printf '%s╭%s╮%s\n' "$C_BOX" "$(_repeat '─' $((bw-2)))" "$C_0"
  printf '%s│%s  %sproxy-setup%s %sv%s%s   %sIP:%s %s%s%s   %sUsers:%s %s%*s%s│%s\n' \
    "$C_BOX" "$C_0" "$C_B" "$C_0" "$C_DIM" "$SCRIPT_VERSION" "$C_0" \
    "$C_DIM" "$C_0" "$C_BOLD" "$ip" "$C_0" "$C_DIM" "$C_0" "$u" "$pad1" "" "$C_BOX" "$C_0"
  printf '%s│%s  %s   %s   %s   %s   %s%*s%s│%s\n' "$C_BOX" "$C_0" \
    "$(_dot "${D_ENABLED:-0}" "$d_lbl")" \
    "$(_dot "${C_ENABLED:-0}" "$c_lbl")" \
    "$(_dot "${H_ENABLED:-0}" "$h_lbl")" \
    "$(_dot "${W_ENABLED:-0}" "$w_lbl")" \
    "$(_dot "${T_APPLIED:-0}" "$t_lbl")" \
    "$pad2" "" "$C_BOX" "$C_0"
  printf '%s╰%s╯%s\n' "$C_BOX" "$(_repeat '─' $((bw-2)))" "$C_0"
}

# menu "Title" default_index "option 1" "option 2" ...   -> result (0-based) in $MENU
# Keys: Up/Down, w/s, k/j, number = jump, Enter = select, q/Esc = last item (Back/Exit).
menu() {
  local title=$1 sel=${2:-0}; shift 2
  local -a opts=("$@"); local n=${#opts[@]} i key rest first=1 cols bw inner txt pad t tfill
  cols=$(tput cols 2>/dev/null || echo 86)
  bw=$(( cols - 2 )); [ $bw -gt 84 ] && bw=84; [ $bw -lt 60 ] && bw=60
  inner=$(( bw - 12 ))
  [ "$sel" -ge "$n" ] && sel=0
  if [ ! -t 0 ] || [ ! -t 1 ]; then
    echo; echo "$title"
    for i in "${!opts[@]}"; do printf '  %d) %s\n' $((i+1)) "${opts[$i]}"; done
    while :; do
      read -r -p "Select [1-$n] (default $((sel+1))): " key || exit 1
      if [ -z "$key" ]; then MENU=$sel; return; fi
      if [[ $key =~ ^[0-9]+$ ]] && [ "$key" -ge 1 ] && [ "$key" -le "$n" ]; then MENU=$((key-1)); return; fi
    done
  fi
  printf '\e[?25l\e[2J\e[H'
  draw_banner "$bw"
  echo
  t=${title:0:$((bw-6))}
  tfill=$(( bw - 5 - ${#t} )); [ $tfill -lt 0 ] && tfill=0
  printf '%s╭─ %s%s%s %s╮%s\n' "$C_BOX" "$C_BOLD" "$t" "$C_BOX" "$(_repeat '─' "$tfill")" "$C_0"
  while :; do
    [ $first -eq 0 ] && printf '\e[%dA' $((n + 2))
    first=0
    for i in "${!opts[@]}"; do
      txt=${opts[$i]:0:$inner}
      pad=$(( inner - ${#txt} ))
      printf '\r\e[2K%s│%s ' "$C_BOX" "$C_0"
      if [ "$i" -eq "$sel" ]; then
        printf '%s ▸ %2d. %s%*s %s' "$C_SEL" $((i+1)) "$txt" "$pad" "" "$C_0"
      elif [[ $txt == '>> '* ]]; then
        printf '   %s%2d.%s %s%s%s%*s ' "$C_DIM" $((i+1)) "$C_0" "$C_G" "$txt" "$C_0" "$pad" ""
      elif [ "$txt" = "Back" ] || [ "$txt" = "Exit" ] || [ "$txt" = "Cancel" ]; then
        printf '   %s%2d. %s%s%*s ' "$C_DIM" $((i+1)) "$txt" "$C_0" "$pad" ""
      else
        printf '   %s%2d.%s %s%*s ' "$C_DIM" $((i+1)) "$C_0" "$txt" "$pad" ""
      fi
      printf ' %s│%s\n' "$C_BOX" "$C_0"
    done
    local hint="↑↓/ws move · Enter select · 1-9 jump · q back"
    local htxt=${hint:0:$((bw-4))}
    local hpad=$(( bw - 4 - ${#htxt} )); [ $hpad -lt 0 ] && hpad=0
    printf '\r\e[2K%s├%s┤%s\n' "$C_BOX" "$(_repeat '─' $((bw-2)))" "$C_0"
    printf '\r\e[2K%s│%s %s%s%*s%s %s│%s\n' "$C_BOX" "$C_0" "$C_DIM" "$htxt" "$hpad" "" "$C_0" "$C_BOX" "$C_0"
    printf '\r\e[2K%s╰%s╯%s' "$C_BOX" "$(_repeat '─' $((bw-2)))" "$C_0"
    IFS= read -rsn1 key
    case "$key" in
      $'\e')
        rest=; IFS= read -rsn2 -t 0.05 rest || true
        case "$rest" in
          '[A'|'OA') sel=$(( (sel - 1 + n) % n )) ;;
          '[B'|'OB') sel=$(( (sel + 1) % n )) ;;
          '') MENU=$((n-1)); break ;;
        esac ;;
      w|W|k|K) sel=$(( (sel - 1 + n) % n )) ;;
      s|S|j|J) sel=$(( (sel + 1) % n )) ;;
      '') MENU=$sel; break ;;
      q|Q) MENU=$((n-1)); break ;;
      [1-9]) [ "$key" -le "$n" ] && sel=$((key-1)) ;;
      0) sel=$((n-1)) ;;
    esac
  done
  echo; printf '\e[?25h'
}

# pick "Title" current_value value1 value2 ...  -> chosen value in $PICK
pick() {
  local title=$1 cur=$2; shift 2
  local -a vals=("$@"); local i def=0
  for i in "${!vals[@]}"; do [ "${vals[$i]}" = "$cur" ] && def=$i; done
  menu "$title" "$def" "${vals[@]}"
  PICK=${vals[$MENU]}
}

# ask "Prompt" "default" -> $ANS (pre-filled, editable)
ask() {
  ANS=
  echo
  if [ -t 0 ]; then read -e -r -p "${C_B}›${C_0} $1: " -i "$2" ANS
  else read -r -p "$1 [$2]: " ANS; ANS=${ANS:-$2}; fi
}
confirm() {
  local a
  read -r -p "${C_Y}?${C_0} $1 ${C_DIM}[y/N]${C_0}: " a
  [[ $a =~ ^[Yy] ]]
}

# run a function in a subshell with errexit; errors return to the menu instead of killing it
run_step() { ( set -e; "$@" ); local rc=$?; [ $rc -ne 0 ] && warn "Step failed (exit $rc)."; return $rc; }

# --------------------------------------------------------------------------- state
save_env() { # save_env file VAR...
  local f=$1 v; shift
  mkdir -p "$STATE"; chmod 700 "$STATE"
  { for v in "$@"; do printf '%s=%q\n' "$v" "${!v}"; done; } > "$f.tmp"
  chmod 600 "$f.tmp"; mv "$f.tmp" "$f"
}
load_env() { [ -f "$1" ] && . "$1"; return 0; }

D_VARS="D_ENABLED D_SECURITY D_SNI D_TARGET D_XVER D_DOMAIN D_NETWORK D_ENC D_FP D_PORT D_XMODE D_XMUX D_MAXDIFF D_PATH D_UUID D_PRIV D_PUB D_SID D_DEC D_ENCSTR D_ENC_KIND D_LOCALPORT"
C_VARS="C_ENABLED C_MODE C_DOMAIN C_PORT C_TOKEN C_TUNNEL_PORT C_ECH C_ECHCFG C_ADDR C_ENC C_FP C_XMODE C_XMUX C_PATH C_UUID C_DEC C_ENCSTR C_ENC_KIND C_LOCALPORT"
H_VARS="H_ENABLED H_PORT H_HOP H_HOP_RANGE H_OBFS H_OBFS_PASS H_PASS H_TLS H_DOMAIN H_EMAIL H_SNI H_MASQ_TYPE H_MASQ H_SNIFF H_UP H_DOWN H_PIN H_PUBPIN"
W_VARS="W_ENABLED W_MODE W_DOMAINS"
T_VARS="T_APPLIED T_IPV6_OFF T_BW T_BBR T_NTP T_SWAP"
USERS_FILE=$STATE/users.tsv
WARP_SOCKS_PORT=10810
XMUX_JSON='{"xPaddingBytes":"100-1000","xmux":{"maxConcurrency":"16-32","cMaxReuseTimes":"64-128","hMaxRequestTimes":"800-900","hMaxReusableSecs":"1800-3000"}}'

defaults() {
  D_ENABLED=0 D_SECURITY=reality D_SNI=www.microsoft.com D_TARGET="" D_XVER=0 D_DOMAIN="" D_NETWORK=tcp D_ENC=none
  D_FP=chrome D_PORT=443 D_XMODE=auto D_XMUX=on D_MAXDIFF=60000 D_PATH="" D_UUID="" D_PRIV="" D_PUB="" D_SID="" D_DEC="" D_ENCSTR="" D_ENC_KIND="" D_LOCALPORT=10443
  C_ENABLED=0 C_MODE=origin C_DOMAIN="" C_PORT=8443 C_TOKEN="" C_TUNNEL_PORT=8088 C_ECH=on C_ECHCFG=$ECH_DEFAULT C_ADDR=cloudflare-ech.com C_ENC=x25519
  C_FP=chrome C_XMODE=auto C_XMUX=on C_PATH="" C_UUID="" C_DEC="" C_ENCSTR="" C_ENC_KIND="" C_LOCALPORT=10444
  H_ENABLED=0 H_PORT=443 H_HOP=off H_HOP_RANGE=20000-50000 H_OBFS=off H_OBFS_PASS="" H_PASS="" H_TLS=selfsigned H_DOMAIN="" H_EMAIL="" H_SNI=www.bing.com
  H_MASQ_TYPE=proxy H_MASQ=https://www.bing.com H_SNIFF=on H_UP="" H_DOWN="" H_PIN="" H_PUBPIN=""
  W_ENABLED=0 W_MODE=domains W_DOMAINS="openai.com chatgpt.com"
  T_APPLIED=0 T_IPV6_OFF=yes T_BW=27mbit T_BBR=yes T_NTP=yes T_SWAP=off
}
load_all() {
  defaults
  load_env "$STATE/direct.env"; load_env "$STATE/cdn.env"; load_env "$STATE/hy2.env"
  load_env "$STATE/warp.env"; load_env "$STATE/tune.env"
}
save_direct() { save_env "$STATE/direct.env" $D_VARS; }
save_cdn()    { save_env "$STATE/cdn.env" $C_VARS; }
save_hy2()    { save_env "$STATE/hy2.env" $H_VARS; }
save_warp()   { save_env "$STATE/warp.env" $W_VARS; }
save_tune()   { save_env "$STATE/tune.env" $T_VARS; }

# ---- multi-user helpers ($STATE/users.tsv: name<TAB>uuid<TAB>hy2pass) --------
gen_uuid() {
  if command -v xray >/dev/null 2>&1; then xray uuid
  elif [ -r /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid
  else python3 -c 'import uuid; print(uuid.uuid4())'; fi
}
ensure_users() {
  mkdir -p "$STATE"
  if [ ! -s "$USERS_FILE" ]; then
    local u=${D_UUID:-${C_UUID:-$(gen_uuid)}} p=${H_PASS:-$(rand_pass 24)}
    printf 'default\t%s\t%s\n' "$u" "$p" > "$USERS_FILE"
    chmod 600 "$USERS_FILE"
  fi
}
sync_default_user() { # keep default row in sync if credentials were generated/rotated
  ensure_users
  local def_u def_p u p
  IFS=$'\t' read -r _ def_u def_p < "$USERS_FILE"
  u=${D_UUID:-${C_UUID:-$def_u}}
  p=${H_PASS:-$def_p}
  awk -F'\t' -v OFS='\t' -v u="$u" -v p="$p" 'NR==1{$2=u;$3=p}1' "$USERS_FILE" > "$USERS_FILE.tmp"
  chmod 600 "$USERS_FILE.tmp"; mv "$USERS_FILE.tmp" "$USERS_FILE"
}
user_count() { ensure_users; awk 'NF>=3{c++} END{print c+0}' "$USERS_FILE"; }
xray_clients_json() { # xray_clients_json flow -> JSON array
  local flow=$1
  ensure_users
  jq -Rn --arg flow "$flow" '[inputs | select(length>0) | split("\t") | select(length>=2) | ({id: .[1], email: .[0]} + (if $flow != "" then {flow: $flow} else {} end))]' < "$USERS_FILE"
}

# ------------------------------------------------------------------------- helpers
uri() { jq -rn --arg s "$1" '$s|@uri'; }
rand_hex() { openssl rand -hex "$1"; }
rand_pass() { openssl rand -base64 24 | tr -d '/+=' | cut -c1-"${1:-24}"; }
get_iface() { ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}'; }
valid_domain() { [[ $1 =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]]; }

SERVER_IP=
get_ip() {
  [ -n "$SERVER_IP" ] && { echo "$SERVER_IP"; return; }
  SERVER_IP=$(curl -4 -s --max-time 8 https://api.ipify.org || curl -4 -s --max-time 8 https://ifconfig.me || true)
  [[ $SERVER_IP =~ ^[0-9.]+$ ]] || SERVER_IP=$(hostname -I | awk '{print $1}')
  echo "$SERVER_IP"
}

open_port() { # open_port 443/tcp
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 22/tcp >/dev/null; ufw allow "$1" >/dev/null && echo "ufw: allowed $1"
  fi
}

port_busy() { # port_busy 443 tcp  -> prints owning process if something else listens
  local flag=-t; [ "$2" = udp ] && flag=-u
  ss -Hlnp $flag "sport = :$1" 2>/dev/null | grep -o 'users:(("[^"]*"' | head -n1 | cut -d'"' -f2
}

need_root() { [ "$(id -u)" -eq 0 ] || die "Please run as root (use: sudo -i)"; }

check_os() {
  [ -f /etc/os-release ] || die "Unsupported OS"
  . /etc/os-release
  case "$ID" in ubuntu|debian) ;; *) warn "Tested on Ubuntu/Debian only (found: $ID)";; esac
  command -v systemctl >/dev/null || die "systemd is required"
}

# ============================================================================
#  SYSTEM UPDATE
# ============================================================================
BASE_PKGS="curl wget jq openssl ca-certificates qrencode iproute2 iptables unzip tar gnupg cron
 debian-keyring debian-archive-keyring apt-transport-https dnsutils lsof socat"

do_system_update() {
  say "Refreshing package lists"
  apt-get update -y
  say "Upgrading ALL packages (full-upgrade) - fresh images often ship with old tools"
  apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
  say "Installing / updating required tools"
  # shellcheck disable=SC2086
  apt-get install -y $BASE_PKGS || apt-get install -y curl wget jq openssl ca-certificates qrencode iproute2 iptables unzip tar gnupg
  apt-get -y autoremove --purge
  apt-get -y clean
  if command -v xray >/dev/null 2>&1; then
    say "Updating Xray core + geodata"
    bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
    systemctl restart xray 2>/dev/null || true
  fi
  if command -v hysteria >/dev/null 2>&1; then
    say "Updating Hysteria2"
    bash <(curl -fsSL https://get.hy2.sh/)
    systemctl restart hysteria-server 2>/dev/null || true
  fi
  mkdir -p "$STATE"; date +%s > "$STATE/.last-update"
  ok "System is up to date"
  if [ -t 0 ] && ! command -v fastfetch >/dev/null 2>&1; then
    if confirm "Install fastfetch (system info tool)?"; then
      install_fastfetch
    fi
  fi
  if [ -t 0 ] && ! command -v micro >/dev/null 2>&1; then
    if confirm "Install micro editor (modern alternative to nano)?"; then
      install_micro
    fi
  fi
  if [ -f /var/run/reboot-required ]; then
    warn "A reboot is required (new kernel/libc). Re-run this script after the reboot."
    if [ -t 0 ] && confirm "Reboot now?"; then reboot; fi
  fi
}

install_fastfetch() {
  say "Installing / updating fastfetch"
  local arch tmp url
  case "$(uname -m)" in
    x86_64|amd64)  arch=amd64 ;;
    aarch64|arm64) arch=aarch64 ;;
    armv7l)        arch=armv7l ;;
    riscv64)       arch=riscv64 ;;
    ppc64le)       arch=ppc64le ;;
    s390x)         arch=s390x ;;
    *)             arch="" ;;
  esac

  # 1) Try native distro package manager when fastfetch is in its repositories
  if command -v apt-get >/dev/null 2>&1 && apt-cache show fastfetch >/dev/null 2>&1; then
    apt-get install -y fastfetch && { ok "fastfetch ready: $(fastfetch --version)"; return 0; }
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y fastfetch && { ok "fastfetch ready: $(fastfetch --version)"; return 0; }
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm --needed fastfetch && { ok "fastfetch ready: $(fastfetch --version)"; return 0; }
  elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive install fastfetch && { ok "fastfetch ready: $(fastfetch --version)"; return 0; }
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache fastfetch && { ok "fastfetch ready: $(fastfetch --version)"; return 0; }
  fi

  # 2) Fallback: official GitHub release (works on Ubuntu 22.04/24.04, Debian 12, and any other Linux distro)
  [ -n "$arch" ] || die "Unsupported architecture for fastfetch binary: $(uname -m)"
  tmp=$(mktemp -d)
  if command -v dpkg >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    url="https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-${arch}.deb"
    say "Downloading $url"
    if curl -fL -o "$tmp/fastfetch.deb" "$url"; then
      apt-get install -y "$tmp/fastfetch.deb" || { dpkg -i "$tmp/fastfetch.deb"; apt-get install -f -y; }
      rm -rf "$tmp"
      ok "fastfetch ready: $(fastfetch --version)"
      return 0
    fi
  fi

  url="https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-${arch}.tar.gz"
  say "Downloading $url"
  curl -fL -o "$tmp/fastfetch.tar.gz" "$url" || { rm -rf "$tmp"; die "Failed to download fastfetch from GitHub"; }
  tar xzf "$tmp/fastfetch.tar.gz" -C "$tmp"
  local dir="$tmp/fastfetch-linux-${arch}"
  install -m 755 "$dir/usr/bin/fastfetch" /usr/local/bin/fastfetch
  [ -f "$dir/usr/bin/flashfetch" ] && install -m 755 "$dir/usr/bin/flashfetch" /usr/local/bin/flashfetch
  if [ -d "$dir/usr/share/fastfetch" ]; then
    mkdir -p /usr/local/share/fastfetch
    cp -r "$dir/usr/share/fastfetch/." /usr/local/share/fastfetch/
  fi
  rm -rf "$tmp"
  command -v fastfetch >/dev/null 2>&1 || die "fastfetch installation failed"
  ok "fastfetch ready: $(fastfetch --version)"
}

install_micro() {
  say "Installing / updating micro editor"
  local tmp
  # 1) Try native distro package manager when micro is in its repositories
  if command -v apt-get >/dev/null 2>&1 && apt-cache show micro >/dev/null 2>&1; then
    apt-get install -y micro && { ok "micro ready: $(micro --version | head -n1)"; return 0; }
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y micro && { ok "micro ready: $(micro --version | head -n1)"; return 0; }
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm --needed micro && { ok "micro ready: $(micro --version | head -n1)"; return 0; }
  elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive install micro && { ok "micro ready: $(micro --version | head -n1)"; return 0; }
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache micro && { ok "micro ready: $(micro --version | head -n1)"; return 0; }
  fi

  # 2) Fallback: official installer (https://getmic.ro -> /usr/local/bin/micro)
  tmp=$(mktemp -d)
  ( cd "$tmp" && curl -fsSL https://getmic.ro | sh ) || { rm -rf "$tmp"; die "Failed to install micro"; }
  install -m 755 "$tmp/micro" /usr/local/bin/micro
  rm -rf "$tmp"
  command -v micro >/dev/null 2>&1 || die "micro installation failed"
  ok "micro ready: $(micro --version | head -n1)"
}

ensure_base() {
  local p missing=
  for p in curl jq openssl qrencode ip iptables unzip; do command -v "$p" >/dev/null 2>&1 || missing=1; done
  if [ -n "$missing" ]; then
    apt-get update -y
    apt-get install -y curl jq openssl ca-certificates qrencode iproute2 iptables unzip tar gnupg
  fi
}

# ============================================================================
#  INSTALLERS
# ============================================================================
install_xray() {
  if ! command -v xray >/dev/null 2>&1; then
    say "Installing Xray"
    bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
  fi
  command -v xray >/dev/null 2>&1 || die "Xray installation failed"
}

install_caddy() {
  command -v caddy >/dev/null 2>&1 && return 0
  say "Installing Caddy (official repo)"
  apt-get install -y debian-keyring debian-archive-keyring apt-transport-https gnupg curl
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
  chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -y
  apt-get install -y caddy
}

install_hysteria() {
  if ! command -v hysteria >/dev/null 2>&1; then
    say "Installing Hysteria2"
    bash <(curl -fsSL https://get.hy2.sh/)
  fi
  command -v hysteria >/dev/null 2>&1 || die "Hysteria2 installation failed"
}

# ============================================================================
#  KEY GENERATION
# ============================================================================
# gen_vlessenc x25519|mlkem768 [random]  -> sets VENC_DEC VENC_ENC
gen_vlessenc() {
  local kind=$1 look=${2:-native} hdr out block
  [ "$kind" = mlkem768 ] && hdr="ML-KEM-768" || hdr="X25519"
  out=$(xray vlessenc) || die "xray vlessenc failed (Xray too old? update it)"
  block=$(printf '%s\n' "$out" | awk -v k="$hdr" 'index($0,"Authentication:")==1{on=(index($0,k)>0)} on')
  VENC_DEC=$(printf '%s\n' "$block" | sed -n 's/.*"decryption": *"\([^"]*\)".*/\1/p' | head -n1)
  VENC_ENC=$(printf '%s\n' "$block" | sed -n 's/.*"encryption": *"\([^"]*\)".*/\1/p' | head -n1)
  [ -n "$VENC_DEC" ] && [ -n "$VENC_ENC" ] || { echo "$out"; die "Could not parse 'xray vlessenc' output"; }
  if [ "$look" = random ]; then
    VENC_DEC=${VENC_DEC/.native./.random.}; VENC_ENC=${VENC_ENC/.native./.random.}
  fi
}

gen_reality_keys() {
  local keys
  keys=$(xray x25519)
  D_PRIV=$(printf '%s\n' "$keys" | grep -i 'private' | awk '{print $NF}')
  D_PUB=$(printf '%s\n' "$keys" | grep -iE 'public|password' | head -n1 | awk '{print $NF}')
  [ -n "$D_PRIV" ] && [ -n "$D_PUB" ] || { echo "$keys"; die "Could not parse x25519 output"; }
  D_SID=$(rand_hex 8)
}

# fill in any missing credential for the direct profile
direct_creds() {
  local force=${1:-0} look=native
  ensure_users
  if [ -z "$D_UUID" ]; then D_UUID=$(awk -F'\t' 'NR==1{print $2}' "$USERS_FILE"); fi
  [ -z "$D_UUID" ] || [ "$force" = 1 ] && D_UUID=$(xray uuid)
  [ -z "$D_PATH" ] || [ "$force" = 1 ] && D_PATH="/$(rand_hex 6)"
  if [ "$D_SECURITY" = reality ] && { [ -z "$D_PRIV" ] || [ "$force" = 1 ]; }; then gen_reality_keys; fi
  [ "$D_SECURITY" = none ] && look=random
  if [ "$D_ENC" != none ]; then
    if [ -z "$D_DEC" ] || [ "$force" = 1 ] || [ "$D_ENC_KIND" != "$D_ENC-$look" ]; then
      gen_vlessenc "$D_ENC" "$look"; D_DEC=$VENC_DEC; D_ENCSTR=$VENC_ENC; D_ENC_KIND="$D_ENC-$look"
    fi
  fi
  sync_default_user
}
cdn_creds() {
  local force=${1:-0}
  ensure_users
  if [ -z "$C_UUID" ]; then C_UUID=$(awk -F'\t' 'NR==1{print $2}' "$USERS_FILE"); fi
  [ -z "$C_UUID" ] || [ "$force" = 1 ] && C_UUID=$(xray uuid)
  [ -z "$C_PATH" ] || [ "$force" = 1 ] && C_PATH="/$(rand_hex 6)"
  if [ "$C_ENC" != none ]; then
    if [ -z "$C_DEC" ] || [ "$force" = 1 ] || [ "$C_ENC_KIND" != "$C_ENC" ]; then
      gen_vlessenc "$C_ENC"; C_DEC=$VENC_DEC; C_ENCSTR=$VENC_ENC; C_ENC_KIND=$C_ENC
    fi
  fi
  sync_default_user
}

# flow: Vision on raw TCP always; on XHTTP only together with VLESS Encryption
d_flow() { if [ "$D_NETWORK" = tcp ] || [ "$D_ENC" != none ]; then echo xtls-rprx-vision; fi; }
c_flow() { if [ "$C_ENC" != none ]; then echo xtls-rprx-vision; fi; }
d_net()  { [ "$D_SECURITY" = tls ] && echo xhttp || echo "$D_NETWORK"; }
d_dec()  { [ "$D_ENC" != none ] && echo "$D_DEC" || echo none; }
d_encs() { [ "$D_ENC" != none ] && echo "$D_ENCSTR" || echo none; }
c_dec()  { [ "$C_ENC" != none ] && echo "$C_DEC" || echo none; }
c_encs() { [ "$C_ENC" != none ] && echo "$C_ENCSTR" || echo none; }

d_target() {
  local t=${D_TARGET:-$D_SNI:443}
  [[ $t == unix:* ]] && t=${t#unix:}
  if [[ $t == /* ]]; then echo "$t"; return; fi
  [[ $t == 0.0.0.0:* ]] && t="127.0.0.1:${t#0.0.0.0:}"
  [[ $t == *:* ]] || t="$t:443"
  echo "$t"
}

check_reality_dest() {
  local target=$1 sni=$2 chk
  if [[ $target == /* ]]; then
    [ -S "$target" ] || warn "Unix socket $target does not exist yet"
    return 0
  fi
  if [ "${D_XVER:-0}" -gt 0 ]; then
    say "Skipping direct openssl check on $target (PROXY protocol xver=$D_XVER enabled)"
    return 0
  fi
  say "Checking REALITY target $target (SNI $sni, TLS 1.3 + h2)"
  chk=$(timeout 10 openssl s_client -connect "$target" -servername "$sni" -tls1_3 -alpn h2 </dev/null 2>/dev/null || true)
  echo "$chk" | grep -q "TLSv1.3" || warn "$target (SNI $sni) may not support TLS 1.3 - pick another target/SNI."
  echo "$chk" | grep -qi "ALPN protocol: h2" || warn "$target (SNI $sni) may not support h2 - pick another target/SNI."
}

# ============================================================================
#  XRAY SERVER CONFIG (built from all enabled profiles + WARP)
# ============================================================================
build_xray_config() { # writes to $1
  local out=$1 inb='[]' obj net freedom_ds=UseIPv4 dclients cclients
  local sniff='{"enabled":true,"destOverride":["http","tls","quic"],"routeOnly":true}'

  if [ "$D_ENABLED" = 1 ]; then
    net=$(d_net)
    dclients=$(xray_clients_json "$(d_flow)")
    obj=$(jq -n --argjson clients "$dclients" --arg dec "$(d_dec)" --arg net "$net" \
      --arg sec "$D_SECURITY" --arg sni "$D_SNI" --arg target "$(d_target)" --arg priv "$D_PRIV" --arg sid "$D_SID" \
      --arg path "$D_PATH" --arg mode "$D_XMODE" --arg xmux "$D_XMUX" --argjson maxdiff "${D_MAXDIFF:-0}" \
      --argjson xver "${D_XVER:-0}" --argjson port "$D_PORT" --argjson lport "$D_LOCALPORT" --argjson sniff "$sniff" '
      {
        tag: "direct-in", protocol: "vless",
        listen: (if $sec == "tls" then "127.0.0.1" else "0.0.0.0" end),
        port: (if $sec == "tls" then $lport else $port end),
        settings: { clients: $clients, decryption: $dec },
        streamSettings: (
          { network: $net, security: (if $sec == "reality" then "reality" else "none" end) }
          + (if $sec == "reality" then { realitySettings: ({ target: $target, serverNames: [$sni], privateKey: $priv, shortIds: [$sid] } + (if $xver > 0 then { xver: $xver } else {} end) + (if $maxdiff > 0 then { maxTimeDiff: $maxdiff } else {} end)) } else {} end)
          + (if $net == "xhttp" then { xhttpSettings: ({ path: $path, mode: $mode } + (if $xmux == "on" then { xPaddingBytes: "100-1000" } else {} end)) } else {} end)
        ),
        sniffing: $sniff
      }')
    inb=$(jq --argjson o "$obj" '. + [$o]' <<<"$inb")
  fi

  if [ "$C_ENABLED" = 1 ]; then
    cclients=$(xray_clients_json "$(c_flow)")
    obj=$(jq -n --argjson clients "$cclients" --arg dec "$(c_dec)" --arg path "$C_PATH" \
      --arg mode "$C_XMODE" --arg xmux "$C_XMUX" --argjson lport "$C_LOCALPORT" --argjson sniff "$sniff" '
      {
        tag: "cdn-in", protocol: "vless", listen: "127.0.0.1", port: $lport,
        settings: { clients: $clients, decryption: $dec },
        streamSettings: { network: "xhttp", security: "none", xhttpSettings: ({ path: $path, mode: $mode } + (if $xmux == "on" then { xPaddingBytes: "100-1000" } else {} end)) },
        sniffing: $sniff
      }')
    inb=$(jq --argjson o "$obj" '. + [$o]' <<<"$inb")
  fi

  [ "$T_APPLIED" = 1 ] && [ "$T_IPV6_OFF" = no ] && freedom_ds=AsIs

  local warp='null' wrule='null' hywrule='null'
  if [ "$W_ENABLED" = 1 ] && [ -f "$WARPDIR/xray-warp.json" ]; then
    warp=$(cat "$WARPDIR/xray-warp.json")
    if [ "$H_ENABLED" = 1 ]; then
      obj=$(jq -n --argjson p "$WARP_SOCKS_PORT" '{ tag: "warp-socks", protocol: "socks", listen: "127.0.0.1", port: $p, settings: { auth: "noauth", udp: true } }')
      inb=$(jq --argjson o "$obj" '. + [$o]' <<<"$inb")
      hywrule='{"type":"field","inboundTag":["warp-socks"],"outboundTag":"warp"}'
    fi
    if [ "$W_MODE" = all ]; then
      wrule='{"type":"field","network":"tcp,udp","outboundTag":"warp"}'
    else
      local dlist d
      dlist=$(for d in ${W_DOMAINS//,/ }; do
        case "$d" in
          http://*|https://*) d=${d#*://}; d=${d%%/*}; [ -n "$d" ] && echo "domain:$d" ;;
          domain:*|full:*|regexp:*|keyword:*|geosite:*|ext:*) echo "$d" ;;
          "") ;;
          *) echo "domain:$d" ;;
        esac
      done | jq -R . | jq -s .)
      if [ "$(jq 'length' <<<"$dlist")" -gt 0 ]; then
        wrule=$(jq -n --argjson d "$dlist" '{type:"field", domain: $d, outboundTag:"warp"}')
      fi
    fi
  fi

  jq -n --argjson inb "$inb" --arg fds "$freedom_ds" --argjson warp "$warp" --argjson wrule "$wrule" --argjson hywrule "$hywrule" '
  {
    log: { loglevel: "warning" },
    inbounds: $inb,
    outbounds: (
      [ { tag: "direct", protocol: "freedom", streamSettings: { sockopt: { domainStrategy: $fds } } },
        { tag: "block", protocol: "blackhole" } ]
      + (if $warp != null then [$warp] else [] end)
    ),
    routing: {
      domainStrategy: "AsIs",
      rules: (
        [ { type: "field", ip: ["geoip:private"], outboundTag: "block" },
          { type: "field", protocol: ["bittorrent"], outboundTag: "block" } ]
        + (if $hywrule != null then [$hywrule] else [] end)
        + (if $wrule != null then [$wrule] else [] end)
      )
    }
  }' > "$out"
}

apply_xray() {
  install_xray
  local new=${XCONF%.json}.new.json
  mkdir -p "$(dirname "$XCONF")"
  build_xray_config "$new"
  xray run -test -config "$new" >/dev/null || { xray run -test -config "$new"; rm -f "$new"; die "Generated Xray config is invalid (kept old one)"; }
  [ -f "$XCONF" ] && cp "$XCONF" "$XCONF.bak"
  mv "$new" "$XCONF"; chmod 644 "$XCONF"
  if [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ] || { [ "$W_ENABLED" = 1 ] && [ "$H_ENABLED" = 1 ]; }; then
    systemctl enable xray >/dev/null 2>&1
    systemctl restart xray; sleep 2
    if ! systemctl is-active --quiet xray; then
      journalctl -u xray --no-pager -n 30
      [ -f "$XCONF.bak" ] && cp "$XCONF.bak" "$XCONF" && systemctl restart xray
      die "Xray failed to start (old config restored)"
    fi
    ok "Xray running"
  else
    systemctl disable --now xray >/dev/null 2>&1 || true
    ok "No Xray profile enabled - Xray stopped"
  fi
}

# ============================================================================
#  CADDY (TLS front for "direct TLS" and Cloudflare CDN profiles) + fake site
# ============================================================================
caddy_needed() { { [ "$D_ENABLED" = 1 ] && [ "$D_SECURITY" = tls ]; } || [ "$C_ENABLED" = 1 ]; }

write_fake_site() {
  [ -f "$SITE_DIR/index.html" ] && return 0
  say "Generating masquerade website in $SITE_DIR"
  local names=("Northwind Studio" "Lumen Field Notes" "Harbor & Pine" "Quiet Signal Lab" "Atlas Paper Co." "Maple Ridge Photo")
  local name=${names[$((RANDOM % ${#names[@]}))]} year
  year=$(date +%Y)
  mkdir -p "$SITE_DIR/posts" "$SITE_DIR/assets"
  cat > "$SITE_DIR/assets/style.css" <<'EOF'
:root{--fg:#1d232a;--muted:#5b6670;--bg:#fbfaf7;--accent:#2f6f62;--card:#fff}
*{box-sizing:border-box}body{margin:0;font:17px/1.65 Georgia,"Times New Roman",serif;color:var(--fg);background:var(--bg)}
header,footer,main{max-width:860px;margin:0 auto;padding:24px}
header{display:flex;justify-content:space-between;align-items:center;border-bottom:1px solid #e6e2da}
header a{color:var(--fg);text-decoration:none}nav a{margin-left:18px;font-family:system-ui,sans-serif;font-size:15px;color:var(--muted)}
.brand{font-weight:700;font-size:20px;letter-spacing:.3px}
.hero{padding:48px 0 24px}.hero h1{font-size:40px;line-height:1.15;margin:0 0 12px}
.hero p{color:var(--muted);font-size:19px;max-width:620px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:20px;margin:24px 0}
.card{background:var(--card);border:1px solid #ece8df;border-radius:10px;padding:20px}
.card h3{margin:0 0 6px;font-size:19px}.card a{color:var(--accent);text-decoration:none}
.meta{font-family:system-ui,sans-serif;font-size:13px;color:var(--muted)}
article h1{font-size:34px;line-height:1.2}footer{color:var(--muted);font-size:14px;border-top:1px solid #e6e2da;font-family:system-ui,sans-serif}
EOF
  cat > "$SITE_DIR/index.html" <<EOF
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$name</title><meta name="description" content="Notes on design, slow travel and photography from $name.">
<link rel="stylesheet" href="/assets/style.css"></head>
<body><header><a class="brand" href="/">$name</a><nav><a href="/">Journal</a><a href="/about.html">About</a><a href="/contact.html">Contact</a></nav></header>
<main>
<section class="hero"><h1>Small notes on making things slowly.</h1>
<p>A quiet journal about design, film photography, and the places we walk through between projects.</p></section>
<section class="grid">
<div class="card"><p class="meta">October $year &middot; 6 min read</p><h3><a href="/posts/light.html">Chasing the last hour of light</a></h3><p>What three weeks of shooting only at dusk taught us about patience.</p></div>
<div class="card"><p class="meta">September $year &middot; 4 min read</p><h3><a href="/posts/paper.html">Why we still sketch on paper</a></h3><p>The case for a slower first draft, and the notebooks we keep coming back to.</p></div>
<div class="card"><p class="meta">August $year &middot; 8 min read</p><h3><a href="/posts/coast.html">A week on the northern coast</a></h3><p>Ferries, fog, and a borrowed medium-format camera.</p></div>
</section></main>
<footer>&copy; $year $name. All rights reserved.</footer></body></html>
EOF
  local p t
  for p in light:"Chasing the last hour of light" paper:"Why we still sketch on paper" coast:"A week on the northern coast"; do
    t=${p#*:}
    cat > "$SITE_DIR/posts/${p%%:*}.html" <<EOF
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$t - $name</title><link rel="stylesheet" href="/assets/style.css"></head>
<body><header><a class="brand" href="/">$name</a><nav><a href="/">Journal</a><a href="/about.html">About</a><a href="/contact.html">Contact</a></nav></header>
<main><article><p class="meta">$year</p><h1>$t</h1>
<p>Some projects ask for speed. Most of the ones we remember asked for the opposite: time to look, to wait, and to throw away the first idea.</p>
<p>We set ourselves a simple rule for this one and kept it for the whole month. The results were uneven, sometimes frustrating, and far more interesting than we expected.</p>
<p>More soon. If you have thoughts, write to us - we read everything.</p></article></main>
<footer>&copy; $year $name.</footer></body></html>
EOF
  done
  cat > "$SITE_DIR/about.html" <<EOF
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>About - $name</title><link rel="stylesheet" href="/assets/style.css"></head>
<body><header><a class="brand" href="/">$name</a><nav><a href="/">Journal</a><a href="/about.html">About</a><a href="/contact.html">Contact</a></nav></header>
<main><article><h1>About</h1><p>$name is a two-person studio working on identity, print and editorial projects. This journal is where we keep the things that don't fit in a portfolio.</p></article></main>
<footer>&copy; $year $name.</footer></body></html>
EOF
  cat > "$SITE_DIR/contact.html" <<EOF
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Contact - $name</title><link rel="stylesheet" href="/assets/style.css"></head>
<body><header><a class="brand" href="/">$name</a><nav><a href="/">Journal</a><a href="/about.html">About</a><a href="/contact.html">Contact</a></nav></header>
<main><article><h1>Contact</h1><p>We are currently booked through the next quarter, but always happy to hear about new work. Reach us at hello at this domain.</p></article></main>
<footer>&copy; $year $name.</footer></body></html>
EOF
  printf 'User-agent: *\nAllow: /\n' > "$SITE_DIR/robots.txt"
  chmod -R a+rX "$SITE_DIR"
}

c_client_port() { [ "$C_MODE" = tunnel ] && echo 443 || echo "$C_PORT"; }

build_caddyfile() { # writes to $1
  local out=$1
  {
    echo "# Generated by proxy-setup.sh - edits will be overwritten"
    echo "{"
    echo "	servers {"
    echo "		protocols h1 h2"      # no h3: UDP/443 is left free for Hysteria2
    echo "	}"
    echo "}"
    if [ "$D_ENABLED" = 1 ] && [ "$D_SECURITY" = tls ]; then
      cat <<EOF

$D_DOMAIN:443 {
	handle $D_PATH* {
		reverse_proxy 127.0.0.1:$D_LOCALPORT {
			flush_interval -1
			transport http {
				versions h2c
			}
		}
	}
	handle {
		root * $SITE_DIR
		file_server
	}
}
EOF
    fi
    if [ "$C_ENABLED" = 1 ]; then
      if [ "$C_MODE" = tunnel ]; then
        cat <<EOF

http://127.0.0.1:${C_TUNNEL_PORT:-8088} {
	handle $C_PATH* {
		reverse_proxy 127.0.0.1:$C_LOCALPORT {
			flush_interval -1
			transport http {
				versions h2c
			}
		}
	}
	handle {
		root * $SITE_DIR
		file_server
	}
}
EOF
      else
        cat <<EOF

:$C_PORT {
	tls /etc/caddy/proxy-cdn-cert.pem /etc/caddy/proxy-cdn-key.pem
	handle $C_PATH* {
		reverse_proxy 127.0.0.1:$C_LOCALPORT {
			flush_interval -1
			transport http {
				versions h2c
			}
		}
	}
	handle {
		root * $SITE_DIR
		file_server
	}
}
EOF
      fi
    fi
  } > "$out"
}

apply_caddy() {
  if ! caddy_needed; then
    if command -v caddy >/dev/null 2>&1; then systemctl disable --now caddy >/dev/null 2>&1 || true; fi
    return 0
  fi
  install_caddy
  write_fake_site
  if [ "$C_ENABLED" = 1 ] && [ "$C_MODE" != tunnel ]; then
    install -m 640 -o root -g caddy "$STATE/cdn-cert.pem" /etc/caddy/proxy-cdn-cert.pem
    install -m 640 -o root -g caddy "$STATE/cdn-key.pem" /etc/caddy/proxy-cdn-key.pem
  fi
  build_caddyfile "$CADDYFILE.new"
  caddy validate --config "$CADDYFILE.new" --adapter caddyfile >/dev/null 2>&1 \
    || { caddy validate --config "$CADDYFILE.new" --adapter caddyfile; die "Generated Caddyfile is invalid"; }
  [ -f "$CADDYFILE" ] && cp "$CADDYFILE" "$CADDYFILE.bak"
  mv "$CADDYFILE.new" "$CADDYFILE"
  systemctl enable caddy >/dev/null 2>&1
  systemctl restart caddy; sleep 2
  systemctl is-active --quiet caddy || { journalctl -u caddy --no-pager -n 30; die "Caddy failed to start"; }
  ok "Caddy running"
}

install_cloudflared() {
  command -v cloudflared >/dev/null 2>&1 && return 0
  say "Installing cloudflared (Cloudflare Zero Trust Tunnel)"
  local arch url
  case "$(uname -m)" in
    x86_64|amd64)  arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    armv7l)        arch=arm ;;
    *) die "Unsupported CPU for cloudflared: $(uname -m)" ;;
  esac
  url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}"
  curl -fL -o /usr/local/bin/cloudflared "$url" || die "Failed to download cloudflared"
  chmod 755 /usr/local/bin/cloudflared
  ok "cloudflared installed: $(cloudflared --version | head -n1)"
}

apply_cloudflared() {
  if [ "$C_ENABLED" != 1 ] || [ "$C_MODE" != tunnel ]; then
    remove_cloudflared
    return 0
  fi
  install_cloudflared
  [ -n "$C_TOKEN" ] || die "Cloudflare Tunnel token is empty"
  mkdir -p "$STATE"
  printf 'TUNNEL_TOKEN=%s\n' "$C_TOKEN" > "$STATE/cloudflared.env"
  chmod 600 "$STATE/cloudflared.env"
  cat > /etc/systemd/system/cloudflared-proxy.service <<EOF
[Unit]
Description=Cloudflare Zero Trust Tunnel (proxy-setup.sh)
After=network-online.target caddy.service
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=$STATE/cloudflared.env
ExecStart=/usr/local/bin/cloudflared tunnel --no-autoupdate run
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable cloudflared-proxy.service >/dev/null 2>&1
  systemctl restart cloudflared-proxy.service; sleep 2
  systemctl is-active --quiet cloudflared-proxy.service || { journalctl -u cloudflared-proxy --no-pager -n 30; die "cloudflared failed to start (check your tunnel token)"; }
  ok "Cloudflare Tunnel (cloudflared) running"
}

remove_cloudflared() {
  if [ -f /etc/systemd/system/cloudflared-proxy.service ]; then
    systemctl disable --now cloudflared-proxy.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/cloudflared-proxy.service "$STATE/cloudflared.env"
    systemctl daemon-reload
  fi
}

# ============================================================================
#  CLIENT CONFIG EXPORT
# ============================================================================
# Each enabled profile writes fragments into $OUT/.frag/<name>.{link,clash,singbox,xray}
frag_dir() { mkdir -p "$OUT/.frag"; echo "$OUT/.frag"; }

clash_header() {
  cat <<'EOF'
mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
ipv6: false
unified-delay: true
dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query
  proxy-server-nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query
EOF
}

clash_full() { # clash_full name...   (fragments from frag dir)
  local fd n; fd=$(frag_dir)
  clash_header
  echo "proxies:"
  for n in "$@"; do cat "$fd/$n.clash"; done
  echo "proxy-groups:"
  echo "  - name: PROXY"
  echo "    type: select"
  echo "    proxies:"
  [ $# -gt 1 ] && echo "      - AUTO"
  for n in "$@"; do echo "      - $n"; done
  echo "      - DIRECT"
  if [ $# -gt 1 ]; then
    echo "  - name: AUTO"
    echo "    type: fallback"
    echo "    url: https://www.gstatic.com/generate_204"
    echo "    interval: 300"
    echo "    proxies:"
    for n in "$@"; do echo "      - $n"; done
  fi
  cat <<'EOF'
rules:
  - GEOIP,LAN,DIRECT,no-resolve
  - MATCH,PROXY
EOF
}

singbox_full() { # singbox_full name...
  local fd n obs='[]' tags; fd=$(frag_dir)
  for n in "$@"; do obs=$(jq --slurpfile o "$fd/$n.singbox" '. + $o' <<<"$obs"); done
  tags=$(jq '[.[].tag]' <<<"$obs")
  jq -n --argjson obs "$obs" --argjson tags "$tags" '
  {
    log: { level: "warn" },
    dns: {
      servers: [
        { type: "https", tag: "remote", server: "1.1.1.1", detour: "proxy" },
        { type: "https", tag: "local", server: "223.5.5.5" }
      ],
      final: "remote", strategy: "ipv4_only"
    },
    inbounds: [
      { type: "tun", tag: "tun-in", address: ["172.19.0.1/30"], auto_route: true, strict_route: true, stack: "mixed" },
      { type: "mixed", tag: "mixed-in", listen: "127.0.0.1", listen_port: 2080 }
    ],
    outbounds: (
      [ { type: "selector", tag: "proxy", outbounds: ((if ($tags|length) > 1 then ["auto"] else [] end) + $tags + ["direct"]) } ]
      + (if ($tags|length) > 1 then [ { type: "urltest", tag: "auto", outbounds: $tags, url: "https://www.gstatic.com/generate_204", interval: "5m" } ] else [] end)
      + $obs
      + [ { type: "direct", tag: "direct" } ]
    ),
    route: {
      rules: [
        { action: "sniff" },
        { protocol: "dns", action: "hijack-dns" },
        { ip_is_private: true, outbound: "direct" }
      ],
      final: "proxy",
      auto_detect_interface: true,
      default_domain_resolver: "local"
    }
  }'
}

xray_client_full() { # xray_client_full outbound-json-file
  jq -n --slurpfile ob "$1" '
  {
    log: { loglevel: "warning" },
    inbounds: [
      { tag: "socks", listen: "127.0.0.1", port: 10808, protocol: "socks", settings: { auth: "noauth", udp: true },
        sniffing: { enabled: true, destOverride: ["http","tls","quic"], routeOnly: true } },
      { tag: "http", listen: "127.0.0.1", port: 10809, protocol: "http" }
    ],
    outbounds: [ ($ob[0] + {tag: "proxy"}), { tag: "direct", protocol: "freedom" }, { tag: "block", protocol: "blackhole" } ],
    routing: { domainStrategy: "IPIfNonMatch", rules: [ { type: "field", ip: ["geoip:private"], outboundTag: "direct" } ] }
  }'
}

# ---- per-profile fragment builders --------------------------------------------
frag_direct() {
  local fd ip net flow enc name=xray-direct link addr sni uid=${U_UUID:-$D_UUID} lbl=${U_TAG:-}
  fd=$(frag_dir); ip=$(get_ip); net=$(d_net); flow=$(d_flow); enc=$(d_encs)
  if [ "$D_SECURITY" = tls ]; then addr=$D_DOMAIN; sni=$D_DOMAIN; else addr=$ip; sni=$D_SNI; fi
  local port=$D_PORT; [ "$D_SECURITY" = tls ] && port=443

  # --- link
  link="vless://$uid@$addr:$port?encryption=$(uri "$enc")"
  [ -n "$flow" ] && link+="&flow=$flow"
  case "$D_SECURITY" in
    reality) link+="&security=reality&sni=$sni&fp=$D_FP&pbk=$D_PUB&sid=$D_SID&spx=%2F" ;;
    tls)     link+="&security=tls&sni=$sni&alpn=h2&fp=$D_FP" ;;
    none)    link+="&security=none" ;;
  esac
  link+="&type=$net"
  if [ "$net" = xhttp ]; then
    link+="&path=$(uri "$D_PATH")&mode=$D_XMODE"
    [ "$D_SECURITY" = tls ] && link+="&host=$D_DOMAIN"
    [ "$D_XMUX" = on ] && link+="&extra=$(uri "$XMUX_JSON")"
  fi
  link+="#$name$lbl"
  echo "$link" > "$fd/$name.link"

  # --- clash (mihomo)
  {
    echo "  - name: $name"
    echo "    type: vless"
    echo "    server: $addr"
    echo "    port: $port"
    echo "    uuid: $uid"
    echo "    udp: true"
    [ -n "$flow" ] && echo "    flow: $flow"
    [ "$enc" != none ] && echo "    encryption: \"$enc\""
    echo "    network: $net"
    if [ "$D_SECURITY" != none ]; then
      echo "    tls: true"
      echo "    servername: $sni"
      echo "    client-fingerprint: $D_FP"
    fi
    if [ "$D_SECURITY" = reality ]; then
      echo "    reality-opts:"
      echo "      public-key: $D_PUB"
      echo "      short-id: $D_SID"
    fi
    [ "$D_SECURITY" = tls ] && echo "    alpn: [h2]"
    if [ "$net" = xhttp ]; then
      echo "    xhttp-opts:"
      echo "      path: \"$D_PATH\""
      [ "$D_SECURITY" = tls ] && echo "      host: $D_DOMAIN"
      echo "      mode: $D_XMODE"
      if [ "$D_XMUX" = on ]; then
        echo "      x-padding-bytes: \"100-1000\""
        echo "      reuse-settings:"
        echo "        max-concurrency: \"16-32\""
        echo "        c-max-reuse-times: \"64-128\""
        echo "        h-max-request-times: \"800-900\""
      fi
    fi
  } > "$fd/$name.clash"

  # --- sing-box (no XHTTP / VLESS Encryption support in sing-box)
  rm -f "$fd/$name.singbox"
  if [ "$net" = tcp ] && [ "$enc" = none ] && [ "$D_SECURITY" = reality ]; then
    jq -n --arg s "$addr" --argjson p "$port" --arg id "$uid" --arg flow "$flow" --arg sni "$sni" \
      --arg fp "$D_FP" --arg pbk "$D_PUB" --arg sid "$D_SID" '
      { type: "vless", tag: "xray-direct", server: $s, server_port: $p, uuid: $id, flow: $flow,
        tls: { enabled: true, server_name: $sni, utls: { enabled: true, fingerprint: $fp },
               reality: { enabled: true, public_key: $pbk, short_id: $sid } } }' > "$fd/$name.singbox"
  fi

  # --- xray outbound
  jq -n --arg s "$addr" --argjson p "$port" --arg id "$uid" --arg flow "$flow" --arg enc "$enc" \
    --arg net "$net" --arg sec "$D_SECURITY" --arg sni "$sni" --arg fp "$D_FP" --arg pbk "$D_PUB" \
    --arg sid "$D_SID" --arg path "$D_PATH" --arg mode "$D_XMODE" --arg host "$D_DOMAIN" \
    --arg xmux "$D_XMUX" --argjson xextra "$XMUX_JSON" '
    { protocol: "vless",
      settings: { vnext: [ { address: $s, port: $p, users: [ ({ id: $id, encryption: $enc } + (if $flow != "" then {flow: $flow} else {} end)) ] } ] },
      streamSettings: (
        { network: $net, security: $sec }
        + (if $sec == "reality" then { realitySettings: { serverName: $sni, fingerprint: $fp, publicKey: $pbk, shortId: $sid, spiderX: "/" } } else {} end)
        + (if $sec == "tls" then { tlsSettings: { serverName: $sni, fingerprint: $fp, alpn: ["h2"] } } else {} end)
        + (if $net == "xhttp" then { xhttpSettings: ({ path: $path, mode: $mode } + (if $sec == "tls" then {host: $host} else {} end) + (if $xmux == "on" then {extra: $xextra} else {} end)) } else {} end)
      ) }' > "$fd/$name.xray"
}

frag_cdn() {
  local fd flow enc name=xray-cdn a i=0 qsn uid=${U_UUID:-$C_UUID} lbl=${U_TAG:-} cport
  fd=$(frag_dir); flow=$(c_flow); enc=$(c_encs); cport=$(c_client_port)
  qsn=${C_ECHCFG%%+*}
  cdn_link() { # cdn_link address label
    local l="vless://$uid@$1:$cport?encryption=$(uri "$enc")"
    [ -n "$flow" ] && l+="&flow=$flow"
    l+="&security=tls&sni=$C_DOMAIN&alpn=h2&fp=$C_FP&type=xhttp&host=$C_DOMAIN&path=$(uri "$C_PATH")&mode=$C_XMODE"
    [ "$C_XMUX" = on ] && l+="&extra=$(uri "$XMUX_JSON")"
    [ "$C_ECH" = on ] && l+="&ech=$(uri "$C_ECHCFG")"
    echo "$l#$2$lbl"
  }
  cdn_link "$C_ADDR" "$name" > "$fd/$name.link"
  : > "$fd/$name.alt"
  for a in $CDN_ALT_ADDRS; do i=$((i+1)); cdn_link "$a" "$name-alt$i" >> "$fd/$name.alt"; done

  {
    echo "  - name: $name"
    echo "    type: vless"
    echo "    server: $C_ADDR"
    echo "    port: $cport"
    echo "    uuid: $uid"
    echo "    udp: true"
    [ -n "$flow" ] && echo "    flow: $flow"
    [ "$enc" != none ] && echo "    encryption: \"$enc\""
    echo "    network: xhttp"
    echo "    tls: true"
    echo "    servername: $C_DOMAIN"
    echo "    alpn: [h2]"
    echo "    client-fingerprint: $C_FP"
    echo "    xhttp-opts:"
    echo "      path: \"$C_PATH\""
    echo "      host: $C_DOMAIN"
    echo "      mode: $C_XMODE"
    if [ "$C_XMUX" = on ]; then
      echo "      x-padding-bytes: \"100-1000\""
      echo "      reuse-settings:"
      echo "        max-concurrency: \"16-32\""
      echo "        c-max-reuse-times: \"64-128\""
      echo "        h-max-request-times: \"800-900\""
    fi
    if [ "$C_ECH" = on ]; then
      echo "    ech-opts:"
      echo "      enable: true"
      echo "      query-server-name: $qsn"
    fi
  } > "$fd/$name.clash"

  rm -f "$fd/$name.singbox"   # sing-box has no XHTTP / VLESS Encryption

  jq -n --arg s "$C_ADDR" --argjson p "$cport" --arg id "$uid" --arg flow "$flow" --arg enc "$enc" \
    --arg sni "$C_DOMAIN" --arg fp "$C_FP" --arg path "$C_PATH" --arg mode "$C_XMODE" \
    --arg ech "$C_ECH" --arg echcfg "$C_ECHCFG" --arg xmux "$C_XMUX" --argjson xextra "$XMUX_JSON" '
    { protocol: "vless",
      settings: { vnext: [ { address: $s, port: $p, users: [ ({ id: $id, encryption: $enc } + (if $flow != "" then {flow: $flow} else {} end)) ] } ] },
      streamSettings: {
        network: "xhttp", security: "tls",
        tlsSettings: ({ serverName: $sni, fingerprint: $fp, alpn: ["h2"] } + (if $ech == "on" then { echConfigList: $echcfg } else {} end)),
        xhttpSettings: ({ host: $sni, path: $path, mode: $mode } + (if $xmux == "on" then { extra: $xextra } else {} end))
      } }' > "$fd/$name.xray"
}

frag_hy2() {
  local fd ip name=hy2 link pinhex host sni auth=${U_HY2AUTH:-$H_PASS} auth_uri lbl=${U_TAG:-}
  fd=$(frag_dir); ip=$(get_ip)
  if [ "$H_TLS" = acme ]; then host=$H_DOMAIN; sni=$H_DOMAIN; else host=$ip; sni=$H_SNI; fi
  pinhex=$(echo "$H_PIN" | tr -d ':' | tr 'A-F' 'a-f')
  if [[ $auth == *:* ]]; then auth_uri="$(uri "${auth%%:*}"):$(uri "${auth#*:}")"; else auth_uri=$(uri "$auth"); fi
  if [ "$H_TLS" = acme ]; then
    link="hysteria2://$auth_uri@$host:$H_PORT/?sni=$sni&alpn=h3"
  else
    link="hysteria2://$auth_uri@$host:$H_PORT/?sni=$sni&insecure=1&pinSHA256=$(uri "$H_PIN")&alpn=h3"
  fi
  [ "$H_OBFS" = salamander ] && link+="&obfs=salamander&obfs-password=$(uri "$H_OBFS_PASS")"
  [ "$H_HOP" = on ] && link+="&mport=$H_HOP_RANGE"
  echo "$link#$name$lbl" > "$fd/$name.link"
  {
    echo "  - name: $name"
    echo "    type: hysteria2"
    echo "    server: $host"
    echo "    port: $H_PORT"
    [ "$H_HOP" = on ] && echo "    ports: \"$H_HOP_RANGE\"" && echo "    hop-interval: 30"
    echo "    password: \"$auth\""
    echo "    sni: $sni"
    [ "$H_TLS" != acme ] && echo "    fingerprint: $pinhex"
    echo "    alpn: [h3]"
    [ -n "$H_UP" ] && echo "    up: \"$H_UP\""
    [ -n "$H_DOWN" ] && echo "    down: \"$H_DOWN\""
    if [ "$H_OBFS" = salamander ]; then
      echo "    obfs: salamander"
      echo "    obfs-password: \"$H_OBFS_PASS\""
    fi
  } > "$fd/$name.clash"
  jq -n --arg s "$host" --argjson p "$H_PORT" --arg pw "$auth" --arg sni "$sni" --arg tls "$H_TLS" --arg pin "$H_PUBPIN" \
    --arg obfs "$H_OBFS" --arg op "$H_OBFS_PASS" --arg hop "$H_HOP" --arg range "${H_HOP_RANGE/-/:}" \
    --arg up "$H_UP" --arg down "$H_DOWN" '
    { type: "hysteria2", tag: "hy2", server: $s, server_port: $p, password: $pw,
      tls: ({ enabled: true, server_name: $sni, alpn: ["h3"] } + (if $tls != "acme" then { certificate_public_key_sha256: [$pin] } else {} end)) }
    + (if $hop == "on" then { server_ports: [$range], hop_interval: "30s" } else {} end)
    + (if $obfs == "salamander" then { obfs: { type: "salamander", password: $op } } else {} end)
    + (if $up != "" then { up_mbps: ($up|gsub("[^0-9]";"")|tonumber) } else {} end)
    + (if $down != "" then { down_mbps: ($down|gsub("[^0-9]";"")|tonumber) } else {} end)' > "$fd/$name.singbox"
  # official Hysteria client config
  {
    if [ "$H_HOP" = on ]; then echo "server: $host:$H_HOP_RANGE"; else echo "server: $host:$H_PORT"; fi
    echo "auth: \"$auth\""
    echo "tls:"
    echo "  sni: $sni"
    if [ "$H_TLS" != acme ]; then
      echo "  insecure: true"
      echo "  pinSHA256: \"$H_PIN\""
    fi
    if [ "$H_OBFS" = salamander ]; then
      echo "obfs:"; echo "  type: salamander"; echo "  salamander:"; echo "    password: \"$H_OBFS_PASS\""
    fi
    [ "$H_HOP" = on ] && printf 'transport:\n  udp:\n    hopInterval: 30s\n'
    printf 'socks5:\n  listen: 127.0.0.1:1080\nhttp:\n  listen: 127.0.0.1:8080\n'
  } > "$fd/$name.hyclient"
}

write_profile_files() { # write_profile_files name "description"
  local n=$1 desc=$2 fd; fd=$(frag_dir)
  local link; link=$(cat "$fd/$n.link")
  clash_full "$n" > "$OUT/$n-clash.yaml"
  if [ -f "$fd/$n.singbox" ]; then singbox_full "$n" > "$OUT/$n-singbox.json"; else rm -f "$OUT/$n-singbox.json"; fi
  if [ -f "$fd/$n.xray" ]; then xray_client_full "$fd/$n.xray" > "$OUT/$n-xray-client.json"; fi
  [ -f "$fd/$n.hyclient" ] && cp "$fd/$n.hyclient" "$OUT/$n-official-client.yaml"
  echo "$link" > "$OUT/$n-link.txt"
  qrencode -o "$OUT/$n-qr.png" -s 8 -m 2 "$link" 2>/dev/null || warn "QR PNG failed for $n (link too long?)"
  {
    echo "=============== $n : $desc ==============="
    echo
    echo "---- 1) SHARE LINK (v2rayN / v2rayNG / Hiddify / Nekobox / Shadowrocket / Karing) ----"
    echo "$link"
    if [ -s "$fd/$n.alt" ]; then
      echo
      echo "---- Alternative Cloudflare entry points (same server, different CF edge) ----"
      cat "$fd/$n.alt"
    fi
    echo
    echo "---- 2) CLASH META / MIHOMO profile: $OUT/$n-clash.yaml ----"
    cat "$OUT/$n-clash.yaml"
    echo
    if [ -f "$OUT/$n-singbox.json" ]; then
      echo "---- 3) SING-BOX profile: $OUT/$n-singbox.json ----"
      cat "$OUT/$n-singbox.json"
    else
      echo "---- 3) SING-BOX: not available - sing-box does not support XHTTP / VLESS Encryption."
      echo "        Use Xray-based apps (v2rayN, v2rayNG, Hiddify, Shadowrocket) or Clash Meta for this profile."
    fi
    echo
    if [ -f "$OUT/$n-xray-client.json" ]; then
      echo "---- 4) XRAY CLIENT JSON: $OUT/$n-xray-client.json ----"
      cat "$OUT/$n-xray-client.json"
      echo
    fi
    if [ -f "$OUT/$n-official-client.yaml" ]; then
      echo "---- 4) OFFICIAL HYSTERIA CLIENT: $OUT/$n-official-client.yaml ----"
      cat "$OUT/$n-official-client.yaml"
      echo
    fi
    echo "KEEP THIS PRIVATE - it contains your credentials."
  } > "$OUT/$n-info.txt"
  chmod 600 "$OUT"/"$n"-* 2>/dev/null || true
}

regen_one() { # regen_one out_dir user_name uuid hy2auth tag
  local OUT=$1 U_NAME=$2 U_UUID=$3 U_HY2AUTH=$4 U_TAG=$5
  mkdir -p "$OUT"; chmod 700 "$OUT"
  local fd all=() sb=() n; fd=$(frag_dir)
  rm -f "$fd"/*
  if [ "$D_ENABLED" = 1 ]; then
    frag_direct
    write_profile_files xray-direct "VLESS $(echo "$D_SECURITY" | tr a-z A-Z) $(d_net) enc=$D_ENC (user: $U_NAME)"
    all+=(xray-direct)
  else rm -f "$OUT"/xray-direct-*; fi
  if [ "$C_ENABLED" = 1 ]; then
    frag_cdn
    write_profile_files xray-cdn "VLESS XHTTP TLS via Cloudflare CDN (ECH=$C_ECH, enc=$C_ENC, user: $U_NAME)"
    all+=(xray-cdn)
  else rm -f "$OUT"/xray-cdn-*; fi
  if [ "$H_ENABLED" = 1 ]; then
    frag_hy2
    write_profile_files hy2 "Hysteria2 (tls=$H_TLS, obfs=$H_OBFS, hop=$H_HOP, user: $U_NAME)"
    all+=(hy2)
  else rm -f "$OUT"/hy2-*; fi

  rm -f "$OUT"/all-*
  if [ ${#all[@]} -gt 0 ]; then
    clash_full "${all[@]}" > "$OUT/all-clash.yaml"
    for n in "${all[@]}"; do [ -f "$fd/$n.singbox" ] && sb+=("$n"); done
    [ ${#sb[@]} -gt 0 ] && singbox_full "${sb[@]}" > "$OUT/all-singbox.json"
    for n in "${all[@]}"; do cat "$fd/$n.link"; done > "$OUT/all-links.txt"
    base64 -w0 "$OUT/all-links.txt" > "$OUT/all-subscription-base64.txt"
    chmod 600 "$OUT"/all-*
  fi
}

regen_outputs() {
  ensure_users
  local cnt uname uu up hyauth first=1
  cnt=$(user_count)
  rm -rf "$OUT/users"
  while IFS=$'\t' read -r uname uu up; do
    [ -n "$uname" ] && [ -n "$uu" ] || continue
    if [ "$cnt" -gt 1 ]; then hyauth="$uname:$up"; else hyauth="$up"; fi
    if [ $first = 1 ]; then
      regen_one "$OUT" "$uname" "$uu" "$hyauth" ""
      first=0
    fi
    if [ "$cnt" -gt 1 ]; then
      regen_one "$OUT/users/$uname" "$uname" "$uu" "$hyauth" "-$uname"
    fi
  done < "$USERS_FILE"
}

show_profile() { # show_profile name
  local n=$1
  [ -f "$OUT/$n-info.txt" ] || { warn "No saved config for $n"; return; }
  cat "$OUT/$n-info.txt"
  echo
  echo "=============== QR CODE ($n) - scan with your phone ==============="
  qrencode -t ANSIUTF8 -m 2 < "$OUT/$n-link.txt" 2>/dev/null || warn "link too long for a terminal QR - use $OUT/$n-qr.png"
  echo "(Enlarge/zoom-out the terminal if it does not scan, or use the PNG file.)"
  echo
}

show_files_hint() {
  local ip; ip=$(get_ip)
  echo
  echo "Files in $OUT :"
  ls -1 "$OUT" 2>/dev/null | sed 's/^/  /'
  echo
  echo "Download everything to your PC:   scp -r root@$ip:$OUT ."
  [ -f "$OUT/all-clash.yaml" ] && echo "All-in-one with auto fallback:    all-clash.yaml / all-singbox.json"
}

show_all() {
  load_all; regen_outputs
  local n any=0
  for n in xray-direct xray-cdn hy2; do [ -f "$OUT/$n-info.txt" ] && { show_profile "$n"; any=1; }; done
  [ $any = 0 ] && warn "Nothing installed yet."
  show_files_hint
}

# ============================================================================
#  XRAY: DIRECT PROFILE (REALITY / TLS own domain / none+encryption)
# ============================================================================
apply_direct() {
  ensure_base; install_xray
  case "$D_SECURITY" in
    reality)
      [ -n "$D_SNI" ] || die "SNI is empty"
      [[ $D_SNI != *:* ]] || die "SNI must be a domain name (no :port). Put host:port in 'REALITY target' instead."
      check_reality_dest "$(d_target)" "$D_SNI" ;;
    tls)     valid_domain "$D_DOMAIN" || die "Set your domain first (DNS only / grey cloud A record -> $(get_ip))" ;;
    none)    [ "$D_ENC" != none ] || die "Security 'none' requires VLESS Encryption" ;;
  esac
  local busy p=$D_PORT; [ "$D_SECURITY" = tls ] && p=443
  busy=$(port_busy "$p" tcp)
  if [ -n "$busy" ] && [ "$busy" != xray ] && [ "$busy" != caddy ]; then die "TCP port $p is used by '$busy'"; fi
  # hand the port over cleanly when switching between REALITY (xray owns :443) and TLS (caddy owns :443)
  if [ "$busy" = xray ] && [ "$D_SECURITY" = tls ]; then systemctl stop xray; fi
  if [ "$busy" = caddy ] && [ "$D_SECURITY" != tls ]; then systemctl stop caddy; fi
  if [ "$D_SECURITY" = tls ]; then
    local res; res=$(getent ahostsv4 "$D_DOMAIN" | awk '{print $1; exit}')
    [ "$res" = "$(get_ip)" ] || warn "$D_DOMAIN resolves to '${res:-nothing}', not $(get_ip). Let's Encrypt will fail until DNS is right (grey cloud!)."
  fi
  direct_creds "${REGEN:-0}"
  D_ENABLED=1
  apply_xray
  apply_caddy
  save_direct
  if [ "$D_SECURITY" = tls ]; then open_port 80/tcp; open_port 443/tcp; else open_port "$D_PORT/tcp"; fi
  regen_outputs
  show_profile xray-direct
  show_files_hint
}

direct_menu() {
  load_all
  local sel=0 regen=0 lbl_sec lbl_enc
  while :; do
    case "$D_SECURITY" in reality) lbl_sec="REALITY (no domain, borrows SNI)";; tls) lbl_sec="TLS (own domain + Caddy + real cert)";; none) lbl_sec="none (VLESS Encryption only, looks random)";; esac
    case "$D_ENC" in none) lbl_enc="none";; x25519) lbl_enc="mlkem768x25519plus (X25519 auth, short link)";; mlkem768) lbl_enc="mlkem768x25519plus (ML-KEM-768 auth, long link)";; esac
    local items=("Security (TLS)   : $lbl_sec")
    if [ "$D_SECURITY" = reality ]; then
      items+=("REALITY SNI      : $D_SNI"
              "REALITY target   : ${D_TARGET:-auto ($D_SNI:443)}")
    else
      items+=("Domain           : ${D_DOMAIN:-<not set>}"
              "REALITY target   : (not used)")
    fi
    if [ "$D_SECURITY" = tls ]; then items+=("Network          : xhttp (required behind Caddy)"); else items+=("Network          : $D_NETWORK"); fi
    items+=("VLESS Encryption : $lbl_enc"
            "XHTTP mode       : $D_XMODE   (pad+xmux: $D_XMUX)"
            "REALITY maxDiff  : $([ "${D_MAXDIFF:-0}" -gt 0 ] && echo "${D_MAXDIFF}ms" || echo "off")"
            "Fingerprint      : $D_FP"
            "Port             : $([ "$D_SECURITY" = tls ] && echo "443 (Caddy)" || echo "$D_PORT")"
            "Keys             : $([ $regen = 1 ] && echo "REGENERATE on apply" || echo "keep existing (if any)")"
            ">> Apply & install"
            "Back")
    menu "Xray direct profile  (defaults = your old script: REALITY + raw TCP + Vision, SNI www.microsoft.com)" "$sel" "${items[@]}"
    sel=$MENU
    case $MENU in
      0) pick "Security" "$D_SECURITY" reality tls none; D_SECURITY=$PICK
         [ "$D_SECURITY" = none ] && [ "$D_ENC" = none ] && D_ENC=x25519 && warn "Security 'none' needs VLESS Encryption - enabled it." ;;
      1) if [ "$D_SECURITY" = reality ]; then ask "REALITY SNI domain (e.g. www.microsoft.com, no :port)" "$D_SNI"; D_SNI=$ANS
         else ask "Your domain (Cloudflare DNS-only / grey cloud, A record -> $(get_ip))" "$D_DOMAIN"; D_DOMAIN=$ANS; fi ;;
      2) if [ "$D_SECURITY" = reality ]; then
           ask "REALITY target host:port (leave empty for $D_SNI:443; e.g. 127.0.0.1:8443)" "$D_TARGET"
           if [[ $ANS == 0.0.0.0:* ]]; then
             ANS="127.0.0.1:${ANS#0.0.0.0:}"
             warn "Converted 0.0.0.0 to 127.0.0.1 ($ANS) - 0.0.0.0 is a listen address, not a dial target."
           fi
           D_TARGET=$ANS
         fi ;;
      3) [ "$D_SECURITY" != tls ] && { pick "Network" "$D_NETWORK" tcp xhttp; D_NETWORK=$PICK; } ;;
      4) pick "VLESS Encryption (post-quantum, Xray 25.9+ clients only)" "$D_ENC" none x25519 mlkem768; D_ENC=$PICK
         [ "$D_SECURITY" = none ] && [ "$D_ENC" = none ] && D_ENC=x25519 && warn "Security 'none' needs VLESS Encryption." ;;
      5) pick "XHTTP mode" "$D_XMODE" auto packet-up stream-up stream-one; D_XMODE=$PICK
         pick "XHTTP randomized padding + xmux (anti-fingerprint)" "$D_XMUX" on off; D_XMUX=$PICK ;;
      6) pick "REALITY maxTimeDiff (anti-replay clock window, ms; 0=off)" "$D_MAXDIFF" 60000 120000 0; D_MAXDIFF=$PICK ;;
      7) pick "uTLS fingerprint" "$D_FP" $FINGERPRINTS; D_FP=$PICK ;;
      8) [ "$D_SECURITY" != tls ] && { ask "TCP port" "$D_PORT"; [[ $ANS =~ ^[0-9]+$ ]] && D_PORT=$ANS; } ;;
      9) regen=$((1 - regen)) ;;
      10) REGEN=$regen run_step apply_direct && { load_all; regen=0; }; pause ;;
      11) return ;;
    esac
  done
}

# ============================================================================
#  XRAY: CLOUDFLARE CDN PROFILE (3x-setup style: XHTTP + TLS + VLESS Enc + ECH)
# ============================================================================
read_pem() { # read_pem target "label" kind(cert|key)
  local target=$1 label=$2 kind=$3 src line tmp
  tmp=$(mktemp)
  menu "$label - how do you want to provide it?" 0 "Paste it here" "Path to a file on this server" "Cancel"
  case $MENU in
    0) echo "Paste the $label (including -----BEGIN/END----- lines), then press Enter:"
       while IFS= read -r line; do
         printf '%s\n' "$line" >> "$tmp"
         [[ $line == -----END* ]] && break
       done ;;
    1) ask "Path" ""; src=$ANS; [ -f "$src" ] || { rm -f "$tmp"; warn "File not found"; return 1; }; cp "$src" "$tmp" ;;
    *) rm -f "$tmp"; return 1 ;;
  esac
  if [ "$kind" = cert ]; then openssl x509 -in "$tmp" -noout 2>/dev/null || { rm -f "$tmp"; warn "Not a valid certificate"; return 1; }
  else openssl pkey -in "$tmp" -noout 2>/dev/null || { rm -f "$tmp"; warn "Not a valid private key"; return 1; }; fi
  mkdir -p "$STATE"; mv "$tmp" "$target"; chmod 600 "$target"
  ok "$label saved"
}

cert_status() {
  [ -f "$STATE/cdn-cert.pem" ] && [ -f "$STATE/cdn-key.pem" ] || { echo "<not set>"; return; }
  local a b
  a=$(openssl x509 -in "$STATE/cdn-cert.pem" -noout -pubkey 2>/dev/null | sha256sum)
  b=$(openssl pkey -in "$STATE/cdn-key.pem" -pubout 2>/dev/null | sha256sum)
  if [ "$a" = "$b" ]; then echo "OK, expires $(openssl x509 -in "$STATE/cdn-cert.pem" -noout -enddate | cut -d= -f2)"
  else echo "MISMATCH: cert and key do not belong together"; fi
}

cdn_guide() {
  if [ "$C_MODE" = tunnel ]; then
    cat <<EOF

${C_BOLD}Cloudflare Zero Trust Tunnel checklist${C_0} (no open ports & no Origin CA cert needed):
  1. Open Cloudflare Zero Trust Dashboard -> ${C_Y}Networks -> Tunnels -> Create a tunnel -> Cloudflared${C_0}
  2. Name it (e.g. proxy-vps) and copy the ${C_Y}Tunnel Token${C_0} (long eyJ... string after --token).
     Paste it into "Tunnel token" in this script.
  3. In the tunnel's ${C_Y}Public Hostname${C_0} tab -> Add a public hostname:
     - Subdomain + Domain: ${C_Y}${C_DOMAIN:-cdn.yourdomain.com}${C_0}
     - Service Type: ${C_Y}HTTP${C_0}, URL: ${C_Y}127.0.0.1:${C_TUNNEL_PORT:-8088}${C_0}
  4. In your domain's Cloudflare dashboard:
     - Network: ${C_Y}gRPC = ON${C_0}
     - Security -> Bots: ${C_Y}Bot Fight Mode = OFF${C_0}, Under Attack Mode = OFF
  Clients connect to Cloudflare on port ${C_Y}443${C_0} (ECH is on by default on Free plans).
EOF
  else
    cat <<EOF

${C_BOLD}Cloudflare checklist for the CDN profile (Origin CA mode)${C_0}:
  1. DNS: A record  <cdn-subdomain>  ->  $(get_ip)   ${C_Y}Proxied (orange cloud)${C_0}
  2. SSL/TLS -> Overview: encryption mode ${C_Y}Full (strict)${C_0}
  3. SSL/TLS -> Edge Certificates: Always Use HTTPS = on, TLS 1.3 = on (ECH is on by default)
  4. Network: ${C_Y}gRPC = on${C_0} (lets XHTTP stream-up pass Cloudflare), WebSockets = on
  5. Security -> Bots: ${C_Y}Bot Fight Mode = OFF${C_0}, Under Attack Mode = OFF, Browser Integrity Check = OFF
  6. SSL/TLS -> Origin Server -> Create Certificate: key type ECC, hostname = your cdn domain
     (or *.yourdomain.com), format PEM. Paste cert + key into "Origin cert/key" in this script.
  Port: clients connect to Cloudflare on ${C_Y}$C_PORT${C_0}; allow TCP $C_PORT in your cloud firewall.
EOF
  fi
}

apply_cdn() {
  ensure_base; install_xray
  valid_domain "$C_DOMAIN" || die "Set the CDN domain first"
  if [ "$C_MODE" = tunnel ]; then
    [ -n "$C_TOKEN" ] || die "Paste your Cloudflare Zero Trust Tunnel token first"
    local busy; busy=$(port_busy "${C_TUNNEL_PORT:-8088}" tcp)
    if [ -n "$busy" ] && [ "$busy" != caddy ]; then die "Local TCP port ${C_TUNNEL_PORT:-8088} is used by '$busy'"; fi
  else
    [ -f "$STATE/cdn-cert.pem" ] && [ -f "$STATE/cdn-key.pem" ] || die "Set the Cloudflare Origin certificate + key first"
    [[ "$(cert_status)" == OK* ]] || die "Certificate problem: $(cert_status)"
    local busy; busy=$(port_busy "$C_PORT" tcp)
    if [ -n "$busy" ] && [ "$busy" != caddy ]; then die "TCP port $C_PORT is used by '$busy'"; fi
  fi
  cdn_creds "${REGEN:-0}"
  C_ENABLED=1
  apply_xray
  apply_caddy
  apply_cloudflared
  save_cdn
  [ "$C_MODE" != tunnel ] && open_port "$C_PORT/tcp"
  regen_outputs
  show_profile xray-cdn
  show_files_hint
  echo
  if [ "$C_MODE" = tunnel ]; then
    echo "Test the fake site:  https://$C_DOMAIN/   (Cloudflare Tunnel -> 127.0.0.1:${C_TUNNEL_PORT:-8088})"
  else
    echo "Test the fake site:  https://$C_DOMAIN:$C_PORT/   (should show the generated website)"
  fi
}

cdn_menu() {
  load_all
  local sel=0 regen=0 lbl_enc lbl_mode lbl_cred lbl_port
  while :; do
    case "$C_ENC" in none) lbl_enc="none";; x25519) lbl_enc="mlkem768x25519plus (X25519 auth, short link)";; mlkem768) lbl_enc="mlkem768x25519plus (ML-KEM-768 auth, long link)";; esac
    if [ "$C_MODE" = tunnel ]; then
      lbl_mode="Zero Trust Tunnel (cloudflared, port 443, no open ports)"
      lbl_cred="Tunnel token     : $([ -n "$C_TOKEN" ] && echo "set (${#C_TOKEN} chars)" || echo "<not set>")"
      lbl_port="Port             : 443 (via Tunnel -> 127.0.0.1:${C_TUNNEL_PORT:-8088})"
    else
      lbl_mode="Origin CA cert (direct to :$C_PORT, Full strict)"
      lbl_cred="Origin cert/key  : $(cert_status)"
      lbl_port="Port             : $C_PORT"
    fi
    local items=(
      "CDN mode         : $lbl_mode"
      "CDN domain       : ${C_DOMAIN:-<not set>}"
      "$lbl_cred"
      "$lbl_port"
      "ECH              : $C_ECH"
      "Client address   : $C_ADDR"
      "VLESS Encryption : $lbl_enc"
      "XHTTP mode       : $C_XMODE   (pad+xmux: $C_XMUX)"
      "Fingerprint      : $C_FP"
      "Keys             : $([ $regen = 1 ] && echo "REGENERATE on apply" || echo "keep existing (if any)")"
      "Show Cloudflare checklist"
      ">> Apply & install"
      "Back")
    menu "Xray Cloudflare CDN profile  (XHTTP + TLS + VLESS Encryption + ECH, fake website)" "$sel" "${items[@]}"
    sel=$MENU
    case $MENU in
      0) pick "Cloudflare CDN mode" "$C_MODE" origin tunnel; C_MODE=$PICK ;;
      1) ask "CDN domain (e.g. cdn.example.com)" "$C_DOMAIN"; C_DOMAIN=$ANS
         [ "$C_ECH" = off ] && C_ADDR=$C_DOMAIN ;;
      2) if [ "$C_MODE" = tunnel ]; then
           ask "Paste Cloudflare Zero Trust Tunnel token (eyJ...)" "$C_TOKEN"
           # strip accidental "cloudflared service install " prefix if user pasted full command
           ANS=${ANS##* }
           C_TOKEN=$ANS
         else
           menu "Origin certificate" 0 "Set certificate + private key" "Back"
           if [ "$MENU" = 0 ]; then read_pem "$STATE/cdn-cert.pem" "Origin CERTIFICATE" cert && read_pem "$STATE/cdn-key.pem" "Origin PRIVATE KEY" key; pause; fi
         fi ;;
      3) if [ "$C_MODE" != tunnel ]; then pick "Cloudflare HTTPS port (443 is taken by REALITY)" "$C_PORT" $CF_HTTPS_PORTS; C_PORT=$PICK; fi ;;
      4) pick "ECH (hides your domain from the GFW; needs a recent Xray/mihomo client)" "$C_ECH" on off; C_ECH=$PICK
         if [ "$C_ECH" = on ]; then [ "$C_ADDR" = "$C_DOMAIN" ] && C_ADDR=cloudflare-ech.com
         else [ "$C_ADDR" = cloudflare-ech.com ] && C_ADDR=${C_DOMAIN:-cloudflare-ech.com}; fi ;;
      5) ask "Address clients dial (cloudflare-ech.com, your domain, or a CF-optimized domain/IP)" "$C_ADDR"; C_ADDR=$ANS ;;
      6) pick "VLESS Encryption" "$C_ENC" x25519 mlkem768 none; C_ENC=$PICK ;;
      7) pick "XHTTP mode (auto works with gRPC enabled on Cloudflare; packet-up works everywhere)" "$C_XMODE" auto packet-up stream-up; C_XMODE=$PICK
         pick "XHTTP randomized padding + xmux (anti-fingerprint)" "$C_XMUX" on off; C_XMUX=$PICK ;;
      8) pick "uTLS fingerprint" "$C_FP" $FINGERPRINTS; C_FP=$PICK ;;
      9) regen=$((1 - regen)) ;;
      10) cdn_guide; pause ;;
      11) REGEN=$regen run_step apply_cdn && { load_all; regen=0; }; pause ;;
      12) return ;;
    esac
  done
}

remove_direct() { load_all; D_ENABLED=0; save_direct; apply_xray; apply_caddy; regen_outputs; ok "Direct profile removed (settings kept)"; }
remove_cdn()    { load_all; C_ENABLED=0; save_cdn; apply_xray; apply_caddy; remove_cloudflared; regen_outputs; ok "CDN profile removed (settings kept)"; }

self_steal_menu() {
  local ss sel=0
  ss="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/setup-self-steal.sh"
  if [ ! -f "$ss" ]; then
    warn "setup-self-steal.sh not found next to proxy-setup.sh ($ss)."
    echo "Upload setup-self-steal.sh into the same directory as proxy-setup.sh, then open this menu again."
    pause; return
  fi
  while :; do
    local st="not configured"
    if [ -f "$STATE/self-steal.conf" ]; then
      local dom lis
      dom=$(sed -n 's/^SS_DOMAIN="\([^"]*\)"/\1/p' "$STATE/self-steal.conf" | head -n1)
      lis=$(sed -n 's/^SS_LISTEN="\([^"]*\)"/\1/p' "$STATE/self-steal.conf" | head -n1)
      st="${dom:-<no domain>} -> ${lis:-127.0.0.1:8444}"
    fi
    menu "Nginx Self-Steal (for Xray Direct REALITY)  [$st]" "$sel" \
      "Edit self-steal.conf (domain, cert mode, port)" \
      ">> Apply Nginx self-steal & wire into Xray" \
      "Check status & TLS 1.3 + HTTP/2 handshake" \
      "Remove Nginx self-steal" \
      "Back"
    sel=$MENU
    case $MENU in
      0) bash "$ss" init ;;
      1) bash "$ss" apply || true; pause ;;
      2) bash "$ss" status || true; pause ;;
      3) bash "$ss" remove || true; pause ;;
      4) return ;;
    esac
  done
}

xray_menu() {
  local sel=0
  while :; do
    load_all
    local sd="off" sc="off" ss_lbl="off"
    [ "$D_ENABLED" = 1 ] && sd="ON  $D_SECURITY/$(d_net)/enc=$D_ENC :$([ "$D_SECURITY" = tls ] && echo 443 || echo "$D_PORT")"
    [ "$C_ENABLED" = 1 ] && sc="ON  $C_MODE $C_DOMAIN:$(c_client_port) ech=$C_ECH enc=$C_ENC"
    [ -n "$D_TARGET" ] && ss_lbl="$D_SNI -> $D_TARGET"
    menu "Xray (main)" "$sel" \
      "Direct profile      [$sd]" \
      "Cloudflare CDN      [$sc]" \
      "Self-steal (Nginx)  [$ss_lbl]" \
      "Disable direct profile" \
      "Disable CDN profile" \
      "Update Xray core" \
      "Back"
    sel=$MENU
    case $MENU in
      0) direct_menu ;;
      1) cdn_menu ;;
      2) self_steal_menu ;;
      3) run_step remove_direct; pause ;;
      4) run_step remove_cdn; pause ;;
      5) run_step bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install && systemctl restart xray; pause ;;
      6) return ;;
    esac
  done
}

# ============================================================================
#  HYSTERIA2
# ============================================================================
hop_unit() {
  local a=${H_HOP_RANGE%-*} b=${H_HOP_RANGE#*-}
  cat > /usr/local/sbin/hy2-porthop.sh <<EOF
#!/bin/bash
# Redirect UDP $a-$b to the Hysteria2 port $H_PORT (port hopping). Generated by proxy-setup.sh
IFACE=\$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if(\$i=="dev"){print \$(i+1); exit}}')
RULE="-i \$IFACE -p udp --dport $a:$b -j REDIRECT --to-ports $H_PORT"
case "\$1" in
  start) iptables -t nat -C PREROUTING \$RULE 2>/dev/null || iptables -t nat -A PREROUTING \$RULE
         if command -v ip6tables >/dev/null && [ "\$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null)" = 0 ]; then
           ip6tables -t nat -C PREROUTING \$RULE 2>/dev/null || ip6tables -t nat -A PREROUTING \$RULE 2>/dev/null || true
         fi ;;
  stop)  iptables -t nat -D PREROUTING \$RULE 2>/dev/null || true
         ip6tables -t nat -D PREROUTING \$RULE 2>/dev/null || true ;;
esac
EOF
  chmod +x /usr/local/sbin/hy2-porthop.sh
  cat > /etc/systemd/system/hy2-porthop.service <<'EOF'
[Unit]
Description=Hysteria2 UDP port hopping (iptables redirect)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/hy2-porthop.sh start
ExecStop=/usr/local/sbin/hy2-porthop.sh stop

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}

remove_hop() {
  if [ -f /etc/systemd/system/hy2-porthop.service ]; then
    systemctl disable --now hy2-porthop.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/hy2-porthop.service /usr/local/sbin/hy2-porthop.sh
    systemctl daemon-reload
  fi
}

build_hy2_config() { # build_hy2_config out_file
  local out=$1 cnt uname uu up d
  ensure_users
  cnt=$(user_count)
  {
    echo "# Generated by proxy-setup.sh"
    echo "listen: :$H_PORT"
    if [ "$H_TLS" = acme ]; then
      echo "acme:"
      echo "  domains:"
      echo "    - $H_DOMAIN"
      [ -n "$H_EMAIL" ] && echo "  email: $H_EMAIL"
    else
      echo "tls:"
      echo "  cert: $HY_DIR/server.crt"
      echo "  key: $HY_DIR/server.key"
    fi
    echo "auth:"
    if [ "$cnt" -gt 1 ]; then
      echo "  type: userpass"
      echo "  userpass:"
      while IFS=$'\t' read -r uname uu up; do
        [ -n "$uname" ] && [ -n "$up" ] && echo "    $uname: \"$up\""
      done < "$USERS_FILE"
    else
      echo "  type: password"
      echo "  password: \"$H_PASS\""
    fi
    if [ "$H_OBFS" = salamander ]; then
      echo "obfs:"; echo "  type: salamander"; echo "  salamander:"; echo "    password: \"$H_OBFS_PASS\""
    fi
    echo "masquerade:"
    if [ "$H_MASQ_TYPE" = file ]; then
      echo "  type: file"
      echo "  file:"
      echo "    dir: $SITE_DIR"
    else
      echo "  type: proxy"
      echo "  proxy:"
      echo "    url: $H_MASQ"
      echo "    rewriteHost: true"
    fi
    if [ "$H_SNIFF" = on ]; then
      echo "sniff:"
      echo "  enable: true"
      echo "  timeout: 2s"
      echo "  rewriteDomain: false"
      echo "  tcpPorts: 80,443,8000-9000"
      echo "  udpPorts: all"
    fi
    echo "outbounds:"
    echo "  - name: direct"
    echo "    type: direct"
    if [ "$W_ENABLED" = 1 ] && [ -f "$WARPDIR/xray-warp.json" ]; then
      echo "  - name: warp"
      echo "    type: socks5"
      echo "    socks5:"
      echo "      addr: 127.0.0.1:$WARP_SOCKS_PORT"
    fi
    echo "acl:"
    echo "  inline:"
    echo "    - reject(10.0.0.0/8)"
    echo "    - reject(172.16.0.0/12)"
    echo "    - reject(192.168.0.0/16)"
    echo "    - reject(127.0.0.0/8)"
    echo "    - reject(fc00::/7)"
    if [ "$W_ENABLED" = 1 ] && [ -f "$WARPDIR/xray-warp.json" ]; then
      if [ "$W_MODE" = all ]; then
        echo "    - warp(all)"
      else
        for d in ${W_DOMAINS//,/ }; do
          case "$d" in
            http://*|https://*) d=${d#*://}; d=${d%%/*}; [ -n "$d" ] && echo "    - warp(suffix:$d)" ;;
            domain:*) echo "    - warp(suffix:${d#domain:})" ;;
            full:*)   echo "    - warp(${d#full:})" ;;
            geosite:*|ext:*|regexp:*|keyword:*|"") ;;
            *)        echo "    - warp(suffix:$d)" ;;
          esac
        done
        echo "    - direct(all)"
      fi
    else
      echo "    - direct(all)"
    fi
  } > "$out"
}

apply_hy2() {
  ensure_base; install_hysteria; ensure_users
  if [ "$H_TLS" = acme ]; then
    valid_domain "$H_DOMAIN" || die "Set your Hysteria2 ACME domain first (DNS-only / grey cloud A record -> $(get_ip))"
    local res; res=$(getent ahostsv4 "$H_DOMAIN" | awk '{print $1; exit}')
    [ "$res" = "$(get_ip)" ] || warn "$H_DOMAIN resolves to '${res:-nothing}', not $(get_ip). Let's Encrypt ACME may fail until DNS points here."
  fi
  local busy; busy=$(port_busy "$H_PORT" udp)
  if [ -n "$busy" ] && [ "$busy" != hysteria ]; then die "UDP port $H_PORT is used by '$busy'"; fi
  if [ -z "$H_PASS" ]; then H_PASS=$(awk -F'\t' 'NR==1{print $3}' "$USERS_FILE"); fi
  [ -z "$H_PASS" ] || [ "${REGEN:-0}" = 1 ] && H_PASS=$(rand_pass 24)
  [ -z "$H_OBFS_PASS" ] || [ "${REGEN:-0}" = 1 ] && H_OBFS_PASS=$(rand_pass 20)
  sync_default_user

  mkdir -p "$HY_DIR"
  if [ "$H_TLS" != acme ]; then
    if [ ! -f "$HY_DIR/server.crt" ] || [ "${REGEN:-0}" = 1 ] || ! openssl x509 -in "$HY_DIR/server.crt" -noout -subject 2>/dev/null | grep -q "$H_SNI"; then
      say "Generating self-signed certificate for $H_SNI (pinned in client configs)"
      openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -days 3650 \
        -keyout "$HY_DIR/server.key" -out "$HY_DIR/server.crt" -subj "/CN=$H_SNI" -addext "subjectAltName=DNS:$H_SNI" 2>/dev/null
    fi
    id hysteria >/dev/null 2>&1 && chown hysteria:hysteria "$HY_DIR/server.key" "$HY_DIR/server.crt"
    chmod 600 "$HY_DIR/server.key"
    H_PIN=$(openssl x509 -in "$HY_DIR/server.crt" -noout -fingerprint -sha256 | cut -d= -f2)
    H_PUBPIN=$(openssl x509 -in "$HY_DIR/server.crt" -noout -pubkey | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64)
  fi
  [ "$H_MASQ_TYPE" = file ] && write_fake_site

  H_ENABLED=1
  if [ "$W_ENABLED" = 1 ] && [ -f "$WARPDIR/xray-warp.json" ]; then
    apply_xray
  fi

  build_hy2_config "$HY_CONF.new"
  [ -f "$HY_CONF" ] && cp "$HY_CONF" "$HY_CONF.bak"
  mv "$HY_CONF.new" "$HY_CONF"
  id hysteria >/dev/null 2>&1 && chown hysteria:hysteria "$HY_CONF"
  chmod 640 "$HY_CONF"

  if [ "$H_HOP" = on ]; then hop_unit; systemctl enable --now hy2-porthop.service >/dev/null; systemctl restart hy2-porthop.service
  else remove_hop; fi

  systemctl enable hysteria-server.service >/dev/null 2>&1
  systemctl restart hysteria-server.service; sleep 2
  systemctl is-active --quiet hysteria-server.service || { journalctl -u hysteria-server --no-pager -n 30; die "Hysteria2 failed to start"; }
  ok "Hysteria2 running on UDP $H_PORT"
  open_port "$H_PORT/udp"
  [ "$H_TLS" = acme ] && open_port 80/tcp
  [ "$H_HOP" = on ] && open_port "${H_HOP_RANGE/-/:}/udp"
  save_hy2
  regen_outputs
  show_profile hy2
  show_files_hint
  echo
  echo "Remember: allow UDP $H_PORT$([ "$H_HOP" = on ] && echo " and UDP $H_HOP_RANGE") in your cloud provider's firewall/security group."
}

remove_hy2() {
  load_all
  systemctl disable --now hysteria-server.service >/dev/null 2>&1 || true
  remove_hop
  H_ENABLED=0; save_hy2
  if [ "$W_ENABLED" = 1 ]; then apply_xray; fi
  regen_outputs
  ok "Hysteria2 stopped (settings kept)"
}

hy2_menu() {
  load_all
  local sel=0 regen=0
  while :; do
    local st="off" tls_lbl masq_lbl; [ "$H_ENABLED" = 1 ] && st="ON"
    if [ "$H_TLS" = acme ]; then tls_lbl="ACME Let's Encrypt ($H_DOMAIN)"
    else tls_lbl="self-signed pinned (SNI: $H_SNI)"; fi
    if [ "$H_MASQ_TYPE" = file ]; then masq_lbl="local fake site ($SITE_DIR)"
    else masq_lbl="proxy ($H_MASQ)"; fi
    local items=(
      "Port (UDP)       : $H_PORT"
      "Port hopping     : $H_HOP $([ "$H_HOP" = on ] && echo "($H_HOP_RANGE)")"
      "Obfuscation      : $H_OBFS $([ "$H_OBFS" = salamander ] && echo "(looks random, no HTTP/3 masquerade)" || echo "(looks like HTTP/3)")"
      "TLS mode         : $tls_lbl"
      "Masquerade       : $masq_lbl"
      "Sniffing (ACL)   : $H_SNIFF"
      "Client up/down   : ${H_UP:-auto (BBR)} / ${H_DOWN:-auto (BBR)}"
      "Keys             : $([ $regen = 1 ] && echo "REGENERATE on apply" || echo "keep existing (if any)")"
      ">> Apply & install   [currently $st]"
      "Disable Hysteria2"
      "Back")
    menu "Hysteria2 (backup)  - UDP/QUIC, independent from Xray" "$sel" "${items[@]}"
    sel=$MENU
    case $MENU in
      0) ask "UDP port" "$H_PORT"; [[ $ANS =~ ^[0-9]+$ ]] && H_PORT=$ANS ;;
      1) pick "Port hopping (helps when one UDP port gets throttled)" "$H_HOP" off on; H_HOP=$PICK
         if [ "$H_HOP" = on ]; then ask "Port range (start-end)" "$H_HOP_RANGE"; [[ $ANS =~ ^[0-9]+-[0-9]+$ ]] && H_HOP_RANGE=$ANS; fi ;;
      2) pick "Obfuscation" "$H_OBFS" off salamander; H_OBFS=$PICK ;;
      3) pick "TLS mode (acme = real Let's Encrypt cert with own domain; selfsigned = no domain)" "$H_TLS" selfsigned acme; H_TLS=$PICK
         if [ "$H_TLS" = acme ]; then
           ask "Domain (DNS-only / grey cloud A record -> $(get_ip))" "$H_DOMAIN"; H_DOMAIN=$ANS
           ask "ACME email (optional)" "$H_EMAIL"; H_EMAIL=$ANS
         else
           ask "SNI for the self-signed cert" "$H_SNI"; H_SNI=$ANS
         fi ;;
      4) pick "Masquerade type (file = serve local fake site over HTTP/3; proxy = reverse-proxy URL)" "$H_MASQ_TYPE" proxy file; H_MASQ_TYPE=$PICK
         [ "$H_MASQ_TYPE" = proxy ] && { ask "Masquerade URL (served to browsers/probes)" "$H_MASQ"; H_MASQ=$ANS; } ;;
      5) pick "Protocol sniffing (enables domain ACL/WARP routing in Hysteria2)" "$H_SNIFF" on off; H_SNIFF=$PICK ;;
      6) echo "Leave empty for BBR (recommended). Set e.g. '30 mbps' / '100 mbps' to use Brutal (your real line speed)."
         ask "Client upload (your upload speed)" "$H_UP"; H_UP=$ANS
         ask "Client download (your download speed)" "$H_DOWN"; H_DOWN=$ANS ;;
      7) regen=$((1 - regen)) ;;
      8) REGEN=$regen run_step apply_hy2 && { load_all; regen=0; }; pause ;;
      9) run_step remove_hy2; pause; load_all ;;
      10) return ;;
    esac
  done
}

# ============================================================================
#  SERVER TUNING (IPv6 toggle, CAKE speed cap, BBR + UDP buffers)
# ============================================================================
TUNE_SYSCTL_V6=/etc/sysctl.d/99-disable-ipv6.conf
TUNE_SYSCTL_NET=/etc/sysctl.d/99-proxy-net.conf
TUNE_SWAP=/swapfile-proxy
CAKE_MOD=/etc/modules-load.d/cake.conf
CAKE_CONF=/etc/default/cake-shaper
CAKE_HELPER=/usr/local/sbin/cake-shaper.sh
CAKE_UNIT=/etc/systemd/system/cake-shaper.service

apply_swap() {
  if [ "$T_SWAP" = off ]; then
    if [ -f "$TUNE_SWAP" ]; then
      say "Removing swap file $TUNE_SWAP"
      swapoff "$TUNE_SWAP" 2>/dev/null || true
      rm -f "$TUNE_SWAP"
      sed -i "\|^$TUNE_SWAP |d" /etc/fstab
    fi
    return 0
  fi
  local cur_mb=0 want_mb=0
  case "$T_SWAP" in
    512M) want_mb=512 ;; 1G) want_mb=1024 ;; 2G) want_mb=2048 ;;
    *) warn "Unsupported swap size '$T_SWAP'"; return 0 ;;
  esac
  if [ -f "$TUNE_SWAP" ]; then
    cur_mb=$(( $(stat -c%s "$TUNE_SWAP") / 1048576 ))
  fi
  if [ "$cur_mb" -ne "$want_mb" ]; then
    say "Creating $T_SWAP swap file at $TUNE_SWAP (helps 512MB RAM VPS avoid OOM)"
    swapoff "$TUNE_SWAP" 2>/dev/null || true
    rm -f "$TUNE_SWAP"
    fallocate -l "$T_SWAP" "$TUNE_SWAP" 2>/dev/null || dd if=/dev/zero of="$TUNE_SWAP" bs=1M count="$want_mb" status=none
    chmod 600 "$TUNE_SWAP"
    mkswap "$TUNE_SWAP" >/dev/null
  fi
  swapon --show=NAME 2>/dev/null | grep -qx "$TUNE_SWAP" || swapon "$TUNE_SWAP"
  grep -q "^$TUNE_SWAP " /etc/fstab || echo "$TUNE_SWAP none swap sw 0 0" >> /etc/fstab
  sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true
}

apply_tune() {
  ensure_base
  local iface; iface=$(get_iface)

  if [ "$T_BBR" = yes ]; then
    say "Enabling BBR, TCP fast-resume/MTU probing & 16MB UDP buffers"
    cat > "$TUNE_SYSCTL_NET" <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
vm.swappiness = 10
EOF
    sysctl -p "$TUNE_SYSCTL_NET" >/dev/null || true
  else
    rm -f "$TUNE_SYSCTL_NET"
  fi

  if [ "$T_NTP" = yes ] && command -v timedatectl >/dev/null 2>&1; then
    say "Enabling NTP time sync (prevents REALITY maxTimeDiff clock drift)"
    timedatectl set-ntp true 2>/dev/null || { apt-get install -y systemd-timesyncd >/dev/null 2>&1 && timedatectl set-ntp true 2>/dev/null || true; }
  fi

  apply_swap

  if [ "$T_IPV6_OFF" = yes ]; then
    say "Disabling IPv6 (permanent)"
    printf 'net.ipv6.conf.all.disable_ipv6 = 1\nnet.ipv6.conf.default.disable_ipv6 = 1\n' > "$TUNE_SYSCTL_V6"
    sysctl -p "$TUNE_SYSCTL_V6" >/dev/null
    [ -n "$iface" ] && sysctl -w "net.ipv6.conf.$iface.disable_ipv6=1" >/dev/null 2>&1 || true
  else
    say "Keeping IPv6 enabled"
    rm -f "$TUNE_SYSCTL_V6"
    sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1 || true
    sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1 || true
    [ -n "$iface" ] && sysctl -w "net.ipv6.conf.$iface.disable_ipv6=0" >/dev/null 2>&1 || true
  fi

  if [ "$T_BW" = off ]; then
    say "Speed cap disabled"
    systemctl disable --now cake-shaper.service >/dev/null 2>&1 || true
    [ -n "$iface" ] && tc qdisc del dev "$iface" root 2>/dev/null || true
    rm -f "$CAKE_UNIT" "$CAKE_HELPER" "$CAKE_CONF" "$CAKE_MOD"
    systemctl daemon-reload
  else
    say "Loading CAKE module"
    if ! modprobe sch_cake 2>/dev/null; then
      apt-get install -y "linux-modules-extra-$(uname -r)" || true
      modprobe sch_cake || die "sch_cake is not available on this kernel"
    fi
    echo sch_cake > "$CAKE_MOD"
    printf 'BANDWIDTH=%s\nDISABLE_IPV6=%s\n' "$T_BW" "$T_IPV6_OFF" > "$CAKE_CONF"
    cat > "$CAKE_HELPER" <<'EOF'
#!/bin/bash
. /etc/default/cake-shaper
IFACE=$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
[ -n "$IFACE" ] || exit 1
modprobe sch_cake 2>/dev/null || true
[ "$DISABLE_IPV6" = yes ] && sysctl -w net.ipv6.conf."$IFACE".disable_ipv6=1 >/dev/null 2>&1
tc qdisc replace dev "$IFACE" root cake bandwidth "$BANDWIDTH"
EOF
    chmod +x "$CAKE_HELPER"
    cat > "$CAKE_UNIT" <<'EOF'
[Unit]
Description=CAKE traffic shaper (proxy-setup.sh)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/cake-shaper.sh

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable cake-shaper.service >/dev/null 2>&1
    systemctl restart cake-shaper.service
  fi

  T_APPLIED=1; save_tune
  # freedom outbound strategy depends on IPv6 setting
  if [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ]; then apply_xray; fi
  # port hopping v6 rule depends on IPv6 setting
  [ "$H_ENABLED" = 1 ] && [ "$H_HOP" = on ] && systemctl restart hy2-porthop.service

  echo
  echo "Interface : $iface"
  echo "IPv6 off  : $(sysctl -n net.ipv6.conf.all.disable_ipv6) (1 = disabled)"
  echo "CC        : $(sysctl -n net.ipv4.tcp_congestion_control)"
  echo "NTP sync  : $(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo n/a)"
  echo "Swap      : $(swapon --show=NAME,SIZE --noheadings 2>/dev/null | tr '\n' ' ' || echo none)"
  [ -n "$iface" ] && tc qdisc show dev "$iface" | head -n 3
}

remove_tune() {
  local iface; iface=$(get_iface)
  systemctl disable --now cake-shaper.service >/dev/null 2>&1 || true
  [ -n "$iface" ] && tc qdisc del dev "$iface" root 2>/dev/null || true
  rm -f "$CAKE_UNIT" "$CAKE_HELPER" "$CAKE_CONF" "$CAKE_MOD" "$TUNE_SYSCTL_V6" "$TUNE_SYSCTL_NET"
  if [ -f "$TUNE_SWAP" ]; then
    swapoff "$TUNE_SWAP" 2>/dev/null || true
    rm -f "$TUNE_SWAP"
    sed -i "\|^$TUNE_SWAP |d" /etc/fstab
  fi
  systemctl daemon-reload
  sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1 || true
  sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1 || true
  [ -n "$iface" ] && sysctl -w "net.ipv6.conf.$iface.disable_ipv6=0" >/dev/null 2>&1 || true
  load_all; T_APPLIED=0; T_SWAP=off; save_tune
  ok "Tuning reverted (IPv6 on, no cap, swap/BBR files removed - reboot to fully reset the CC)"
}

tune_menu() {
  load_all
  local sel=0
  while :; do
    menu "Server tuning" "$sel" \
      "Disable IPv6     : $T_IPV6_OFF" \
      "Speed cap (CAKE) : $T_BW   (shapes server->you, e.g. 90% of your plan)" \
      "BBR + TCP/UDP    : $T_BBR  (BBR, MTU probe, no idle slow-start, 16MB UDP)" \
      "NTP time sync    : $T_NTP  (prevents REALITY clock-drift errors)" \
      "Swap file        : $T_SWAP (helpful on 512MB RAM VPS)" \
      ">> Apply   [currently $([ "$T_APPLIED" = 1 ] && echo applied || echo "not applied")]" \
      "Revert everything" \
      "Back"
    sel=$MENU
    case $MENU in
      0) pick "Disable IPv6 on the server?" "$T_IPV6_OFF" yes no; T_IPV6_OFF=$PICK ;;
      1) ask "Speed cap: e.g. 27mbit, 50, 1gbit, or 'off'" "$T_BW"
         if [ "$ANS" = off ]; then T_BW=off
         elif [[ $ANS =~ ^[0-9]+(\.[0-9]+)?$ ]]; then T_BW="${ANS}mbit"
         elif [[ $ANS =~ ^[0-9]+(\.[0-9]+)?(kbit|mbit|gbit)$ ]]; then T_BW=$ANS
         else warn "Invalid value '$ANS'"; pause; fi ;;
      2) pick "BBR + TCP/UDP sysctl tuning" "$T_BBR" yes no; T_BBR=$PICK ;;
      3) pick "Enable NTP time sync?" "$T_NTP" yes no; T_NTP=$PICK ;;
      4) pick "Swap file size (off = none; 1G recommended for 512MB RAM)" "$T_SWAP" off 512M 1G 2G; T_SWAP=$PICK ;;
      5) run_step apply_tune && load_all; pause ;;
      6) run_step remove_tune; pause; load_all ;;
      7) return ;;
    esac
  done
}

# ============================================================================
#  WARP (Cloudflare WARP as an Xray outbound)
# ============================================================================
warp_register() {
  mkdir -p "$WARPDIR"; cd "$WARPDIR"
  if [ ! -f wgcf-account.toml ] && ! command -v wgcf >/dev/null 2>&1; then
    say "Downloading wgcf"
    local arch url
    case "$(uname -m)" in x86_64) arch=amd64;; aarch64) arch=arm64;; *) die "Unsupported CPU $(uname -m)";; esac
    url=$(curl -s https://api.github.com/repos/ViRb3/wgcf/releases/latest | jq -r --arg a "linux_$arch" '.assets[] | select(.name | endswith($a)) | .browser_download_url' | head -n1)
    [ -n "$url" ] || die "Could not find the wgcf download"
    curl -fL -o /usr/local/bin/wgcf "$url"; chmod +x /usr/local/bin/wgcf
  fi
  if [ ! -f wgcf-account.toml ]; then
    say "Registering a free WARP account"
    wgcf register --accept-tos || die "Registration failed (Cloudflare may refuse datacenter IPs). Run 'wgcf register && wgcf generate' on your PC and upload wgcf-account.toml + wgcf-profile.conf to $WARPDIR"
  fi
  [ -f wgcf-profile.conf ] || wgcf generate

  local P=$WARPDIR/wgcf-profile.conf priv pub ep addr mtu host port ip
  priv=$(sed -n 's/^PrivateKey *= *//p' "$P" | head -n1)
  pub=$(sed -n 's/^PublicKey *= *//p' "$P" | head -n1)
  ep=$(sed -n 's/^Endpoint *= *//p' "$P" | head -n1)
  addr=$(grep -i '^Address' "$P" | grep -o '[0-9]\+\.[0-9]\+\.[0-9]\+\.[0-9]\+/[0-9]\+' | head -n1)
  mtu=$(sed -n 's/^MTU *= *//p' "$P" | head -n1); mtu=${mtu:-1280}
  [ -n "$priv" ] && [ -n "$pub" ] && [ -n "$ep" ] && [ -n "$addr" ] || { cat "$P"; die "Could not read the WARP profile"; }
  host=${ep%:*}; port=${ep##*:}
  ip=$(getent ahostsv4 "$host" | awk '{print $1; exit}')
  [ -n "$ip" ] && ep="$ip:$port"
  jq -n --arg key "$priv" --arg addr "$addr" --arg pub "$pub" --arg ep "$ep" --argjson mtu "$mtu" '
    { tag: "warp", protocol: "wireguard",
      settings: { secretKey: $key, address: [$addr], mtu: $mtu,
                  peers: [ { publicKey: $pub, endpoint: $ep, allowedIPs: ["0.0.0.0/0"] } ],
                  domainStrategy: "ForceIPv4" } }' > "$WARPDIR/xray-warp.json"
}

apply_warp() {
  [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ] || [ "$H_ENABLED" = 1 ] || die "Install Xray or Hysteria2 first"
  if [ "$W_MODE" != all ]; then
    local trimmed=${W_DOMAINS//[,[:space:]]/}
    [ -n "$trimmed" ] || die "Domains list is empty - enter at least one domain, or switch Mode to 'all'"
  fi
  ensure_base
  warp_register
  W_ENABLED=1
  apply_xray
  save_warp
  if [ "$H_ENABLED" = 1 ]; then
    build_hy2_config "$HY_CONF.new"
    [ -f "$HY_CONF" ] && cp "$HY_CONF" "$HY_CONF.bak"
    mv "$HY_CONF.new" "$HY_CONF"
    id hysteria >/dev/null 2>&1 && chown hysteria:hysteria "$HY_CONF"
    chmod 640 "$HY_CONF"
    systemctl restart hysteria-server.service
    ok "Hysteria2 updated to route matching traffic via WARP"
  fi
  if [ "$W_MODE" = all ]; then ok "ALL Xray & Hysteria2 traffic now exits via WARP (Cloudflare IP)"
  else ok "WARP used for: $W_DOMAINS (Xray + Hysteria2)"; fi
  echo "Test: https://www.cloudflare.com/cdn-cgi/trace shows warp=on (only if cloudflare.com is routed via WARP)."
}

remove_warp() {
  load_all; W_ENABLED=0; save_warp
  if [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ] || command -v xray >/dev/null 2>&1; then apply_xray; fi
  if [ "$H_ENABLED" = 1 ]; then
    build_hy2_config "$HY_CONF.new"
    mv "$HY_CONF.new" "$HY_CONF"
    id hysteria >/dev/null 2>&1 && chown hysteria:hysteria "$HY_CONF"
    chmod 640 "$HY_CONF"
    systemctl restart hysteria-server.service
  fi
  ok "WARP outbound removed (Xray + Hysteria2)"
}

warp_menu() {
  load_all
  local sel=0
  while :; do
    menu "WARP outbound (changes the EXIT IP of the server; does not change what the GFW sees)" "$sel" \
      "Mode    : $W_MODE   (domains = only listed sites, all = every connection)" \
      "Domains : $W_DOMAINS" \
      ">> Apply   [currently $([ "$W_ENABLED" = 1 ] && echo ON || echo off)]" \
      "Remove WARP" \
      "Back"
    sel=$MENU
    case $MENU in
      0) pick "WARP mode" "$W_MODE" domains all; W_MODE=$PICK ;;
      1) ask "Space separated (e.g. openai.com netflix.com geosite:openai)" "$W_DOMAINS"; W_DOMAINS=$ANS ;;
      2) run_step apply_warp && load_all; pause ;;
      3) run_step remove_warp; pause; load_all ;;
      4) return ;;
    esac
  done
}

# ============================================================================
#  BACKUP / RESTORE / UNINSTALL
# ============================================================================
do_backup() {
  [ -d "$STATE" ] || die "Nothing to back up"
  local f="/root/proxy-setup-backup-$(date +%Y%m%d-%H%M%S).tar.gz"
  tar czf "$f" -C / "${STATE#/}" "${HY_DIR#/}" 2>/dev/null || tar czf "$f" -C / "${STATE#/}"
  chmod 600 "$f"
  ok "Backup saved: $f"
  echo "Copy it to your PC:   scp root@$(get_ip):$f ."
  echo "After a rebuild:      scp it back, then: bash proxy-setup.sh restore $(basename "$f")"
}

do_restore() {
  local f=$1
  [ -f "$f" ] || die "Backup file not found: $f"
  say "Restoring settings from $f"
  tar xzf "$f" -C /
  load_all
  ensure_base
  [ "$T_APPLIED" = 1 ] && apply_tune
  if [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ]; then
    install_xray
    [ "$W_ENABLED" = 1 ] && warp_register
    apply_xray; apply_caddy; apply_cloudflared
    if [ "$D_ENABLED" = 1 ]; then if [ "$D_SECURITY" = tls ]; then open_port 80/tcp; open_port 443/tcp; else open_port "$D_PORT/tcp"; fi; fi
    [ "$C_ENABLED" = 1 ] && [ "$C_MODE" != tunnel ] && open_port "$C_PORT/tcp"
  fi
  [ "$H_ENABLED" = 1 ] && apply_hy2
  regen_outputs
  ok "Restore complete. Same credentials as before - only the server IP may have changed."
  show_files_hint
}

uninstall_menu() {
  menu "Uninstall" 6 \
    "Xray (+ its profiles)" "Hysteria2" "Caddy + fake site" "Server tuning" "WARP" "EVERYTHING (incl. settings & client files)" "Back"
  case $MENU in
    0) confirm "Remove Xray?" && run_step bash -c 'systemctl disable --now xray; bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge' \
         && { load_all; D_ENABLED=0; C_ENABLED=0; save_direct; save_cdn; apply_caddy; remove_cloudflared; regen_outputs; } ;;
    1) confirm "Remove Hysteria2?" && run_step bash -c 'systemctl disable --now hysteria-server; bash <(curl -fsSL https://get.hy2.sh/) --remove' \
         && { remove_hop; load_all; H_ENABLED=0; save_hy2; regen_outputs; } ;;
    2) confirm "Remove Caddy and $SITE_DIR?" && run_step bash -c "systemctl disable --now caddy; apt-get purge -y caddy; rm -rf $SITE_DIR /etc/caddy" ;;
    3) run_step remove_tune ;;
    4) run_step remove_warp ;;
    5) if confirm "Really remove EVERYTHING?"; then
         systemctl disable --now xray hysteria-server caddy cloudflared-proxy >/dev/null 2>&1
         bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge || true
         bash <(curl -fsSL https://get.hy2.sh/) --remove || true
         apt-get purge -y caddy || true
         remove_hop; remove_tune; remove_cloudflared
         rm -rf "$STATE" "$OUT" "$SITE_DIR" "$HY_DIR" /etc/caddy /usr/local/bin/wgcf /usr/local/bin/cloudflared
         ok "Everything removed."
       fi ;;
    *) return ;;
  esac
  pause
}

backup_menu() {
  menu "Backup / restore settings" 0 "Create backup" "Restore from file" "Back"
  case $MENU in
    0) run_step do_backup ;;
    1) ask "Backup file path" "$(ls -1t /root/proxy-setup-backup-*.tar.gz 2>/dev/null | head -n1)"; run_step do_restore "$ANS" ;;
    *) return ;;
  esac
  pause
}

# ============================================================================
#  MAIN
# ============================================================================
status_line() {
  local x="off" c="off" h="off" t="-" u
  [ "$D_ENABLED" = 1 ] && x="$D_SECURITY/$(d_net)"
  [ "$C_ENABLED" = 1 ] && c="on"
  [ "$H_ENABLED" = 1 ] && h="on"
  [ "$T_APPLIED" = 1 ] && t="cap=$T_BW ipv6off=$T_IPV6_OFF"
  u=$(user_count)
  echo "IP $SERVER_IP | direct:$x cdn:$c hy2:$h | users:$u | tuning:$t | warp:$([ "$W_ENABLED" = 1 ] && echo "$W_MODE" || echo off)"
}

apply_users_change() {
  load_all
  if [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ]; then apply_xray; fi
  if [ "$H_ENABLED" = 1 ]; then
    build_hy2_config "$HY_CONF.new"
    [ -f "$HY_CONF" ] && cp "$HY_CONF" "$HY_CONF.bak"
    mv "$HY_CONF.new" "$HY_CONF"
    id hysteria >/dev/null 2>&1 && chown hysteria:hysteria "$HY_CONF"
    chmod 640 "$HY_CONF"
    systemctl restart hysteria-server.service
    ok "Hysteria2 updated"
  fi
  regen_outputs
}

show_user_configs() { # show_user_configs username
  local uname=$1 dir=$OUT n any=0
  load_all; regen_outputs
  [ "$(user_count)" -gt 1 ] && dir="$OUT/users/$uname"
  for n in xray-direct xray-cdn hy2; do
    if [ -f "$dir/$n-info.txt" ]; then
      OUT=$dir show_profile "$n"
      any=1
    fi
  done
  [ $any = 0 ] && warn "Nothing installed yet."
  echo "User config folder: $dir"
  echo "Download to PC:     scp -r root@$(get_ip):$dir ."
}

users_menu() {
  local sel=0
  while :; do
    load_all; ensure_users
    local cnt; cnt=$(user_count)
    menu "Users & client configs  ($cnt user(s))" "$sel" \
      "Show default user configs & QR" \
      "Show configs & QR for a specific user" \
      "List all users" \
      "Add user / device" \
      "Remove user / device" \
      "Back"
    sel=$MENU
    case $MENU in
      0) run_step show_all; pause ;;
      1) local -a unames=(); local u
         while IFS=$'\t' read -r u _ _; do [ -n "$u" ] && unames+=("$u"); done < "$USERS_FILE"
         pick "Select user to show" "${unames[0]}" "${unames[@]}"
         run_step show_user_configs "$PICK"; pause ;;
      2) echo; printf '%-16s  %-36s  %s\n' "USER" "XRAY UUID" "HYSTERIA2 PASS"
         printf '%-16s  %-36s  %s\n' "----" "---------" "--------------"
         while IFS=$'\t' read -r u uu up; do [ -n "$u" ] && printf '%-16s  %-36s  %s\n' "$u" "$uu" "$up"; done < "$USERS_FILE"
         echo; pause ;;
      3) ask "New username (letters, digits, _ or -)" ""
         local nu=$ANS
         if [[ ! $nu =~ ^[A-Za-z0-9_-]{1,24}$ ]]; then warn "Invalid username '$nu'"; pause; continue; fi
         if awk -F'\t' -v u="$nu" '$1==u{f=1} END{exit !f}' "$USERS_FILE"; then warn "User '$nu' already exists"; pause; continue; fi
         printf '%s\t%s\t%s\n' "$nu" "$(gen_uuid)" "$(rand_pass 24)" >> "$USERS_FILE"
         chmod 600 "$USERS_FILE"
         run_step apply_users_change && ok "Added user '$nu'. Configs saved in $OUT/users/$nu/"
         pause ;;
      4) if [ "$cnt" -le 1 ]; then warn "Cannot remove the only user."; pause; continue; fi
         local -a unames=(); local u
         while IFS=$'\t' read -r u _ _; do [ -n "$u" ] && unames+=("$u"); done < "$USERS_FILE"
         unames+=("Cancel")
         pick "Select user to REMOVE" "Cancel" "${unames[@]}"
         if [ "$PICK" != "Cancel" ] && confirm "Remove user '$PICK' and revoke their access?"; then
           awk -F'\t' -v u="$PICK" '$1!=u' "$USERS_FILE" > "$USERS_FILE.tmp"
           chmod 600 "$USERS_FILE.tmp"; mv "$USERS_FILE.tmp" "$USERS_FILE"
           # keep D_UUID/C_UUID/H_PASS synced with new first user
           IFS=$'\t' read -r _ D_UUID H_PASS < "$USERS_FILE"; C_UUID=$D_UUID
           save_direct; save_cdn; save_hy2
           run_step apply_users_change && ok "Removed user '$PICK'"
         fi
         pause ;;
      5) return ;;
    esac
  done
}

update_menu() {
  local sel=0 ff_st mc_st
  while :; do
    if command -v fastfetch >/dev/null 2>&1; then ff_st="installed ($(fastfetch --version | awk '{print $2}'))"
    else ff_st="not installed"; fi
    if command -v micro >/dev/null 2>&1; then mc_st="installed ($(micro --version | awk 'NR==1{print $2}'))"
    else mc_st="not installed"; fi
    menu "System updates & tools (fastfetch, micro)" "$sel" \
      "Update all OS packages & cores" \
      "Install / update fastfetch   [$ff_st]" \
      "Run fastfetch" \
      "Install / update micro       [$mc_st]" \
      "Back"
    sel=$MENU
    case $MENU in
      0) run_step do_system_update; pause ;;
      1) run_step install_fastfetch; pause ;;
      2) if command -v fastfetch >/dev/null 2>&1; then fastfetch; else warn "fastfetch is not installed yet."; fi; pause ;;
      3) run_step install_micro; pause ;;
      4) return ;;
    esac
  done
}

main_menu() {
  local sel=0
  while :; do
    load_all
    menu "Main Menu" "$sel" \
      "Xray (main)" \
      "Hysteria2 (backup)" \
      "Users & client configs / QR codes" \
      "Server tuning (IPv6, speed cap, BBR)" \
      "WARP outbound (Xray + Hysteria2)" \
      "Update system, cores & tools" \
      "Backup / restore settings" \
      "Uninstall" \
      "Exit"
    sel=$MENU
    case $MENU in
      0) xray_menu ;;
      1) hy2_menu ;;
      2) users_menu ;;
      3) tune_menu ;;
      4) warp_menu ;;
      5) update_menu ;;
      6) backup_menu ;;
      7) uninstall_menu ;;
      8) exit 0 ;;
    esac
  done
}

main() {
  need_root; check_os
  mkdir -p "$STATE"; chmod 700 "$STATE"
  case "${1:-}" in
    update)    do_system_update; exit ;;
    fastfetch) install_fastfetch; exit ;;
    micro)     install_micro; exit ;;
    show)      ensure_base; show_all; exit ;;
    backup)    do_backup; exit ;;
    restore)   [ -n "${2:-}" ] || die "Usage: $0 restore <backup.tar.gz>"; [ -f "$STATE/.last-update" ] || do_system_update; do_restore "$2"; exit ;;
    "") ;;
    *) die "Unknown command '$1' (use: update | fastfetch | micro | show | backup | restore FILE)" ;;
  esac
  if [ ! -f "$STATE/.last-update" ]; then
    say "First run on this server: bringing every package up to date before installing anything."
    run_step do_system_update || warn "System update had errors - continuing."
  elif [ $(( $(date +%s) - $(cat "$STATE/.last-update" 2>/dev/null || echo 0) )) -gt 604800 ]; then
    warn "Last system update was more than 7 days ago. Use 'Update system & cores' in the menu."
  fi
  ensure_base
  get_ip >/dev/null
  main_menu
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
