#!/usr/bin/env bash
# =============================================================================
# setup-self-steal.sh - Nginx self-steal companion for proxy-setup.sh
#
# Sets up a real Nginx HTTPS website (TLS 1.3 + HTTP/2 + Let's Encrypt) on a
# local loopback port (default 127.0.0.1:8444) and points Xray REALITY on :443
# to it as the fallback target.
#
# Usage (as root):
#   bash setup-self-steal.sh init     # create & edit /etc/proxy-setup/self-steal.conf
#   bash setup-self-steal.sh apply    # install nginx+certbot, obtain cert, wire into Xray
#   bash setup-self-steal.sh status   # check nginx, cert expiry & TLS 1.3 + h2 handshake
#   bash setup-self-steal.sh remove   # remove nginx self-steal vhost & reset Xray target
# =============================================================================

set -euo pipefail
umask 022

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROXY_SCRIPT="$SCRIPT_DIR/proxy-setup.sh"
STATE=/etc/proxy-setup
CONF=$STATE/self-steal.conf
CERT_DIR=$STATE/self-steal-certs

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a NEEDRESTART_SUSPEND=1

say()  { printf '\e[1;36m▸\e[0m %s\n' "$*"; }
ok()   { printf '\e[1;32m✔\e[0m %s\n' "$*"; }
warn() { printf '\e[1;33m▲\e[0m %s\n' "$*" >&2; }
die()  { printf '\e[1;31m✖\e[0m %s\n' "$*" >&2; exit 1; }

CURRENT_STEP="init"
STOPPED_SERVICES=()
on_err() {
  local rc=$?
  echo
  warn "Stopped during step: '$CURRENT_STEP' (exit $rc)"
  case "$CURRENT_STEP" in
    dns)      echo "  Fix: Point your domain's A record to this VPS IP (Cloudflare DNS-only / grey cloud)." ;;
    ports)    echo "  Fix: Stop the service using port 80/443 or pick a different SS_LISTEN port in $CONF." ;;
    certbot)  echo "  Fix: Make sure TCP 80 & 443 are open in your VPS cloud firewall (Azure/AWS/etc.) and DNS is grey cloud." ;;
    nginx)    echo "  Fix: Run 'nginx -t' and 'journalctl -u nginx -n 30' to see the exact Nginx error." ;;
    xray)     echo "  Fix: Run 'xray run -test -config /usr/local/etc/xray/config.json' to inspect the Xray error." ;;
  esac
  for svc in "${STOPPED_SERVICES[@]}"; do
    say "Restoring temporarily stopped service: $svc"
    systemctl start "$svc" 2>/dev/null || true
  done
  exit "$rc"
}
trap on_err ERR

need_root() { [ "$(id -u)" -eq 0 ] || die "Please run as root (use: sudo -i)"; }
valid_domain() { [[ $1 =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]]; }
port_owner() { ss -Hlnpt "sport = :$1" 2>/dev/null | grep -o 'users:(("[^"]*"' | head -n1 | cut -d'"' -f2; }

nginx_supports_http2_directive() {
  # Nginx >= 1.25.1 uses "http2 on;"; older versions (Ubuntu 22.04 / Debian 12) use "listen ... ssl http2;"
  local ver
  ver=$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)
  [ -n "$ver" ] || return 1
  local maj min pat
  IFS=. read -r maj min pat <<<"$ver"
  [ "$maj" -gt 1 ] || { [ "$maj" -eq 1 ] && [ "$min" -gt 25 ]; } || { [ "$maj" -eq 1 ] && [ "$min" -eq 25 ] && [ "${pat:-0}" -ge 1 ]; }
}

