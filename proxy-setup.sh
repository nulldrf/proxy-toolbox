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

# --------------------------------------------------------------------------- i18n
UI_LANG="en"

load_lang() {
  if [ -n "${PROXY_LANG:-}" ]; then
    UI_LANG=$PROXY_LANG
  elif [ -f "$STATE/ui.env" ]; then
    . "$STATE/ui.env"
  else
    case "${LC_ALL:-${LANG:-}}" in
      ja*)              UI_LANG="ja" ;;
      zh_TW*|zh_HK*)    UI_LANG="zh-TW" ;;
      zh_CN*|zh_SG*|zh*) UI_LANG="zh-CN" ;;
      *)                UI_LANG="en" ;;
    esac
  fi
  case "$UI_LANG" in en|ja|zh-TW|zh-CN) ;; *) UI_LANG="en" ;; esac
}

save_lang() {
  mkdir -p "$STATE"; chmod 700 "$STATE"
  printf 'UI_LANG=%q\n' "$UI_LANG" > "$STATE/ui.env.tmp"
  chmod 600 "$STATE/ui.env.tmp"; mv "$STATE/ui.env.tmp" "$STATE/ui.env"
}

lang_label() {
  case "$UI_LANG" in
    ja)    echo "日本語" ;;
    zh-TW) echo "繁體中文" ;;
    zh-CN) echo "简体中文" ;;
    *)     echo "English" ;;
  esac
}

declare -A I18N_EN=(
  [back]="Back"
  [exit]="Exit"
  [cancel]="Cancel"
  [on]="ON"
  [off]="off"
  [not_set]="<not set>"
  [not_installed]="not installed"
  [installed_ver]="installed (%s)"
  [press_any_key]="Press any key to continue..."
  [menu_hint]="↑↓/ws move · Enter select · 1-9 jump · q back"
  [select_prompt]="Select [1-%d] (default %d): "
  [step_failed]="Step failed (exit %d)."
  [banner_users]="Users:"
  [need_root]="Please run as root (use: sudo -i)"
  [first_run_update]="First run on this server: updating system packages before installing anything."
  [update_had_errors]="System update had errors - continuing."
  [stale_update_warn]="Last system update was more than 7 days ago. Use 'Update system, cores & tools' in the menu."
  [unknown_cmd]="Unknown command '%s' (use: update | fastfetch | micro | show | backup | restore FILE)"

  # Main menu
  [main_title]="Main Menu"
  [main_xray]="Xray (main)"
  [main_hy2]="Hysteria2 (backup)"
  [main_users]="Users & client configs / QR codes"
  [main_tune]="Server tuning (IPv6, speed cap, BBR)"
  [main_warp]="WARP outbound (Xray + Hysteria2)"
  [main_update]="Update system, cores & tools"
  [main_backup]="Backup / restore settings"
  [main_lang]="Language / 言語 / 語言 / 语言"
  [main_uninstall]="Uninstall"

  # Language menu
  [lang_title]="Select language"

  # Xray menu
  [xray_title]="Xray (main)"
  [xray_direct]="Direct profile"
  [xray_cdn]="Cloudflare CDN"
  [xray_self_steal]="Self-steal (Nginx)"
  [xray_disable_direct]="Disable direct profile"
  [xray_disable_cdn]="Disable CDN profile"
  [xray_update]="Update Xray core"
  [x_adv_menu]="Server tuning (optional)  [%s]"
  [x_adv_title]="Xray server tuning (all optional, defaults preserved)"
  [x_adv_log]="Log level / DNS  : %s"
  [x_adv_dns]="Built-in DNS     : %s"
  [x_adv_routing]="Routing strategy : %s"
  [x_adv_blocks]="Traffic blocks   : %s"
  [x_adv_block_dom]="Blocked domains  : %s"
  [x_adv_sniff]="Sniffing         : %s"
  [x_adv_sockopt]="Direct sockopt   : %s"
  [x_adv_policy]="Policy timeouts  : %s"
  [x_adv_stats]="Stats + API      : %s"
  [x_adv_reality]="REALITY versions : %s"
  [x_adv_apply]=">> Save & apply to Xray"
  [x_adv_reset]="Reset all tuning to defaults"
  [pick_x_loglevel]="Xray log level"
  [pick_x_dnslog]="Log DNS queries (dnsLog)?"
  [pick_x_dns]="Built-in Xray DNS (off = system resolver)"
  [ask_x_dns_server]="Custom DNS server (e.g. https://1.1.1.1/dns-query or 8.8.8.8)"
  [pick_x_dns_query]="DNS queryStrategy"
  [pick_x_routing_ds]="Routing domainStrategy"
  [pick_x_block_bt]="Block BitTorrent traffic?"
  [pick_x_block_ads]="Block ads (geosite:category-ads-all)?"
  [pick_x_block_quic]="Block QUIC (UDP 443)?"
  [ask_x_block_dom]="Extra blocked domains (space-separated, empty = none)"
  [pick_x_sniff]="Enable protocol sniffing (http/tls/quic)?"
  [pick_x_sniff_route]="Sniffing routeOnly (do not override destination IP)?"
  [pick_x_out_ds]="Direct outbound domainStrategy (auto = follows IPv6 tuning)"
  [pick_x_tfo]="Enable TCP Fast Open on direct outbound?"
  [ask_x_keepalive]="TCP keepalive interval in seconds (empty = default)"
  [pick_x_tcp_cc]="TCP congestion control on direct outbound (empty = system default)"
  [ask_x_conn_idle]="Policy connIdle timeout in seconds (empty = default 300)"
  [ask_x_buf_size]="Policy bufferSize per connection in KB (empty = default; e.g. 4 for low RAM)"
  [pick_x_stats]="Enable Xray StatsService API on 127.0.0.1?"
  [ask_x_api_port]="Local API port (127.0.0.1 only)"
  [ask_x_minver]="REALITY minClientVer (empty = no limit, e.g. 25.9.11)"
  [ask_x_maxver]="REALITY maxClientVer (empty = no limit)"
  [ok_x_adv_saved]="Xray server tuning saved."
  [ok_x_adv_reset]="Xray server tuning reset to defaults."

  # Direct menu
  [direct_title]="Xray Direct profile (REALITY / TLS / VLESS Encryption)"
  [d_sec_reality]="REALITY (no domain, borrows SNI)"
  [d_sec_tls]="TLS (own domain + Caddy + real cert)"
  [d_sec_none]="none (VLESS Encryption only, looks random)"
  [enc_none]="none"
  [enc_x25519]="mlkem768x25519plus (X25519 auth, short link)"
  [enc_mlkem768]="mlkem768x25519plus (ML-KEM-768 auth, long link)"
  [d_item_sec]="Security (TLS)   : %s"
  [d_item_sni]="REALITY SNI      : %s"
  [d_item_target]="REALITY target   : %s"
  [d_item_target_auto]="auto (%s:443)"
  [d_item_domain]="Domain           : %s"
  [d_item_target_unused]="(not used)"
  [d_item_net_caddy]="Network          : xhttp (required behind Caddy)"
  [d_item_net]="Network          : %s"
  [d_item_enc]="VLESS Encryption : %s"
  [d_item_xmode]="XHTTP mode       : %s   (pad+xmux: %s)"
  [d_item_maxdiff]="REALITY maxDiff  : %s"
  [d_item_fp]="Fingerprint      : %s"
  [d_item_port]="Port             : %s"
  [d_item_port_caddy]="443 (Caddy)"
  [item_keys]="Keys             : %s"
  [keys_regen]="REGENERATE on apply"
  [keys_keep]="keep existing (if any)"
  [apply_install]=">> Apply & install"
  [apply_install_st]=">> Apply & install   [currently %s]"
  [pick_security]="Security"
  [warn_none_needs_enc]="Security 'none' requires VLESS Encryption - enabled automatically."
  [ask_sni]="REALITY SNI domain (e.g. www.microsoft.com, no :port)"
  [ask_domain_dnsonly]="Your domain (Cloudflare DNS-only / grey cloud, A record -> %s)"
  [ask_target]="REALITY target host:port (leave empty for %s:443; e.g. 127.0.0.1:8443)"
  [warn_target_zero]="Converted 0.0.0.0 to 127.0.0.1 (%s) - 0.0.0.0 is a listen address, not a dial target."
  [pick_network]="Network"
  [pick_vless_enc]="VLESS Encryption (post-quantum, Xray 25.9+ clients only)"
  [pick_xhttp_mode]="XHTTP mode"
  [pick_xmux]="XHTTP randomized padding + xmux (anti-fingerprint)"
  [pick_maxdiff]="REALITY maxTimeDiff (anti-replay clock window, ms; 0=off)"
  [pick_fp]="uTLS fingerprint"
  [ask_tcp_port]="TCP port"

  # CDN menu
  [cdn_title]="Xray Cloudflare CDN profile (XHTTP + TLS + VLESS Enc + ECH)"
  [c_mode_tunnel]="Zero Trust Tunnel (cloudflared, port 443, no open ports)"
  [c_mode_origin]="Origin CA cert (direct to :%s, Full strict)"
  [c_item_mode]="CDN mode         : %s"
  [c_item_domain]="CDN domain       : %s"
  [c_item_token]="Tunnel token     : %s"
  [c_token_set]="set (%d chars)"
  [c_item_cert]="Origin cert/key  : %s"
  [c_item_port_tunnel]="Port             : 443 (via Tunnel -> 127.0.0.1:%s)"
  [c_item_port]="Port             : %s"
  [c_item_ech]="ECH              : %s"
  [c_item_addr]="Client address   : %s"
  [c_item_guide]="Show Cloudflare checklist"
  [pick_cdn_mode]="Cloudflare CDN mode"
  [ask_cdn_domain]="CDN domain (e.g. cdn.example.com)"
  [ask_tunnel_token]="Paste Cloudflare Zero Trust Tunnel token (eyJ...)"
  [menu_origin_cert]="Origin certificate"
  [set_cert_key]="Set certificate + private key"
  [pem_how]="%s - how would you like to provide it?"
  [pem_paste]="Paste it here"
  [pem_file]="Path to a file on this server"
  [pem_paste_hint]="Paste the %s (including -----BEGIN/END----- lines), then press Enter:"
  [pem_path]="File path"
  [pem_not_found]="File not found"
  [pem_bad_cert]="Not a valid certificate"
  [pem_bad_key]="Not a valid private key"
  [pem_saved]="%s saved"
  [cert_ok]="OK, expires %s"
  [cert_mismatch]="MISMATCH: cert and key do not match"
  [pick_cf_port]="Cloudflare HTTPS port (443 is used by REALITY)"
  [pick_ech]="ECH (hides your domain from SNI inspection; requires recent Xray/mihomo)"
  [ask_cdn_addr]="Client dial address (cloudflare-ech.com, your domain, or a CF IP/domain)"
  [pick_cdn_xmode]="XHTTP mode (auto works with gRPC on Cloudflare; packet-up works everywhere)"

  # Self-steal menu
  [ss_not_found]="setup-self-steal.sh not found next to proxy-setup.sh (%s)."
  [ss_upload_hint]="Place setup-self-steal.sh in the same directory as proxy-setup.sh, then reopen this menu."
  [ss_not_configured]="not configured"
  [ss_title]="Nginx Self-Steal (for Xray Direct REALITY)  [%s]"
  [ss_edit]="Edit self-steal.conf (domain, cert mode, port)"
  [ss_apply]=">> Apply Nginx self-steal & wire into Xray"
  [ss_status]="Check status & TLS 1.3 + HTTP/2 handshake"
  [ss_remove]="Remove Nginx self-steal"

  # Hysteria2 menu
  [hy2_title]="Hysteria2 (backup) - UDP/QUIC, independent from Xray"
  [h_tls_acme]="ACME Let's Encrypt (%s)"
  [h_tls_self]="self-signed pinned (SNI: %s)"
  [h_masq_file]="local fake site (%s)"
  [h_masq_proxy]="proxy (%s)"
  [h_obfs_sal]="(looks random, no HTTP/3 masquerade)"
  [h_obfs_off]="(looks like HTTP/3)"
  [h_auto_bbr]="auto (BBR)"
  [h_item_port]="Port (UDP)       : %s"
  [h_item_hop]="Port hopping     : %s"
  [h_item_obfs]="Obfuscation      : %s %s"
  [h_item_tls]="TLS mode         : %s"
  [h_item_masq]="Masquerade       : %s"
  [h_item_sniff]="Sniffing (ACL)   : %s"
  [h_item_bw]="Client up/down   : %s / %s"
  [h_disable]="Disable Hysteria2"
  [h_update]="Update Hysteria2"
  [ask_udp_port]="UDP port"
  [pick_hop]="Port hopping (helps when a single UDP port is throttled)"
  [ask_hop_range]="Port range (start-end)"
  [pick_obfs]="Obfuscation"
  [pick_hy2_tls]="TLS mode (acme = Let's Encrypt with own domain; selfsigned = no domain)"
  [ask_acme_email]="ACME email (optional)"
  [ask_self_sni]="SNI for the self-signed certificate"
  [pick_masq_type]="Masquerade type (file = local fake site over HTTP/3; proxy = reverse-proxy URL)"
  [ask_masq_url]="Masquerade URL (served to browsers/probes)"
  [pick_sniff]="Protocol sniffing (enables domain ACL/WARP routing in Hysteria2)"
  [hy2_bw_hint]="Leave empty for BBR (recommended). Set e.g. '30 mbps' / '100 mbps' for Brutal."
  [ask_up_bw]="Client upload speed"
  [ask_down_bw]="Client download speed"
  [h_masq_string]="string (%s)"
  [h_obfs_gecko]="(gecko: fragmented random)"
  [h_adv_menu]="Server tuning (optional)  [%s]"
  [h_adv_default]="default"
  [h_adv_custom]="%d custom"
  [h_adv_title]="Hysteria2 server tuning (all optional, off by default)"
  [h_adv_bw]="Server bandwidth : %s / %s"
  [h_adv_ign_bw]="Ignore client BW : %s"
  [h_adv_cc]="Congestion ctrl  : %s"
  [h_adv_sniguard]="TLS sniGuard     : %s"
  [h_adv_ech]="ECH key path     : %s"
  [h_adv_acme]="ACME options     : %s"
  [h_adv_speedtest]="Speed test API   : %s"
  [h_adv_udp]="UDP forwarding   : %s"
  [h_adv_direct]="Direct outbound  : %s"
  [h_adv_resolver]="Custom resolver  : %s"
  [h_adv_stats]="TrafficStats API : %s"
  [h_adv_masq_http]="HTTP/S masq ports: %s"
  [h_adv_quic]="QUIC tuning      : %s"
  [h_adv_reset]="Reset all tuning to defaults"
  [ask_srv_bw_hint]="Server-side per-client Brutal cap (leave empty for no limit, e.g. '100 mbps' or '1 gbps')."
  [ask_srv_up]="Server upload cap (client download)"
  [ask_srv_down]="Server download cap (client upload)"
  [pick_no_loss_comp]="Disable Brutal loss compensation (bandwidth.disableLossCompensation)?"
  [pick_ign_bw]="Ignore client bandwidth hints (forces BBR/Reno for all clients)"
  [pick_cc]="Congestion controller (used when Brutal is not active)"
  [pick_bbr_profile]="BBR profile"
  [pick_sniguard]="TLS sniGuard (selfsigned/tls mode only)"
  [ask_ech_key]="Path to ECH private key PEM file (leave empty to disable)"
  [pick_acme_ca]="ACME Certificate Authority (acme mode only)"
  [pick_acme_type]="ACME challenge type (acme mode only)"
  [ask_acme_port]="ACME altPort (leave empty for default 80/443)"
  [pick_speedtest]="Enable built-in Hysteria2 speed test server?"
  [pick_disable_udp]="Disable UDP forwarding (TCP only)?"
  [ask_udp_timeout]="UDP idle timeout (leave empty for default 60s, e.g. 60s, 120s)"
  [pick_direct_mode]="Direct outbound IP mode (4 = IPv4 only, 46 = IPv4 first, auto = dual)"
  [pick_fast_open]="Enable TCP Fast Open on direct outbound?"
  [pick_resolver_type]="Custom DNS resolver type (off = system default)"
  [ask_resolver_addr]="Resolver address:port (e.g. 1.1.1.1:853 or 8.8.8.8:53)"
  [ask_resolver_sni]="Resolver TLS SNI (e.g. cloudflare-dns.com)"
  [ask_stats_listen]="TrafficStats HTTP listen address (e.g. 127.0.0.1:9999; empty = off)"
  [ask_stats_secret]="TrafficStats API secret (recommended)"
  [pick_masq_http]="Enable TCP HTTP/HTTPS masquerade? (WARNING: :443 conflicts with Xray)"
  [ask_masq_str]="Static string content returned by masquerade"
  [ask_quic_idle]="QUIC maxIdleTimeout (leave empty for default 30s)"
  [ask_quic_streams]="QUIC maxIncomingStreams (leave empty for default 1024)"
  [ok_hy2_adv_reset]="Hysteria2 server tuning reset to defaults (Apply to take effect)."

  # Tune menu
  [tune_title]="Server tuning"
  [t_item_ipv6]="Disable IPv6     : %s"
  [t_item_bw]="Speed cap (CAKE) : %s   (shapes server->you, e.g. 90%% of your plan)"
  [t_item_bbr]="BBR + TCP/UDP    : %s  (BBR, MTU probe, no idle slow-start, 16MB UDP)"
  [t_item_ntp]="NTP time sync    : %s  (prevents REALITY clock-drift errors)"
  [t_item_swap]="Swap file        : %s (helpful on 512MB RAM VPS)"
  [t_applied]="applied"
  [t_not_applied]="not applied"
  [t_apply]=">> Apply   [currently %s]"
  [t_revert]="Revert everything"
  [pick_ipv6]="Disable IPv6 on the server?"
  [ask_bw_cap]="Speed cap: e.g. 27mbit, 50, 1gbit, or 'off'"
  [warn_invalid_val]="Invalid value '%s'"
  [pick_bbr]="BBR + TCP/UDP sysctl tuning"
  [pick_ntp]="Enable NTP time sync?"
  [pick_swap]="Swap file size (off = none; 1G recommended for 512MB RAM)"

  # WARP menu
  [warp_title]="WARP outbound (changes server exit IP for routed traffic)"
  [w_item_mode]="Mode    : %s   (domains = listed sites only, all = all traffic)"
  [w_item_domains]="Domains : %s"
  [w_apply]=">> Apply   [currently %s]"
  [w_remove]="Remove WARP"
  [pick_warp_mode]="WARP mode"
  [ask_warp_domains]="Space-separated domains (e.g. openai.com netflix.com geosite:openai)"

  # Users menu
  [users_title]="Users & client configs (%d user(s))"
  [u_show_default]="Show default user configs & QR"
  [u_show_one]="Show configs & QR for a specific user"
  [u_list]="List all users"
  [u_add]="Add user / device"
  [u_remove]="Remove user / device"
  [pick_user_show]="Select user to show"
  [ask_new_user]="New username (letters, digits, _ or -)"
  [warn_invalid_user]="Invalid username '%s'"
  [warn_user_exists]="User '%s' already exists"
  [ok_user_added]="Added user '%s'. Configs saved in %s/users/%s/"
  [warn_only_user]="Cannot remove the only user."
  [pick_user_remove]="Select user to REMOVE"
  [confirm_remove_user]="Remove user '%s' and revoke access?"
  [ok_user_removed]="Removed user '%s'"

  # Update menu & updates
  [update_title]="System updates & tools"
  [upd_all]="Update all OS packages & cores"
  [upd_xray]="Update Xray core"
  [upd_hy2]="Update Hysteria2"
  [upd_ff]="Install / update fastfetch   [%s]"
  [upd_run_ff]="Run fastfetch"
  [upd_micro]="Install / update micro       [%s]"
  [warn_ff_missing]="fastfetch is not installed yet."
  [updating_xray]="Updating Xray core + geodata"
  [xray_updated]="Xray core updated"
  [updating_hy2]="Updating Hysteria2"
  [hy2_updated]="Hysteria2 updated"
  [confirm_install_ff]="Install fastfetch (system info tool)?"
  [confirm_install_micro]="Install micro editor (modern alternative to nano)?"
  [reboot_required]="A reboot is required (new kernel/libc). Re-run this script after rebooting."
  [confirm_reboot]="Reboot now?"

  # Backup & Uninstall
  [backup_title]="Backup / restore settings"
  [backup_create]="Create backup"
  [backup_restore]="Restore from file"
  [ask_backup_path]="Backup file path"
  [uninstall_title]="Uninstall"
  [un_xray]="Xray (+ its profiles)"
  [un_hy2]="Hysteria2"
  [un_caddy]="Caddy + fake site"
  [un_tune]="Server tuning"
  [un_warp]="WARP"
  [un_all]="EVERYTHING (incl. settings & client files)"
  [confirm_un_xray]="Remove Xray?"
  [confirm_un_hy2]="Remove Hysteria2?"
  [confirm_un_caddy]="Remove Caddy and %s?"
  [confirm_un_all]="Really remove EVERYTHING?"
  [ok_un_all]="Everything removed."
)

