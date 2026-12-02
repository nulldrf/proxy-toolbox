[English](README.md) | [日本語](README.ja.md) | **简体中文** | [繁體中文](README.zh-TW.md)

# proxy-setup

面向 Ubuntu 22.04 / 24.04 / 26.04 和 Debian 12 / 13 的一体化交互式部署脚本，专为快速重装 VPS 及在某协议遭遇限速或封锁时提供多层回退方案而设计。

> **注意：** 本脚本**暂不支持在 Docker 容器内运行**（依赖 `systemd` 及宿主机内核权限以配置 `sysctl` / CAKE / `iptables`）。在已安装 Docker 的 VPS 宿主机上直接运行不受影响，只要端口不冲突即可。

## 快速开始

从 GitHub 下载并以 root 权限运行（将 `nulldrf/proxy-toolbox` 替换为你的仓库路径）：

```bash
sudo -i

# 方式 1：git clone（一次下载全部脚本与文档）
git clone https://github.com/nulldrf/proxy-toolbox.git && cd proxy-toolbox
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh

# 方式 2：仅使用 curl（适用于未安装 git 的精简系统）
mkdir -p ~/proxy-setup && cd ~/proxy-setup
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/proxy-setup.sh
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/setup-self-steal.sh
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh
```

- **首次运行**会自动执行 `apt-get update && full-upgrade` 并安装/更新所需基础工具，避免新重装的 VPS 镜像自带过旧软件包。
- **键盘操作**：`↑`/`↓`（或 `w`/`s`、`k`/`j`）移动，`1`–`9` 快速跳转，`Enter` 确认，`q`/`Esc` 返回。

### 命令行快捷方式

```bash
bash proxy-setup.sh            # 打开交互式菜单
bash proxy-setup.sh update     # 更新系统软件包 + Xray + Hysteria2（可选安装 fastfetch 和 micro）
bash proxy-setup.sh fastfetch  # 跨发行版安装或更新 fastfetch
bash proxy-setup.sh micro      # 安装或更新 micro 编辑器（nano 的现代替代品）
bash proxy-setup.sh show       # 显示所有已保存的客户端配置和二维码
bash proxy-setup.sh backup     # 将凭据和证书备份到 /root/proxy-setup-backup-*.tar.gz
bash proxy-setup.sh restore F  # 在重装后的服务器上从备份 F 恢复配置并重新安装服务
```

## 推荐的三层回退方案（单台服务器同时运行）

以下三个配置互不占用端口，可在同一台 VPS 上同时启用：

| 优先级 | 方案 | 端口 | 适用场景 |
|---|---|---|---|
| **1（主力）** | **Xray Direct**（VLESS + REALITY + Vision，默认 SNI `www.microsoft.com`，也可选 XHTTP / VLESS Encryption / 自有域名 TLS） | `443/tcp` | 延迟最低，日常主力使用 |
| **2（备用）** | **Hysteria2**（QUIC，可选 Salamander 混淆 + UDP 端口跳跃） | `443/udp`（+ 跳跃端口段） | TCP 被限速或丢包率较高时使用 |
| **3（保底 / 防封）** | **Xray Cloudflare CDN + ECH**（参考 3x-setup：Caddy + 伪装静态网站 + XHTTP + VLESS Encryption + Cloudflare ECH） | `8443/tcp`（Tunnel 模式为 `443/tcp`） | 直连 IP 或 REALITY 在当地被限速或封锁时使用 |

客户端配置文件统一导出在 `/root/proxy-configs/`：
- 单节点文件：`*-link.txt`、`*-qr.png`、`*-clash.yaml`、`*-singbox.json`（仅支持的协议）、`*-xray-client.json` / `*-official-client.yaml`、`*-info.txt`
- 汇总文件：`all-clash.yaml`（内置跨节点自动回退 `AUTO` 策略组）、`all-singbox.json`、`all-links.txt`、`all-subscription-base64.txt`

> **关于 sing-box：** 目前 `sing-box` 尚不支持 XHTTP 与 VLESS Encryption。凡是使用 XHTTP 或 VLESS Encryption 的节点（包括 Cloudflare CDN 节点），请使用 Xray 内核客户端（v2rayN、v2rayNG、Hiddify、Shadowrocket 等）或 Clash Meta / Mihomo（`*-clash.yaml`）。