write_default_conf() {
  mkdir -p "$STATE"; chmod 700 "$STATE"
  cat > "$CONF" <<'EOF'
# ============================================================================
# Nginx Self-Steal configuration for Xray REALITY (proxy-setup.sh)
# Edit this file, then run:  bash setup-self-steal.sh apply
# ============================================================================

# 1) Your own domain (DNS A record -> VPS IP; if on Cloudflare, MUST be grey cloud / DNS only)
SS_DOMAIN=""

# 2) Email for Let's Encrypt expiry notifications (optional)
SS_EMAIL=""

# 3) Website root directory (drop your own index.html & assets here; never overwritten once customized)
SS_SITE_DIR="/var/www/self-steal"

# 4) Local address Nginx listens on & Xray REALITY forwards fallback probes to.
#    Make sure this port does not conflict with other services (default: 127.0.0.1:8444)
SS_LISTEN="127.0.0.1:8444"

# 5) Keep Nginx listening on TCP port 80 for HTTP->HTTPS redirect & automatic certbot renewals (yes | no)
SS_KEEP_PORT80="yes"

# 6) Certificate method:
#    certbot  - Let's Encrypt via certbot --nginx (needs TCP 80 & 443 open during issuance)
#    acme-cf  - Let's Encrypt DNS-01 via acme.sh + Cloudflare API token (no port 80 needed)
#    manual   - Supply your own existing fullchain.pem & privkey.pem below
SS_CERT_MODE="certbot"

# Only needed if SS_CERT_MODE="acme-cf" (Cloudflare API token with Zone:DNS:Edit)
SS_CF_TOKEN=""

# Only needed if SS_CERT_MODE="manual"
SS_CERT_FILE=""
SS_KEY_FILE=""

# 7) PROXY protocol v1 between Xray and Nginx (0 = standard HTTPS, 1 = Nginx logs real client IPs)
SS_XVER="0"
EOF
  chmod 600 "$CONF"
}

load_conf() {
  [ -f "$CONF" ] || die "Config not found: $CONF  (run: bash $0 init)"
  # shellcheck disable=SC1090
  . "$CONF"
  SS_DOMAIN=${SS_DOMAIN:-}
  SS_EMAIL=${SS_EMAIL:-}
  SS_SITE_DIR=${SS_SITE_DIR:-/var/www/self-steal}
  SS_LISTEN=${SS_LISTEN:-127.0.0.1:8444}
  SS_KEEP_PORT80=${SS_KEEP_PORT80:-yes}
  SS_CERT_MODE=${SS_CERT_MODE:-certbot}
  SS_CF_TOKEN=${SS_CF_TOKEN:-}
  SS_CERT_FILE=${SS_CERT_FILE:-}
  SS_KEY_FILE=${SS_KEY_FILE:-}
  SS_XVER=${SS_XVER:-0}
  NGINX_AVAIL="/etc/nginx/sites-available/$SS_DOMAIN"
  NGINX_ENAB="/etc/nginx/sites-enabled/$SS_DOMAIN"
}

cmd_init() {
  if [ ! -f "$CONF" ]; then
    write_default_conf
    ok "Created $CONF"
  else
    say "Opening existing $CONF"
  fi
  local ed=""
  for ed in "${EDITOR:-}" micro nano vi; do
    [ -n "$ed" ] && command -v "$ed" >/dev/null 2>&1 && break
    ed=""
  done
  if [ -n "$ed" ] && [ -t 0 ]; then
    "$ed" "$CONF"
  else
    echo "Edit $CONF and then run:  bash $0 apply"
  fi
}

