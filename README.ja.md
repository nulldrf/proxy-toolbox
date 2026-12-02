[English](README.md) | **日本語** | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md)

# proxy-setup

Ubuntu 22.04 / 24.04 / 26.04 および Debian 12 / 13 向けのオールインワン対話型セットアップスクリプトです。サーバーの再構築を素早く行えるほか、特定のプロトコルが帯域制限やブロックを受けた際に切り替えられる多段フォールバック構成に対応しています。

> **注意:** 現時点では **Docker コンテナ内での実行には非対応** です（`systemd` および `sysctl` / CAKE / `iptables` 用のホストカーネル権限が必要なため）。VPS ホスト上で他の Docker コンテナと併用すること自体は、ポートが競合しない限り問題ありません。

## クイックスタート

GitHub からダウンロードして root 権限で実行します（`nulldrf/proxy-toolbox` はご自身のリポジトリに置き換えてください）。

```bash
sudo -i

# 方法 1: git clone（全スクリプト・ドキュメントを一括取得）
git clone https://github.com/nulldrf/proxy-toolbox.git && cd proxy-toolbox
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh

# 方法 2: curl のみ（git 未導入環境向け）
mkdir -p ~/proxy-setup && cd ~/proxy-setup
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/proxy-setup.sh
curl -fsSLO https://raw.githubusercontent.com/nulldrf/proxy-toolbox/main/setup-self-steal.sh
chmod +x proxy-setup.sh setup-self-steal.sh
bash proxy-setup.sh
```

- **初回実行時**は自動的に `apt-get update && full-upgrade` を実行し、必要なツールを最新化します（再構築直後の VPS で古いパッケージのままになるのを防ぎます）。
- **操作方法**: `↑`/`↓`（または `w`/`s`、`k`/`j`）で移動、`1`–`9` でジャンプ、`Enter` で決定、`q`/`Esc` で戻る。

### CLI ショートカット

```bash
bash proxy-setup.sh            # 対話メニューを起動
bash proxy-setup.sh update     # OS パッケージ + Xray + Hysteria2 を更新（fastfetch / micro の導入も選択可）
bash proxy-setup.sh fastfetch  # fastfetch をインストール / 更新（各種 Linux ディストリビューション対応）
bash proxy-setup.sh micro      # micro エディタをインストール / 更新（nano の代替）
bash proxy-setup.sh show       # 保存済みのクライアント設定と QR コードをすべて表示
bash proxy-setup.sh backup     # 認証情報と証明書を /root/proxy-setup-backup-*.tar.gz にバックアップ
bash proxy-setup.sh restore F  # 再構築後のサーバーでバックアップ F から全設定を復元・再導入
```

## 推奨の 3 層フォールバック構成（1 台のサーバーで併用可能）

以下の 3 つのプロファイルはポートが競合しないため、同一サーバー上で同時に稼働できます。

| 優先度 | プロファイル | ポート | 用途 |
|---|---|---|---|
| **1（メイン）** | **Xray Direct**（VLESS + REALITY + Vision、デフォルト SNI `www.microsoft.com`。XHTTP / VLESS Encryption / 独自ドメイン TLS も選択可） | `443/tcp` | 低遅延で普段使いに最適 |
| **2（バックアップ）** | **Hysteria2**（QUIC、オプションで Salamander 難読化 + UDP ポートホッピング対応） | `443/udp`（+ ホップ範囲） | TCP が帯域制限される場合やパケットロスが多い環境向け |
| **3（非常用 / ブロック回避）** | **Xray Cloudflare CDN + ECH**（3x-setup 構成: Caddy + 偽装静的サイト + XHTTP + VLESS Encryption + Cloudflare ECH） | `8443/tcp`（Tunnel 時は `443/tcp`） | 直接 IP や REALITY が制限・ブロックされた地域向け |

クライアント設定は `/root/proxy-configs/` に出力されます。
- プロファイル別: `*-link.txt`、`*-qr.png`、`*-clash.yaml`、`*-singbox.json`（対応プロトコルのみ）、`*-xray-client.json` / `*-official-client.yaml`、`*-info.txt`
- 統合ファイル: `all-clash.yaml`（全プロファイル間の自動フォールバック `AUTO` グループ付き）、`all-singbox.json`、`all-links.txt`、`all-subscription-base64.txt`