## Cloudflare 配置说明（CDN + ECH 节点）

### 方式 A：Origin CA 源站证书模式（端口 `8443`，默认）

在 Cloudflare 控制台一次性完成以下设置：
1. **DNS**：为 CDN 子域名（如 `cdn.yourdomain.com`）添加 `A` 记录，指向服务器真实 IPv4，并开启 **Proxied（橙色小云朵）**。
2. **SSL/TLS → Overview**：加密模式选择 **Full (strict)**。
3. **SSL/TLS → Edge Certificates**：开启 **Always Use HTTPS** 和 **TLS 1.3**。
   - **ECH (Encrypted ClientHello)** 在 **Cloudflare 免费版默认已开启**——免费版控制台不显示该开关，也**不需要**购买 Advanced Certificate Manager (ACM)。可通过 `dig +short HTTPS cdn.yourdomain.com` 检查是否包含 `ech=...`。
4. **Network**：开启 **gRPC**（使 XHTTP 的 `stream-up` / `auto` 模式可顺利通过 Cloudflare）和 **WebSockets**。
5. **Security（非常重要，避免出现 `HTTP/2 403` / `cf-mitigated: challenge`）**：
   - **Security → Bots → Bot Fight Mode**：设为 **OFF** *（免费版的 Bot Fight Mode 会拦截 Xray 等非浏览器请求，且无法通过 WAF 规则跳过）*。
   - **Overview → Quick Actions**：确认 **Under Attack Mode** 为 **OFF**。
   - **Security → Settings**：将 **Security Level** 设为 **Essentially Off**（或 **Low**），并将 **Browser Integrity Check** 设为 **OFF**。
6. **SSL/TLS → Origin Server → Create Certificate**：密钥类型选 **ECC**，主机名填 `cdn.yourdomain.com`（或 `*.yourdomain.com`），格式选 **PEM**。将证书与私钥粘贴到脚本的 `Xray (main) → Cloudflare CDN → Origin cert/key`。

由于 `8443` 属于 Cloudflare 标准 HTTPS 端口（`443, 2053, 2083, 2087, 2096, 8443`），因此无需配置 Origin Rule。

### 方式 B：Cloudflare Zero Trust Tunnel（`cloudflared`，端口 `443`，无需开放入站端口）

在 `Xray (main) → Cloudflare CDN` 中将 **CDN mode** 切换为 **`tunnel`**：
1. 进入 **Cloudflare Zero Trust Dashboard → Networks → Tunnels → Create a tunnel → Cloudflared**，创建隧道并复制 **Tunnel Token**（以 `eyJ...` 开头）。
2. 将其粘贴到脚本的 **Tunnel token** 中（Token 以 `chmod 600` 保存在 `/etc/proxy-setup/cloudflared.env`，通过 systemd `EnvironmentFile` 加载，不会暴露在 `ps` 进程列表中）。
3. 在隧道的 **Public Hostname** 页面添加 `cdn.yourdomain.com`，Service Type 选 **`HTTP`**，URL 填 **`127.0.0.1:8088`**。
4. 在域名设置中保持 **gRPC = ON**、**Bot Fight Mode = OFF**。客户端直接通过标准 **`443`** 端口 + ECH 连接，无需 Origin CA 证书，也无需在云厂商防火墙开放任何入站端口。

### 验证 Cloudflare CDN 是否就绪
```bash
# Origin CA 模式：
curl -I https://cdn.yourdomain.com:8443/
# Zero Trust Tunnel 模式：
curl -I https://cdn.yourdomain.com/
```
看到 **`HTTP/2 200`** 且 `server: cloudflare`（无 `cf-mitigated: challenge`）即表示正常。常见报错：
- **`403` 带 `cf-mitigated: challenge`**：Bot Fight Mode、Under Attack Mode、Browser Integrity Check 或某条 WAF 规则触发了质询。
- **`1000`**：DNS `A` 记录指向了 Cloudflare IP，而非你的服务器真实 IP。
- **`525` / `526`**：Origin CA 证书不匹配，或 SSL/TLS 模式未设为 `Full (strict)`。