check_dns() {
  CURRENT_STEP="dns"
  local vps_ip res_ip
  vps_ip=$(curl -4 -s --max-time 8 https://api.ipify.org || curl -4 -s --max-time 8 https://ifconfig.me || hostname -I | awk '{print $1}')
  res_ip=$(getent ahostsv4 "$SS_DOMAIN" | awk '{print $1; exit}' || true)
  if [ -z "$res_ip" ]; then
    die "$SS_DOMAIN does not resolve to any IPv4 address. Add a DNS A record -> $vps_ip (grey cloud if on Cloudflare)."
  elif [ "$res_ip" != "$vps_ip" ]; then
    warn "$SS_DOMAIN resolves to $res_ip, but this VPS IP is $vps_ip."
    warn "If you use Cloudflare, make sure the A record is DNS-only (GREY cloud, not orange)!"
    if [ "$SS_CERT_MODE" = certbot ]; then
      die "Certbot HTTP-01 will fail until $SS_DOMAIN points directly to $vps_ip."
    fi
  else
    ok "DNS OK: $SS_DOMAIN -> $res_ip"
  fi
}

ensure_default_site() {
  # Avoid leaving the default Nginx welcome page ("Welcome to nginx!")
  if [ -f "$SS_SITE_DIR/index.html" ] && ! grep -qi "Welcome to nginx" "$SS_SITE_DIR/index.html"; then
    ok "Keeping your existing website in $SS_SITE_DIR"
    return 0
  fi
  say "Writing starter index.html in $SS_SITE_DIR (replace with your own files anytime)"
  mkdir -p "$SS_SITE_DIR"
  cat > "$SS_SITE_DIR/index.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>$SS_DOMAIN</title>
  <style>
    body{margin:0;font:17px/1.65 system-ui,-apple-system,sans-serif;color:#1f2933;background:#f8f9fa}
    main{max-width:720px;margin:80px auto;padding:0 24px}
    h1{font-size:2rem;margin-bottom:.5rem}p{color:#52606d}
  </style>
</head>
<body>
  <main>
    <h1>$SS_DOMAIN</h1>
    <p>Personal notes, technical essays, and project logs.</p>
    <p>New articles are published periodically. Thank you for visiting.</p>
  </main>
</body>
</html>
EOF
  printf 'User-agent: *\nAllow: /\n' > "$SS_SITE_DIR/robots.txt"
  chmod -R a+rX "$SS_SITE_DIR"
}

install_nginx_packages() {
  CURRENT_STEP="nginx"
  local pkgs=(nginx)
  [ "$SS_CERT_MODE" = certbot ] && pkgs+=(certbot python3-certbot-nginx)
  say "Installing ${pkgs[*]}"
  apt-get update -y
  apt-get install -y "${pkgs[@]}"
  rm -f /etc/nginx/sites-enabled/default
}

free_ports_for_certbot() {
  CURRENT_STEP="ports"
  local p owner
  for p in 80 443; do
    owner=$(port_owner "$p")
    [ -z "$owner" ] && continue
    case "$owner" in
      nginx) ;; # nginx is expected on 80 during certbot --nginx
      xray|caddy)
        say "Port $p is used by $owner - temporarily stopping $owner for certbot"
        systemctl stop "$owner"
        STOPPED_SERVICES+=("$owner") ;;
      *)
        die "TCP port $p is occupied by '$owner'. Stop/kill '$owner' first, then re-run 'bash $0 apply'." ;;
    esac
  done
}