> **sing-box に関する注意:** 現時点で `sing-box` は XHTTP および VLESS Encryption に未対応です。XHTTP / VLESS Encryption を使用するプロファイル（Cloudflare CDN プロファイルを含む）は、Xray 系クライアント（v2rayN、v2rayNG、Hiddify、Shadowrocket など）または Clash Meta / Mihomo（`*-clash.yaml`）をご利用ください。

## Cloudflare の設定（CDN + ECH プロファイル向け）

### 方式 A: Origin CA 証明書モード（ポート `8443`、デフォルト）

Cloudflare ダッシュボードで以下を一度だけ設定します。
1. **DNS**: CDN 用サブドメイン（例: `cdn.yourdomain.com`）の `A` レコードを作成し、サーバーの実際の IPv4 を指定して **Proxied（オレンジの雲）** を有効にします。
2. **SSL/TLS → Overview**: 暗号化モードを **Full (strict)** に設定します。
3. **SSL/TLS → Edge Certificates**: **Always Use HTTPS** と **TLS 1.3** をオンにします。
   - **ECH (Encrypted ClientHello)** は **Cloudflare Free プランでデフォルト有効** です。Free プランのダッシュボードにはトグルが表示されず、Advanced Certificate Manager (ACM) の契約も不要です。`dig +short HTTPS cdn.yourdomain.com` の出力に `ech=...` が含まれていれば有効です。
4. **Network**: **gRPC**（XHTTP の `stream-up` / `auto` を Cloudflare 経由で通すために必要）と **WebSockets** をオンにします。
5. **Security（重要 — `HTTP/2 403` / `cf-mitigated: challenge` 回避のため）**:
   - **Security → Bots → Bot Fight Mode**: **OFF** *(Free プランでは Xray のような非ブラウザ通信がブロックされ、WAF ルールでスキップできません)*。
   - **Overview → Quick Actions**: **Under Attack Mode** が **OFF** であることを確認します。
   - **Security → Settings**: **Security Level** を **Essentially Off**（または **Low**）にし、**Browser Integrity Check** を **OFF** にします。
6. **SSL/TLS → Origin Server → Create Certificate**: 鍵タイプ **ECC**、ホスト名に `cdn.yourdomain.com`（または `*.yourdomain.com`）、形式 **PEM** で発行し、証明書と秘密鍵をスクリプトの `Xray (main) → Cloudflare CDN → Origin cert/key` に貼り付けます。

ポート `8443` は Cloudflare 標準の HTTPS ポート（`443, 2053, 2083, 2087, 2096, 8443`）のため、Origin Rule の作成は不要です。

### 方式 B: Cloudflare Zero Trust Tunnel（`cloudflared`、ポート `443`、ポート開放不要）

`Xray (main) → Cloudflare CDN` で **CDN mode** を **`tunnel`** に切り替えます。
1. **Cloudflare Zero Trust Dashboard → Networks → Tunnels → Create a tunnel → Cloudflared** でトンネルを作成し、**Tunnel Token**（`eyJ...`）をコピーします。
2. スクリプトの **Tunnel token** に貼り付けます（トークンは `/etc/proxy-setup/cloudflared.env` に `chmod 600` で保存され、`EnvironmentFile` 経由で読み込まれるため `ps` に露出しません）。
3. トンネルの **Public Hostname** タブで `cdn.yourdomain.com` を追加し、Service Type を **`HTTP`**、URL を **`127.0.0.1:8088`** に設定します。
4. Cloudflare 側で **gRPC = ON**、**Bot Fight Mode = OFF** にしておきます。クライアントは標準ポート **`443`** + ECH で接続でき、Origin CA 証明書もクラウドファイアウォールでのインバウンド開放も不要です。

### 疎通確認
```bash
# Origin CA モードの場合:
curl -I https://cdn.yourdomain.com:8443/
# Zero Trust Tunnel モードの場合:
curl -I https://cdn.yourdomain.com/
```
`server: cloudflare` かつ **`HTTP/2 200`** が返れば準備完了です（`cf-mitigated: challenge` が出ないこと）。よくあるエラー:
- **`403`（`cf-mitigated: challenge`）**: Bot Fight Mode / Under Attack Mode / Browser Integrity Check / WAF ルールがチャレンジを返しています。
- **`1000`**: DNS の `A` レコードがサーバーの実 IP ではなく Cloudflare IP を指しています。
- **`525` / `526`**: Origin CA 証明書の不一致、または SSL/TLS モードが `Full (strict)` になっていません。