declare -A I18N_JA=(
  [back]="戻る"
  [exit]="終了"
  [cancel]="キャンセル"
  [on]="有効"
  [off]="無効"
  [not_set]="<未設定>"
  [not_installed]="未導入"
  [installed_ver]="導入済 (%s)"
  [press_any_key]="何かキーを押すと続行します..."
  [menu_hint]="↑↓/ws 移動 · Enter 決定 · 1-9 ジャンプ · q 戻る"
  [select_prompt]="選択 [1-%d] (デフォルト %d): "
  [step_failed]="処理に失敗しました (終了コード %d)。"
  [banner_users]="ユーザー:"
  [need_root]="root 権限で実行してください (sudo -i)"
  [first_run_update]="初回実行のため、導入前にシステムパッケージを最新化します。"
  [update_had_errors]="システム更新中にエラーが発生しましたが続行します。"
  [stale_update_warn]="前回のシステム更新から7日以上経過しています。メニューの「システム・コア・ツールの更新」を実行してください。"
  [unknown_cmd]="不明なコマンド '%s' (指定可能: update | fastfetch | micro | show | backup | restore FILE)"

  # Main menu
  [main_title]="メインメニュー"
  [main_xray]="Xray（メイン）"
  [main_hy2]="Hysteria2（バックアップ）"
  [main_users]="ユーザー・クライアント設定 / QRコード"
  [main_tune]="サーバーチューニング（IPv6・帯域制限・BBR）"
  [main_warp]="WARP アウトバウンド（Xray + Hysteria2）"
  [main_update]="システム・コア・ツールの更新"
  [main_backup]="設定のバックアップ / 復元"
  [main_lang]="言語 / Language"
  [main_uninstall]="アンインストール"

  # Language menu
  [lang_title]="表示言語を選択"

  # Xray menu
  [xray_title]="Xray（メイン）"
  [xray_direct]="Direct プロファイル"
  [xray_cdn]="Cloudflare CDN"
  [xray_self_steal]="Self-steal（Nginx 偽装）"
  [xray_disable_direct]="Direct プロファイルを無効化"
  [xray_disable_cdn]="CDN プロファイルを無効化"
  [xray_update]="Xray コアを更新"
  [x_adv_menu]="サーバー詳細チューニング（任意） [%s]"
  [x_adv_title]="Xray サーバー詳細チューニング（すべて任意・既定値維持）"
  [x_adv_log]="ログレベル / DNS : %s"
  [x_adv_dns]="内蔵 DNS         : %s"
  [x_adv_routing]="ルーティング戦略 : %s"
  [x_adv_blocks]="通信ブロック     : %s"
  [x_adv_block_dom]="追加ブロック対象 : %s"
  [x_adv_sniff]="プロトコル判別   : %s"
  [x_adv_sockopt]="Direct sockopt   : %s"
  [x_adv_policy]="接続ポリシー     : %s"
  [x_adv_stats]="統計 + API       : %s"
  [x_adv_reality]="REALITY 制限版   : %s"
  [x_adv_apply]=">> 保存して Xray に適用"
  [x_adv_reset]="詳細設定をすべてデフォルトに戻す"
  [pick_x_loglevel]="Xray ログレベル"
  [pick_x_dnslog]="DNS クエリログ（dnsLog）を出力しますか？"
  [pick_x_dns]="Xray 内蔵 DNS（off = システムの DNS を使用）"
  [ask_x_dns_server]="カスタム DNS（例: https://1.1.1.1/dns-query または 8.8.8.8）"
  [pick_x_dns_query]="DNS queryStrategy"
  [pick_x_routing_ds]="ルーティングの domainStrategy"
  [pick_x_block_bt]="BitTorrent 通信をブロックしますか？"
  [pick_x_block_ads]="広告ドメイン（geosite:category-ads-all）をブロックしますか？"
  [pick_x_block_quic]="QUIC（UDP 443）をブロックしますか？"
  [ask_x_block_dom]="追加でブロックするドメイン（スペース区切り、空欄でなし）"
  [pick_x_sniff]="プロトコル判別（http/tls/quic）を有効化しますか？"
  [pick_x_sniff_route]="routeOnly（ルーティングのみ使用し宛先 IP を書き換えない）？"
  [pick_x_out_ds]="Direct 出入口の domainStrategy（auto = IPv6 チューニングに連動）"
  [pick_x_tfo]="Direct 出入口で TCP Fast Open を有効化しますか？"
  [ask_x_keepalive]="TCP Keepalive 間隔（秒・空欄で既定値）"
  [pick_x_tcp_cc]="Direct 出入口の TCP 輻輳制御（default = OS 既定）"
  [ask_x_conn_idle]="Policy connIdle タイムアウト（秒・空欄で既定 300）"
  [ask_x_buf_size]="Policy 接続ごとの bufferSize（KB・空欄で既定、省メモリ時は 4 など）"
  [pick_x_stats]="Xray StatsService API（127.0.0.1 専用）を有効化しますか？"
  [ask_x_api_port]="ローカル API ポート（127.0.0.1 のみ）"
  [ask_x_minver]="REALITY minClientVer（空欄で制限なし、例: 25.9.11）"
  [ask_x_maxver]="REALITY maxClientVer（空欄で制限なし）"
  [ok_x_adv_saved]="Xray サーバー詳細チューニングを保存しました。"
  [ok_x_adv_reset]="Xray サーバー詳細チューニングをデフォルトに戻しました。"

  # Direct menu
  [direct_title]="Xray Direct プロファイル（REALITY / TLS / VLESS Encryption）"
  [d_sec_reality]="REALITY（ドメイン不要・他サイトSNI借用）"
  [d_sec_tls]="TLS（独自ドメイン + Caddy + 正規証明書）"
  [d_sec_none]="なし（VLESS Encryption のみ）"
  [enc_none]="なし"
  [enc_x25519]="mlkem768x25519plus（X25519 認証・短いリンク）"
  [enc_mlkem768]="mlkem768x25519plus（ML-KEM-768 認証・長いリンク）"
  [d_item_sec]="セキュリティ (TLS): %s"
  [d_item_sni]="REALITY SNI      : %s"
  [d_item_target]="REALITY 転送先   : %s"
  [d_item_target_auto]="自動 (%s:443)"
  [d_item_domain]="ドメイン         : %s"
  [d_item_target_unused]="(未使用)"
  [d_item_net_caddy]="トランスポート   : xhttp (Caddy 経由時は固定)"
  [d_item_net]="トランスポート   : %s"
  [d_item_enc]="VLESS Encryption : %s"
  [d_item_xmode]="XHTTP モード     : %s   (pad+xmux: %s)"
  [d_item_maxdiff]="REALITY 時刻許容 : %s"
  [d_item_fp]="フィンガープリント: %s"
  [d_item_port]="ポート           : %s"
  [d_item_port_caddy]="443 (Caddy)"
  [item_keys]="鍵の扱い         : %s"
  [keys_regen]="適用時に再生成"
  [keys_keep]="既存の鍵を維持"
  [apply_install]=">> 適用してインストール"
  [apply_install_st]=">> 適用してインストール  [現在: %s]"
  [pick_security]="セキュリティ方式を選択"
  [warn_none_needs_enc]="セキュリティ「なし」には VLESS Encryption が必須のため自動で有効化しました。"
  [ask_sni]="REALITY の SNI ドメイン (例: www.microsoft.com、ポート不要)"
  [ask_domain_dnsonly]="独自ドメイン (Cloudflare DNS-only / 灰色の雲、Aレコード -> %s)"
  [ask_target]="REALITY 転送先 host:port (空欄で %s:443、例: 127.0.0.1:8443)"
  [warn_target_zero]="0.0.0.0 は接続先に指定できないため 127.0.0.1 (%s) に変換しました。"
  [pick_network]="トランスポート方式"
  [pick_vless_enc]="VLESS Encryption（耐量子暗号・Xray 25.9+ クライアント対応）"
  [pick_xhttp_mode]="XHTTP モード"
  [pick_xmux]="XHTTP ランダムパディング + xmux（フィンガープリント対策）"
  [pick_maxdiff]="REALITY maxTimeDiff（リプレイ対策の許容時刻差 ms、0=無効）"
  [pick_fp]="uTLS フィンガープリント"
  [ask_tcp_port]="TCP ポート番号"

  # CDN menu
  [cdn_title]="Xray Cloudflare CDN プロファイル（XHTTP + TLS + VLESS Enc + ECH）"
  [c_mode_tunnel]="Zero Trust Tunnel（cloudflared・443番・ポート開放不要）"
  [c_mode_origin]="Origin CA 証明書（:%s へ直結・Full strict）"
  [c_item_mode]="CDN 方式         : %s"
  [c_item_domain]="CDN ドメイン     : %s"
  [c_item_token]="Tunnel トークン  : %s"
  [c_token_set]="設定済 (%d 文字)"
  [c_item_cert]="Origin 証明書/鍵 : %s"
  [c_item_port_tunnel]="ポート           : 443 (Tunnel -> 127.0.0.1:%s)"
  [c_item_port]="ポート           : %s"
  [c_item_ech]="ECH              : %s"
  [c_item_addr]="接続先アドレス   : %s"
  [c_item_guide]="Cloudflare 設定チェックリストを表示"
  [pick_cdn_mode]="Cloudflare CDN 方式を選択"
  [ask_cdn_domain]="CDN 用ドメイン (例: cdn.example.com)"
  [ask_tunnel_token]="Cloudflare Zero Trust Tunnel トークンを貼り付け (eyJ...)"
  [menu_origin_cert]="Origin CA 証明書"
  [set_cert_key]="証明書と秘密鍵を設定"
  [pem_how]="%s の入力方法を選択"
  [pem_paste]="ここに直接貼り付ける"
  [pem_file]="サーバー上のファイルパスを指定"
  [pem_paste_hint]="%s を貼り付けてください（-----BEGIN/END----- 行を含む）:"
  [pem_path]="ファイルパス"
  [pem_not_found]="ファイルが見つかりません"
  [pem_bad_cert]="有効な証明書ではありません"
  [pem_bad_key]="有効な秘密鍵ではありません"
  [pem_saved]="%s を保存しました"
  [cert_ok]="正常 (有効期限: %s)"
  [cert_mismatch]="不一致: 証明書と秘密鍵の組み合わせが正しくありません"
  [pick_cf_port]="Cloudflare HTTPS ポート（443 は REALITY で使用）"
  [pick_ech]="ECH（SNI 検査からドメインを秘匿・最新の Xray/mihomo が必要）"
  [ask_cdn_addr]="クライアント接続先（cloudflare-ech.com、独自ドメイン、最適化IPなど）"
  [pick_cdn_xmode]="XHTTP モード（auto は Cloudflare gRPC 有効時向け、packet-up は汎用）"

  # Self-steal menu
  [ss_not_found]="proxy-setup.sh と同じフォルダに setup-self-steal.sh が見つかりません (%s)。"
  [ss_upload_hint]="setup-self-steal.sh を同じディレクトリに配置してから再度開いてください。"
  [ss_not_configured]="未設定"
  [ss_title]="Nginx Self-Steal（Xray Direct REALITY 用） [%s]"
  [ss_edit]="self-steal.conf を編集（ドメイン・証明書方式・ポート）"
  [ss_apply]=">> Nginx Self-Steal を適用して Xray に連携"
  [ss_status]="状態確認と TLS 1.3 + HTTP/2 ハンドシェイク検証"
  [ss_remove]="Nginx Self-Steal を削除"

  # Hysteria2 menu
  [hy2_title]="Hysteria2（バックアップ） - UDP/QUIC、Xray と独立稼働"
  [h_tls_acme]="ACME Let's Encrypt (%s)"
  [h_tls_self]="自己署名証明書ピン留め (SNI: %s)"
  [h_masq_file]="ローカル偽装サイト (%s)"
  [h_masq_proxy]="リバースプロキシ (%s)"
  [h_obfs_sal]="(ランダム偽装・HTTP/3 偽装なし)"
  [h_obfs_off]="(HTTP/3 偽装あり)"
  [h_auto_bbr]="自動 (BBR)"
  [h_item_port]="UDP ポート       : %s"
  [h_item_hop]="ポートホッピング : %s"
  [h_item_obfs]="難読化           : %s %s"
  [h_item_tls]="TLS 方式         : %s"
  [h_item_masq]="偽装 (Masquerade): %s"
  [h_item_sniff]="プロトコル判別   : %s"
  [h_item_bw]="帯域設定 上/下   : %s / %s"
  [h_disable]="Hysteria2 を無効化"
  [h_update]="Hysteria2 を更新"
  [ask_udp_port]="UDP ポート番号"
  [pick_hop]="ポートホッピング（単一 UDP ポートの帯域制限対策）"
  [ask_hop_range]="ホップ範囲 (開始-終了)"
  [pick_obfs]="難読化方式"
  [pick_hy2_tls]="TLS 方式（acme = 独自ドメイン + Let's Encrypt、selfsigned = ドメイン不要）"
  [ask_acme_email]="ACME 用メールアドレス（任意）"
  [ask_self_sni]="自己署名証明書に使用する SNI"
  [pick_masq_type]="偽装方式（file = ローカル偽装サイト、proxy = 指定 URL へ中継）"
  [ask_masq_url]="偽装先 URL（ブラウザやプローブからのアクセス時に応答）"
  [pick_sniff]="プロトコル判別（Hysteria2 のドメイン ACL / WARP ルーティングを有効化）"
  [hy2_bw_hint]="空欄で BBR 自動制御（推奨）。Brutal を使う場合は '30 mbps' / '100 mbps' のように実回線速度を指定。"
  [ask_up_bw]="クライアント側の上り速度"
  [ask_down_bw]="クライアント側の下り速度"
  [h_masq_string]="文字列応答 (%s)"
  [h_obfs_gecko]="(gecko: ハンドシェイク分割・ランダム偽装)"
  [h_adv_menu]="サーバー詳細チューニング（任意） [%s]"
  [h_adv_default]="デフォルト"
  [h_adv_custom]="%d 項目変更"
  [h_adv_title]="Hysteria2 サーバー詳細チューニング（すべて任意・初期値無効）"
  [h_adv_bw]="サーバー帯域上限 : %s / %s"
  [h_adv_ign_bw]="クライアント帯域無視: %s"
  [h_adv_cc]="輻輳制御         : %s"
  [h_adv_sniguard]="TLS sniGuard     : %s"
  [h_adv_ech]="ECH 秘密鍵パス   : %s"
  [h_adv_acme]="ACME 詳細設定    : %s"
  [h_adv_speedtest]="速度測定 API     : %s"
  [h_adv_udp]="UDP 転送設定     : %s"
  [h_adv_direct]="Direct 出入口    : %s"
  [h_adv_resolver]="独自 DNS リゾルバ: %s"
  [h_adv_stats]="TrafficStats API : %s"
  [h_adv_masq_http]="HTTP/S 偽装ポート: %s"
  [h_adv_quic]="QUIC パラメータ  : %s"
  [h_adv_reset]="詳細設定をすべてデフォルトに戻す"
  [ask_srv_bw_hint]="サーバー側の1クライアントあたり Brutal 上限（空欄で無制限、例: '100 mbps' / '1 gbps'）"
  [ask_srv_up]="サーバー上り上限（クライアント側下り）"
  [ask_srv_down]="サーバー下り上限（クライアント側上り）"
  [pick_no_loss_comp]="Brutal の損失補償を無効化しますか（bandwidth.disableLossCompensation）？"
  [pick_ign_bw]="クライアント指定の帯域を無視（全クライアントに BBR/Reno を強制）"
  [pick_cc]="輻輳制御アルゴリズム（Brutal 未使用時に適用）"
  [pick_bbr_profile]="BBR プロファイル"
  [pick_sniguard]="TLS sniGuard（自己署名 / tls モード時のみ）"
  [ask_ech_key]="ECH 秘密鍵 PEM ファイルのパス（空欄で無効）"
  [pick_acme_ca]="ACME 認証局（acme モード時のみ）"
  [pick_acme_type]="ACME 検証方式（acme モード時のみ）"
  [ask_acme_port]="ACME altPort（空欄で既定の 80/443）"
  [pick_speedtest]="Hysteria2 内蔵の速度測定サーバーを有効化しますか？"
  [pick_disable_udp]="UDP 転送を無効化しますか（TCP のみ許可）？"
  [ask_udp_timeout]="UDP アイドルタイムアウト（空欄で既定 60s、例: 60s、120s）"
  [pick_direct_mode]="Direct 出入口の IP 優先モード（4=IPv4のみ、46=IPv4優先、auto=自動）"
  [pick_fast_open]="Direct 出入口で TCP Fast Open を有効化しますか？"
  [pick_resolver_type]="カスタム DNS リゾルバ種別（off = システム既定）"
  [ask_resolver_addr]="リゾルバのアドレス:ポート（例: 1.1.1.1:853、8.8.8.8:53）"
  [ask_resolver_sni]="リゾルバの TLS SNI（例: cloudflare-dns.com）"
  [ask_stats_listen]="TrafficStats HTTP 待受アドレス（例: 127.0.0.1:9999、空欄で無効）"
  [ask_stats_secret]="TrafficStats API シークレット（設定推奨）"
  [pick_masq_http]="TCP HTTP/HTTPS 偽装を有効化しますか？（注意: 443番は Xray と競合します）"
  [ask_masq_str]="偽装時に返す固定文字列"
  [ask_quic_idle]="QUIC maxIdleTimeout（空欄で既定 30s）"
  [ask_quic_streams]="QUIC maxIncomingStreams（空欄で既定 1024）"
  [ok_hy2_adv_reset]="Hysteria2 の詳細チューニングをデフォルトに戻しました（適用で反映）。"

  # Tune menu
  [tune_title]="サーバーチューニング"
  [t_item_ipv6]="IPv6 を無効化    : %s"
  [t_item_bw]="帯域上限 (CAKE)  : %s   (下り整形・契約帯域の9割程度が目安)"
  [t_item_bbr]="BBR + TCP/UDP    : %s  (BBR・MTU探査・16MB UDPバッファ)"
  [t_item_ntp]="NTP 時刻同期     : %s  (REALITY の時刻ズレ防止)"
  [t_item_swap]="スワップファイル : %s (512MB RAM の VPS で有効)"
  [t_applied]="適用済"
  [t_not_applied]="未適用"
  [t_apply]=">> 適用する  [現在: %s]"
  [t_revert]="すべて元に戻す"
  [pick_ipv6]="サーバーの IPv6 を無効化しますか？"
  [ask_bw_cap]="帯域上限（例: 27mbit、50、1gbit、無効化は off）"
  [warn_invalid_val]="無効な値です: '%s'"
  [pick_bbr]="BBR + TCP/UDP カーネル最適化"
  [pick_ntp]="NTP 時刻同期を有効化しますか？"
  [pick_swap]="スワップ容量（off = なし、512MB RAM では 1G を推奨）"

  # WARP menu
  [warp_title]="WARP アウトバウンド（対象通信の出口 IP を Cloudflare に変更）"
  [w_item_mode]="モード   : %s   (domains = 指定ドメインのみ、all = 全通信)"
  [w_item_domains]="ドメイン : %s"
  [w_apply]=">> 適用する  [現在: %s]"
  [w_remove]="WARP を解除"
  [pick_warp_mode]="WARP ルーティング方式"
  [ask_warp_domains]="スペース区切りで指定 (例: openai.com netflix.com geosite:openai)"

  # Users menu
  [users_title]="ユーザー・クライアント設定（%d 名）"
  [u_show_default]="デフォルトユーザーの設定と QR を表示"
  [u_show_one]="指定ユーザーの設定と QR を表示"
  [u_list]="全ユーザー一覧"
  [u_add]="ユーザー / 端末を追加"
  [u_remove]="ユーザー / 端末を削除"
  [pick_user_show]="表示するユーザーを選択"
  [ask_new_user]="新しいユーザー名（英数字・_・-）"
  [warn_invalid_user]="ユーザー名が不正です: '%s'"
  [warn_user_exists]="ユーザー '%s' は既に存在します"
  [ok_user_added]="ユーザー '%s' を追加しました（設定保存先: %s/users/%s/）"
  [warn_only_user]="最後の1ユーザーは削除できません。"
  [pick_user_remove]="削除するユーザーを選択"
  [confirm_remove_user]="ユーザー '%s' を削除し、接続権限を取り消しますか？"
  [ok_user_removed]="ユーザー '%s' を削除しました"

  # Update menu & updates
  [update_title]="システム・コア・ツールの更新"
  [upd_all]="OS パッケージと全コアを一括更新"
  [upd_xray]="Xray コアを更新"
  [upd_hy2]="Hysteria2 を更新"
  [upd_ff]="fastfetch を導入 / 更新   [%s]"
  [upd_run_ff]="fastfetch を実行"
  [upd_micro]="micro を導入 / 更新       [%s]"
  [warn_ff_missing]="fastfetch はまだインストールされていません。"
  [updating_xray]="Xray コアと geodata を更新中"
  [xray_updated]="Xray コアを更新しました"
  [updating_hy2]="Hysteria2 を更新中"
  [hy2_updated]="Hysteria2 を更新しました"
  [confirm_install_ff]="fastfetch（システム情報表示ツール）をインストールしますか？"
  [confirm_install_micro]="micro エディタ（nano のモダン代替）をインストールしますか？"
  [reboot_required]="カーネルまたは libc 更新のため再起動が必要です。再起動後に再実行してください。"
  [confirm_reboot]="今すぐ再起動しますか？"

  # Backup & Uninstall
  [backup_title]="設定のバックアップ / 復元"
  [backup_create]="バックアップを作成"
  [backup_restore]="バックアップから復元"
  [ask_backup_path]="バックアップファイルのパス"
  [uninstall_title]="アンインストール"
  [un_xray]="Xray（関連プロファイル含む）"
  [un_hy2]="Hysteria2"
  [un_caddy]="Caddy + 偽装サイト"
  [un_tune]="サーバーチューニング"
  [un_warp]="WARP"
  [un_all]="すべて削除（設定とクライアントファイル含む）"
  [confirm_un_xray]="Xray を削除しますか？"
  [confirm_un_hy2]="Hysteria2 を削除しますか？"
  [confirm_un_caddy]="Caddy と %s を削除しますか？"
  [confirm_un_all]="本当にすべて削除しますか？"
  [ok_un_all]="すべて削除しました。"
)