check_listen_port() {
  CURRENT_STEP="ports"
  [[ $SS_LISTEN == unix:* || $SS_LISTEN == /* ]] && return 0
  local port=${SS_LISTEN##*:} owner
  owner=$(port_owner "$port")
  if [ -n "$owner" ] && [ "$owner" != nginx ]; then
    die "SS_LISTEN port $port is already used by '$owner'. Change SS_LISTEN in $CONF (e.g. 127.0.0.1:8445) and re-run."
  fi
}

obtain_cert() {
  CURRENT_STEP="certbot"
  mkdir -p "$CERT_DIR"
  case "$SS_CERT_MODE" in
    certbot)
      free_ports_for_certbot
      # Minimal HTTP vhost so certbot --nginx can complete HTTP-01 cleanly
      cat > "$NGINX_AVAIL" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $SS_DOMAIN;
    root $SS_SITE_DIR;
    index index.html;
}
EOF
      ln -sf "$NGINX_AVAIL" "$NGINX_ENAB"
      nginx -t && systemctl restart nginx
      if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow 80/tcp >/dev/null
        ufw allow 443/tcp >/dev/null
      fi
      local email_arg=(--register-unsafely-without-email)
      [ -n "$SS_EMAIL" ] && email_arg=(--email "$SS_EMAIL")
      say "Obtaining Let's Encrypt certificate via certbot certonly --nginx -d $SS_DOMAIN"
      certbot certonly --nginx -d "$SS_DOMAIN" \
        --non-interactive --agree-tos --keep-until-expiring \
        --deploy-hook "systemctl reload nginx" "${email_arg[@]}"
      RESOLVED_CERT="/etc/letsencrypt/live/$SS_DOMAIN/fullchain.pem"
      RESOLVED_KEY="/etc/letsencrypt/live/$SS_DOMAIN/privkey.pem"
      ;;
    acme-cf)
      [ -n "$SS_CF_TOKEN" ] || die "SS_CF_TOKEN is empty (set your Cloudflare Zone:DNS:Edit API token in $CONF)"
      if [ ! -x /root/.acme.sh/acme.sh ]; then
        say "Installing acme.sh"
        curl -fsSL https://get.acme.sh | sh -s -- ${SS_EMAIL:+email="$SS_EMAIL"}
      fi
      say "Requesting Let's Encrypt certificate via acme.sh (Cloudflare DNS-01)"
      CF_Token="$SS_CF_TOKEN" /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt
      CF_Token="$SS_CF_TOKEN" /root/.acme.sh/acme.sh --issue --dns dns_cf -d "$SS_DOMAIN" --keylength ec-256 || true
      /root/.acme.sh/acme.sh --install-cert -d "$SS_DOMAIN" --ecc \
        --fullchain-file "$CERT_DIR/fullchain.pem" \
        --key-file "$CERT_DIR/privkey.pem" \
        --reloadcmd "systemctl reload nginx"
      RESOLVED_CERT="$CERT_DIR/fullchain.pem"
      RESOLVED_KEY="$CERT_DIR/privkey.pem"
      ;;
    manual)
      [ -f "$SS_CERT_FILE" ] && [ -f "$SS_KEY_FILE" ] || die "Manual cert/key files not found: '$SS_CERT_FILE' / '$SS_KEY_FILE'"
      RESOLVED_CERT="$SS_CERT_FILE"
      RESOLVED_KEY="$SS_KEY_FILE"
      ;;
    *)
      die "Unknown SS_CERT_MODE '$SS_CERT_MODE' (use: certbot | acme-cf | manual)"
      ;;
  esac
  # Step 7: explicitly verify both fullchain.pem and privkey.pem exist and are valid
  [ -s "$RESOLVED_CERT" ] || die "Missing certificate file: $RESOLVED_CERT"
  [ -s "$RESOLVED_KEY" ]  || die "Missing private key file: $RESOLVED_KEY"
  local err
  if ! err=$(openssl x509 -in "$RESOLVED_CERT" -noout 2>&1); then
    [ -n "$err" ] && printf '  %s\n' "$err" >&2
    die "Invalid certificate: $RESOLVED_CERT"
  fi
  if ! err=$(openssl pkey -in "$RESOLVED_KEY" -noout 2>&1); then
    [ -n "$err" ] && printf '  %s\n' "$err" >&2
    die "Invalid private key: $RESOLVED_KEY"
  fi
  ok "Verified both cert & key: $RESOLVED_CERT + $RESOLVED_KEY"
}

write_nginx_vhost() { # write_nginx_vhost out_file cert_file key_file
  local out=$1 cert=$2 key=$3 pp="" realip="" listen_line http2_line=""
  if [ "$SS_XVER" = 1 ]; then
    pp=" proxy_protocol"
    realip="    set_real_ip_from 127.0.0.1;
    set_real_ip_from unix:;
    real_ip_header proxy_protocol;"
  fi
  if nginx_supports_http2_directive; then
    listen_line="listen $SS_LISTEN ssl$pp;"
    http2_line="    http2 on;"
  else
    listen_line="listen $SS_LISTEN ssl http2$pp;"
  fi

  {
    echo "# Generated by setup-self-steal.sh (edit $CONF and re-run apply)"
    if [ "$SS_KEEP_PORT80" = yes ]; then
      cat <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $SS_DOMAIN;
    location / { return 301 https://\$host\$request_uri; }
}

EOF
    fi
    cat <<EOF
server {
    $listen_line
${http2_line}
    server_name $SS_DOMAIN;

    ssl_certificate     $cert;
    ssl_certificate_key $key;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_ecdh_curve X25519:prime256v1;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 1d;

$realip

    root $SS_SITE_DIR;
    index index.html index.htm;

    location / {
        try_files \$uri \$uri/ =404;
    }
}
EOF
  } > "$out"
}

wire_into_xray() {
  CURRENT_STEP="xray"
  [ -f "$PROXY_SCRIPT" ] || { warn "proxy-setup.sh not found at $PROXY_SCRIPT - set Xray Direct SNI=$SS_DOMAIN, target=$SS_LISTEN manually."; return 0; }
  say "Wiring Nginx self-steal into Xray Direct REALITY (SNI=$SS_DOMAIN, target=$SS_LISTEN, xver=$SS_XVER)"
  # shellcheck disable=SC1090
  source "$PROXY_SCRIPT"
  load_all
  ensure_base; install_xray
  D_SECURITY=reality
  D_SNI=$SS_DOMAIN
  D_TARGET=$SS_LISTEN
  D_XVER=$SS_XVER
  direct_creds 0
  D_ENABLED=1
  apply_xray
  apply_caddy
  save_direct
  open_port "$D_PORT/tcp"
  regen_outputs
  show_profile xray-direct
  show_files_hint
}

cmd_apply() {
  load_conf
  valid_domain "$SS_DOMAIN" || die "Set a valid SS_DOMAIN in $CONF first (run: bash $0 init)"
  [[ $SS_XVER == 0 || $SS_XVER == 1 ]] || die "SS_XVER must be 0 or 1"
  check_dns
  check_listen_port
  install_nginx_packages
  ensure_default_site
  obtain_cert

  CURRENT_STEP="nginx"
  rm -f /etc/nginx/sites-enabled/default
  write_nginx_vhost "$NGINX_AVAIL" "$RESOLVED_CERT" "$RESOLVED_KEY"
  ln -sf "$NGINX_AVAIL" "$NGINX_ENAB"
  nginx -t || die "Nginx config test failed"
  systemctl enable nginx >/dev/null 2>&1
  if systemctl is-active --quiet nginx; then systemctl reload nginx; else systemctl restart nginx; fi
  ok "Nginx self-steal running on $SS_LISTEN for $SS_DOMAIN"

  STOPPED_SERVICES=()
  wire_into_xray
  ok "Self-steal active! Test with: bash $0 status"
}

cmd_status() {
  load_conf
  local xport=443 d_enabled=""
  if [ -f "$STATE/direct.env" ]; then
    xport=$(sed -n 's/^D_PORT=//p' "$STATE/direct.env" | tr -d "\"'" | head -n1)
    d_enabled=$(sed -n 's/^D_ENABLED=//p' "$STATE/direct.env" | tr -d "\"'" | head -n1)
    xport=${xport:-443}
  fi
  echo "Config    : $CONF"
  echo "Domain    : $SS_DOMAIN"
  echo "Listen    : $SS_LISTEN (xver=$SS_XVER, port80=$SS_KEEP_PORT80)"
  echo "Site dir  : $SS_SITE_DIR"
  echo "Cert mode : $SS_CERT_MODE"
  echo "Nginx     : $(systemctl is-active nginx 2>/dev/null || echo inactive)"
  echo "Xray      : $(systemctl is-active xray 2>/dev/null || echo inactive)"
  say "Testing TLS 1.3 + HTTP/2 via Xray on 127.0.0.1:$xport (SNI $SS_DOMAIN)"
  local chk rc=0 summary err_lines owner_x listen_port owner_n
  chk=$(timeout 10 openssl s_client -connect "127.0.0.1:$xport" -servername "$SS_DOMAIN" -tls1_3 -alpn h2 </dev/null 2>&1) || rc=$?
  summary=$(printf '%s\n' "$chk" | grep -E "Protocol|Cipher|ALPN protocol|subject=|issuer=" | head -n 8 || true)
  if [ -n "$summary" ] && printf '%s\n' "$chk" | grep -q "TLSv1.3"; then
    printf '%s\n' "$summary"
    printf '%s\n' "$chk" | grep -qi "ALPN protocol: h2" || warn "ALPN h2 was not negotiated (HTTP/2 is required for REALITY)"
    return 0
  fi

  warn "Handshake check failed (exit $rc)"
  [ "$rc" -eq 124 ] && warn "Reason: timed out after 10s connecting to 127.0.0.1:$xport"
  err_lines=$(printf '%s\n' "$chk" | grep -iE "connect:|errno=|alert|error|refused|reset|eof|no peer|verify|protocol|wrong version|unrecognized|handshake" | head -n 8 || true)
  if [ -n "$err_lines" ]; then
    echo "OpenSSL output:"
    printf '%s\n' "$err_lines" | sed 's/^/  /'
  elif [ -n "$summary" ]; then
    printf '%s\n' "$summary" | sed 's/^/  /'
  fi

  owner_x=$(port_owner "$xport")
  echo "Port :$xport listener : ${owner_x:-<nothing listening>}"
  [ "$d_enabled" = 0 ] && warn "Xray Direct profile is currently disabled in $STATE/direct.env"

  if [[ $SS_LISTEN == *:* ]]; then
    listen_port=${SS_LISTEN##*:}
    owner_n=$(port_owner "$listen_port")
    echo "Nginx $SS_LISTEN listener : ${owner_n:-<nothing listening>}"
    if [ "${SS_XVER:-0}" = 0 ] && [ -n "$owner_n" ]; then
      say "Testing Nginx directly on $SS_LISTEN (SNI $SS_DOMAIN)"
      local nchk nrc=0
      nchk=$(timeout 10 openssl s_client -connect "$SS_LISTEN" -servername "$SS_DOMAIN" -tls1_3 -alpn h2 </dev/null 2>&1) || nrc=$?
      if printf '%s\n' "$nchk" | grep -q "TLSv1.3"; then
        ok "Direct Nginx handshake succeeded -> issue is on Xray side (port, SNI, or target config)"
      else
        warn "Direct Nginx handshake also failed (exit $nrc):"
        printf '%s\n' "$nchk" | grep -iE "connect:|errno=|alert|error|refused|reset|eof|wrong version|unrecognized|handshake" | head -n 5 | sed 's/^/  /'
      fi
    elif [ "${SS_XVER:-0}" = 1 ]; then
      echo "Note: SS_XVER=1 (PROXY protocol) is enabled on Nginx — make sure Xray target has xver=1."
    fi
  fi

  if [ -f /var/log/nginx/error.log ]; then
    local nerr; nerr=$(tail -n 5 /var/log/nginx/error.log 2>/dev/null || true)
    [ -n "$nerr" ] && { echo "Recent Nginx error.log:"; printf '%s\n' "$nerr" | sed 's/^/  /'; }
  fi
  if command -v journalctl >/dev/null 2>&1; then
    local xerr; xerr=$(journalctl -u xray --no-pager -n 5 --output=cat 2>/dev/null || true)
    [ -n "$xerr" ] && { echo "Recent Xray logs:"; printf '%s\n' "$xerr" | sed 's/^/  /'; }
  fi
}

cmd_remove() {
  if [ -f "$CONF" ]; then load_conf; else NGINX_AVAIL=""; NGINX_ENAB=""; SS_SITE_DIR="/var/www/self-steal"; fi
  say "Removing Nginx self-steal vhost (your files in $SS_SITE_DIR are kept)"
  [ -n "${NGINX_ENAB:-}" ] && rm -f "$NGINX_ENAB"
  [ -n "${NGINX_AVAIL:-}" ] && rm -f "$NGINX_AVAIL"
  rm -f /etc/nginx/sites-enabled/proxy-self-steal.conf /etc/nginx/sites-available/proxy-self-steal.conf
  if command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
    systemctl reload nginx 2>/dev/null || true
  fi
  if [ -f "$PROXY_SCRIPT" ]; then
    # shellcheck disable=SC1090
    source "$PROXY_SCRIPT"
    load_all
    D_TARGET=""
    D_XVER=0
    save_direct
    [ "$D_ENABLED" = 1 ] && apply_xray
    regen_outputs
  fi
  ok "Nginx self-steal removed"
}

main() {
  need_root
  case "${1:-}" in
    init)   cmd_init ;;
    apply)  cmd_apply ;;
    status) cmd_status ;;
    remove) cmd_remove ;;
    "")
      echo "Nginx Self-Steal for Xray REALITY"
      echo "  1) init   - create & edit $CONF"
      echo "  2) apply  - install nginx+certbot, obtain cert & wire into Xray REALITY"
      echo "  3) status - check nginx, Xray & TLS 1.3 + h2 handshake"
      echo "  4) remove - remove nginx self-steal vhost"
      echo "  5) exit"
      local c; read -r -p "Select [1-5]: " c
      case "$c" in
        1) cmd_init ;; 2) cmd_apply ;; 3) cmd_status ;; 4) cmd_remove ;; *) exit 0 ;;
      esac ;;
    *) die "Usage: bash $0 {init|apply|status|remove}" ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
