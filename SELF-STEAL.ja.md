[English](SELF-STEAL.md) | **日本語** | [简体中文](SELF-STEAL.zh-CN.md) | [繁體中文](SELF-STEAL.zh-TW.md)

# Nginx Self-Steal ガイド（Xray REALITY 向け）

独自ドメインをお持ちの場合、`setup-self-steal.sh` を使うことで、外部ドメイン（`www.microsoft.com` など）を借用する代わりに、ポート `443` の Xray REALITY のフォールバック先を自前のローカル Nginx HTTPS サイトにできます。

## 事前準備

1. **独自ドメインを用意する**（例: `site.yourdomain.com`）。
2. **DNS `A` レコードを設定する**: `site.yourdomain.com` が VPS の実際のグローバル IPv4 を直接指すようにします。
   - Cloudflare を利用している場合は、必ず **DNS-only（グレーの雲）** にしてください。オレンジの雲（Proxied）のままだと REALITY Self-Steal と Certbot HTTP-01 の両方が失敗します。
3. **クラウドファイアウォール / Security Group**（Azure、AWS、Oracle、Vultr など）:
   - インバウンドの **TCP `80`** と **TCP `443`** を許可してください（`80` は Certbot HTTP-01 の証明書取得・更新に使用します。`acme-cf` DNS-01 モードを使う場合は `80` の開放は不要です）。

## クイックスタート

`setup-self-steal.sh` を `proxy-setup.sh` と同じディレクトリに配置し、root で実行します（`proxy-setup.sh` の `Xray (main) → Self-steal (Nginx)` メニューからも操作できます）。

```bash
chmod +x setup-self-steal.sh
bash setup-self-steal.sh init     # /etc/proxy-setup/self-steal.conf を作成して編集
bash setup-self-steal.sh apply    # nginx + certbot 導入、証明書取得、Nginx と Xray へ反映
bash setup-self-steal.sh status   # nginx・Xray の状態と :443 の TLS 1.3 + HTTP/2 ハンドシェイクを確認
```

## 設定項目（`/etc/proxy-setup/self-steal.conf`）

| 項目 | デフォルト | 説明 |
|---|---|---|
| `SS_DOMAIN` | *（必須）* | この VPS を直接指す DNS-only（グレーの雲）のドメイン |
| `SS_EMAIL` | `""` | Let's Encrypt の期限通知用メールアドレス（任意） |
| `SS_SITE_DIR` | `/var/www/self-steal` | 静的サイトの配置先（自前の `index.html` や素材を配置可能） |
| `SS_LISTEN` | `127.0.0.1:8444` | Nginx の待受先兼 Xray REALITY のフォールバック先（`unix:/dev/shm/nginx.sock` も指定可） |
| `SS_KEEP_PORT80` | `yes` | HTTP→HTTPS リダイレクトおよび certbot 自動更新用に `:80` を開けておくか（`no` で `:80` なし） |
| `SS_CERT_MODE` | `certbot` | `certbot`（`python3-certbot-nginx` による HTTP-01）、`acme-cf`（`acme.sh` + Cloudflare DNS-01、80 番不要）、`manual`（既存証明書） |
| `SS_CF_TOKEN` | `""` | Cloudflare API トークン（`Zone:DNS:Edit`、`acme-cf` 時のみ必要） |
| `SS_CERT_FILE` / `SS_KEY_FILE` | `""` | 既存の `fullchain.pem` と `privkey.pem` のパス（`manual` 時のみ必要） |
| `SS_XVER` | `0` | `0` = 標準 HTTPS、`1` = PROXY protocol v1（Nginx のログにクライアントの実 IP を記録） |

## `apply` 実行時の自動処理内容

1. **DNS チェック**: ドメインがこの VPS の IPv4 に直接解決されるか確認します（Cloudflare オレンジの雲が残っていれば警告・停止します）。
2. **ポート競合チェック**:
   - Certbot 実行中に `xray` または `caddy` が `80`/`443` を使っていれば一時停止し、失敗した場合は自動で復旧します。
   - `SS_LISTEN`（デフォルト `8444`）が別プロセスと競合していないか確認し、競合時は該当プロセス名を表示します。
3. **パッケージ導入**: `nginx`、`certbot`、`python3-certbot-nginx` をインストールし、`/etc/nginx/sites-enabled/default` を削除します。
4. **サイトの用意**: `SS_SITE_DIR/index.html` が未作成、または Nginx の初期ページ（`"Welcome to nginx!"`）のままの場合はシンプルな初期ページを自動生成します。ご自身で配置したファイルは上書きしません。
5. **TLS 証明書の取得と検証**: `certbot certonly --nginx -d <domain>`（自動リロードフック付き）を実行し、`fullchain.pem` と `privkey.pem` の両方が正常に存在・有効であることを検証します。
6. **Nginx 設定の生成**: `/etc/nginx/sites-available/<yourdomain>` を作成し、Nginx のバージョンに応じて HTTP/2 構文を自動切替します。
   - Nginx `< 1.25.1`（Ubuntu 22.04 / Debian 12）: `listen 127.0.0.1:8444 ssl http2;`
   - Nginx `>= 1.25.1`（Ubuntu 24.04 / 26.04 / Debian 13）: `listen 127.0.0.1:8444 ssl;` + `http2 on;`
   - `TLSv1.2 TLSv1.3`、`X25519:prime256v1`、`ssl_prefer_server_ciphers off;` を設定します。
7. **設定テストと反映**: `nginx -t` で検証後、稼働中なら `reload`、停止中なら `restart` します。
8. **Xray への反映**: Xray Direct REALITY の `SNI = SS_DOMAIN`、`target = SS_LISTEN`、`xver = SS_XVER` を更新して再起動し、クライアント設定と QR コードを再生成します。

## トラブルシューティング

途中で失敗した場合は、停止したステップ名と対処ヒントを表示し、一時停止したサービスも自動復旧します。
- **`dns`**: ドメインが VPS の IP を指していません。DNS 反映を待つか、Cloudflare をグレーの雲に切り替えてください。
- **`ports`**: 別のサービスが `80` / `443` / `SS_LISTEN` を占有しています。該当プロセスを止めるか、`/etc/proxy-setup/self-steal.conf` の `SS_LISTEN` を別ポートに変更してください。
- **`certbot`**: VPS プロバイダのファイアウォール（Azure NSG / AWS Security Group など）で TCP `80` と `443` が開放されているか、DNS がグレーの雲になっているか確認してください。
- **`nginx`**: `nginx -t` および `journalctl -u nginx -n 30` で詳細を確認してください。
- **`xray`**: `xray run -test -config /usr/local/etc/xray/config.json` で設定エラーを確認してください。

Nginx Self-Steal を解除する場合（サイト内のファイルは削除されません）:
```bash
bash setup-self-steal.sh remove
```