declare -A I18N_ZHTW=(
  [back]="返回"
  [exit]="離開"
  [cancel]="取消"
  [on]="啟用"
  [off]="停用"
  [not_set]="<未設定>"
  [not_installed]="未安裝"
  [installed_ver]="已安裝 (%s)"
  [press_any_key]="按任意鍵繼續..."
  [menu_hint]="↑↓/ws 移動 · Enter 確認 · 1-9 跳轉 · q 返回"
  [select_prompt]="請選擇 [1-%d] (預設 %d): "
  [step_failed]="步驟執行失敗（退出碼 %d）。"
  [banner_users]="使用者:"
  [need_root]="請以 root 身分執行（使用 sudo -i）"
  [first_run_update]="首次在此伺服器執行：正在先更新系統套件。"
  [update_had_errors]="系統更新發生部分錯誤，將繼續執行。"
  [stale_update_warn]="距離上次系統更新已超過 7 天，建議在選單中執行「更新系統、核心與工具」。"
  [unknown_cmd]="未知指令 '%s'（可用：update | fastfetch | micro | show | backup | restore FILE）"

  # Main menu
  [main_title]="主選單"
  [main_xray]="Xray（主力）"
  [main_hy2]="Hysteria2（備援）"
  [main_users]="使用者與用戶端設定 / QR Code"
  [main_tune]="伺服器調校（IPv6、限速、BBR）"
  [main_warp]="WARP 出站（Xray + Hysteria2）"
  [main_update]="更新系統、核心與工具"
  [main_backup]="備份 / 還原設定"
  [main_lang]="語言 / Language"
  [main_uninstall]="解除安裝"

  # Language menu
  [lang_title]="選擇介面語言"

  # Xray menu
  [xray_title]="Xray（主力）"
  [xray_direct]="Direct 直連節點"
  [xray_cdn]="Cloudflare CDN 節點"
  [xray_self_steal]="Self-steal（Nginx 偽裝）"
  [xray_disable_direct]="停用 Direct 直連節點"
  [xray_disable_cdn]="停用 CDN 節點"
  [xray_update]="更新 Xray 核心"
  [x_adv_menu]="伺服器進階調校（選填）  [%s]"
  [x_adv_title]="Xray 伺服器進階調校（皆為選填，預設值不變）"
  [x_adv_log]="日誌層級 / DNS   : %s"
  [x_adv_dns]="內建 DNS         : %s"
  [x_adv_routing]="路由網域策略     : %s"
  [x_adv_blocks]="流量封鎖規則     : %s"
  [x_adv_block_dom]="額外封鎖網域     : %s"
  [x_adv_sniff]="協定探測         : %s"
  [x_adv_sockopt]="Direct sockopt   : %s"
  [x_adv_policy]="連線逾時與緩衝   : %s"
  [x_adv_stats]="流量統計 + API   : %s"
  [x_adv_reality]="REALITY 版本限制 : %s"
  [x_adv_apply]=">> 儲存並套用到 Xray"
  [x_adv_reset]="全部重設為預設值"
  [pick_x_loglevel]="選擇 Xray 日誌層級"
  [pick_x_dnslog]="是否記錄 DNS 查詢（dnsLog）？"
  [pick_x_dns]="Xray 內建 DNS（off = 使用系統解析器）"
  [ask_x_dns_server]="自訂 DNS 伺服器（例：https://1.1.1.1/dns-query 或 8.8.8.8）"
  [pick_x_dns_query]="DNS queryStrategy"
  [pick_x_routing_ds]="路由 domainStrategy"
  [pick_x_block_bt]="是否封鎖 BitTorrent 流量？"
  [pick_x_block_ads]="是否封鎖廣告網域（geosite:category-ads-all）？"
  [pick_x_block_quic]="是否封鎖 QUIC（UDP 443）？"
  [ask_x_block_dom]="額外封鎖的網域（空白分隔，留空不設）"
  [pick_x_sniff]="是否啟用協定探測（http/tls/quic）？"
  [pick_x_sniff_route]="探測僅用於路由（routeOnly，不覆寫目標 IP）？"
  [pick_x_out_ds]="Direct 出站 domainStrategy（auto = 跟隨 IPv6 調校）"
  [pick_x_tfo]="Direct 出站是否啟用 TCP Fast Open？"
  [ask_x_keepalive]="TCP Keepalive 間隔秒數（留空使用預設）"
  [pick_x_tcp_cc]="Direct 出站 TCP 壅塞控制（default = 系統預設）"
  [ask_x_conn_idle]="Policy connIdle 閒置逾時秒數（留空預設 300）"
  [ask_x_buf_size]="Policy 單一連線 bufferSize（KB，留空預設；低記憶體可設 4）"
  [pick_x_stats]="是否於 127.0.0.1 啟用 Xray StatsService API？"
  [ask_x_api_port]="本機 API 連接埠（僅監聽 127.0.0.1）"
  [ask_x_minver]="REALITY minClientVer（留空不限制，例：25.9.11）"
  [ask_x_maxver]="REALITY maxClientVer（留空不限制）"
  [ok_x_adv_saved]="已儲存 Xray 伺服器進階調校。"
  [ok_x_adv_reset]="已將 Xray 伺服器進階調校重設為預設值。"

  # Direct menu
  [direct_title]="Xray Direct 直連設定（REALITY / TLS / VLESS Encryption）"
  [d_sec_reality]="REALITY（免網域，借用他站 SNI）"
  [d_sec_tls]="TLS（自有網域 + Caddy + 正式憑證）"
  [d_sec_none]="無（僅 VLESS Encryption）"
  [enc_none]="無"
  [enc_x25519]="mlkem768x25519plus（X25519 驗證，短連結）"
  [enc_mlkem768]="mlkem768x25519plus（ML-KEM-768 驗證，長連結）"
  [d_item_sec]="傳輸安全 (TLS)   : %s"
  [d_item_sni]="REALITY SNI      : %s"
  [d_item_target]="REALITY 目標     : %s"
  [d_item_target_auto]="自動 (%s:443)"
  [d_item_domain]="網域             : %s"
  [d_item_target_unused]="(未使用)"
  [d_item_net_caddy]="傳輸協定         : xhttp（經 Caddy 固定使用）"
  [d_item_net]="傳輸協定         : %s"
  [d_item_enc]="VLESS Encryption : %s"
  [d_item_xmode]="XHTTP 模式       : %s   (pad+xmux: %s)"
  [d_item_maxdiff]="REALITY 時差容許 : %s"
  [d_item_fp]="指紋偽裝         : %s"
  [d_item_port]="連接埠           : %s"
  [d_item_port_caddy]="443 (Caddy)"
  [item_keys]="金鑰處理         : %s"
  [keys_regen]="套用時重新產生"
  [keys_keep]="沿用現有金鑰"
  [apply_install]=">> 套用並安裝"
  [apply_install_st]=">> 套用並安裝  [目前: %s]"
  [pick_security]="選擇傳輸安全模式"
  [warn_none_needs_enc]="安全模式設為「無」時必須啟用 VLESS Encryption，已自動開啟。"
  [ask_sni]="REALITY SNI 網域（例：www.microsoft.com，不需連接埠）"
  [ask_domain_dnsonly]="自有網域（Cloudflare 僅 DNS / 灰雲，A 記錄 -> %s）"
  [ask_target]="REALITY 目標 host:port（留空為 %s:443，例：127.0.0.1:8443）"
  [warn_target_zero]="已將 0.0.0.0 轉為 127.0.0.1 (%s) — 0.0.0.0 僅用於監聽而非撥號目標。"
  [pick_network]="選擇傳輸協定"
  [pick_vless_enc]="VLESS Encryption（後量子加密，需 Xray 25.9+ 用戶端）"
  [pick_xhttp_mode]="XHTTP 模式"
  [pick_xmux]="XHTTP 隨機填充 + xmux（抗指紋辨識）"
  [pick_maxdiff]="REALITY maxTimeDiff（防重放時差視窗 ms，0=關閉）"
  [pick_fp]="uTLS 指紋"
  [ask_tcp_port]="TCP 連接埠"

  # CDN menu
  [cdn_title]="Xray Cloudflare CDN 設定（XHTTP + TLS + VLESS Enc + ECH）"
  [c_mode_tunnel]="Zero Trust Tunnel（cloudflared，443 埠，免開入站埠）"
  [c_mode_origin]="Origin CA 憑證（直連 :%s，Full strict）"
  [c_item_mode]="CDN 模式         : %s"
  [c_item_domain]="CDN 網域         : %s"
  [c_item_token]="Tunnel Token     : %s"
  [c_token_set]="已設定 (%d 字元)"
  [c_item_cert]="Origin 憑證/私鑰 : %s"
  [c_item_port_tunnel]="連接埠           : 443 (Tunnel -> 127.0.0.1:%s)"
  [c_item_port]="連接埠           : %s"
  [c_item_ech]="ECH              : %s"
  [c_item_addr]="用戶端連線位址   : %s"
  [c_item_guide]="顯示 Cloudflare 設定檢查清單"
  [pick_cdn_mode]="選擇 Cloudflare CDN 模式"
  [ask_cdn_domain]="CDN 網域（例：cdn.example.com）"
  [ask_tunnel_token]="貼上 Cloudflare Zero Trust Tunnel Token（eyJ...）"
  [menu_origin_cert]="Origin CA 源站憑證"
  [set_cert_key]="設定憑證與私鑰"
  [pem_how]="請選擇提供 %s 的方式"
  [pem_paste]="直接貼上內容"
  [pem_file]="指定伺服器上的檔案路徑"
  [pem_paste_hint]="請貼上 %s（包含 -----BEGIN/END----- 行），完成後按 Enter:"
  [pem_path]="檔案路徑"
  [pem_not_found]="找不到檔案"
  [pem_bad_cert]="不是有效的憑證檔案"
  [pem_bad_key]="不是有效的私鑰檔案"
  [pem_saved]="已儲存 %s"
  [cert_ok]="正常，到期日 %s"
  [cert_mismatch]="不符：憑證與私鑰無法配對"
  [pick_cf_port]="Cloudflare HTTPS 連接埠（443 已由 REALITY 使用）"
  [pick_ech]="ECH（隱藏真實 SNI 網域，需新版 Xray / Mihomo 用戶端）"
  [ask_cdn_addr]="用戶端撥號位址（cloudflare-ech.com、自有網域或優選網域/IP）"
  [pick_cdn_xmode]="XHTTP 模式（Cloudflare 開啟 gRPC 時可用 auto，否則選 packet-up）"

  # Self-steal menu
  [ss_not_found]="在 proxy-setup.sh 同目錄下找不到 setup-self-steal.sh（%s）。"
  [ss_upload_hint]="請將 setup-self-steal.sh 放在與 proxy-setup.sh 相同目錄後再開啟此選單。"
  [ss_not_configured]="尚未設定"
  [ss_title]="Nginx Self-Steal（搭配 Xray Direct REALITY） [%s]"
  [ss_edit]="編輯 self-steal.conf（網域、憑證模式、連接埠）"
  [ss_apply]=">> 套用 Nginx Self-Steal 並接上 Xray"
  [ss_status]="檢查狀態與 TLS 1.3 + HTTP/2 交握"
  [ss_remove]="移除 Nginx Self-Steal"

  # Hysteria2 menu
  [hy2_title]="Hysteria2（備援） - UDP/QUIC，獨立於 Xray 運行"
  [h_tls_acme]="ACME Let's Encrypt (%s)"
  [h_tls_self]="自簽憑證釘選 (SNI: %s)"
  [h_masq_file]="本機偽裝網站 (%s)"
  [h_masq_proxy]="反向代理 (%s)"
  [h_obfs_sal]="(隨機流量，無 HTTP/3 偽裝)"
  [h_obfs_off]="(偽裝為 HTTP/3)"
  [h_auto_bbr]="自動 (BBR)"
  [h_item_port]="UDP 連接埠       : %s"
  [h_item_hop]="連接埠跳躍       : %s"
  [h_item_obfs]="混淆模式         : %s %s"
  [h_item_tls]="TLS 模式         : %s"
  [h_item_masq]="偽裝方式         : %s"
  [h_item_sniff]="協定探測 (ACL)   : %s"
  [h_item_bw]="用戶端上下行     : %s / %s"
  [h_disable]="停用 Hysteria2"
  [h_update]="更新 Hysteria2"
  [ask_udp_port]="UDP 連接埠"
  [pick_hop]="連接埠跳躍（改善單一 UDP 連接埠被限速的問題）"
  [ask_hop_range]="跳躍連接埠範圍（起始-結束）"
  [pick_obfs]="選擇混淆模式"
  [pick_hy2_tls]="TLS 模式（acme = 自有網域 Let's Encrypt；selfsigned = 免網域）"
  [ask_acme_email]="ACME 電子郵件（選填）"
  [ask_self_sni]="自簽憑證使用的 SNI"
  [pick_masq_type]="偽裝類型（file = 本機偽裝網站；proxy = 反向代理指定網址）"
  [ask_masq_url]="偽裝網址（供瀏覽器或探測請求回應）"
  [pick_sniff]="協定探測（啟用 Hysteria2 網域 ACL / WARP 分流）"
  [hy2_bw_hint]="留空使用 BBR（建議）。若要啟用 Brutal，請輸入實際頻寬，例如 '30 mbps' / '100 mbps'。"
  [ask_up_bw]="用戶端上傳速度"
  [ask_down_bw]="用戶端下載速度"
  [h_masq_string]="固定字串 (%s)"
  [h_obfs_gecko]="(gecko: 交握分片隨機流量)"
  [h_adv_menu]="伺服器進階調校（選填）  [%s]"
  [h_adv_default]="預設"
  [h_adv_custom]="已調整 %d 項"
  [h_adv_title]="Hysteria2 伺服器進階調校（皆為選填，預設關閉）"
  [h_adv_bw]="伺服器頻寬上限   : %s / %s"
  [h_adv_ign_bw]="忽略用戶端頻寬   : %s"
  [h_adv_cc]="壅塞控制         : %s"
  [h_adv_sniguard]="TLS sniGuard     : %s"
  [h_adv_ech]="ECH 私鑰路徑     : %s"
  [h_adv_acme]="ACME 進階選項    : %s"
  [h_adv_speedtest]="內建測速 API     : %s"
  [h_adv_udp]="UDP 轉發設定     : %s"
  [h_adv_direct]="Direct 出站設定  : %s"
  [h_adv_resolver]="自訂 DNS 解析器  : %s"
  [h_adv_stats]="TrafficStats API : %s"
  [h_adv_masq_http]="HTTP/S 偽裝埠    : %s"
  [h_adv_quic]="QUIC 參數調校    : %s"
  [h_adv_reset]="全部重設為預設值"
  [ask_srv_bw_hint]="伺服器端單一用戶端 Brutal 上限（留空不限速，例：'100 mbps' 或 '1 gbps'）"
  [ask_srv_up]="伺服器上傳上限（對應用戶端下載）"
  [ask_srv_down]="伺服器下載上限（對應用戶端上傳）"
  [pick_no_loss_comp]="是否停用 Brutal 丟包補償（bandwidth.disableLossCompensation）？"
  [pick_ign_bw]="忽略用戶端頻寬設定（強制所有用戶端改用 BBR/Reno）"
  [pick_cc]="壅塞控制演算法（未使用 Brutal 時生效）"
  [pick_bbr_profile]="BBR 設定檔"
  [pick_sniguard]="TLS sniGuard（僅 selfsigned / tls 模式有效）"
  [ask_ech_key]="ECH 私鑰 PEM 檔案路徑（留空關閉）"
  [pick_acme_ca]="ACME 憑證機構（僅 acme 模式有效）"
  [pick_acme_type]="ACME 驗證方式（僅 acme 模式有效）"
  [ask_acme_port]="ACME altPort（留空使用預設 80/443）"
  [pick_speedtest]="是否啟用 Hysteria2 內建測速服務？"
  [pick_disable_udp]="是否停用 UDP 轉發（僅允許 TCP）？"
  [ask_udp_timeout]="UDP 閒置逾時（留空預設 60s，例：60s、120s）"
  [pick_direct_mode]="Direct 出站 IP 模式（4=僅 IPv4，46=IPv4 優先，auto=雙棧）"
  [pick_fast_open]="Direct 出站是否啟用 TCP Fast Open？"
  [pick_resolver_type]="自訂 DNS 解析器類型（off = 使用系統預設）"
  [ask_resolver_addr]="解析器位址:連接埠（例：1.1.1.1:853 或 8.8.8.8:53）"
  [ask_resolver_sni]="解析器 TLS SNI（例：cloudflare-dns.com）"
  [ask_stats_listen]="TrafficStats HTTP 監聽位址（例：127.0.0.1:9999，留空關閉）"
  [ask_stats_secret]="TrafficStats API 金鑰（建議設定）"
  [pick_masq_http]="啟用 TCP HTTP/HTTPS 偽裝？（警告：:443 會與 Xray 衝突）"
  [ask_masq_str]="偽裝模式回傳的固定字串內容"
  [ask_quic_idle]="QUIC maxIdleTimeout（留空預設 30s）"
  [ask_quic_streams]="QUIC maxIncomingStreams（留空預設 1024）"
  [ok_hy2_adv_reset]="已將 Hysteria2 伺服器調校重設為預設值（請套用生效）。"

  # Tune menu
  [tune_title]="伺服器調校"
  [t_item_ipv6]="停用 IPv6        : %s"
  [t_item_bw]="限速整形 (CAKE)  : %s   (限制伺服器下行，建議設方案頻寬 90%%)"
  [t_item_bbr]="BBR + TCP/UDP    : %s  (BBR、MTU 探測、16MB UDP 緩衝)"
  [t_item_ntp]="NTP 時間同步     : %s  (避免 REALITY 時鐘偏移錯誤)"
  [t_item_swap]="Swap 交換檔      : %s (適用於 512MB RAM VPS)"
  [t_applied]="已套用"
  [t_not_applied]="未套用"
  [t_apply]=">> 套用設定  [目前: %s]"
  [t_revert]="還原所有調校"
  [pick_ipv6]="是否停用伺服器 IPv6？"
  [ask_bw_cap]="限速值（例：27mbit、50、1gbit，關閉填 off）"
  [warn_invalid_val]="無效的數值 '%s'"
  [pick_bbr]="BBR + TCP/UDP 系統參數調校"
  [pick_ntp]="是否啟用 NTP 時間同步？"
  [pick_swap]="Swap 大小（off = 不建立；512MB RAM 建議選 1G）"

  # WARP menu
  [warp_title]="WARP 出站（更改分流流量的伺服器出口 IP）"
  [w_item_mode]="模式 : %s   (domains = 僅指定網域，all = 全部流量)"
  [w_item_domains]="網域 : %s"
  [w_apply]=">> 套用設定  [目前: %s]"
  [w_remove]="移除 WARP"
  [pick_warp_mode]="選擇 WARP 模式"
  [ask_warp_domains]="以空白分隔（例：openai.com netflix.com geosite:openai）"

  # Users menu
  [users_title]="使用者與用戶端設定（共 %d 位）"
  [u_show_default]="顯示預設使用者設定與 QR Code"
  [u_show_one]="顯示指定使用者設定與 QR Code"
  [u_list]="列出所有使用者"
  [u_add]="新增使用者 / 裝置"
  [u_remove]="移除使用者 / 裝置"
  [pick_user_show]="選擇要檢視的使用者"
  [ask_new_user]="新使用者名稱（英數字、_ 或 -）"
  [warn_invalid_user]="使用者名稱格式不正確：'%s'"
  [warn_user_exists]="使用者 '%s' 已存在"
  [ok_user_added]="已新增使用者 '%s'，設定檔位於 %s/users/%s/"
  [warn_only_user]="無法移除唯一的使用者。"
  [pick_user_remove]="選擇要移除的使用者"
  [confirm_remove_user]="確定要移除使用者 '%s' 並撤銷其存取權限嗎？"
  [ok_user_removed]="已移除使用者 '%s'"

  # Update menu & updates
  [update_title]="系統、核心與工具更新"
  [upd_all]="更新所有系統套件與代理核心"
  [upd_xray]="更新 Xray 核心"
  [upd_hy2]="更新 Hysteria2"
  [upd_ff]="安裝 / 更新 fastfetch   [%s]"
  [upd_run_ff]="執行 fastfetch"
  [upd_micro]="安裝 / 更新 micro       [%s]"
  [warn_ff_missing]="尚未安裝 fastfetch。"
  [updating_xray]="正在更新 Xray 核心與地理資料"
  [xray_updated]="Xray 核心更新完成"
  [updating_hy2]="正在更新 Hysteria2"
  [hy2_updated]="Hysteria2 更新完成"
  [confirm_install_ff]="要安裝 fastfetch（系統資訊工具）嗎？"
  [confirm_install_micro]="要安裝 micro 編輯器（nano 的現代替代品）嗎？"
  [reboot_required]="已更新核心或 libc，需要重新開機。重開機後請重新執行此腳本。"
  [confirm_reboot]="現在重新開機嗎？"

  # Backup & Uninstall
  [backup_title]="備份 / 還原設定"
  [backup_create]="建立備份"
  [backup_restore]="從備份檔還原"
  [ask_backup_path]="備份檔案路徑"
  [uninstall_title]="解除安裝"
  [un_xray]="Xray（含其所有節點）"
  [un_hy2]="Hysteria2"
  [un_caddy]="Caddy + 偽裝網站"
  [un_tune]="伺服器調校"
  [un_warp]="WARP"
  [un_all]="全部移除（含設定與用戶端檔案）"
  [confirm_un_xray]="確定移除 Xray 嗎？"
  [confirm_un_hy2]="確定移除 Hysteria2 嗎？"
  [confirm_un_caddy]="確定移除 Caddy 與 %s 嗎？"
  [confirm_un_all]="真的要移除所有元件與設定嗎？"
  [ok_un_all]="已全部移除。"
)

