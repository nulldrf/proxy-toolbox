**English** | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md)

# proxy-setup

All-in-one interactive setup script for Ubuntu 22.04/24.04/26.04 and Debian 12/13, designed for quick server rebuilds and multi-layer fallback when one protocol gets throttled or blocked.

> **Note:** Running inside Docker containers is **not supported for now** (requires `systemd` and host kernel access for `sysctl`/CAKE/`iptables`). Running on a VPS host alongside Docker containers is fine as long as ports don't conflict.

## Quick start

Download from GitHub and run as root (replace `nulldrf/proxy-toolbox` with your repository):

```bash
sudo -i

# Option 1: git clone (downloads all scripts & docs)
git clone https://github.com/nulldrf/proxy-toolbox.git && cd proxy-toolbox
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh

# Option 2: curl only (if git is not installed)
mkdir -p ~/proxy-setup && cd ~/proxy-setup
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/proxy-setup.sh
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/setup-self-steal.sh
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh
```

- **First run** automatically runs `apt-get update && full-upgrade` and installs/updates required tools so freshly rebuilt VPS images aren't stuck with old packages.
- **Navigation**: `↑`/`↓` (or `w`/`s`, `k`/`j`), `1`–`9` to jump, `Enter` to select, `q`/`Esc` to go back.

### CLI shortcuts

```bash
bash proxy-setup.sh            # interactive menu
bash proxy-setup.sh update     # update OS packages + Xray + Hysteria2 (+ optional fastfetch & micro)
bash proxy-setup.sh fastfetch  # install or update fastfetch (cross-distro)
bash proxy-setup.sh micro      # install or update micro editor (alternative to nano)
bash proxy-setup.sh show       # print all saved client configs + QR codes
bash proxy-setup.sh backup     # save credentials & certs to /root/proxy-setup-backup-*.tar.gz
bash proxy-setup.sh restore F  # restore settings on a rebuilt server and reinstall everything
```

## Recommended 3-layer fallback plan (all on one server)

All three profiles can run simultaneously without port conflicts:

| Priority | Profile | Port | When to use |
|---|---|---|---|
| **1 (Main)** | **Xray Direct** (VLESS + REALITY + Vision, default SNI `www.microsoft.com`, or XHTTP / VLESS Encryption / own-domain TLS) | `443/tcp` | Lowest latency, daily driver |
| **2 (Backup)** | **Hysteria2** (QUIC, optional Salamander obfuscation + UDP port hopping) | `443/udp` (+ hop range) | When TCP is throttled or packet loss is high |
| **3 (Emergency / Anti-block)** | **Xray Cloudflare CDN + ECH** (3x-setup style: Caddy + fake static website + XHTTP + VLESS Encryption + Cloudflare ECH) | `8443/tcp` | When direct IP/REALITY is throttled or blocked in a region |

Exported files in `/root/proxy-configs/`:
- Per-profile: `*-link.txt`, `*-qr.png`, `*-clash.yaml`, `*-singbox.json` (where supported), `*-xray-client.json` / `*-official-client.yaml`, `*-info.txt`
- Combined: `all-clash.yaml` (includes an `AUTO` fallback group across all enabled profiles), `all-singbox.json`, `all-links.txt`, `all-subscription-base64.txt`

> **Note on sing-box:** `sing-box` does not currently support XHTTP or VLESS Encryption. For XHTTP/VLESS-Encryption profiles (including the Cloudflare CDN profile), use Xray-based clients (v2rayN, v2rayNG, Hiddify, Shadowrocket) or Clash Meta / Mihomo (`*-clash.yaml`).

## Cloudflare setup (for the CDN + ECH profile)

Do this once in your Cloudflare dashboard:
1. **DNS**: Add an `A` record for your CDN subdomain (e.g. `cdn.yourdomain.com`) pointing to your server's real IPv4, with **Proxied (orange cloud)** enabled.
2. **SSL/TLS → Overview**: Set encryption mode to **Full (strict)**.
3. **SSL/TLS → Edge Certificates**: Enable **Always Use HTTPS** and **TLS 1.3**.
   - **ECH (Encrypted ClientHello)** is **enabled by default on Cloudflare Free plans** — Cloudflare hides the toggle in the Free dashboard, and you do **not** need Advanced Certificate Manager (ACM). You can verify it with `dig +short HTTPS cdn.yourdomain.com` (look for `ech=...`).
4. **Network**: Enable **gRPC** (allows XHTTP `stream-up` / `auto` through Cloudflare) and **WebSockets**.
5. **Security (important — avoids `HTTP/2 403` / `cf-mitigated: challenge`)**:
   - **Security → Bots → Bot Fight Mode**: **OFF** *(blocks non-browser clients like Xray and cannot be skipped by WAF rules on the Free plan)*.
   - **Overview → Quick Actions**: make sure **Under Attack Mode** is **OFF**.
   - **Security → Settings**: set **Security Level** to **Essentially Off** (or **Low**) and turn **Browser Integrity Check** **OFF**.
6. **SSL/TLS → Origin Server → Create Certificate**: Key type **ECC**, hostname `cdn.yourdomain.com` (or `*.yourdomain.com`), format **PEM**. Paste the certificate and private key into `Xray (main) → Cloudflare CDN → Origin cert/key`.

No Origin Rule is required because port `8443` is one of Cloudflare's standard HTTPS ports (`443, 2053, 2083, 2087, 2096, 8443`).