## 调优、WARP 与多用户管理

- **多用户与客户端配置**：可按设备或成员独立增删账号（各自独立的 Xray UUID 与 Hysteria2 `user:pass`）。每个用户的配置分别存放在 `/root/proxy-configs/users/<name>/`（默认用户同时保留在 `/root/proxy-configs/`）。
- **Xray 进阶选项**：支持分别设置 **REALITY SNI** 与 **REALITY target (`host:port`)**、**REALITY `maxTimeDiff`**（防重放时间窗口）以及 **XHTTP 随机填充 + `xmux`**（抗指纹）。
- **Hysteria2 进阶选项**：支持自有域名 **ACME (Let's Encrypt)** 正式证书（无需 `insecure=1`）、本地伪装站（`file` 模式直接托管 `/var/www/proxy-site`）、流量嗅探 **Sniffing** 以及 **ACL + WARP 分流**。
- **服务器调优**：可选是否禁用 IPv6（默认 `yes`）、自定义 CAKE 出站限速（默认 `27mbit`，也可设为 `off`）、开启 BBR 及增大 QUIC/Hysteria2 的 UDP 缓冲区。
- **WARP 出站（同时支持 Xray + Hysteria2）**：将指定域名（如 `openai.com chatgpt.com`）或全部流量（`all`）经 Cloudflare WARP 发出以更换**出口 IP**（Hysteria2 通过本机回环 SOCKS5 桥接至 Xray 的 WARP 出站）。注意：WARP 仅改变出口 IP，不改变 GFW 看到的入站特征，抗封锁请使用 Cloudflare CDN + ECH 节点。

## 服务器重装快速恢复流程

1. 重装前备份配置并下载到本地电脑：
   ```bash
   bash proxy-setup.sh backup
   # 在本地电脑执行：
   scp root@<OLD_IP>:/root/proxy-setup-backup-*.tar.gz .
   ```
2. 在新服务器上上传 `proxy-setup.sh` 和备份包后执行：
   ```bash
   bash proxy-setup.sh restore proxy-setup-backup-*.tar.gz
   ```
3. 将 Cloudflare DNS 的 `A` 记录更新为新 IP（如使用 Zero Trust Tunnel 则连 DNS 都无需修改）——手机和电脑上的 Cloudflare CDN 配置无需任何改动即可恢复使用。

## Nginx 自偷（Self-Steal，可选）

如果你有自己的域名，希望用本地 Nginx（TLS 1.3 + HTTP/2）作为 Xray REALITY 的回落目标，请参阅独立文档 **[SELF-STEAL.zh-CN.md](SELF-STEAL.zh-CN.md)**（`setup-self-steal.sh`）。

## 致谢与参考项目

本脚本基于并参考了以下开源项目：

- **Project X / Xray-core** — https://github.com/XTLS（VLESS、REALITY、XHTTP、VLESS Encryption、Xray-install）
- **Hysteria 2 / HyNetworks** — https://github.com/HyNetworks 与 https://github.com/apernet/hysteria（QUIC 代理、Salamander 混淆、端口跳跃、ACL）
- **3x-setup by Anthrop44** — https://github.com/Anthrop44/3x-setup（Cloudflare CDN + ECH + XHTTP + VLESS Encryption + Caddy 伪装站架构及优选域名参考）
- **Caddy** — https://github.com/caddyserver/caddy（TLS 终结、h2c 反向代理与静态伪装站托管）
- **Nginx** — https://nginx.org（本地 TLS 1.3 + HTTP/2 Self-Steal 伪装站点）
- **Certbot** — https://certbot.eff.org 与 **acme.sh** — https://github.com/acmesh-official/acme.sh（Let's Encrypt TLS 证书自动签发与续期）
- **Cloudflare Tunnel (`cloudflared`)** — https://github.com/cloudflare/cloudflared（Zero Trust 纯出站隧道）
- **wgcf by ViRb3** — https://github.com/ViRb3/wgcf（Cloudflare WARP WireGuard 配置生成工具）
- **Fastfetch** — https://github.com/fastfetch-cli/fastfetch（跨发行版系统信息展示工具）
- **Micro** — https://github.com/zyedidia/micro（现代化终端文本编辑器，替代 `nano`）