declare -A I18N_ZHCN=(
  [back]="返回"
  [exit]="退出"
  [cancel]="取消"
  [on]="开启"
  [off]="关闭"
  [not_set]="<未设置>"
  [not_installed]="未安装"
  [installed_ver]="已安装 (%s)"
  [press_any_key]="按任意键继续..."
  [menu_hint]="↑↓/ws 移动 · Enter 确认 · 1-9 跳转 · q 返回"
  [select_prompt]="请选择 [1-%d] (默认 %d): "
  [step_failed]="步骤执行失败（退出码 %d）。"
  [banner_users]="用户:"
  [need_root]="请以 root 权限运行（使用 sudo -i）"
  [first_run_update]="首次在此服务器运行：正在先更新系统软件包。"
  [update_had_errors]="系统更新出现部分错误，将继续运行。"
  [stale_update_warn]="距离上次系统更新已超过 7 天，建议在菜单中执行「更新系统、核心与工具」。"
  [unknown_cmd]="未知命令 '%s'（可用：update | fastfetch | micro | show | backup | restore FILE）"

  # Main menu
  [main_title]="主菜单"
  [main_xray]="Xray（主力）"
  [main_hy2]="Hysteria2（备用）"
  [main_users]="用户与客户端配置 / 二维码"
  [main_tune]="服务器调优（IPv6、限速、BBR）"
  [main_warp]="WARP 出站（Xray + Hysteria2）"
  [main_update]="更新系统、核心与工具"
  [main_backup]="备份 / 恢复配置"
  [main_lang]="语言 / Language"
  [main_uninstall]="卸载"

  # Language menu
  [lang_title]="选择界面语言"

  # Xray menu
  [xray_title]="Xray（主力）"
  [xray_direct]="Direct 直连节点"
  [xray_cdn]="Cloudflare CDN 节点"
  [xray_self_steal]="Self-steal（Nginx 伪装）"
  [xray_disable_direct]="停用 Direct 直连节点"
  [xray_disable_cdn]="停用 CDN 节点"
  [xray_update]="更新 Xray 核心"
  [x_adv_menu]="服务器进阶调优（选填）  [%s]"
  [x_adv_title]="Xray 服务器进阶调优（均为选填，默认值不变）"
  [x_adv_log]="日志级别 / DNS   : %s"
  [x_adv_dns]="内置 DNS         : %s"
  [x_adv_routing]="路由域名策略     : %s"
  [x_adv_blocks]="流量拦截规则     : %s"
  [x_adv_block_dom]="额外拦截域名     : %s"
  [x_adv_sniff]="协议嗅探         : %s"
  [x_adv_sockopt]="Direct sockopt   : %s"
  [x_adv_policy]="连接超时与缓冲   : %s"
  [x_adv_stats]="流量统计 + API   : %s"
  [x_adv_reality]="REALITY 版本限制 : %s"
  [x_adv_apply]=">> 保存并应用到 Xray"
  [x_adv_reset]="全部重置为默认值"
  [pick_x_loglevel]="选择 Xray 日志级别"
  [pick_x_dnslog]="是否记录 DNS 查询（dnsLog）？"
  [pick_x_dns]="Xray 内置 DNS（off = 使用系统解析器）"
  [ask_x_dns_server]="自定义 DNS 服务器（例：https://1.1.1.1/dns-query 或 8.8.8.8）"
  [pick_x_dns_query]="DNS queryStrategy"
  [pick_x_routing_ds]="路由 domainStrategy"
  [pick_x_block_bt]="是否拦截 BitTorrent 流量？"
  [pick_x_block_ads]="是否拦截广告域名（geosite:category-ads-all）？"
  [pick_x_block_quic]="是否拦截 QUIC（UDP 443）？"
  [ask_x_block_dom]="额外拦截的域名（空格分隔，留空不设）"
  [pick_x_sniff]="是否启用协议嗅探（http/tls/quic）？"
  [pick_x_sniff_route]="嗅探仅用于路由（routeOnly，不覆盖目标 IP）？"
  [pick_x_out_ds]="Direct 出站 domainStrategy（auto = 跟随 IPv6 调优）"
  [pick_x_tfo]="Direct 出站是否启用 TCP Fast Open？"
  [ask_x_keepalive]="TCP Keepalive 间隔秒数（留空使用默认）"
  [pick_x_tcp_cc]="Direct 出站 TCP 拥塞控制（default = 系统默认）"
  [ask_x_conn_idle]="Policy connIdle 空闲超时秒数（留空默认 300）"
  [ask_x_buf_size]="Policy 单连接 bufferSize（KB，留空默认；低内存可设 4）"
  [pick_x_stats]="是否在 127.0.0.1 启用 Xray StatsService API？"
  [ask_x_api_port]="本地 API 端口（仅监听 127.0.0.1）"
  [ask_x_minver]="REALITY minClientVer（留空不限制，例：25.9.11）"
  [ask_x_maxver]="REALITY maxClientVer（留空不限制）"
  [ok_x_adv_saved]="已保存 Xray 服务器进阶调优。"
  [ok_x_adv_reset]="已将 Xray 服务器进阶调优重置为默认值。"

  # Direct menu
  [direct_title]="Xray Direct 直连配置（REALITY / TLS / VLESS Encryption）"
  [d_sec_reality]="REALITY（免域名，借用他站 SNI）"
  [d_sec_tls]="TLS（自有域名 + Caddy + 正式证书）"
  [d_sec_none]="无（仅 VLESS Encryption）"
  [enc_none]="无"
  [enc_x25519]="mlkem768x25519plus（X25519 认证，短链接）"
  [enc_mlkem768]="mlkem768x25519plus（ML-KEM-768 认证，长链接）"
  [d_item_sec]="传输安全 (TLS)   : %s"
  [d_item_sni]="REALITY SNI      : %s"
  [d_item_target]="REALITY 目标     : %s"
  [d_item_target_auto]="自动 (%s:443)"
  [d_item_domain]="域名             : %s"
  [d_item_target_unused]="(未使用)"
  [d_item_net_caddy]="传输协议         : xhttp（经 Caddy 固定使用）"
  [d_item_net]="传输协议         : %s"
  [d_item_enc]="VLESS Encryption : %s"
  [d_item_xmode]="XHTTP 模式       : %s   (pad+xmux: %s)"
  [d_item_maxdiff]="REALITY 时差容许 : %s"
  [d_item_fp]="指纹伪装         : %s"
  [d_item_port]="端口             : %s"
  [d_item_port_caddy]="443 (Caddy)"
  [item_keys]="密钥处理         : %s"
  [keys_regen]="应用时重新生成"
  [keys_keep]="保留现有密钥"
  [apply_install]=">> 应用并安装"
  [apply_install_st]=">> 应用并安装  [当前: %s]"
  [pick_security]="选择传输安全模式"
  [warn_none_needs_enc]="安全模式设为「无」时必须启用 VLESS Encryption，已自动开启。"
  [ask_sni]="REALITY SNI 域名（例：www.microsoft.com，不带端口）"
  [ask_domain_dnsonly]="自有域名（Cloudflare 仅 DNS / 灰云，A 记录 -> %s）"
  [ask_target]="REALITY 目标 host:port（留空为 %s:443，例：127.0.0.1:8443）"
  [warn_target_zero]="已将 0.0.0.0 转为 127.0.0.1 (%s) — 0.0.0.0 仅用于监听而非回落目标。"
  [pick_network]="选择传输协议"
  [pick_vless_enc]="VLESS Encryption（后量子加密，需 Xray 25.9+ 客户端）"
  [pick_xhttp_mode]="XHTTP 模式"
  [pick_xmux]="XHTTP 随机填充 + xmux（抗指纹识别）"
  [pick_maxdiff]="REALITY maxTimeDiff（防重放时差窗口 ms，0=关闭）"
  [pick_fp]="uTLS 指纹"
  [ask_tcp_port]="TCP 端口"

  # CDN menu
  [cdn_title]="Xray Cloudflare CDN 配置（XHTTP + TLS + VLESS Enc + ECH）"
  [c_mode_tunnel]="Zero Trust Tunnel（cloudflared，443 端口，免开入站端口）"
  [c_mode_origin]="Origin CA 证书（直连 :%s，Full strict）"
  [c_item_mode]="CDN 模式         : %s"
  [c_item_domain]="CDN 域名         : %s"
  [c_item_token]="Tunnel Token     : %s"
  [c_token_set]="已设置 (%d 字符)"
  [c_item_cert]="Origin 证书/私钥 : %s"
  [c_item_port_tunnel]="端口             : 443 (Tunnel -> 127.0.0.1:%s)"
  [c_item_port]="端口             : %s"
  [c_item_ech]="ECH              : %s"
  [c_item_addr]="客户端连接地址   : %s"
  [c_item_guide]="显示 Cloudflare 配置检查清单"
  [pick_cdn_mode]="选择 Cloudflare CDN 模式"
  [ask_cdn_domain]="CDN 域名（例：cdn.example.com）"
  [ask_tunnel_token]="粘贴 Cloudflare Zero Trust Tunnel Token（eyJ...）"
  [menu_origin_cert]="Origin CA 源站证书"
  [set_cert_key]="设置证书与私钥"
  [pem_how]="请选择提供 %s 的方式"
  [pem_paste]="直接粘贴内容"
  [pem_file]="指定服务器上的文件路径"
  [pem_paste_hint]="请粘贴 %s（包含 -----BEGIN/END----- 行），完成后按 Enter:"
  [pem_path]="文件路径"
  [pem_not_found]="找不到文件"
  [pem_bad_cert]="不是有效的证书文件"
  [pem_bad_key]="不是有效的私钥文件"
  [pem_saved]="已保存 %s"
  [cert_ok]="正常，到期时间 %s"
  [cert_mismatch]="不匹配：证书与私钥无法配对"
  [pick_cf_port]="Cloudflare HTTPS 端口（443 已被 REALITY 占用）"
  [pick_ech]="ECH（隐藏真实 SNI 域名，需新版 Xray / Mihomo 客户端）"
  [ask_cdn_addr]="客户端连接地址（cloudflare-ech.com、自有域名或优选域名/IP）"
  [pick_cdn_xmode]="XHTTP 模式（Cloudflare 开启 gRPC 时可用 auto，否则选 packet-up）"

  # Self-steal menu
  [ss_not_found]="在 proxy-setup.sh 同目录下未找到 setup-self-steal.sh（%s）。"
  [ss_upload_hint]="请将 setup-self-steal.sh 放到与 proxy-setup.sh 相同目录后再打开此菜单。"
  [ss_not_configured]="未配置"
  [ss_title]="Nginx Self-Steal（配合 Xray Direct REALITY） [%s]"
  [ss_edit]="编辑 self-steal.conf（域名、证书模式、端口）"
  [ss_apply]=">> 应用 Nginx Self-Steal 并接入 Xray"
  [ss_status]="检查状态与 TLS 1.3 + HTTP/2 握手"
  [ss_remove]="移除 Nginx Self-Steal"

  # Hysteria2 menu
  [hy2_title]="Hysteria2（备用） - UDP/QUIC，独立于 Xray 运行"
  [h_tls_acme]="ACME Let's Encrypt (%s)"
  [h_tls_self]="自签证书固定 (SNI: %s)"
  [h_masq_file]="本地伪装网站 (%s)"
  [h_masq_proxy]="反向代理 (%s)"
  [h_obfs_sal]="(随机流量，无 HTTP/3 伪装)"
  [h_obfs_off]="(伪装为 HTTP/3)"
  [h_auto_bbr]="自动 (BBR)"
  [h_item_port]="UDP 端口         : %s"
  [h_item_hop]="端口跳跃         : %s"
  [h_item_obfs]="混淆模式         : %s %s"
  [h_item_tls]="TLS 模式         : %s"
  [h_item_masq]="伪装方式         : %s"
  [h_item_sniff]="协议嗅探 (ACL)   : %s"
  [h_item_bw]="客户端上下行     : %s / %s"
  [h_disable]="停用 Hysteria2"
  [h_update]="更新 Hysteria2"
  [ask_udp_port]="UDP 端口"
  [pick_hop]="端口跳跃（缓解单 UDP 端口被限速的问题）"
  [ask_hop_range]="跳跃端口范围（起始-结束）"
  [pick_obfs]="选择混淆模式"
  [pick_hy2_tls]="TLS 模式（acme = 自有域名 Let's Encrypt；selfsigned = 免域名）"
  [ask_acme_email]="ACME 邮箱（选填）"
  [ask_self_sni]="自签证书使用的 SNI"
  [pick_masq_type]="伪装类型（file = 本地伪装网站；proxy = 反向代理指定网址）"
  [ask_masq_url]="伪装网址（供浏览器或探测请求响应）"
  [pick_sniff]="协议嗅探（启用 Hysteria2 域名 ACL / WARP 分流）"
  [hy2_bw_hint]="留空使用 BBR（推荐）。如需启用 Brutal，请填写实际带宽，例如 '30 mbps' / '100 mbps'。"
  [ask_up_bw]="客户端上传速度"
  [ask_down_bw]="客户端下载速度"
  [h_masq_string]="固定字符串 (%s)"
  [h_obfs_gecko]="(gecko: 握手分片随机流量)"
  [h_adv_menu]="服务器进阶调优（选填）  [%s]"
  [h_adv_default]="默认"
  [h_adv_custom]="已调整 %d 项"
  [h_adv_title]="Hysteria2 服务器进阶调优（均为选填，默认关闭）"
  [h_adv_bw]="服务器带宽上限   : %s / %s"
  [h_adv_ign_bw]="忽略客户端带宽   : %s"
  [h_adv_cc]="拥塞控制         : %s"
  [h_adv_sniguard]="TLS sniGuard     : %s"
  [h_adv_ech]="ECH 私钥路径     : %s"
  [h_adv_acme]="ACME 进阶选项    : %s"
  [h_adv_speedtest]="内置测速 API     : %s"
  [h_adv_udp]="UDP 转发设置     : %s"
  [h_adv_direct]="Direct 出站设置  : %s"
  [h_adv_resolver]="自定义 DNS 解析器: %s"
  [h_adv_stats]="TrafficStats API : %s"
  [h_adv_masq_http]="HTTP/S 伪装端口  : %s"
  [h_adv_quic]="QUIC 参数调优    : %s"
  [h_adv_reset]="全部重置为默认值"
  [ask_srv_bw_hint]="服务器端单客户端 Brutal 上限（留空不限速，例：'100 mbps' 或 '1 gbps'）"
  [ask_srv_up]="服务器上传上限（对应客户端下载）"
  [ask_srv_down]="服务器下载上限（对应客户端上传）"
  [pick_no_loss_comp]="是否禁用 Brutal 丢包补偿（bandwidth.disableLossCompensation）？"
  [pick_ign_bw]="忽略客户端带宽设置（强制所有客户端改用 BBR/Reno）"
  [pick_cc]="拥塞控制算法（未使用 Brutal 时生效）"
  [pick_bbr_profile]="BBR 策略"
  [pick_sniguard]="TLS sniGuard（仅 selfsigned / tls 模式有效）"
  [ask_ech_key]="ECH 私钥 PEM 文件路径（留空关闭）"
  [pick_acme_ca]="ACME 证书机构（仅 acme 模式有效）"
  [pick_acme_type]="ACME 验证方式（仅 acme 模式有效）"
  [ask_acme_port]="ACME altPort（留空使用默认 80/443）"
  [pick_speedtest]="是否启用 Hysteria2 内置测速服务？"
  [pick_disable_udp]="是否禁用 UDP 转发（仅允许 TCP）？"
  [ask_udp_timeout]="UDP 空闲超时（留空默认 60s，例：60s、120s）"
  [pick_direct_mode]="Direct 出站 IP 模式（4=仅 IPv4，46=IPv4 优先，auto=双栈）"
  [pick_fast_open]="Direct 出站是否启用 TCP Fast Open？"
  [pick_resolver_type]="自定义 DNS 解析器类型（off = 使用系统默认）"
  [ask_resolver_addr]="解析器地址:端口（例：1.1.1.1:853 或 8.8.8.8:53）"
  [ask_resolver_sni]="解析器 TLS SNI（例：cloudflare-dns.com）"
  [ask_stats_listen]="TrafficStats HTTP 监听地址（例：127.0.0.1:9999，留空关闭）"
  [ask_stats_secret]="TrafficStats API 密钥（建议设置）"
  [pick_masq_http]="启用 TCP HTTP/HTTPS 伪装？（警告：:443 会与 Xray 冲突）"
  [ask_masq_str]="伪装模式返回的固定字符串内容"
  [ask_quic_idle]="QUIC maxIdleTimeout（留空默认 30s）"
  [ask_quic_streams]="QUIC maxIncomingStreams（留空默认 1024）"
  [ok_hy2_adv_reset]="已将 Hysteria2 服务器调优重置为默认值（请应用生效）。"

  # Tune menu
  [tune_title]="服务器调优"
  [t_item_ipv6]="禁用 IPv6        : %s"
  [t_item_bw]="限速整形 (CAKE)  : %s   (限制服务器下行，建议设为带宽 90%%)"
  [t_item_bbr]="BBR + TCP/UDP    : %s  (BBR、MTU 探测、16MB UDP 缓冲)"
  [t_item_ntp]="NTP 时间同步     : %s  (避免 REALITY 时钟偏移报错)"
  [t_item_swap]="Swap 交换文件    : %s (适用于 512MB RAM VPS)"
  [t_applied]="已应用"
  [t_not_applied]="未应用"
  [t_apply]=">> 应用配置  [当前: %s]"
  [t_revert]="恢复所有调优"
  [pick_ipv6]="是否禁用服务器 IPv6？"
  [ask_bw_cap]="限速值（例：27mbit、50、1gbit，关闭填 off）"
  [warn_invalid_val]="无效的数值 '%s'"
  [pick_bbr]="BBR + TCP/UDP 内核参数调优"
  [pick_ntp]="是否启用 NTP 时间同步？"
  [pick_swap]="Swap 大小（off = 不创建；512MB RAM 建议选 1G）"

  # WARP menu
  [warp_title]="WARP 出站（更改分流流量的服务器出口 IP）"
  [w_item_mode]="模式 : %s   (domains = 仅指定域名，all = 全部流量)"
  [w_item_domains]="域名 : %s"
  [w_apply]=">> 应用配置  [当前: %s]"
  [w_remove]="移除 WARP"
  [pick_warp_mode]="选择 WARP 模式"
  [ask_warp_domains]="以空格分隔（例：openai.com netflix.com geosite:openai）"

  # Users menu
  [users_title]="用户与客户端配置（共 %d 位）"
  [u_show_default]="显示默认用户配置与二维码"
  [u_show_one]="显示指定用户配置与二维码"
  [u_list]="列出所有用户"
  [u_add]="添加用户 / 设备"
  [u_remove]="移除用户 / 设备"
  [pick_user_show]="选择要查看的用户"
  [ask_new_user]="新用户名（字母、数字、_ 或 -）"
  [warn_invalid_user]="用户名格式不正确：'%s'"
  [warn_user_exists]="用户 '%s' 已存在"
  [ok_user_added]="已添加用户 '%s'，配置文件位于 %s/users/%s/"
  [warn_only_user]="无法移除唯一的用户。"
  [pick_user_remove]="选择要移除的用户"
  [confirm_remove_user]="确定要移除用户 '%s' 并撤销其访问权限吗？"
  [ok_user_removed]="已移除用户 '%s'"

  # Update menu & updates
  [update_title]="系统、核心与工具更新"
  [upd_all]="更新所有系统软件包与代理核心"
  [upd_xray]="更新 Xray 核心"
  [upd_hy2]="更新 Hysteria2"
  [upd_ff]="安装 / 更新 fastfetch   [%s]"
  [upd_run_ff]="运行 fastfetch"
  [upd_micro]="安装 / 更新 micro       [%s]"
  [warn_ff_missing]="尚未安装 fastfetch。"
  [updating_xray]="正在更新 Xray 核心与地理数据"
  [xray_updated]="Xray 核心更新完成"
  [updating_hy2]="正在更新 Hysteria2"
  [hy2_updated]="Hysteria2 更新完成"
  [confirm_install_ff]="是否安装 fastfetch（系统信息工具）？"
  [confirm_install_micro]="是否安装 micro 编辑器（nano 的现代替代品）？"
  [reboot_required]="已更新内核或 libc，需要重启生效。重启后请重新运行此脚本。"
  [confirm_reboot]="现在重启吗？"

  # Backup & Uninstall
  [backup_title]="备份 / 恢复配置"
  [backup_create]="创建备份"
  [backup_restore]="从备份文件恢复"
  [ask_backup_path]="备份文件路径"
  [uninstall_title]="卸载"
  [un_xray]="Xray（含其所有节点）"
  [un_hy2]="Hysteria2"
  [un_caddy]="Caddy + 伪装网站"
  [un_tune]="服务器调优"
  [un_warp]="WARP"
  [un_all]="全部移除（含配置与客户端文件）"
  [confirm_un_xray]="确定卸载 Xray 吗？"
  [confirm_un_hy2]="确定卸载 Hysteria2 吗？"
  [confirm_un_caddy]="确定移除 Caddy 与 %s 吗？"
  [confirm_un_all]="真的要移除所有组件与配置吗？"
  [ok_un_all]="已全部移除。"
)

