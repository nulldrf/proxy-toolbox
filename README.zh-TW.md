[English](README.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | **繁體中文**

# proxy-setup

適用於 Ubuntu 22.04 / 24.04 / 26.04 與 Debian 12 / 13 的一體化互動式部署腳本，專為快速重建 VPS 以及在單一協定遭到限速或封鎖時提供多層備援而設計。

> **注意：** 本腳本**暫不支援於 Docker 容器內執行**（需要 `systemd` 與主機核心權限以設定 `sysctl` / CAKE / `iptables`）。在裝有 Docker 的 VPS 主機上直接執行則沒有問題，只要連接埠不衝突即可。

## 快速開始

從 GitHub 下載並以 root 身分執行（將 `nulldrf/proxy-toolbox` 替換為您的儲存庫路徑）：

```bash
sudo -i

# 方式 1：git clone（一次下載全部腳本與文件）
git clone https://github.com/nulldrf/proxy-toolbox.git && cd proxy-toolbox
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh

# 方式 2：僅使用 curl（適用於未安裝 git 的精簡環境）
mkdir -p ~/proxy-setup && cd ~/proxy-setup
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/proxy-setup.sh
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/setup-self-steal.sh
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh
```

- **首次執行**會自動執行 `apt-get update && full-upgrade` 並安裝/更新所需基礎工具，避免剛重建好的 VPS 映像檔仍停留在舊版套件。
- **鍵盤操作**：`↑`/`↓`（或 `w`/`s`、`k`/`j`）移動、`1`–`9` 快速跳轉、`Enter` 確認、`q`/`Esc` 返回。

### 命令列快捷指令

```bash
bash proxy-setup.sh            # 開啟互動式選單
bash proxy-setup.sh update     # 更新系統套件 + Xray + Hysteria2（可選安裝 fastfetch 與 micro）
bash proxy-setup.sh fastfetch  # 跨發行版安裝或更新 fastfetch
bash proxy-setup.sh micro      # 安裝或更新 micro 編輯器（nano 的現代替代品）
bash proxy-setup.sh show       # 顯示所有已儲存的用戶端設定與 QR Code
bash proxy-setup.sh backup     # 將憑證與金鑰備份至 /root/proxy-setup-backup-*.tar.gz
bash proxy-setup.sh restore F  # 於重建後的伺服器從備份檔 F 還原設定並重新安裝服務
```

## 建議的三層備援架構（單台伺服器同時運行）

以下三組設定彼此不衝突，可在同一台 VPS 上同時啟用：

| 優先順序 | 方案 | 連接埠 | 適用情境 |
|---|---|---|---|
| **1（主力）** | **Xray Direct**（VLESS + REALITY + Vision，預設 SNI `www.microsoft.com`，亦可選 XHTTP / VLESS Encryption / 自有網域 TLS） | `443/tcp` | 延遲最低，日常主力使用 |
| **2（備援）** | **Hysteria2**（QUIC，可選 Salamander 混淆 + UDP 連接埠跳躍） | `443/udp`（+ 跳躍範圍） | TCP 遭限速或封包遺失較高時使用 |
| **3（保底 / 抗封鎖）** | **Xray Cloudflare CDN + ECH**（參考 3x-setup：Caddy + 偽裝靜態網站 + XHTTP + VLESS Encryption + Cloudflare ECH） | `8443/tcp`（Tunnel 模式為 `443/tcp`） | 直連 IP 或 REALITY 在當地被限速或封鎖時使用 |

用戶端設定統一匯出至 `/root/proxy-configs/`：
- 單一節點檔案：`*-link.txt`、`*-qr.png`、`*-clash.yaml`、`*-singbox.json`（僅支援的協定）、`*-xray-client.json` / `*-official-client.yaml`、`*-info.txt`
- 整合檔案：`all-clash.yaml`（內建跨節點自動切換的 `AUTO` 備援群組）、`all-singbox.json`、`all-links.txt`、`all-subscription-base64.txt`

> **關於 sing-box：** 目前 `sing-box` 尚未支援 XHTTP 與 VLESS Encryption。凡使用 XHTTP 或 VLESS Encryption 的節點（含 Cloudflare CDN 節點），請改用 Xray 核心用戶端（v2rayN、v2rayNG、Hiddify、Shadowrocket 等）或 Clash Meta / Mihomo（`*-clash.yaml`）。

## Cloudflare 設定（CDN + ECH 節點）

### 方式 A：Origin CA 源站憑證模式（連接埠 `8443`，預設）

在 Cloudflare 控制台一次性完成以下設定：
1. **DNS**：為 CDN 子網域（例如 `cdn.yourdomain.com`）新增 `A` 記錄指向伺服器真實 IPv4，並開啟 **Proxied（橘色雲朵）**。
2. **SSL/TLS → Overview**：加密模式設為 **Full (strict)**。
3. **SSL/TLS → Edge Certificates**：開啟 **Always Use HTTPS** 與 **TLS 1.3**。
   - **ECH (Encrypted ClientHello)** 在 **Cloudflare 免費方案預設即已啟用**——免費版介面不會顯示開關，也**不需要**加購 Advanced Certificate Manager (ACM)。可執行 `dig +short HTTPS cdn.yourdomain.com` 檢查輸出是否帶有 `ech=...`。
4. **Network**：開啟 **gRPC**（讓 XHTTP 的 `stream-up` / `auto` 模式順利通過 Cloudflare）與 **WebSockets**。
5. **Security（重要 — 避免 `HTTP/2 403` / `cf-mitigated: challenge`）**：
   - **Security → Bots → Bot Fight Mode**：設為 **OFF** *（免費版的 Bot Fight Mode 會阻擋 Xray 等非瀏覽器連線，且無法透過 WAF 規則略過）*。
   - **Overview → Quick Actions**：確認 **Under Attack Mode** 為 **OFF**。
   - **Security → Settings**：將 **Security Level** 設為 **Essentially Off**（或 **Low**），並將 **Browser Integrity Check** 設為 **OFF**。
6. **SSL/TLS → Origin Server → Create Certificate**：金鑰類型選 **ECC**，主機名稱填 `cdn.yourdomain.com`（或 `*.yourdomain.com`），格式選 **PEM**。將憑證與私鑰貼進腳本的 `Xray (main) → Cloudflare CDN → Origin cert/key`。

由於 `8443` 屬於 Cloudflare 標準 HTTPS 連接埠（`443, 2053, 2083, 2087, 2096, 8443`），因此不需要建立 Origin Rule。

### 方式 B：Cloudflare Zero Trust Tunnel（`cloudflared`，連接埠 `443`，免開入站埠）

在 `Xray (main) → Cloudflare CDN` 將 **CDN mode** 切換為 **`tunnel`**：
1. 前往 **Cloudflare Zero Trust Dashboard → Networks → Tunnels → Create a tunnel → Cloudflared** 建立隧道並複製 **Tunnel Token**（`eyJ...`）。
2. 將其貼入腳本的 **Tunnel token**（Token 會以 `chmod 600` 儲存於 `/etc/proxy-setup/cloudflared.env`，並由 systemd `EnvironmentFile` 載入，不會顯示於 `ps` 中）。
3. 在隧道的 **Public Hostname** 分頁新增 `cdn.yourdomain.com`，Service Type 選 **`HTTP`**，URL 填 **`127.0.0.1:8088`**。
4. 在網域設定中保持 **gRPC = ON**、**Bot Fight Mode = OFF**。用戶端可直接使用標準 **`443`** 埠 + ECH 連線，不需 Origin CA 憑證，也無需在雲端防火牆開放任何入站埠。

### 驗證 Cloudflare CDN 是否就緒
```bash
# Origin CA 模式：
curl -I https://cdn.yourdomain.com:8443/
# Zero Trust Tunnel 模式：
curl -I https://cdn.yourdomain.com/
```
回應 **`HTTP/2 200`** 且帶有 `server: cloudflare`（沒有 `cf-mitigated: challenge`）即表示正常。常見錯誤：
- **`403` 帶 `cf-mitigated: challenge`**：Bot Fight Mode、Under Attack Mode、Browser Integrity Check 或某條 WAF 規則攔截了連線。
- **`1000`**：DNS `A` 記錄指向了 Cloudflare IP 而非伺服器真實 IP。
- **`525` / `526`**：Origin CA 憑證不符，或 SSL/TLS 模式不是 `Full (strict)`。

## 調校、WARP 與多使用者管理

- **多使用者與用戶端設定**：可依裝置或成員新增/移除獨立帳號（各自獨立的 Xray UUID 與 Hysteria2 `user:pass`）。每位使用者的檔案會輸出至 `/root/proxy-configs/users/<name>/`（預設使用者亦保留於 `/root/proxy-configs/`）。
- **Xray 進階選項**：支援分別設定 **REALITY SNI** 與 **REALITY target (`host:port`)**、**REALITY `maxTimeDiff`**（防重放時間窗）與 **XHTTP 隨機填充 + `xmux`**（抗指紋）。
- **Hysteria2 進階選項**：支援自有網域 **ACME (Let's Encrypt)** 正式憑證（免 `insecure=1`）、本機偽裝網站（`file` 模式直接提供 `/var/www/proxy-site`）、協定嗅探 **Sniffing** 以及 **ACL + WARP 分流**。
- **伺服器調校**：可切換是否停用 IPv6（預設 `yes`）、自訂 CAKE 出站頻寬上限（預設 `27mbit`，亦可設為 `off`）、啟用 BBR 並加大 QUIC/Hysteria2 的 UDP 緩衝區。
- **WARP 出站（同時支援 Xray + Hysteria2）**：將指定網域（如 `openai.com chatgpt.com`）或全部流量（`all`）改由 Cloudflare WARP 送出以更換**出口 IP**（Hysteria2 透過本機回環 SOCKS5 橋接至 Xray 的 WARP 出站）。注意：WARP 只改變出口 IP，不影響 GFW 看到的入站特徵，抗封鎖請使用 Cloudflare CDN + ECH 節點。

## 伺服器重建快速還原流程

1. 重建前先備份設定並下載到本機電腦：
   ```bash
   bash proxy-setup.sh backup
   # 於本機電腦執行：
   scp root@<OLD_IP>:/root/proxy-setup-backup-*.tar.gz .
   ```
2. 在新伺服器上傳 `proxy-setup.sh` 與備份壓縮檔後執行：
   ```bash
   bash proxy-setup.sh restore proxy-setup-backup-*.tar.gz
   ```
3. 將 Cloudflare DNS 的 `A` 記錄改為新 IP（若使用 Zero Trust Tunnel 則連 DNS 都免改）——手機與電腦上的 Cloudflare CDN 設定不需任何修改即可繼續使用。

## Nginx 自偷（Self-Steal，選用）

若您擁有自己的網域，想以本機 Nginx（TLS 1.3 + HTTP/2）作為 Xray REALITY 的回落目標，請參閱獨立文件 **[SELF-STEAL.zh-TW.md](SELF-STEAL.zh-TW.md)**（`setup-self-steal.sh`）。

## 致謝與參考專案

本腳本建構並參考自以下開源專案：

- **Project X / Xray-core** — https://github.com/XTLS（VLESS、REALITY、XHTTP、VLESS Encryption、Xray-install）
- **Hysteria 2 / HyNetworks** — https://github.com/HyNetworks 與 https://github.com/apernet/hysteria（QUIC 代理、Salamander 混淆、連接埠跳躍、ACL）
- **3x-setup by Anthrop44** — https://github.com/Anthrop44/3x-setup（Cloudflare CDN + ECH + XHTTP + VLESS Encryption + Caddy 偽裝站架構與優選網域參考）
- **Caddy** — https://github.com/caddyserver/caddy（TLS 終端、h2c 反向代理與靜態偽裝網站）
- **Nginx** — https://nginx.org（本機 TLS 1.3 + HTTP/2 Self-Steal 偽裝站台）
- **Certbot** — https://certbot.eff.org 與 **acme.sh** — https://github.com/acmesh-official/acme.sh（Let's Encrypt TLS 憑證自動簽發與續期）
- **Cloudflare Tunnel (`cloudflared`)** — https://github.com/cloudflare/cloudflared（Zero Trust 純出站隧道）
- **wgcf by ViRb3** — https://github.com/ViRb3/wgcf（Cloudflare WARP WireGuard 設定產生器）
- **Fastfetch** — https://github.com/fastfetch-cli/fastfetch（跨發行版系統資訊工具）
- **Micro** — https://github.com/zyedidia/micro（現代化終端文字編輯器，替代 `nano`）
