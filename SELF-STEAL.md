**English** | [日本語](SELF-STEAL.ja.md) | [简体中文](SELF-STEAL.zh-CN.md) | [繁體中文](SELF-STEAL.zh-TW.md)

# Nginx Self-Steal Guide (for Xray REALITY)

Use `setup-self-steal.sh` when you have your own domain and want Xray REALITY on port `443` to fall back to your own local Nginx HTTPS website instead of stealing an external domain like `www.microsoft.com`.

## Prerequisites

1. **Own a domain** (e.g. `site.yourdomain.com`).
2. **DNS `A` record**: Point `site.yourdomain.com` directly to your VPS public IPv4.
   - If you use Cloudflare, it **must be DNS-only (grey cloud)** — orange cloud breaks REALITY self-steal and Certbot HTTP-01.
3. **Cloud firewall / Security Group** (Azure, AWS, Oracle, Vultr, etc.):
   - Allow **TCP `80`** and **TCP `443`** inbound (port `80` is needed for Certbot HTTP-01 issuance/renewal; if you use `acme-cf` DNS-01 mode, port `80` is not needed).

## Quick Start

Upload `setup-self-steal.sh` next to `proxy-setup.sh` and run as root (or open `Xray (main) → Self-steal (Nginx)` inside `proxy-setup.sh`):

```bash
chmod +x setup-self-steal.sh
bash setup-self-steal.sh init     # creates & opens /etc/proxy-setup/self-steal.conf
bash setup-self-steal.sh apply    # installs nginx+certbot, gets cert, configures nginx & Xray
bash setup-self-steal.sh status   # checks nginx, Xray & TLS 1.3 + HTTP/2 handshake on :443
```

## Configuration (`/etc/proxy-setup/self-steal.conf`)

| Option | Default | Description |
|---|---|---|
| `SS_DOMAIN` | *(required)* | Your DNS-only (grey cloud) domain pointing to this VPS |
| `SS_EMAIL` | `""` | Optional email for Let's Encrypt expiry alerts |
| `SS_SITE_DIR` | `/var/www/self-steal` | Folder for your static website (drop your own `index.html` & assets here) |
| `SS_LISTEN` | `127.0.0.1:8444` | Local address Nginx listens on & Xray forwards fallback probes to (also accepts `unix:/dev/shm/nginx.sock`) |
| `SS_KEEP_PORT80` | `yes` | Keep Nginx listening on `:80` for HTTP→HTTPS redirect & certbot renewals (`no` disables `:80`) |
| `SS_CERT_MODE` | `certbot` | `certbot` (HTTP-01 via `python3-certbot-nginx`), `acme-cf` (Cloudflare DNS-01 via `acme.sh`, no port 80), or `manual` |
| `SS_CF_TOKEN` | `""` | Cloudflare API token (`Zone:DNS:Edit`), only for `acme-cf` |
| `SS_CERT_FILE` / `SS_KEY_FILE` | `""` | Existing `fullchain.pem` & `privkey.pem` paths, only for `manual` |
| `SS_XVER` | `0` | `0` = standard HTTPS, `1` = PROXY protocol v1 (Nginx logs real client IPs) |

## What `apply` Does Automatically

1. **Verifies DNS** resolves directly to your VPS IPv4 (warns/stops if Cloudflare orange cloud is still on).
2. **Checks port conflicts**:
   - Temporarily stops `xray`/`caddy` if they hold port `80` or `443` during Certbot issuance (and restores them if anything fails).
   - Checks that `SS_LISTEN` (default `8444`) is free — if occupied, tells you which process owns it so you can pick another port.
3. **Installs packages**: `nginx`, `certbot`, and `python3-certbot-nginx`, and removes `/etc/nginx/sites-enabled/default`.
4. **Prepares your website**: if `SS_SITE_DIR/index.html` is missing or still contains the default `"Welcome to nginx!"` page, writes a clean starter page. Your own custom files are never overwritten.
5. **Obtains & verifies TLS certs**: runs `certbot certonly --nginx -d <domain>` (with auto-reload hook) and checks that both `fullchain.pem` and `privkey.pem` exist and are valid.
6. **Writes Nginx config** to `/etc/nginx/sites-available/<yourdomain>` with automatic version-aware HTTP/2 syntax:
   - Nginx `< 1.25.1` (Ubuntu 22.04, Debian 12): `listen 127.0.0.1:8444 ssl http2;`
   - Nginx `>= 1.25.1` (Ubuntu 24.04/26.04, Debian 13): `listen 127.0.0.1:8444 ssl;` + `http2 on;`
   - Always enables `TLSv1.2 TLSv1.3`, `X25519:prime256v1`, and `ssl_prefer_server_ciphers off;`.
7. **Tests & reloads Nginx** (`nginx -t` → `reload` if already running, or `restart`).
8. **Wires into Xray**: updates Xray Direct REALITY (`SNI = SS_DOMAIN`, `target = SS_LISTEN`, `xver = SS_XVER`), restarts Xray, and regenerates all client configs & QR codes.

## Troubleshooting

If `apply` stops mid-way, it prints the failing step and restores any temporarily stopped services:
- **`dns`**: Domain doesn't resolve to your VPS IP. Wait for DNS propagation or turn off Cloudflare orange cloud.
- **`ports`**: Another service is holding port `80`, `443`, or `SS_LISTEN`. Stop that service or change `SS_LISTEN` in `/etc/proxy-setup/self-steal.conf`.
- **`certbot`**: Ensure TCP `80` and `443` are open in your VPS provider's cloud firewall (e.g. Azure NSG / AWS Security Group) and DNS is grey cloud.
- **`nginx`**: Run `nginx -t` and `journalctl -u nginx -n 30`.
- **`xray`**: Run `xray run -test -config /usr/local/etc/xray/config.json`.

To undo Nginx self-steal (keeps your website files intact):
```bash
bash setup-self-steal.sh remove
```