### Option B: Cloudflare Zero Trust Tunnel (`cloudflared`, port `443`, no open ports)

In `Xray (main) → Cloudflare CDN`, switch **CDN mode** to **`tunnel`**:
1. In **Cloudflare Zero Trust Dashboard → Networks → Tunnels → Create a tunnel → Cloudflared**, name your tunnel and copy the **Tunnel Token** (`eyJ...`).
2. Paste the token into **Tunnel token** in the script (the token is stored in `/etc/proxy-setup/cloudflared.env` with `chmod 600` and loaded via `EnvironmentFile`, never exposed in `ps`).
3. In the tunnel's **Public Hostname** tab, add `cdn.yourdomain.com` pointing to **`HTTP`** → **`127.0.0.1:8088`**.
4. Keep **gRPC = ON** and **Bot Fight Mode = OFF** in Cloudflare. Clients connect on standard port **`443`** with ECH — no Origin CA cert and no inbound firewall ports required.

### Verify Cloudflare CDN is ready
```bash
# Origin CA mode:
curl -I https://cdn.yourdomain.com:8443/
# Zero Trust Tunnel mode:
curl -I https://cdn.yourdomain.com/
```
You should see **`HTTP/2 200`** with `server: cloudflare` (and no `cf-mitigated: challenge`). Common errors:
- **`403` with `cf-mitigated: challenge`**: Bot Fight Mode, Under Attack Mode, Browser Integrity Check, or a WAF rule is challenging requests.
- **`1000`**: DNS `A` record points to a Cloudflare IP instead of your server's real IP.
- **`525` / `526`**: Origin CA certificate mismatch or SSL/TLS mode isn't `Full (strict)`.

## Tuning, WARP & Multi-user

- **Users & client configs**: Add or remove separate per-device/per-user accounts (unique Xray UUID + Hysteria2 `user:pass` credentials). Each user gets their own folder in `/root/proxy-configs/users/<name>/` (the first/default user also stays at `/root/proxy-configs/`).
- **Xray extras**: Supports separate **REALITY SNI** and **REALITY target (`host:port`)**, **REALITY `maxTimeDiff`** (anti-replay), and **XHTTP randomized padding + `xmux`** (anti-fingerprint).
- **Hysteria2 extras**: Supports **ACME (Let's Encrypt)** TLS with your own domain (no `insecure=1` needed), **local fake-site masquerade** (`file` mode serving `/var/www/proxy-site`), protocol **sniffing**, and **ACL + WARP routing**.
- **Server tuning**: Toggle IPv6 disable (`yes`/`no`, default `yes`), customize the CAKE outbound speed cap (default `27mbit`, or `off`), and enable BBR + larger UDP buffers for QUIC/Hysteria2.
- **WARP outbound (Xray + Hysteria2)**: Routes selected domains (e.g. `openai.com chatgpt.com`) or `all` egress through Cloudflare WARP for **both Xray and Hysteria2** (via a local loopback SOCKS5 bridge to Xray's WARP outbound) to change your exit IP. (WARP does not change what the GFW sees — use the Cloudflare CDN + ECH profile for that.)

## Fast server rebuild workflow

1. Before rebuilding, save a backup to your PC:
   ```bash
   bash proxy-setup.sh backup
   # on your PC:
   scp root@<OLD_IP>:/root/proxy-setup-backup-*.tar.gz .
   ```
2. On the new server, upload `proxy-setup.sh` and the backup tarball, then run:
   ```bash
   bash proxy-setup.sh restore proxy-setup-backup-*.tar.gz
   ```
3. Update your Cloudflare DNS `A` record to the new IP (or do nothing if using Zero Trust Tunnel) — your Cloudflare CDN client config keeps working with zero changes on your phone/PC.

## Nginx Self-Steal (optional)

For hosting your own Nginx TLS 1.3 + HTTP/2 website as the Xray REALITY fallback target with your own domain, see **[SELF-STEAL.md](SELF-STEAL.md)** (`setup-self-steal.sh`).

## Credits & References

This script builds on and draws inspiration from the following open-source projects:

- **Project X / Xray-core** — https://github.com/XTLS (VLESS, REALITY, XHTTP, VLESS Encryption, Xray-install)
- **Hysteria 2 / HyNetworks** — https://github.com/HyNetworks and https://github.com/apernet/hysteria (QUIC proxy, Salamander obfuscation, port hopping, ACL)
- **3x-setup by Anthrop44** — https://github.com/Anthrop44/3x-setup (reference architecture for Cloudflare CDN + ECH + XHTTP + VLESS Encryption + Caddy masquerade site and optimized edge domains)
- **Caddy** — https://github.com/caddyserver/caddy (TLS termination, h2c reverse proxy, and static masquerade web server)
- **Nginx** — https://nginx.org (local TLS 1.3 + HTTP/2 self-steal web server)
- **Certbot** — https://certbot.eff.org & **acme.sh** — https://github.com/acmesh-official/acme.sh (Let's Encrypt TLS certificate automation)
- **Cloudflare Tunnel (`cloudflared`)** — https://github.com/cloudflare/cloudflared (Zero Trust outbound-only tunnel)
- **wgcf by ViRb3** — https://github.com/ViRb3/wgcf (Cloudflare WARP WireGuard profile generator)
- **Fastfetch** — https://github.com/fastfetch-cli/fastfetch (cross-distro system info tool)
- **Micro** — https://github.com/zyedidia/micro (modern terminal text editor, alternative to `nano`)
