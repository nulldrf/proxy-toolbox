[English](SELF-STEAL.md) | [日本語](SELF-STEAL.ja.md) | [简体中文](SELF-STEAL.zh-CN.md) | **繁體中文**

# Nginx 自偷（Self-Steal）設定指南（用於 Xray REALITY）

若您擁有自己的網域，可透過 `setup-self-steal.sh` 在本機架設真實的 Nginx HTTPS 網站，讓 443 埠上的 Xray REALITY 回落到您自己的網站，而不需借用 `www.microsoft.com` 等外部網域。

## 事前準備

1. **準備自有網域**（例如 `site.yourdomain.com`）。
2. **新增 DNS `A` 記錄**：將 `site.yourdomain.com` 直接指向您的 VPS 公網 IPv4。
   - 若使用 Cloudflare，**務必設為僅 DNS（灰色雲朵）**——開啟橘色雲朵會導致 REALITY Self-Steal 與 Certbot HTTP-01 雙雙失敗。
3. **雲端防火牆 / Security Group**（Azure、AWS、Oracle、Vultr 等）：
   - 允許入站 **TCP `80`** 與 **TCP `443`**（Certbot HTTP-01 簽發與續期需要 80 埠；若改用 `acme-cf` DNS-01 模式，則不需開放 80 埠）。

## 快速開始

將 `setup-self-steal.sh` 放在與 `proxy-setup.sh` 相同的目錄並以 root 執行（亦可直接從 `proxy-setup.sh` 的 `Xray (main) → Self-steal (Nginx)` 選單操作）：

```bash
chmod +x setup-self-steal.sh
bash setup-self-steal.sh init     # 建立並開啟 /etc/proxy-setup/self-steal.conf
bash setup-self-steal.sh apply    # 安裝 nginx + certbot、簽發憑證並自動串接至 Xray
bash setup-self-steal.sh status   # 檢查 nginx、Xray 狀態與 :443 的 TLS 1.3 + HTTP/2 交握
```

## 設定檔說明（`/etc/proxy-setup/self-steal.conf`）

| 參數 | 預設值 | 說明 |
|---|---|---|
| `SS_DOMAIN` | *（必填）* | 直接指向本機 VPS 的網域（Cloudflare 須為灰雲） |
| `SS_EMAIL` | `""` | Let's Encrypt 憑證到期通知信箱（選填） |
| `SS_SITE_DIR` | `/var/www/self-steal` | 靜態網站根目錄（可隨時放入您自己的 `index.html` 與檔案） |
| `SS_LISTEN` | `127.0.0.1:8444` | Nginx 本機監聽位址，也是 Xray REALITY 的回落目標（亦支援 `unix:/dev/shm/nginx.sock`） |
| `SS_KEEP_PORT80` | `yes` | 是否保留 Nginx 監聽 `:80` 供 HTTP→HTTPS 轉址與 certbot 自動續期（`no` 則不監聽 `:80`） |
| `SS_CERT_MODE` | `certbot` | `certbot`（透過 `python3-certbot-nginx` 走 HTTP-01）、`acme-cf`（`acme.sh` + Cloudflare DNS-01，免 80 埠）、`manual`（手動提供憑證） |
| `SS_CF_TOKEN` | `""` | Cloudflare API Token（需 `Zone:DNS:Edit` 權限，僅 `acme-cf` 使用） |
| `SS_CERT_FILE` / `SS_KEY_FILE` | `""` | 現有 `fullchain.pem` 與 `privkey.pem` 路徑（僅 `manual` 使用） |
| `SS_XVER` | `0` | `0` = 標準 HTTPS，`1` = PROXY protocol v1（讓 Nginx 記錄用戶端真實 IP） |

## `apply` 自動執行的步驟

1. **檢查 DNS**：確認網域直接解析到本機 VPS IPv4（若偵測到 Cloudflare 橘雲會直接提醒並停止）。
2. **檢查連接埠衝突**：
   - 若 Certbot 簽發期間 `80`/`443` 正由 `xray` 或 `caddy` 使用，會暫時停止它們（若中途失敗會自動復原）。
   - 確認 `SS_LISTEN`（預設 `8444`）未被佔用，若有衝突會列出佔用程序以便更換連接埠。
3. **安裝套件**：安裝 `nginx`、`certbot` 與 `python3-certbot-nginx`，並移除 `/etc/nginx/sites-enabled/default`。
4. **準備網站首頁**：若 `SS_SITE_DIR/index.html` 不存在或仍為預設的 `"Welcome to nginx!"` 歡迎頁，會自動產生簡潔的起始頁；您自行放入的網站檔案不會被覆蓋。
5. **簽發並驗證憑證**：執行 `certbot certonly --nginx -d <domain>`（含自動重載 hook），並確認 `fullchain.pem` 與 `privkey.pem` 皆存在且有效。
6. **產生 Nginx 設定**：寫入 `/etc/nginx/sites-available/<您的網域>`，並依 Nginx 版本自動選擇正確的 HTTP/2 語法：
   - Nginx `< 1.25.1`（Ubuntu 22.04 / Debian 12）：`listen 127.0.0.1:8444 ssl http2;`
   - Nginx `>= 1.25.1`（Ubuntu 24.04 / 26.04 / Debian 13）：`listen 127.0.0.1:8444 ssl;` + `http2 on;`
   - 啟用 `TLSv1.2 TLSv1.3`、`X25519:prime256v1` 與 `ssl_prefer_server_ciphers off;`。
7. **測試並重載 Nginx**：執行 `nginx -t` 通過後，若 Nginx 已啟動則 `reload`，否則 `restart`。
8. **自動串接 Xray**：將 Xray Direct REALITY 更新為 `SNI = SS_DOMAIN`、`target = SS_LISTEN`、`xver = SS_XVER`，重新啟動 Xray 並重新產生所有用戶端設定與 QR Code。

## 疑難排解

若 `apply` 在中途失敗，腳本會顯示卡住的步驟與修正方向，並自動恢復暫停的服務：
- **`dns`**：網域尚未解析到 VPS IP。請等待 DNS 生效或關閉 Cloudflare 橘雲。
- **`ports`**：其他服務正在佔用 `80`、`443` 或 `SS_LISTEN`。請停止該服務或於 `/etc/proxy-setup/self-steal.conf` 更改 `SS_LISTEN` 連接埠。
- **`certbot`**：確認雲端防火牆（例如 Azure NSG / AWS Security Group）已開啟 TCP `80` 與 `443`，且 DNS 為灰雲。
- **`nginx`**：執行 `nginx -t` 與 `journalctl -u nginx -n 30` 檢視詳細錯誤。
- **`xray`**：執行 `xray run -test -config /usr/local/etc/xray/config.json` 檢查設定。

移除 Nginx Self-Steal（您的網站檔案會完整保留）：
```bash
bash setup-self-steal.sh remove
```