T() {
  local k=$1; shift
  local fmt
  case "$UI_LANG" in
    ja)    fmt=${I18N_JA[$k]:-${I18N_EN[$k]:-$k}} ;;
    zh-TW) fmt=${I18N_ZHTW[$k]:-${I18N_EN[$k]:-$k}} ;;
    zh-CN) fmt=${I18N_ZHCN[$k]:-${I18N_EN[$k]:-$k}} ;;
    *)     fmt=${I18N_EN[$k]:-$k} ;;
  esac
  if [ $# -gt 0 ]; then printf "$fmt" "$@"; else printf '%s' "$fmt"; fi
}

lang_menu() {
  local def=0
  case "$UI_LANG" in en) def=0;; ja) def=1;; zh-TW) def=2;; zh-CN) def=3;; esac
  menu "$(T lang_title)" "$def" \
    "English" \
    "日本語" \
    "繁體中文" \
    "简体中文" \
    "$(T back)"
  case $MENU in
    0) UI_LANG="en"; save_lang ;;
    1) UI_LANG="ja"; save_lang ;;
    2) UI_LANG="zh-TW"; save_lang ;;
    3) UI_LANG="zh-CN"; save_lang ;;
    *) return ;;
  esac
}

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
    printf '%s  %s%s' "$C_DIM" "$(T press_any_key)" "$C_0"
    IFS= read -rsn1 _; echo
  fi
}

_repeat() { local c=$1 n=$2 s=""; [ "$n" -le 0 ] && return; printf -v s '%*s' "$n" ''; printf '%s' "${s// /$c}"; }

_wlen() { LC_ALL=C.UTF-8 printf '%s' "$1" | wc -L; }
_wtrunc() {
  local s=$1 max=$2 w
  w=$(_wlen "$s")
  if [ "$w" -le "$max" ]; then printf '%s' "$s"; return; fi
  while [ "${#s}" -gt 0 ] && [ "$(_wlen "$s")" -gt "$max" ]; do
    s=${s%?}
  done
  printf '%s' "$s"
}

_dot() { # _dot 1|0 label
  if [ "$1" = 1 ]; then printf '%s●%s %s' "$C_G" "$C_0" "$2"
  else printf '%s○%s %s%s%s' "$C_DIM" "$C_0" "$C_DIM" "$2" "$C_0"; fi
}

