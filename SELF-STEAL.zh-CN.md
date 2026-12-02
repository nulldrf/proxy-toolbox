[English](SELF-STEAL.md) | [日本語](SELF-STEAL.ja.md) | **简体中文** | [繁體中文](SELF-STEAL.zh-TW.md)

# Nginx 自偷（Self-Steal）配置指南（用于 Xray REALITY）

如果你有自己的域名，可以使用 `setup-self-steal.sh` 在本机搭建真实的 Nginx HTTPS 站点，让 443 端口上的 Xray REALITY 回落到你自己的站点，而不再借用 `www.microsoft.com` 等外部域名。

## 前置条件

1. **准备一个自有域名**（例如 `site.yourdomain.com`）。
2. **添加 DNS `A` 记录**：将 `site.yourdomain.com` 直接指向你的 VPS 公网 IPv4。
   - 若使用 Cloudflare，**必须保持仅 DNS（灰色小云朵）**——开启橙色小云朵会导致 REALITY Self-Steal 与 Certbot HTTP-01 均失败。
3. **云厂商防火墙 / 安全组**（Azure、AWS、Oracle、Vultr 等）：
   - 放行入站 **TCP `80`** 和 **TCP `443`**（Certbot HTTP-01 签发与续期需要 80 端口；若改用 `acme-cf` DNS-01 模式，则无需开放 80 端口）。

## 快速开始

将 `setup-self-steal.sh` 放在 `proxy-setup.sh` 同级目录下并以 root 运行（也可直接在 `proxy-setup.sh` 中进入 `Xray (main) → Self-steal (Nginx)` 操作）：

```bash
chmod +x setup-self-steal.sh
bash setup-self-steal.sh init     # 创建并打开 /etc/proxy-setup/self-steal.conf
bash setup-self-steal.sh apply    # 安装 nginx + certbot、签发证书并自动接入 Xray
bash setup-self-steal.sh status   # 检查 nginx、Xray 状态以及 :443 的 TLS 1.3 + HTTP/2 握手
```

## 配置文件说明（`/etc/proxy-setup/self-steal.conf`）

| 参数 | 默认值 | 说明 |
|---|---|---|
| `SS_DOMAIN` | *（必填）* | 直接指向本机 VPS 的域名（Cloudflare 需为灰云） |
| `SS_EMAIL` | `""` | Let's Encrypt 证书到期提醒邮箱（可选） |
| `SS_SITE_DIR` | `/var/www/self-steal` | 静态网站根目录（可随时放入你自己的 `index.html` 与资源文件） |
| `SS_LISTEN` | `127.0.0.1:8444` | Nginx 本地监听地址，也是 Xray REALITY 的回落目标（也支持 `unix:/dev/shm/nginx.sock`） |
| `SS_KEEP_PORT80` | `yes` | 是否保留 Nginx 监听 `:80` 用于 HTTP→HTTPS 跳转与 certbot 自动续期（`no` 则不监听 `:80`） |
| `SS_CERT_MODE` | `certbot` | `certbot`（通过 `python3-certbot-nginx` 走 HTTP-01）、`acme-cf`（`acme.sh` + Cloudflare DNS-01，免 80 端口）、`manual`（手动指定证书） |
| `SS_CF_TOKEN` | `""` | Cloudflare API Token（需 `Zone:DNS:Edit` 权限，仅 `acme-cf` 需要） |
| `SS_CERT_FILE` / `SS_KEY_FILE` | `""` | 已有 `fullchain.pem` 与 `privkey.pem` 的路径（仅 `manual` 需要） |
| `SS_XVER` | `0` | `0` = 标准 HTTPS，`1` = PROXY protocol v1（让 Nginx 记录客户端真实 IP） |

## `apply` 自动执行的步骤

1. **校验 DNS**：确认域名直接解析到当前 VPS IPv4（若检测到 Cloudflare 橙云会直接提示并中止）。
2. **检测端口冲突**：
   - 若 Certbot 签发时 `80`/`443` 被 `xray` 或 `caddy` 占用，会先临时停止它们（失败时自动恢复）。
   - 检查 `SS_LISTEN`（默认 `8444`）是否空闲，若被占用会直接指出占用进程，方便你更换端口。
3. **安装组件**：安装 `nginx`、`certbot` 和 `python3-certbot-nginx`，并删除 `/etc/nginx/sites-enabled/default`。
4. **准备站点首页**：若 `SS_SITE_DIR/index.html` 不存在或仍为默认的 `"Welcome to nginx!"` 欢迎页，会自动生成简洁的初始页面；你自定义替换后的文件不会被覆盖。
5. **签发并校验证书**：执行 `certbot certonly --nginx -d <domain>`（带自动重载钩子），并核验 `fullchain.pem` 与 `privkey.pem` 均存在且有效。
6. **生成 Nginx 配置**：写入 `/etc/nginx/sites-available/<你的域名>`，并根据本机 Nginx 版本自动适配 HTTP/2 语法：
   - Nginx `< 1.25.1`（Ubuntu 22.04 / Debian 12）：`listen 127.0.0.1:8444 ssl http2;`
   - Nginx `>= 1.25.1`（Ubuntu 24.04 / 26.04 / Debian 13）：`listen 127.0.0.1:8444 ssl;` + `http2 on;`
   - 启用 `TLSv1.2 TLSv1.3`、`X25519:prime256v1` 与 `ssl_prefer_server_ciphers off;`。
7. **校验并重载 Nginx**：通过 `nginx -t` 后，若 Nginx 已运行则 `reload`，否则 `restart`。
8. **自动接入 Xray**：将 Xray Direct REALITY 更新为 `SNI = SS_DOMAIN`、`target = SS_LISTEN`、`xver = SS_XVER`，重启 Xray 并重新生成所有客户端配置与二维码。

## 排错参考

若 `apply` 在中途失败，脚本会明确提示出错的步骤并自动恢复临时停止的服务：
- **`dns`**：域名未解析到本机 IP。等待 DNS 生效或关闭 Cloudflare 橙云。
- **`ports`**：其他进程占用了 `80`、`443` 或 `SS_LISTEN`。停止该进程或在 `/etc/proxy-setup/self-steal.conf` 中更换 `SS_LISTEN` 端口。
- **`certbot`**：确认云厂商防火墙（如 Azure NSG / AWS 安全组）已放行 TCP `80` 和 `443`，且 DNS 为灰云。
- **`nginx`**：运行 `nginx -t` 和 `journalctl -u nginx -n 30` 查看具体报错。
- **`xray`**：运行 `xray run -test -config /usr/local/etc/xray/config.json` 检查配置。

移除 Nginx Self-Steal（会保留你的网站文件）：
```bash
bash setup-self-steal.sh remove
```