## チューニング・WARP・マルチユーザー

- **ユーザー管理とクライアント設定**: デバイス・利用者ごとに個別のアカウント（Xray の UUID と Hysteria2 の `user:pass`）を追加・削除できます。各ユーザーの設定は `/root/proxy-configs/users/<name>/` に出力されます（デフォルトユーザーの設定は `/root/proxy-configs/` にも維持されます）。
- **Xray 拡張オプション**: **REALITY SNI** と **REALITY target (`host:port`)** の個別設定、**REALITY `maxTimeDiff`**（リプレイ対策）、**XHTTP ランダムパディング + `xmux`**（フィンガープリント対策）に対応。
- **Hysteria2 拡張オプション**: 独自ドメインによる **ACME (Let's Encrypt)** 正式証明書（`insecure=1` 不要）、ローカル偽装サイト配信（`file` モードで `/var/www/proxy-site` を配信）、プロトコル **Sniffing**、**ACL + WARP ルーティング** に対応。
- **サーバーチューニング**: IPv6 無効化のオン/オフ（デフォルト `yes`）、CAKE による送信帯域上限の調整（デフォルト `27mbit`、`off` も可）、BBR と QUIC/Hysteria2 向け UDP バッファ拡大に対応。
- **WARP アウトバウンド（Xray + Hysteria2）**: 指定ドメイン（例: `openai.com chatgpt.com`）または全通信（`all`）を Cloudflare WARP 経由で外部へ出力し、**出口 IP** を変更します（Hysteria2 もローカル SOCKS5 ブリッジ経由で連携）。※GFW 対策には Cloudflare CDN + ECH プロファイルを使用してください。

## サーバー再構築時の高速リカバリ手順

1. 再構築前にバックアップを作成して手元の PC に退避します。
   ```bash
   bash proxy-setup.sh backup
   # PC 側で実行:
   scp root@<OLD_IP>:/root/proxy-setup-backup-*.tar.gz .
   ```
2. 新しいサーバーに `proxy-setup.sh` とバックアップをアップロードし、復元を実行します。
   ```bash
   bash proxy-setup.sh restore proxy-setup-backup-*.tar.gz
   ```
3. Cloudflare DNS の `A` レコードを新しい IP に更新します（Zero Trust Tunnel を利用している場合は更新すら不要です）。クライアント側の Cloudflare CDN 設定はそのまま使い続けられます。

## Nginx Self-Steal（オプション）

独自ドメインとローカル Nginx（TLS 1.3 + HTTP/2）を Xray REALITY のフォールバック先として使う場合は、専用ガイド **[SELF-STEAL.ja.md](SELF-STEAL.ja.md)**（`setup-self-steal.sh`）をご覧ください。

## クレジット・参考プロジェクト

本スクリプトは以下のオープンソースプロジェクトを基盤・参考にしています。

- **Project X / Xray-core** — https://github.com/XTLS (VLESS, REALITY, XHTTP, VLESS Encryption, Xray-install)
- **Hysteria 2 / HyNetworks** — https://github.com/HyNetworks および https://github.com/apernet/hysteria (QUIC プロキシ, Salamander 難読化, ポートホッピング, ACL)
- **3x-setup by Anthrop44** — https://github.com/Anthrop44/3x-setup (Cloudflare CDN + ECH + XHTTP + VLESS Encryption + Caddy 偽装サイト構成および最適化ドメインの参考)
- **Caddy** — https://github.com/caddyserver/caddy (TLS 終端, h2c リバースプロキシ, 静的偽装サイト配信)
- **Nginx** — https://nginx.org (ローカル TLS 1.3 + HTTP/2 Self-Steal 用 Web サーバー)
- **Certbot** — https://certbot.eff.org & **acme.sh** — https://github.com/acmesh-official/acme.sh (Let's Encrypt TLS 証明書自動取得)
- **Cloudflare Tunnel (`cloudflared`)** — https://github.com/cloudflare/cloudflared (Zero Trust アウトバウンド専用トンネル)
- **wgcf by ViRb3** — https://github.com/ViRb3/wgcf (Cloudflare WARP 用 WireGuard プロファイル生成)
- **Fastfetch** — https://github.com/fastfetch-cli/fastfetch (クロスディストロ対応システム情報ツール)
- **Micro** — https://github.com/zyedidia/micro (`nano` の代替となるモダンなターミナルエディタ)