draw_banner() {
  local bw=$1 ip=${SERVER_IP:-$(get_ip)} u u_lbl
  u=$(user_count 2>/dev/null || echo 1)
  u_lbl=$(T banner_users)
  local d_lbl="direct" c_lbl="cdn" h_lbl="hy2" w_lbl="warp" t_lbl="tune"
  [ "${D_ENABLED:-0}" = 1 ] && d_lbl="direct:${D_SECURITY}/$(d_net)"
  [ "${C_ENABLED:-0}" = 1 ] && c_lbl="cdn:${C_MODE:-origin}"
  [ "${H_ENABLED:-0}" = 1 ] && h_lbl="hy2:${H_PORT}"
  [ "${W_ENABLED:-0}" = 1 ] && w_lbl="warp:${W_MODE}"
  [ "${T_APPLIED:-0}" = 1 ] && t_lbl="cap:${T_BW}"

  local p1="  proxy-setup v${SCRIPT_VERSION}   IP: ${ip}   ${u_lbl} ${u}"
  local p2="  ● ${d_lbl}   ● ${c_lbl}   ● ${h_lbl}   ● ${w_lbl}   ● ${t_lbl}"
  local pad1=$(( bw - 2 - $(_wlen "$p1") )); [ $pad1 -lt 0 ] && pad1=0
  local pad2=$(( bw - 2 - $(_wlen "$p2") )); [ $pad2 -lt 0 ] && pad2=0

  printf '%s╭%s╮%s\n' "$C_BOX" "$(_repeat '─' $((bw-2)))" "$C_0"
  printf '%s│%s  %sproxy-setup%s %sv%s%s   %sIP:%s %s%s%s   %s%s%s %s%*s%s│%s\n' \
    "$C_BOX" "$C_0" "$C_B" "$C_0" "$C_DIM" "$SCRIPT_VERSION" "$C_0" \
    "$C_DIM" "$C_0" "$C_BOLD" "$ip" "$C_0" "$C_DIM" "$u_lbl" "$C_0" "$u" "$pad1" "" "$C_BOX" "$C_0"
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
  local -a opts=("$@") opts_txt=() opts_pad=()
  local n=${#opts[@]} i key rest first=1 cols bw inner txt pad t tfill hint htxt hpad
  local l_back l_exit l_cancel
  l_back=$(T back); l_exit=$(T exit); l_cancel=$(T cancel)
  cols=$(tput cols 2>/dev/null || echo 86)
  bw=$(( cols - 2 )); [ $bw -gt 84 ] && bw=84; [ $bw -lt 60 ] && bw=60
  inner=$(( bw - 12 ))
  [ "$sel" -ge "$n" ] && sel=0
  if [ ! -t 0 ] || [ ! -t 1 ]; then
    echo; echo "$title"
    for i in "${!opts[@]}"; do printf '  %d) %s\n' $((i+1)) "${opts[$i]}"; done
    while :; do
      read -r -p "$(T select_prompt "$n" "$((sel+1))")" key || exit 1
      if [ -z "$key" ]; then MENU=$sel; return; fi
      if [[ $key =~ ^[0-9]+$ ]] && [ "$key" -ge 1 ] && [ "$key" -le "$n" ]; then MENU=$((key-1)); return; fi
    done
  fi
  for i in "${!opts[@]}"; do
    txt=$(_wtrunc "${opts[$i]}" "$inner")
    pad=$(( inner - $(_wlen "$txt") )); [ $pad -lt 0 ] && pad=0
    opts_txt[$i]=$txt
    opts_pad[$i]=$pad
  done
  t=$(_wtrunc "$title" $((bw-6)))
  tfill=$(( bw - 5 - $(_wlen "$t") )); [ $tfill -lt 0 ] && tfill=0
  hint=$(T menu_hint)
  htxt=$(_wtrunc "$hint" $((bw-4)))
  hpad=$(( bw - 4 - $(_wlen "$htxt") )); [ $hpad -lt 0 ] && hpad=0

  printf '\e[?25l\e[2J\e[H'
  draw_banner "$bw"
  echo
  printf '%s╭─ %s%s%s %s╮%s\n' "$C_BOX" "$C_BOLD" "$t" "$C_BOX" "$(_repeat '─' "$tfill")" "$C_0"
  while :; do
    [ $first -eq 0 ] && printf '\e[%dA' $((n + 2))
    first=0
    for i in "${!opts[@]}"; do
      txt=${opts_txt[$i]}
      pad=${opts_pad[$i]}
      printf '\r\e[2K%s│%s ' "$C_BOX" "$C_0"
      if [ "$i" -eq "$sel" ]; then
        printf '%s ▸ %2d. %s%*s %s' "$C_SEL" $((i+1)) "$txt" "$pad" "" "$C_0"
      elif [[ $txt == '>> '* ]]; then
        printf '   %s%2d.%s %s%s%s%*s ' "$C_DIM" $((i+1)) "$C_0" "$C_G" "$txt" "$C_0" "$pad" ""
      elif [ "$txt" = "$l_back" ] || [ "$txt" = "$l_exit" ] || [ "$txt" = "$l_cancel" ] || [ "$txt" = "Back" ] || [ "$txt" = "Exit" ] || [ "$txt" = "Cancel" ]; then
        printf '   %s%2d. %s%s%*s ' "$C_DIM" $((i+1)) "$txt" "$C_0" "$pad" ""
      else
        printf '   %s%2d.%s %s%*s ' "$C_DIM" $((i+1)) "$C_0" "$txt" "$pad" ""
      fi
      printf ' %s│%s\n' "$C_BOX" "$C_0"
    done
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
run_step() { ( set -e; "$@" ); local rc=$?; [ $rc -ne 0 ] && warn "$(T step_failed "$rc")"; return $rc; }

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
X_VARS="X_LOGLEVEL X_DNSLOG X_DNS_MODE X_DNS_SERVER X_DNS_QUERY X_ROUTING_DS X_BLOCK_BT X_BLOCK_ADS X_BLOCK_QUIC X_BLOCK_DOMAINS X_SNIFF X_SNIFF_ROUTE X_OUT_DS X_TFO X_KEEPALIVE X_TCP_CC X_POLICY_IDLE X_POLICY_BUF X_STATS X_API_PORT X_REALITY_MINVER X_REALITY_MAXVER"
H_VARS="H_ENABLED H_PORT H_HOP H_HOP_RANGE H_OBFS H_OBFS_PASS H_PASS H_TLS H_DOMAIN H_EMAIL H_SNI H_MASQ_TYPE H_MASQ H_MASQ_STR H_MASQ_HTTP H_SNIFF H_UP H_DOWN H_PIN H_PUBPIN H_SRV_UP H_SRV_DOWN H_NO_LOSS_COMP H_IGN_BW H_CC H_BBR_PROFILE H_SNI_GUARD H_ECH_KEY H_ACME_CA H_ACME_TYPE H_ACME_PORT H_SPEEDTEST H_DISABLE_UDP H_UDP_TIMEOUT H_DIRECT_MODE H_FAST_OPEN H_RESOLVER_TYPE H_RESOLVER_ADDR H_RESOLVER_SNI H_STATS_LISTEN H_STATS_SECRET H_QUIC_IDLE H_QUIC_STREAMS"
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
  X_LOGLEVEL=warning X_DNSLOG=off X_DNS_MODE=off X_DNS_SERVER="" X_DNS_QUERY=UseIPv4 X_ROUTING_DS=AsIs
  X_BLOCK_BT=on X_BLOCK_ADS=off X_BLOCK_QUIC=off X_BLOCK_DOMAINS="" X_SNIFF=on X_SNIFF_ROUTE=on
  X_OUT_DS=auto X_TFO=off X_KEEPALIVE="" X_TCP_CC=default X_POLICY_IDLE="" X_POLICY_BUF=""
  X_STATS=off X_API_PORT=10085 X_REALITY_MINVER="" X_REALITY_MAXVER=""
  H_ENABLED=0 H_PORT=443 H_HOP=off H_HOP_RANGE=20000-50000 H_OBFS=off H_OBFS_PASS="" H_PASS="" H_TLS=selfsigned H_DOMAIN="" H_EMAIL="" H_SNI=www.bing.com
  H_MASQ_TYPE=proxy H_MASQ=https://www.bing.com H_MASQ_STR="Hello World" H_MASQ_HTTP=off H_SNIFF=on H_UP="" H_DOWN="" H_PIN="" H_PUBPIN=""
  H_SRV_UP="" H_SRV_DOWN="" H_NO_LOSS_COMP=off H_IGN_BW=off H_CC=default H_BBR_PROFILE=standard H_SNI_GUARD=default H_ECH_KEY=""
  H_ACME_CA=default H_ACME_TYPE=default H_ACME_PORT="" H_SPEEDTEST=off H_DISABLE_UDP=off H_UDP_TIMEOUT=""
  H_DIRECT_MODE=default H_FAST_OPEN=off H_RESOLVER_TYPE=off H_RESOLVER_ADDR="" H_RESOLVER_SNI=""
  H_STATS_LISTEN="" H_STATS_SECRET="" H_QUIC_IDLE="" H_QUIC_STREAMS=""
  W_ENABLED=0 W_MODE=domains W_DOMAINS="openai.com chatgpt.com"
  T_APPLIED=0 T_IPV6_OFF=yes T_BW=27mbit T_BBR=yes T_NTP=yes T_SWAP=off
}
load_all() {
  defaults
  load_env "$STATE/direct.env"; load_env "$STATE/cdn.env"; load_env "$STATE/xray-adv.env"; load_env "$STATE/hy2.env"
  load_env "$STATE/warp.env"; load_env "$STATE/tune.env"
}
save_direct()   { save_env "$STATE/direct.env" $D_VARS; }
save_cdn()      { save_env "$STATE/cdn.env" $C_VARS; }
save_xray_adv() { save_env "$STATE/xray-adv.env" $X_VARS; }
save_hy2()      { save_env "$STATE/hy2.env" $H_VARS; }
save_warp()     { save_env "$STATE/warp.env" $W_VARS; }
save_tune()     { save_env "$STATE/tune.env" $T_VARS; }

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

need_root() { [ "$(id -u)" -eq 0 ] || die "$(T need_root)"; }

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

update_xray_core() {
  say "$(T updating_xray)"
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
  if systemctl list-unit-files xray.service >/dev/null 2>&1 && systemctl is-enabled --quiet xray 2>/dev/null; then
    systemctl restart xray || warn "xray failed to restart (check: journalctl -u xray -n 20)"
  fi
  ok "$(T xray_updated)"
}

update_hy2_core() {
  say "$(T updating_hy2)"
  bash <(curl -fsSL https://get.hy2.sh/)
  if systemctl list-unit-files hysteria-server.service >/dev/null 2>&1 && systemctl is-enabled --quiet hysteria-server 2>/dev/null; then
    systemctl restart hysteria-server || warn "hysteria-server failed to restart (check: journalctl -u hysteria-server -n 20)"
  fi
  ok "$(T hy2_updated)"
}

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
    update_xray_core
  fi
  if command -v hysteria >/dev/null 2>&1; then
    update_hy2_core
  fi
  mkdir -p "$STATE"; date +%s > "$STATE/.last-update"
  ok "System is up to date"
  if [ -t 0 ] && ! command -v fastfetch >/dev/null 2>&1; then
    if confirm "$(T confirm_install_ff)"; then
      install_fastfetch
    fi
  fi
  if [ -t 0 ] && ! command -v micro >/dev/null 2>&1; then
    if confirm "$(T confirm_install_micro)"; then
      install_micro
    fi
  fi
  if [ -f /var/run/reboot-required ]; then
    warn "$(T reboot_required)"
    if [ -t 0 ] && confirm "$(T confirm_reboot)"; then reboot; fi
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
  local target=$1 sni=$2 chk rc=0 err_lines
  if [[ $target == /* ]]; then
    [ -S "$target" ] || warn "Unix socket $target does not exist yet"
    return 0
  fi
  if [ "${D_XVER:-0}" -gt 0 ]; then
    say "Skipping direct openssl check on $target (PROXY protocol xver=$D_XVER enabled)"
    return 0
  fi
  say "Checking REALITY target $target (SNI $sni, TLS 1.3 + h2)"
  chk=$(timeout 10 openssl s_client -connect "$target" -servername "$sni" -tls1_3 -alpn h2 </dev/null 2>&1) || rc=$?
  local ok_tls=1 ok_h2=1
  printf '%s\n' "$chk" | grep -q "TLSv1.3" || ok_tls=0
  printf '%s\n' "$chk" | grep -qi "ALPN protocol: h2" || ok_h2=0
  if [ "$ok_tls" = 0 ] || [ "$ok_h2" = 0 ]; then
    [ "$rc" -eq 124 ] && warn "$target timed out after 10s."
    [ "$ok_tls" = 0 ] && warn "$target (SNI $sni) did not negotiate TLS 1.3 - pick another target/SNI."
    [ "$ok_h2" = 0 ] && warn "$target (SNI $sni) did not negotiate HTTP/2 (h2) - pick another target/SNI."
    err_lines=$(printf '%s\n' "$chk" | grep -iE "connect:|errno=|alert|error|refused|reset|eof|no peer|Protocol|ALPN|wrong version|unrecognized|handshake" | head -n 6 || true)
    [ -n "$err_lines" ] && printf '%s\n' "$err_lines" | sed 's/^/  /'
  fi
}

# ============================================================================
#  XRAY SERVER CONFIG (built from all enabled profiles + WARP)
# ============================================================================
build_xray_config() { # writes to $1
  local out=$1 inb='[]' obj net freedom_ds=UseIPv4 dclients cclients
  local sniff
  if [ "${X_SNIFF:-on}" = on ]; then
    sniff=$(jq -n --argjson ro "$([ "${X_SNIFF_ROUTE:-on}" = on ] && echo true || echo false)" \
      '{enabled:true, destOverride:["http","tls","quic"], routeOnly:$ro}')
  else
    sniff='{"enabled":false}'
  fi

  if [ "$D_ENABLED" = 1 ]; then
    net=$(d_net)
    dclients=$(xray_clients_json "$(d_flow)")
    obj=$(jq -n --argjson clients "$dclients" --arg dec "$(d_dec)" --arg net "$net" \
      --arg sec "$D_SECURITY" --arg sni "$D_SNI" --arg target "$(d_target)" --arg priv "$D_PRIV" --arg sid "$D_SID" \
      --arg path "$D_PATH" --arg mode "$D_XMODE" --arg xmux "$D_XMUX" --argjson maxdiff "${D_MAXDIFF:-0}" \
      --argjson xver "${D_XVER:-0}" --argjson port "$D_PORT" --argjson lport "$D_LOCALPORT" --argjson sniff "$sniff" \
      --arg minver "${X_REALITY_MINVER:-}" --arg maxver "${X_REALITY_MAXVER:-}" '
      {
        tag: "direct-in", protocol: "vless",
        listen: (if $sec == "tls" then "127.0.0.1" else "0.0.0.0" end),
        port: (if $sec == "tls" then $lport else $port end),
        settings: { clients: $clients, decryption: $dec },
        streamSettings: (
          { network: $net, security: (if $sec == "reality" then "reality" else "none" end) }
          + (if $sec == "reality" then { realitySettings: (
              { target: $target, serverNames: [$sni], privateKey: $priv, shortIds: [$sid] }
              + (if $xver > 0 then { xver: $xver } else {} end)
              + (if $maxdiff > 0 then { maxTimeDiff: $maxdiff } else {} end)
              + (if $minver != "" then { minClientVer: $minver } else {} end)
              + (if $maxver != "" then { maxClientVer: $maxver } else {} end)
            ) } else {} end)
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

  if [ "${X_OUT_DS:-auto}" != auto ]; then
    freedom_ds=$X_OUT_DS
  elif [ "$T_APPLIED" = 1 ] && [ "$T_IPV6_OFF" = no ]; then
    freedom_ds=AsIs
  fi

  local sockopt
  sockopt=$(jq -n --arg fds "$freedom_ds" --arg tfo "${X_TFO:-off}" --arg ka "${X_KEEPALIVE:-}" --arg cc "${X_TCP_CC:-default}" '
    { domainStrategy: $fds }
    + (if $tfo == "on" then { tcpFastOpen: true } else {} end)
    + (if ($ka | test("^[0-9]+$")) then { tcpKeepAliveInterval: ($ka | tonumber) } else {} end)
    + (if $cc != "default" and $cc != "" then { tcpCongestion: $cc } else {} end)')

  local log_obj
  log_obj=$(jq -n --arg ll "${X_LOGLEVEL:-warning}" --arg dl "${X_DNSLOG:-off}" \
    '{ loglevel: $ll } + (if $dl == "on" then { dnsLog: true } else {} end)')

  local dns_obj='null'
  if [ "${X_DNS_MODE:-off}" != off ]; then
    local dns_srv=""
    case "$X_DNS_MODE" in
      cf-doh)     dns_srv="https://1.1.1.1/dns-query" ;;
      google-doh) dns_srv="https://8.8.8.8/dns-query" ;;
      custom)     dns_srv=$X_DNS_SERVER ;;
    esac
    if [ -n "$dns_srv" ]; then
      dns_obj=$(jq -n --arg s "$dns_srv" --arg qs "${X_DNS_QUERY:-UseIPv4}" '{ servers: [$s], queryStrategy: $qs }')
    fi
  fi

  local stats_obj='null' api_obj='null' policy_obj='null'
  if [ "${X_STATS:-off}" = on ]; then
    stats_obj='{}'
    api_obj=$(jq -n --arg p "${X_API_PORT:-10085}" '{ tag: "api", listen: ("127.0.0.1:" + $p), services: ["StatsService"] }')
  fi
  if [ "${X_STATS:-off}" = on ] || [ -n "${X_POLICY_IDLE:-}" ] || [ -n "${X_POLICY_BUF:-}" ]; then
    policy_obj=$(jq -n --arg st "${X_STATS:-off}" --arg idle "${X_POLICY_IDLE:-}" --arg buf "${X_POLICY_BUF:-}" '
      (if $st == "on" then { system: { statsInboundUplink: true, statsInboundDownlink: true, statsOutboundUplink: true, statsOutboundDownlink: true } } else {} end)
      + { levels: { "0": (
          {}
          + (if $st == "on" then { statsUserUplink: true, statsUserDownlink: true } else {} end)
          + (if ($idle | test("^[0-9]+$")) then { connIdle: ($idle | tonumber) } else {} end)
          + (if ($buf | test("^[0-9]+$")) then { bufferSize: ($buf | tonumber) } else {} end)
        ) } }')
  fi

  local bdom_rule='null'
  if [ -n "${X_BLOCK_DOMAINS:-}" ]; then
    local bdlist d
    bdlist=$(for d in ${X_BLOCK_DOMAINS//,/ }; do
      case "$d" in
        http://*|https://*) d=${d#*://}; d=${d%%/*}; [ -n "$d" ] && echo "domain:$d" ;;
        domain:*|full:*|regexp:*|keyword:*|geosite:*|ext:*) echo "$d" ;;
        "") ;;
        *) echo "domain:$d" ;;
      esac
    done | jq -R . | jq -s .)
    if [ "$(jq 'length' <<<"$bdlist")" -gt 0 ]; then
      bdom_rule=$(jq -n --argjson d "$bdlist" '{type:"field", domain: $d, outboundTag:"block"}')
    fi
  fi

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

  jq -n --argjson log "$log_obj" --argjson dns "$dns_obj" --argjson stats "$stats_obj" --argjson api "$api_obj" \
    --argjson policy "$policy_obj" --argjson inb "$inb" --argjson sockopt "$sockopt" \
    --arg rds "${X_ROUTING_DS:-AsIs}" --arg bbt "${X_BLOCK_BT:-on}" --arg bads "${X_BLOCK_ADS:-off}" \
    --arg bquic "${X_BLOCK_QUIC:-off}" --argjson bdom "$bdom_rule" \
    --argjson warp "$warp" --argjson wrule "$wrule" --argjson hywrule "$hywrule" '
  { log: $log }
  + (if $dns != null then { dns: $dns } else {} end)
  + (if $stats != null then { stats: $stats } else {} end)
  + (if $api != null then { api: $api } else {} end)
  + (if $policy != null then { policy: $policy } else {} end)
  + {
    inbounds: $inb,
    outbounds: (
      [ { tag: "direct", protocol: "freedom", streamSettings: { sockopt: $sockopt } },
        { tag: "block", protocol: "blackhole" } ]
      + (if $warp != null then [$warp] else [] end)
    ),
    routing: {
      domainStrategy: $rds,
      rules: (
        [ { type: "field", ip: ["geoip:private"], outboundTag: "block" } ]
        + (if $bbt == "on" then [{ type: "field", protocol: ["bittorrent"], outboundTag: "block" }] else [] end)
        + (if $bads == "on" then [{ type: "field", domain: ["geosite:category-ads-all"], outboundTag: "block" }] else [] end)
        + (if $bquic == "on" then [{ type: "field", network: "udp", port: "443", outboundTag: "block" }] else [] end)
        + (if $bdom != null then [$bdom] else [] end)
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
  if [ "$H_OBFS" = salamander ] || [ "$H_OBFS" = gecko ]; then
    link+="&obfs=$H_OBFS&obfs-password=$(uri "$H_OBFS_PASS")"
  fi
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
    if [ "$H_OBFS" = salamander ] || [ "$H_OBFS" = gecko ]; then
      echo "    obfs: $H_OBFS"
      echo "    obfs-password: \"$H_OBFS_PASS\""
    fi
  } > "$fd/$name.clash"
  jq -n --arg s "$host" --argjson p "$H_PORT" --arg pw "$auth" --arg sni "$sni" --arg tls "$H_TLS" --arg pin "$H_PUBPIN" \
    --arg obfs "$H_OBFS" --arg op "$H_OBFS_PASS" --arg hop "$H_HOP" --arg range "${H_HOP_RANGE/-/:}" \
    --arg up "$H_UP" --arg down "$H_DOWN" '
    { type: "hysteria2", tag: "hy2", server: $s, server_port: $p, password: $pw,
      tls: ({ enabled: true, server_name: $sni, alpn: ["h3"] } + (if $tls != "acme" then { certificate_public_key_sha256: [$pin] } else {} end)) }
    + (if $hop == "on" then { server_ports: [$range], hop_interval: "30s" } else {} end)
    + (if $obfs == "salamander" or $obfs == "gecko" then { obfs: { type: $obfs, password: $op } } else {} end)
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
    if [ "$H_OBFS" = salamander ] || [ "$H_OBFS" = gecko ]; then
      echo "obfs:"; echo "  type: $H_OBFS"; echo "  $H_OBFS:"; echo "    password: \"$H_OBFS_PASS\""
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
  local qr_err
  if ! qr_err=$(qrencode -o "$OUT/$n-qr.png" -s 8 -m 2 "$link" 2>&1); then
    warn "QR PNG failed for $n: ${qr_err:-unknown error}"
  fi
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
  local qr_out
  if qr_out=$(qrencode -t ANSIUTF8 -m 2 < "$OUT/$n-link.txt" 2>&1); then
    printf '%s\n' "$qr_out"
  else
    warn "Terminal QR failed (${qr_out:-link too long?}) - use $OUT/$n-qr.png"
  fi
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
    case "$D_SECURITY" in reality) lbl_sec=$(T d_sec_reality);; tls) lbl_sec=$(T d_sec_tls);; none) lbl_sec=$(T d_sec_none);; esac
    case "$D_ENC" in none) lbl_enc=$(T enc_none);; x25519) lbl_enc=$(T enc_x25519);; mlkem768) lbl_enc=$(T enc_mlkem768);; esac
    local items=("$(T d_item_sec "$lbl_sec")")
    if [ "$D_SECURITY" = reality ]; then
      items+=("$(T d_item_sni "$D_SNI")"
              "$(T d_item_target "${D_TARGET:-$(T d_item_target_auto "$D_SNI")}")")
    else
      items+=("$(T d_item_domain "${D_DOMAIN:-$(T not_set)}")"
              "$(T d_item_target "$(T d_item_target_unused)")")
    fi
    if [ "$D_SECURITY" = tls ]; then items+=("$(T d_item_net_caddy)"); else items+=("$(T d_item_net "$D_NETWORK")"); fi
    items+=("$(T d_item_enc "$lbl_enc")"
            "$(T d_item_xmode "$D_XMODE" "$D_XMUX")"
            "$(T d_item_maxdiff "$([ "${D_MAXDIFF:-0}" -gt 0 ] && echo "${D_MAXDIFF}ms" || T off)")"
            "$(T d_item_fp "$D_FP")"
            "$(T d_item_port "$([ "$D_SECURITY" = tls ] && T d_item_port_caddy || echo "$D_PORT")")"
            "$(T item_keys "$([ $regen = 1 ] && T keys_regen || T keys_keep)")"
            "$(T apply_install)"
            "$(T back)")
    menu "$(T direct_title)" "$sel" "${items[@]}"
    sel=$MENU
    case $MENU in
      0) pick "$(T pick_security)" "$D_SECURITY" reality tls none; D_SECURITY=$PICK
         [ "$D_SECURITY" = none ] && [ "$D_ENC" = none ] && D_ENC=x25519 && warn "$(T warn_none_needs_enc)" ;;
      1) if [ "$D_SECURITY" = reality ]; then ask "$(T ask_sni)" "$D_SNI"; D_SNI=$ANS
         else ask "$(T ask_domain_dnsonly "$(get_ip)")" "$D_DOMAIN"; D_DOMAIN=$ANS; fi ;;
      2) if [ "$D_SECURITY" = reality ]; then
           ask "$(T ask_target "$D_SNI")" "$D_TARGET"
           if [[ $ANS == 0.0.0.0:* ]]; then
             ANS="127.0.0.1:${ANS#0.0.0.0:}"
             warn "$(T warn_target_zero "$ANS")"
           fi
           D_TARGET=$ANS
         fi ;;
      3) [ "$D_SECURITY" != tls ] && { pick "$(T pick_network)" "$D_NETWORK" tcp xhttp; D_NETWORK=$PICK; } ;;
      4) pick "$(T pick_vless_enc)" "$D_ENC" none x25519 mlkem768; D_ENC=$PICK
         [ "$D_SECURITY" = none ] && [ "$D_ENC" = none ] && D_ENC=x25519 && warn "$(T warn_none_needs_enc)" ;;
      5) pick "$(T pick_xhttp_mode)" "$D_XMODE" auto packet-up stream-up stream-one; D_XMODE=$PICK
         pick "$(T pick_xmux)" "$D_XMUX" on off; D_XMUX=$PICK ;;
      6) pick "$(T pick_maxdiff)" "$D_MAXDIFF" 60000 120000 0; D_MAXDIFF=$PICK ;;
      7) pick "$(T pick_fp)" "$D_FP" $FINGERPRINTS; D_FP=$PICK ;;
      8) [ "$D_SECURITY" != tls ] && { ask "$(T ask_tcp_port)" "$D_PORT"; [[ $ANS =~ ^[0-9]+$ ]] && D_PORT=$ANS; } ;;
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
  menu "$(T pem_how "$label")" 0 "$(T pem_paste)" "$(T pem_file)" "$(T cancel)"
  case $MENU in
    0) echo "$(T pem_paste_hint "$label")"
       while IFS= read -r line; do
         printf '%s\n' "$line" >> "$tmp"
         [[ $line == -----END* ]] && break
       done ;;
    1) ask "$(T pem_path)" ""; src=$ANS; [ -f "$src" ] || { rm -f "$tmp"; warn "$(T pem_not_found)"; return 1; }; cp "$src" "$tmp" ;;
    *) rm -f "$tmp"; return 1 ;;
  esac
  local err
  if [ "$kind" = cert ]; then
    if ! err=$(openssl x509 -in "$tmp" -noout 2>&1); then
      rm -f "$tmp"; warn "$(T pem_bad_cert)"; [ -n "$err" ] && printf '  %s\n' "$err" >&2; return 1
    fi
  else
    if ! err=$(openssl pkey -in "$tmp" -noout 2>&1); then
      rm -f "$tmp"; warn "$(T pem_bad_key)"; [ -n "$err" ] && printf '  %s\n' "$err" >&2; return 1
    fi
  fi
  mkdir -p "$STATE"; mv "$tmp" "$target"; chmod 600 "$target"
  ok "$(T pem_saved "$label")"
}

cert_status() {
  [ -f "$STATE/cdn-cert.pem" ] && [ -f "$STATE/cdn-key.pem" ] || { T not_set; echo; return 1; }
  local a b exp
  a=$(openssl x509 -in "$STATE/cdn-cert.pem" -noout -pubkey 2>/dev/null | sha256sum)
  b=$(openssl pkey -in "$STATE/cdn-key.pem" -pubout 2>/dev/null | sha256sum)
  if [ "$a" = "$b" ]; then
    exp=$(openssl x509 -in "$STATE/cdn-cert.pem" -noout -enddate | cut -d= -f2)
    T cert_ok "$exp"; echo; return 0
  else
    T cert_mismatch; echo; return 1
  fi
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
    cert_status >/dev/null || die "Certificate problem: $(cert_status)"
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
    case "$C_ENC" in none) lbl_enc=$(T enc_none);; x25519) lbl_enc=$(T enc_x25519);; mlkem768) lbl_enc=$(T enc_mlkem768);; esac
    if [ "$C_MODE" = tunnel ]; then
      lbl_mode=$(T c_mode_tunnel)
      lbl_cred=$(T c_item_token "$([ -n "$C_TOKEN" ] && T c_token_set "${#C_TOKEN}" || T not_set)")
      lbl_port=$(T c_item_port_tunnel "${C_TUNNEL_PORT:-8088}")
    else
      lbl_mode=$(T c_mode_origin "$C_PORT")
      lbl_cred=$(T c_item_cert "$(cert_status || true)")
      lbl_port=$(T c_item_port "$C_PORT")
    fi
    local items=(
      "$(T c_item_mode "$lbl_mode")"
      "$(T c_item_domain "${C_DOMAIN:-$(T not_set)}")"
      "$lbl_cred"
      "$lbl_port"
      "$(T c_item_ech "$C_ECH")"
      "$(T c_item_addr "$C_ADDR")"
      "$(T d_item_enc "$lbl_enc")"
      "$(T d_item_xmode "$C_XMODE" "$C_XMUX")"
      "$(T d_item_fp "$C_FP")"
      "$(T item_keys "$([ $regen = 1 ] && T keys_regen || T keys_keep)")"
      "$(T c_item_guide)"
      "$(T apply_install)"
      "$(T back)")
    menu "$(T cdn_title)" "$sel" "${items[@]}"
    sel=$MENU
    case $MENU in
      0) pick "$(T pick_cdn_mode)" "$C_MODE" origin tunnel; C_MODE=$PICK ;;
      1) ask "$(T ask_cdn_domain)" "$C_DOMAIN"; C_DOMAIN=$ANS
         [ "$C_ECH" = off ] && C_ADDR=$C_DOMAIN ;;
      2) if [ "$C_MODE" = tunnel ]; then
           ask "$(T ask_tunnel_token)" "$C_TOKEN"
           # strip accidental "cloudflared service install " prefix if user pasted full command
           ANS=${ANS##* }
           C_TOKEN=$ANS
         else
           menu "$(T menu_origin_cert)" 0 "$(T set_cert_key)" "$(T back)"
           if [ "$MENU" = 0 ]; then read_pem "$STATE/cdn-cert.pem" "Origin CERTIFICATE" cert && read_pem "$STATE/cdn-key.pem" "Origin PRIVATE KEY" key; pause; fi
         fi ;;
      3) if [ "$C_MODE" != tunnel ]; then pick "$(T pick_cf_port)" "$C_PORT" $CF_HTTPS_PORTS; C_PORT=$PICK; fi ;;
      4) pick "$(T pick_ech)" "$C_ECH" on off; C_ECH=$PICK
         if [ "$C_ECH" = on ]; then [ "$C_ADDR" = "$C_DOMAIN" ] && C_ADDR=cloudflare-ech.com
         else [ "$C_ADDR" = cloudflare-ech.com ] && C_ADDR=${C_DOMAIN:-cloudflare-ech.com}; fi ;;
      5) ask "$(T ask_cdn_addr)" "$C_ADDR"; C_ADDR=$ANS ;;
      6) pick "$(T pick_vless_enc)" "$C_ENC" x25519 mlkem768 none; C_ENC=$PICK ;;
      7) pick "$(T pick_cdn_xmode)" "$C_XMODE" auto packet-up stream-up; C_XMODE=$PICK
         pick "$(T pick_xmux)" "$C_XMUX" on off; C_XMUX=$PICK ;;
      8) pick "$(T pick_fp)" "$C_FP" $FINGERPRINTS; C_FP=$PICK ;;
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
    warn "$(T ss_not_found "$ss")"
    echo "$(T ss_upload_hint)"
    pause; return
  fi
  while :; do
    local st
    st=$(T ss_not_configured)
    if [ -f "$STATE/self-steal.conf" ]; then
      local dom lis
      dom=$(sed -n 's/^SS_DOMAIN="\([^"]*\)"/\1/p' "$STATE/self-steal.conf" | head -n1)
      lis=$(sed -n 's/^SS_LISTEN="\([^"]*\)"/\1/p' "$STATE/self-steal.conf" | head -n1)
      st="${dom:-$(T not_set)} -> ${lis:-127.0.0.1:8444}"
    fi
    menu "$(T ss_title "$st")" "$sel" \
      "$(T ss_edit)" \
      "$(T ss_apply)" \
      "$(T ss_status)" \
      "$(T ss_remove)" \
      "$(T back)"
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

xray_adv_count() {
  local c=0
  { [ "${X_LOGLEVEL:-warning}" != warning ] || [ "${X_DNSLOG:-off}" = on ]; } && c=$((c+1))
  [ "${X_DNS_MODE:-off}" != off ] && c=$((c+1))
  [ "${X_ROUTING_DS:-AsIs}" != AsIs ] && c=$((c+1))
  { [ "${X_BLOCK_BT:-on}" != on ] || [ "${X_BLOCK_ADS:-off}" = on ] || [ "${X_BLOCK_QUIC:-off}" = on ]; } && c=$((c+1))
  [ -n "${X_BLOCK_DOMAINS:-}" ] && c=$((c+1))
  { [ "${X_SNIFF:-on}" != on ] || [ "${X_SNIFF_ROUTE:-on}" != on ]; } && c=$((c+1))
  { [ "${X_OUT_DS:-auto}" != auto ] || [ "${X_TFO:-off}" = on ] || [ -n "${X_KEEPALIVE:-}" ] || [ "${X_TCP_CC:-default}" != default ]; } && c=$((c+1))
  { [ -n "${X_POLICY_IDLE:-}" ] || [ -n "${X_POLICY_BUF:-}" ]; } && c=$((c+1))
  [ "${X_STATS:-off}" = on ] && c=$((c+1))
  { [ -n "${X_REALITY_MINVER:-}" ] || [ -n "${X_REALITY_MAXVER:-}" ]; } && c=$((c+1))
  echo "$c"
}

xray_adv_menu() {
  load_all
  local sel=0
  while :; do
    local log_lbl dns_lbl blk_lbl sniff_lbl sock_lbl pol_lbl st_lbl rver_lbl
    log_lbl="${X_LOGLEVEL:-warning} (dnsLog=${X_DNSLOG:-off})"
    if [ "${X_DNS_MODE:-off}" = off ]; then dns_lbl=$(T off)
    else dns_lbl="$X_DNS_MODE ($X_DNS_QUERY)"; fi
    blk_lbl="bt=${X_BLOCK_BT:-on} ads=${X_BLOCK_ADS:-off} quic=${X_BLOCK_QUIC:-off}"
    if [ "${X_SNIFF:-on}" = on ]; then sniff_lbl="on (routeOnly=${X_SNIFF_ROUTE:-on})"
    else sniff_lbl=$(T off); fi
    sock_lbl="ds=${X_OUT_DS:-auto} tfo=${X_TFO:-off}${X_KEEPALIVE:+ ka=${X_KEEPALIVE}s}$([ "${X_TCP_CC:-default}" != default ] && echo " cc=$X_TCP_CC")"
    if [ -n "${X_POLICY_IDLE:-}" ] || [ -n "${X_POLICY_BUF:-}" ]; then
      pol_lbl="idle=${X_POLICY_IDLE:-300}s buf=${X_POLICY_BUF:-default}KB"
    else pol_lbl=$(T h_adv_default); fi
    if [ "${X_STATS:-off}" = on ]; then st_lbl="ON (127.0.0.1:${X_API_PORT:-10085})"
    else st_lbl=$(T off); fi
    if [ -n "${X_REALITY_MINVER:-}" ] || [ -n "${X_REALITY_MAXVER:-}" ]; then
      rver_lbl="min=${X_REALITY_MINVER:--} max=${X_REALITY_MAXVER:--}"
    else rver_lbl=$(T h_adv_default); fi

    menu "$(T x_adv_title)" "$sel" \
      "$(T x_adv_log "$log_lbl")" \
      "$(T x_adv_dns "$dns_lbl")" \
      "$(T x_adv_routing "${X_ROUTING_DS:-AsIs}")" \
      "$(T x_adv_blocks "$blk_lbl")" \
      "$(T x_adv_block_dom "${X_BLOCK_DOMAINS:-$(T off)}")" \
      "$(T x_adv_sniff "$sniff_lbl")" \
      "$(T x_adv_sockopt "$sock_lbl")" \
      "$(T x_adv_policy "$pol_lbl")" \
      "$(T x_adv_stats "$st_lbl")" \
      "$(T x_adv_reality "$rver_lbl")" \
      "$(T x_adv_apply)" \
      "$(T x_adv_reset)" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) pick "$(T pick_x_loglevel)" "$X_LOGLEVEL" warning error info none; X_LOGLEVEL=$PICK
         pick "$(T pick_x_dnslog)" "$X_DNSLOG" off on; X_DNSLOG=$PICK ;;
      1) pick "$(T pick_x_dns)" "$X_DNS_MODE" off cf-doh google-doh custom; X_DNS_MODE=$PICK
         if [ "$X_DNS_MODE" = custom ]; then ask "$(T ask_x_dns_server)" "$X_DNS_SERVER"; X_DNS_SERVER=$ANS; fi
         [ "$X_DNS_MODE" != off ] && { pick "$(T pick_x_dns_query)" "$X_DNS_QUERY" UseIPv4 UseIP UseIPv6 UseIPv4v6; X_DNS_QUERY=$PICK; } ;;
      2) pick "$(T pick_x_routing_ds)" "$X_ROUTING_DS" AsIs IPIfNonMatch IPOnDemand; X_ROUTING_DS=$PICK ;;
      3) pick "$(T pick_x_block_bt)" "$X_BLOCK_BT" on off; X_BLOCK_BT=$PICK
         pick "$(T pick_x_block_ads)" "$X_BLOCK_ADS" off on; X_BLOCK_ADS=$PICK
         pick "$(T pick_x_block_quic)" "$X_BLOCK_QUIC" off on; X_BLOCK_QUIC=$PICK ;;
      4) ask "$(T ask_x_block_dom)" "$X_BLOCK_DOMAINS"; X_BLOCK_DOMAINS=$ANS ;;
      5) pick "$(T pick_x_sniff)" "$X_SNIFF" on off; X_SNIFF=$PICK
         [ "$X_SNIFF" = on ] && { pick "$(T pick_x_sniff_route)" "$X_SNIFF_ROUTE" on off; X_SNIFF_ROUTE=$PICK; } ;;
      6) pick "$(T pick_x_out_ds)" "$X_OUT_DS" auto UseIPv4 UseIP UseIPv4v6 AsIs; X_OUT_DS=$PICK
         pick "$(T pick_x_tfo)" "$X_TFO" off on; X_TFO=$PICK
         ask "$(T ask_x_keepalive)" "$X_KEEPALIVE"
         if [ -z "$ANS" ] || [[ $ANS =~ ^[0-9]+$ ]]; then X_KEEPALIVE=$ANS; fi
         pick "$(T pick_x_tcp_cc)" "$X_TCP_CC" default bbr cubic; X_TCP_CC=$PICK ;;
      7) ask "$(T ask_x_conn_idle)" "$X_POLICY_IDLE"
         if [ -z "$ANS" ] || [[ $ANS =~ ^[0-9]+$ ]]; then X_POLICY_IDLE=$ANS; fi
         ask "$(T ask_x_buf_size)" "$X_POLICY_BUF"
         if [ -z "$ANS" ] || [[ $ANS =~ ^[0-9]+$ ]]; then X_POLICY_BUF=$ANS; fi ;;
      8) pick "$(T pick_x_stats)" "$X_STATS" off on; X_STATS=$PICK
         if [ "$X_STATS" = on ]; then
           ask "$(T ask_x_api_port)" "${X_API_PORT:-10085}"
           [[ $ANS =~ ^[0-9]+$ ]] && X_API_PORT=$ANS
         fi ;;
      9) ask "$(T ask_x_minver)" "$X_REALITY_MINVER"; X_REALITY_MINVER=$ANS
         ask "$(T ask_x_maxver)" "$X_REALITY_MAXVER"; X_REALITY_MAXVER=$ANS ;;
      10) save_xray_adv
          if [ "$D_ENABLED" = 1 ] || [ "$C_ENABLED" = 1 ]; then
            run_step apply_xray
          else
            ok "$(T ok_x_adv_saved)"
          fi
          pause ;;
      11) X_LOGLEVEL=warning X_DNSLOG=off X_DNS_MODE=off X_DNS_SERVER="" X_DNS_QUERY=UseIPv4 X_ROUTING_DS=AsIs
          X_BLOCK_BT=on X_BLOCK_ADS=off X_BLOCK_QUIC=off X_BLOCK_DOMAINS="" X_SNIFF=on X_SNIFF_ROUTE=on
          X_OUT_DS=auto X_TFO=off X_KEEPALIVE="" X_TCP_CC=default X_POLICY_IDLE="" X_POLICY_BUF=""
          X_STATS=off X_API_PORT=10085 X_REALITY_MINVER="" X_REALITY_MAXVER=""
          save_xray_adv
          ok "$(T ok_x_adv_reset)"; pause ;;
      12) save_xray_adv; return ;;
    esac
  done
}

xray_menu() {
  local sel=0
  while :; do
    load_all
    local sd sc ss_lbl xadv_n xadv_lbl
    sd=$(T off); sc=$(T off); ss_lbl=$(T off)
    [ "$D_ENABLED" = 1 ] && sd="$(T on)  $D_SECURITY/$(d_net)/enc=$D_ENC :$([ "$D_SECURITY" = tls ] && echo 443 || echo "$D_PORT")"
    [ "$C_ENABLED" = 1 ] && sc="$(T on)  $C_MODE $C_DOMAIN:$(c_client_port) ech=$C_ECH enc=$C_ENC"
    [ -n "$D_TARGET" ] && ss_lbl="$D_SNI -> $D_TARGET"
    xadv_n=$(xray_adv_count)
    if [ "$xadv_n" -gt 0 ]; then xadv_lbl=$(T h_adv_custom "$xadv_n"); else xadv_lbl=$(T h_adv_default); fi
    menu "$(T xray_title)" "$sel" \
      "$(T xray_direct)      [$sd]" \
      "$(T xray_cdn)      [$sc]" \
      "$(T xray_self_steal)  [$ss_lbl]" \
      "$(T x_adv_menu "$xadv_lbl")" \
      "$(T xray_disable_direct)" \
      "$(T xray_disable_cdn)" \
      "$(T xray_update)" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) direct_menu ;;
      1) cdn_menu ;;
      2) self_steal_menu ;;
      3) xray_adv_menu ;;
      4) run_step remove_direct; pause ;;
      5) run_step remove_cdn; pause ;;
      6) run_step update_xray_core; pause ;;
      7) return ;;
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
      [ "${H_ACME_CA:-default}" != default ] && echo "  ca: $H_ACME_CA"
      if [ "${H_ACME_TYPE:-default}" != default ]; then
        echo "  type: $H_ACME_TYPE"
        if [ -n "${H_ACME_PORT:-}" ]; then
          echo "  $H_ACME_TYPE:"
          echo "    altPort: $H_ACME_PORT"
        fi
      fi
    else
      echo "tls:"
      echo "  cert: $HY_DIR/server.crt"
      echo "  key: $HY_DIR/server.key"
      [ "${H_SNI_GUARD:-default}" != default ] && echo "  sniGuard: $H_SNI_GUARD"
    fi
    if [ -n "${H_ECH_KEY:-}" ]; then
      echo "ech:"
      echo "  keyPath: $H_ECH_KEY"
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
    if [ "$H_OBFS" = salamander ] || [ "$H_OBFS" = gecko ]; then
      echo "obfs:"; echo "  type: $H_OBFS"; echo "  $H_OBFS:"; echo "    password: \"$H_OBFS_PASS\""
    fi
    if [ -n "${H_QUIC_IDLE:-}" ] || [ -n "${H_QUIC_STREAMS:-}" ]; then
      echo "quic:"
      [ -n "${H_QUIC_IDLE:-}" ] && echo "  maxIdleTimeout: $H_QUIC_IDLE"
      [ -n "${H_QUIC_STREAMS:-}" ] && echo "  maxIncomingStreams: $H_QUIC_STREAMS"
    fi
    if [ -n "${H_SRV_UP:-}" ] || [ -n "${H_SRV_DOWN:-}" ] || [ "${H_NO_LOSS_COMP:-off}" = on ]; then
      echo "bandwidth:"
      [ -n "${H_SRV_UP:-}" ] && echo "  up: $H_SRV_UP"
      [ -n "${H_SRV_DOWN:-}" ] && echo "  down: $H_SRV_DOWN"
      [ "${H_NO_LOSS_COMP:-off}" = on ] && echo "  disableLossCompensation: true"
    fi
    [ "${H_IGN_BW:-off}" = on ] && echo "ignoreClientBandwidth: true"
    if [ "${H_CC:-default}" != default ]; then
      echo "congestion:"
      echo "  type: $H_CC"
      [ "$H_CC" = bbr ] && [ "${H_BBR_PROFILE:-standard}" != standard ] && echo "  bbrProfile: $H_BBR_PROFILE"
    fi
    [ "${H_SPEEDTEST:-off}" = on ] && echo "speedTest: true"
    [ "${H_DISABLE_UDP:-off}" = on ] && echo "disableUDP: true"
    [ -n "${H_UDP_TIMEOUT:-}" ] && echo "udpIdleTimeout: $H_UDP_TIMEOUT"
    if [ "${H_RESOLVER_TYPE:-off}" != off ] && [ -n "${H_RESOLVER_ADDR:-}" ]; then
      echo "resolver:"
      echo "  type: $H_RESOLVER_TYPE"
      echo "  $H_RESOLVER_TYPE:"
      echo "    addr: $H_RESOLVER_ADDR"
      if { [ "$H_RESOLVER_TYPE" = tls ] || [ "$H_RESOLVER_TYPE" = https ]; } && [ -n "${H_RESOLVER_SNI:-}" ]; then
        echo "    sni: $H_RESOLVER_SNI"
      fi
    fi
    if [ -n "${H_STATS_LISTEN:-}" ]; then
      echo "trafficStats:"
      echo "  listen: $H_STATS_LISTEN"
      [ -n "${H_STATS_SECRET:-}" ] && echo "  secret: \"$H_STATS_SECRET\""
    fi
    echo "masquerade:"
    if [ "$H_MASQ_TYPE" = file ]; then
      echo "  type: file"
      echo "  file:"
      echo "    dir: $SITE_DIR"
    elif [ "$H_MASQ_TYPE" = string ]; then
      echo "  type: string"
      echo "  string:"
      echo "    content: \"${H_MASQ_STR:-Hello World}\""
      echo "    statusCode: 200"
    else
      echo "  type: proxy"
      echo "  proxy:"
      echo "    url: $H_MASQ"
      echo "    rewriteHost: true"
    fi
    if [ "${H_MASQ_HTTP:-off}" = on ]; then
      echo "  listenHTTP: :80"
      echo "  listenHTTPS: :443"
      echo "  forceHTTPS: true"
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
    if [ "${H_DIRECT_MODE:-default}" != default ] || [ "${H_FAST_OPEN:-off}" = on ]; then
      echo "    direct:"
      [ "${H_DIRECT_MODE:-default}" != default ] && echo "      mode: $H_DIRECT_MODE"
      [ "${H_FAST_OPEN:-off}" = on ] && echo "      fastOpen: true"
    fi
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
      local cert_err
      if ! cert_err=$(openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -days 3650 \
        -keyout "$HY_DIR/server.key" -out "$HY_DIR/server.crt" -subj "/CN=$H_SNI" -addext "subjectAltName=DNS:$H_SNI" 2>&1); then
        [ -n "$cert_err" ] && printf '  %s\n' "$cert_err" >&2
        die "Failed to generate self-signed certificate for $H_SNI"
      fi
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

hy2_adv_count() {
  local c=0
  { [ -n "${H_SRV_UP:-}" ] || [ -n "${H_SRV_DOWN:-}" ] || [ "${H_NO_LOSS_COMP:-off}" = on ]; } && c=$((c+1))
  [ "${H_IGN_BW:-off}" = on ] && c=$((c+1))
  [ "${H_CC:-default}" != default ] && c=$((c+1))
  [ "${H_SNI_GUARD:-default}" != default ] && c=$((c+1))
  [ -n "${H_ECH_KEY:-}" ] && c=$((c+1))
  { [ "${H_ACME_CA:-default}" != default ] || [ "${H_ACME_TYPE:-default}" != default ] || [ -n "${H_ACME_PORT:-}" ]; } && c=$((c+1))
  [ "${H_SPEEDTEST:-off}" = on ] && c=$((c+1))
  { [ "${H_DISABLE_UDP:-off}" = on ] || [ -n "${H_UDP_TIMEOUT:-}" ]; } && c=$((c+1))
  { [ "${H_DIRECT_MODE:-default}" != default ] || [ "${H_FAST_OPEN:-off}" = on ]; } && c=$((c+1))
  [ "${H_RESOLVER_TYPE:-off}" != off ] && c=$((c+1))
  [ -n "${H_STATS_LISTEN:-}" ] && c=$((c+1))
  [ "${H_MASQ_HTTP:-off}" = on ] && c=$((c+1))
  { [ -n "${H_QUIC_IDLE:-}" ] || [ -n "${H_QUIC_STREAMS:-}" ]; } && c=$((c+1))
  echo "$c"
}

hy2_adv_menu() {
  local sel=0
  while :; do
    local bw_down_lbl cc_lbl acme_lbl udp_lbl dir_lbl res_lbl stats_lbl quic_lbl
    bw_down_lbl="${H_SRV_DOWN:-$(T off)}"
    [ "${H_NO_LOSS_COMP:-off}" = on ] && bw_down_lbl="$bw_down_lbl (noLossComp)"
    if [ "${H_CC:-default}" = bbr ]; then cc_lbl="bbr (${H_BBR_PROFILE:-standard})"
    else cc_lbl="${H_CC:-default}"; fi
    acme_lbl="ca=${H_ACME_CA:-default} type=${H_ACME_TYPE:-default}${H_ACME_PORT:+ port=$H_ACME_PORT}"
    if [ "${H_DISABLE_UDP:-off}" = on ]; then udp_lbl="disabled"
    else udp_lbl="enabled (timeout=${H_UDP_TIMEOUT:-60s})"; fi
    dir_lbl="mode=${H_DIRECT_MODE:-default} fastOpen=${H_FAST_OPEN:-off}"
    if [ "${H_RESOLVER_TYPE:-off}" = off ]; then res_lbl=$(T off)
    else res_lbl="$H_RESOLVER_TYPE (${H_RESOLVER_ADDR:-$(T not_set)})"; fi
    if [ -n "${H_STATS_LISTEN:-}" ]; then stats_lbl="$H_STATS_LISTEN"
    else stats_lbl=$(T off); fi
    if [ -n "${H_QUIC_IDLE:-}" ] || [ -n "${H_QUIC_STREAMS:-}" ]; then
      quic_lbl="idle=${H_QUIC_IDLE:-30s} streams=${H_QUIC_STREAMS:-1024}"
    else quic_lbl=$(T h_adv_default); fi
    menu "$(T h_adv_title)" "$sel" \
      "$(T h_adv_bw "${H_SRV_UP:-$(T off)}" "$bw_down_lbl")" \
      "$(T h_adv_ign_bw "${H_IGN_BW:-off}")" \
      "$(T h_adv_cc "$cc_lbl")" \
      "$(T h_adv_sniguard "${H_SNI_GUARD:-default}")" \
      "$(T h_adv_ech "${H_ECH_KEY:-$(T off)}")" \
      "$(T h_adv_acme "$acme_lbl")" \
      "$(T h_adv_speedtest "${H_SPEEDTEST:-off}")" \
      "$(T h_adv_udp "$udp_lbl")" \
      "$(T h_adv_direct "$dir_lbl")" \
      "$(T h_adv_resolver "$res_lbl")" \
      "$(T h_adv_stats "$stats_lbl")" \
      "$(T h_adv_masq_http "${H_MASQ_HTTP:-off}")" \
      "$(T h_adv_quic "$quic_lbl")" \
      "$(T h_adv_reset)" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) echo "$(T ask_srv_bw_hint)"
         ask "$(T ask_srv_up)" "$H_SRV_UP"; H_SRV_UP=$ANS
         ask "$(T ask_srv_down)" "$H_SRV_DOWN"; H_SRV_DOWN=$ANS
         pick "$(T pick_no_loss_comp)" "${H_NO_LOSS_COMP:-off}" off on; H_NO_LOSS_COMP=$PICK ;;
      1) pick "$(T pick_ign_bw)" "$H_IGN_BW" off on; H_IGN_BW=$PICK ;;
      2) pick "$(T pick_cc)" "$H_CC" default bbr reno; H_CC=$PICK
         [ "$H_CC" = bbr ] && { pick "$(T pick_bbr_profile)" "$H_BBR_PROFILE" standard conservative aggressive; H_BBR_PROFILE=$PICK; } ;;
      3) pick "$(T pick_sniguard)" "$H_SNI_GUARD" default dns-san strict disable; H_SNI_GUARD=$PICK ;;
      4) ask "$(T ask_ech_key)" "$H_ECH_KEY"; H_ECH_KEY=$ANS ;;
      5) pick "$(T pick_acme_ca)" "$H_ACME_CA" default letsencrypt zerossl; H_ACME_CA=$PICK
         pick "$(T pick_acme_type)" "$H_ACME_TYPE" default http tls; H_ACME_TYPE=$PICK
         if [ "$H_ACME_TYPE" != default ]; then
           ask "$(T ask_acme_port)" "$H_ACME_PORT"
           if [ -z "$ANS" ] || [[ $ANS =~ ^[0-9]+$ ]]; then H_ACME_PORT=$ANS; fi
         else H_ACME_PORT=""; fi ;;
      6) pick "$(T pick_speedtest)" "$H_SPEEDTEST" off on; H_SPEEDTEST=$PICK ;;
      7) pick "$(T pick_disable_udp)" "$H_DISABLE_UDP" off on; H_DISABLE_UDP=$PICK
         if [ "$H_DISABLE_UDP" = off ]; then
           ask "$(T ask_udp_timeout)" "$H_UDP_TIMEOUT"; H_UDP_TIMEOUT=$ANS
         fi ;;
      8) pick "$(T pick_direct_mode)" "$H_DIRECT_MODE" default auto 4 46 64 6; H_DIRECT_MODE=$PICK
         pick "$(T pick_fast_open)" "$H_FAST_OPEN" off on; H_FAST_OPEN=$PICK ;;
      9) pick "$(T pick_resolver_type)" "$H_RESOLVER_TYPE" off udp tcp tls https; H_RESOLVER_TYPE=$PICK
         if [ "$H_RESOLVER_TYPE" != off ]; then
           ask "$(T ask_resolver_addr)" "${H_RESOLVER_ADDR:-1.1.1.1:853}"; H_RESOLVER_ADDR=$ANS
           if [ "$H_RESOLVER_TYPE" = tls ] || [ "$H_RESOLVER_TYPE" = https ]; then
             ask "$(T ask_resolver_sni)" "${H_RESOLVER_SNI:-cloudflare-dns.com}"; H_RESOLVER_SNI=$ANS
           fi
         fi ;;
      10) ask "$(T ask_stats_listen)" "$H_STATS_LISTEN"; H_STATS_LISTEN=$ANS
          if [ -n "$H_STATS_LISTEN" ]; then
            ask "$(T ask_stats_secret)" "${H_STATS_SECRET:-$(rand_pass 16)}"; H_STATS_SECRET=$ANS
          fi ;;
      11) pick "$(T pick_masq_http)" "$H_MASQ_HTTP" off on; H_MASQ_HTTP=$PICK ;;
      12) ask "$(T ask_quic_idle)" "$H_QUIC_IDLE"; H_QUIC_IDLE=$ANS
          ask "$(T ask_quic_streams)" "$H_QUIC_STREAMS"
          if [ -z "$ANS" ] || [[ $ANS =~ ^[0-9]+$ ]]; then H_QUIC_STREAMS=$ANS; fi ;;
      13) H_SRV_UP="" H_SRV_DOWN="" H_NO_LOSS_COMP=off H_IGN_BW=off H_CC=default H_BBR_PROFILE=standard H_SNI_GUARD=default H_ECH_KEY=""
          H_ACME_CA=default H_ACME_TYPE=default H_ACME_PORT="" H_SPEEDTEST=off H_DISABLE_UDP=off H_UDP_TIMEOUT=""
          H_DIRECT_MODE=default H_FAST_OPEN=off H_RESOLVER_TYPE=off H_RESOLVER_ADDR="" H_RESOLVER_SNI=""
          H_STATS_LISTEN="" H_STATS_SECRET="" H_MASQ_HTTP=off H_QUIC_IDLE="" H_QUIC_STREAMS=""
          ok "$(T ok_hy2_adv_reset)"; pause ;;
      14) return ;;
    esac
  done
}

hy2_menu() {
  load_all
  local sel=0 regen=0
  while :; do
    local st tls_lbl masq_lbl hop_lbl obfs_note adv_n adv_lbl
    st=$([ "$H_ENABLED" = 1 ] && T on || T off)
    if [ "$H_TLS" = acme ]; then tls_lbl=$(T h_tls_acme "$H_DOMAIN")
    else tls_lbl=$(T h_tls_self "$H_SNI"); fi
    if [ "$H_MASQ_TYPE" = file ]; then masq_lbl=$(T h_masq_file "$SITE_DIR")
    elif [ "$H_MASQ_TYPE" = string ]; then masq_lbl=$(T h_masq_string "${H_MASQ_STR:-Hello World}")
    else masq_lbl=$(T h_masq_proxy "$H_MASQ"); fi
    hop_lbl="$H_HOP"
    [ "$H_HOP" = on ] && hop_lbl="$H_HOP ($H_HOP_RANGE)"
    case "$H_OBFS" in
      salamander) obfs_note=$(T h_obfs_sal) ;;
      gecko)      obfs_note=$(T h_obfs_gecko) ;;
      *)          obfs_note=$(T h_obfs_off) ;;
    esac
    adv_n=$(hy2_adv_count)
    if [ "$adv_n" -gt 0 ]; then adv_lbl=$(T h_adv_custom "$adv_n"); else adv_lbl=$(T h_adv_default); fi
    local items=(
      "$(T h_item_port "$H_PORT")"
      "$(T h_item_hop "$hop_lbl")"
      "$(T h_item_obfs "$H_OBFS" "$obfs_note")"
      "$(T h_item_tls "$tls_lbl")"
      "$(T h_item_masq "$masq_lbl")"
      "$(T h_item_sniff "$H_SNIFF")"
      "$(T h_item_bw "${H_UP:-$(T h_auto_bbr)}" "${H_DOWN:-$(T h_auto_bbr)}")"
      "$(T h_adv_menu "$adv_lbl")"
      "$(T item_keys "$([ $regen = 1 ] && T keys_regen || T keys_keep)")"
      "$(T apply_install_st "$st")"
      "$(T h_disable)"
      "$(T h_update)"
      "$(T back)")
    menu "$(T hy2_title)" "$sel" "${items[@]}"
    sel=$MENU
    case $MENU in
      0) ask "$(T ask_udp_port)" "$H_PORT"; [[ $ANS =~ ^[0-9]+$ ]] && H_PORT=$ANS ;;
      1) pick "$(T pick_hop)" "$H_HOP" off on; H_HOP=$PICK
         if [ "$H_HOP" = on ]; then ask "$(T ask_hop_range)" "$H_HOP_RANGE"; [[ $ANS =~ ^[0-9]+-[0-9]+$ ]] && H_HOP_RANGE=$ANS; fi ;;
      2) pick "$(T pick_obfs)" "$H_OBFS" off salamander gecko; H_OBFS=$PICK ;;
      3) pick "$(T pick_hy2_tls)" "$H_TLS" selfsigned acme; H_TLS=$PICK
         if [ "$H_TLS" = acme ]; then
           ask "$(T ask_domain_dnsonly "$(get_ip)")" "$H_DOMAIN"; H_DOMAIN=$ANS
           ask "$(T ask_acme_email)" "$H_EMAIL"; H_EMAIL=$ANS
         else
           ask "$(T ask_self_sni)" "$H_SNI"
           ANS=${ANS#http://}; ANS=${ANS#https://}; ANS=${ANS%%/*}
           [ -n "$ANS" ] && H_SNI=$ANS
         fi ;;
      4) pick "$(T pick_masq_type)" "$H_MASQ_TYPE" proxy file string; H_MASQ_TYPE=$PICK
         if [ "$H_MASQ_TYPE" = proxy ]; then
           ask "$(T ask_masq_url)" "$H_MASQ"
           if [ -n "$ANS" ] && [[ $ANS != http://* ]] && [[ $ANS != https://* ]]; then ANS="https://$ANS"; fi
           [ -n "$ANS" ] && H_MASQ=$ANS
         elif [ "$H_MASQ_TYPE" = string ]; then
           ask "$(T ask_masq_str)" "${H_MASQ_STR:-Hello World}"; H_MASQ_STR=$ANS
         fi ;;
      5) pick "$(T pick_sniff)" "$H_SNIFF" on off; H_SNIFF=$PICK ;;
      6) echo "$(T hy2_bw_hint)"
         ask "$(T ask_up_bw)" "$H_UP"; H_UP=$ANS
         ask "$(T ask_down_bw)" "$H_DOWN"; H_DOWN=$ANS ;;
      7) hy2_adv_menu ;;
      8) regen=$((1 - regen)) ;;
      9) REGEN=$regen run_step apply_hy2 && { load_all; regen=0; }; pause ;;
      10) run_step remove_hy2; pause; load_all ;;
      11) run_step update_hy2_core; pause ;;
      12) return ;;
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
    local ntp_err
    if ! ntp_err=$(timedatectl set-ntp true 2>&1); then
      apt-get install -y systemd-timesyncd >/dev/null 2>&1 || true
      if ! ntp_err=$(timedatectl set-ntp true 2>&1); then
        warn "Could not enable NTP: ${ntp_err:-unknown error}"
      fi
    fi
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
    menu "$(T tune_title)" "$sel" \
      "$(T t_item_ipv6 "$T_IPV6_OFF")" \
      "$(T t_item_bw "$T_BW")" \
      "$(T t_item_bbr "$T_BBR")" \
      "$(T t_item_ntp "$T_NTP")" \
      "$(T t_item_swap "$T_SWAP")" \
      "$(T t_apply "$([ "$T_APPLIED" = 1 ] && T t_applied || T t_not_applied)")" \
      "$(T t_revert)" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) pick "$(T pick_ipv6)" "$T_IPV6_OFF" yes no; T_IPV6_OFF=$PICK ;;
      1) ask "$(T ask_bw_cap)" "$T_BW"
         if [ "$ANS" = off ]; then T_BW=off
         elif [[ $ANS =~ ^[0-9]+(\.[0-9]+)?$ ]]; then T_BW="${ANS}mbit"
         elif [[ $ANS =~ ^[0-9]+(\.[0-9]+)?(kbit|mbit|gbit)$ ]]; then T_BW=$ANS
         else warn "$(T warn_invalid_val "$ANS")"; pause; fi ;;
      2) pick "$(T pick_bbr)" "$T_BBR" yes no; T_BBR=$PICK ;;
      3) pick "$(T pick_ntp)" "$T_NTP" yes no; T_NTP=$PICK ;;
      4) pick "$(T pick_swap)" "$T_SWAP" off 512M 1G 2G; T_SWAP=$PICK ;;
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
    menu "$(T warp_title)" "$sel" \
      "$(T w_item_mode "$W_MODE")" \
      "$(T w_item_domains "$W_DOMAINS")" \
      "$(T w_apply "$([ "$W_ENABLED" = 1 ] && T on || T off)")" \
      "$(T w_remove)" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) pick "$(T pick_warp_mode)" "$W_MODE" domains all; W_MODE=$PICK ;;
      1) ask "$(T ask_warp_domains)" "$W_DOMAINS"; W_DOMAINS=$ANS ;;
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
  menu "$(T uninstall_title)" 6 \
    "$(T un_xray)" "$(T un_hy2)" "$(T un_caddy)" "$(T un_tune)" "$(T un_warp)" "$(T un_all)" "$(T back)"
  case $MENU in
    0) confirm "$(T confirm_un_xray)" && run_step bash -c 'systemctl disable --now xray; bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge' \
         && { load_all; D_ENABLED=0; C_ENABLED=0; save_direct; save_cdn; apply_caddy; remove_cloudflared; regen_outputs; } ;;
    1) confirm "$(T confirm_un_hy2)" && run_step bash -c 'systemctl disable --now hysteria-server; bash <(curl -fsSL https://get.hy2.sh/) --remove' \
         && { remove_hop; load_all; H_ENABLED=0; save_hy2; regen_outputs; } ;;
    2) confirm "$(T confirm_un_caddy "$SITE_DIR")" && run_step bash -c "systemctl disable --now caddy; apt-get purge -y caddy; rm -rf $SITE_DIR /etc/caddy" ;;
    3) run_step remove_tune ;;
    4) run_step remove_warp ;;
    5) if confirm "$(T confirm_un_all)"; then
         systemctl disable --now xray hysteria-server caddy cloudflared-proxy >/dev/null 2>&1
         bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge || true
         bash <(curl -fsSL https://get.hy2.sh/) --remove || true
         apt-get purge -y caddy || true
         remove_hop; remove_tune; remove_cloudflared
         rm -rf "$STATE" "$OUT" "$SITE_DIR" "$HY_DIR" /etc/caddy /usr/local/bin/wgcf /usr/local/bin/cloudflared
         ok "$(T ok_un_all)"
       fi ;;
    *) return ;;
  esac
  pause
}

backup_menu() {
  menu "$(T backup_title)" 0 "$(T backup_create)" "$(T backup_restore)" "$(T back)"
  case $MENU in
    0) run_step do_backup ;;
    1) ask "$(T ask_backup_path)" "$(ls -1t /root/proxy-setup-backup-*.tar.gz 2>/dev/null | head -n1)"; run_step do_restore "$ANS" ;;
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
    menu "$(T users_title "$cnt")" "$sel" \
      "$(T u_show_default)" \
      "$(T u_show_one)" \
      "$(T u_list)" \
      "$(T u_add)" \
      "$(T u_remove)" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) run_step show_all; pause ;;
      1) local -a unames=(); local u
         while IFS=$'\t' read -r u _ _; do [ -n "$u" ] && unames+=("$u"); done < "$USERS_FILE"
         pick "$(T pick_user_show)" "${unames[0]}" "${unames[@]}"
         run_step show_user_configs "$PICK"; pause ;;
      2) echo; printf '%-16s  %-36s  %s\n' "USER" "XRAY UUID" "HYSTERIA2 PASS"
         printf '%-16s  %-36s  %s\n' "----" "---------" "--------------"
         while IFS=$'\t' read -r u uu up; do [ -n "$u" ] && printf '%-16s  %-36s  %s\n' "$u" "$uu" "$up"; done < "$USERS_FILE"
         echo; pause ;;
      3) ask "$(T ask_new_user)" ""
         local nu=$ANS
         if [[ ! $nu =~ ^[A-Za-z0-9_-]{1,24}$ ]]; then warn "$(T warn_invalid_user "$nu")"; pause; continue; fi
         if awk -F'\t' -v u="$nu" '$1==u{f=1} END{exit !f}' "$USERS_FILE"; then warn "$(T warn_user_exists "$nu")"; pause; continue; fi
         printf '%s\t%s\t%s\n' "$nu" "$(gen_uuid)" "$(rand_pass 24)" >> "$USERS_FILE"
         chmod 600 "$USERS_FILE"
         run_step apply_users_change && ok "$(T ok_user_added "$nu" "$OUT" "$nu")"
         pause ;;
      4) if [ "$cnt" -le 1 ]; then warn "$(T warn_only_user)"; pause; continue; fi
         local -a unames=(); local u c_lbl
         c_lbl=$(T cancel)
         while IFS=$'\t' read -r u _ _; do [ -n "$u" ] && unames+=("$u"); done < "$USERS_FILE"
         unames+=("$c_lbl")
         pick "$(T pick_user_remove)" "$c_lbl" "${unames[@]}"
         if [ "$PICK" != "$c_lbl" ] && confirm "$(T confirm_remove_user "$PICK")"; then
           awk -F'\t' -v u="$PICK" '$1!=u' "$USERS_FILE" > "$USERS_FILE.tmp"
           chmod 600 "$USERS_FILE.tmp"; mv "$USERS_FILE.tmp" "$USERS_FILE"
           # keep D_UUID/C_UUID/H_PASS synced with new first user
           IFS=$'\t' read -r _ D_UUID H_PASS < "$USERS_FILE"; C_UUID=$D_UUID
           save_direct; save_cdn; save_hy2
           run_step apply_users_change && ok "$(T ok_user_removed "$PICK")"
         fi
         pause ;;
      5) return ;;
    esac
  done
}

update_menu() {
  local sel=0 ff_st mc_st
  while :; do
    if command -v fastfetch >/dev/null 2>&1; then ff_st=$(T installed_ver "$(fastfetch --version | awk '{print $2}')")
    else ff_st=$(T not_installed); fi
    if command -v micro >/dev/null 2>&1; then mc_st=$(T installed_ver "$(micro --version | awk 'NR==1{print $2}')")
    else mc_st=$(T not_installed); fi
    menu "$(T update_title)" "$sel" \
      "$(T upd_all)" \
      "$(T upd_xray)" \
      "$(T upd_hy2)" \
      "$(T upd_ff "$ff_st")" \
      "$(T upd_run_ff)" \
      "$(T upd_micro "$mc_st")" \
      "$(T back)"
    sel=$MENU
    case $MENU in
      0) run_step do_system_update; pause ;;
      1) run_step update_xray_core; pause ;;
      2) run_step update_hy2_core; pause ;;
      3) run_step install_fastfetch; pause ;;
      4) if command -v fastfetch >/dev/null 2>&1; then fastfetch; else warn "$(T warn_ff_missing)"; fi; pause ;;
      5) run_step install_micro; pause ;;
      6) return ;;
    esac
  done
}

main_menu() {
  local sel=0
  while :; do
    load_all
    menu "$(T main_title)" "$sel" \
      "$(T main_xray)" \
      "$(T main_hy2)" \
      "$(T main_users)" \
      "$(T main_tune)" \
      "$(T main_warp)" \
      "$(T main_update)" \
      "$(T main_backup)" \
      "$(T main_lang)   [$(lang_label)]" \
      "$(T main_uninstall)" \
      "$(T exit)"
    sel=$MENU
    case $MENU in
      0) xray_menu ;;
      1) hy2_menu ;;
      2) users_menu ;;
      3) tune_menu ;;
      4) warp_menu ;;
      5) update_menu ;;
      6) backup_menu ;;
      7) lang_menu ;;
      8) uninstall_menu ;;
      9) exit 0 ;;
    esac
  done
}

main() {
  load_lang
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
    *) die "$(T unknown_cmd "$1")" ;;
  esac
  if [ ! -f "$STATE/.last-update" ]; then
    say "$(T first_run_update)"
    run_step do_system_update || warn "$(T update_had_errors)"
  elif [ $(( $(date +%s) - $(cat "$STATE/.last-update" 2>/dev/null || echo 0) )) -gt 604800 ]; then
    warn "$(T stale_update_warn)"
  fi
  ensure_base
  get_ip >/dev/null
  main_menu
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
