# OQ-SYS-01 TLS 1.2 以上だけを受ける（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-SYS-01 画面と MCP の入口が TLS 1.2 以上だけを受け、TLS 1.0・1.1 の接続を拒否する |
| 内容（DS-14 4.4） | TLS 1.2 以上だけを受ける（TLS 1.0・1.1 の接続は拒否される）。本番環境の入口は TLS 1.3 だけを受ける。接続の試験ツールの出力で確かめる |
| 合格基準 | 1.2 未満の接続の成功が 0。本番環境では 1.3 未満の接続の成功が 0（承認した例外の入口を除く）。手順 1〜6 の期待結果をすべて満たす |
| 要求 | URS-SEC-001 |
| 対象の版 | リリース候補のタグ〈 〉、IaC のタグ〈 〉、環境〈UAT／本番〉（環境ごとに 1 枚）、画面のホスト〈 〉、MCP のホスト〈 〉（同じなら同じと書く） |
| 実施者・日時 | 氏名〈 〉、開始〈 〉、終了〈 〉 |

## 前提

- 実施者の PC に OpenSSL〈版。TLS 1.0・1.1 を送れる版〉と〈testssl.sh の版か nmap の版〉がある。OpenSSL が既定で TLS 1.0・1.1 を送らないときは、`-cipher 'DEFAULT:@SECLEVEL=0'` を付ける（付けたことを特記に書く）。
- 通信は TLS 1.2 以上（ALB・RDS・内部の HTTPS。基本設計 9 章、URS-SEC-001）。RDS の側（`rds.force_ssl`・`ssl_min_protocol_version`）は OQ-SYS-04 の手順 1 で確かめる。
- **本番環境の入口は TLS 1.3 だけ**（基本設計 3.5.1）。例外の施設のための 1.2 の入口があるときは、承認の記録〈番号〉を特記に書き、その入口は UAT の期待結果で別の 1 枚に確かめる。
- 本番環境の入口はクライアント証明書を求める。手順 2〜5 では、`openssl s_client` に `-cert 〈確かめ用の端末の証明書〉 -key 〈鍵〉` を付ける（付けないと、TLS の版でなく証明書がないために断られ、確かめにならない）。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | `aws elbv2 describe-listeners --load-balancer-arn 〈ALB〉 --query "Listeners[].[Port,Protocol,SslPolicy]"` | 443 の HTTPS のリスナーの `SslPolicy` が UAT は TLS 1.2 以上だけの方針〈例: `ELBSecurityPolicy-TLS13-1-2-2021-06`〉、本番環境は TLS 1.3 だけの方針〈例: `ELBSecurityPolicy-TLS13-1-3-2021-06`〉。80 は HTTPS への転送だけ | | | |
| 2 | 画面のホストで `openssl s_client -connect 〈ホスト〉:443 -servername 〈ホスト〉 -tls1 < /dev/null` と `-tls1_1` を流す | どちらもハンドシェイクが失敗する（`handshake failure`・`no protocols available` など。`Protocol` に TLSv1・TLSv1.1 が出ない） | | | |
| 3 | 同じホストで `-tls1_2` と `-tls1_3` を流す | UAT はどちらも接続でき、`Protocol` が TLSv1.2・TLSv1.3。本番環境は `-tls1_2` がハンドシェイクで失敗し、`-tls1_3` だけが接続できる。接続できたときは、証明書が〈ホスト〉のもので検証に合格（`Verify return code: 0 (ok)`） | | | |
| 4 | MCP のホストで手順 2・3 を流す（画面と同じホストなら「手順 2・3 と同じ」と書く） | 手順 2・3 と同じ | | | |
| 5 | 〈`testssl.sh --protocols --server-defaults https://〈ホスト〉/`（か `nmap --script ssl-enum-ciphers -p 443 〈ホスト〉`）〉を流す | SSLv2・SSLv3・TLS 1.0・TLS 1.1 が「not offered」、TLS 1.2・TLS 1.3 だけが「offered」。本番環境は TLS 1.2 も「not offered」 | | | |
| 6 | `curl -sI http://〈ホスト〉/` を流す | 301 か 302 で `Location` が `https://〈ホスト〉/`（平文の HTTP で画面を返さない） | | | |

## 試行

- AWS の構成の前のため、まだ試していない（開発の PC のサーバーは TLS を使わない）。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| 1 | `OQ-SYS-01_01_listeners.json` | | ALB のリスナー |
| 2 | `OQ-SYS-01_02_old_tls.txt` | | TLS 1.0・1.1 の拒否 |
| 3 | `OQ-SYS-01_03_new_tls.txt` | | TLS 1.2・1.3 の接続（本番環境は 1.2 の拒否） |
| 4 | `OQ-SYS-01_04_mcp.txt` | | MCP のホスト |
| 5 | `OQ-SYS-01_05_scan.txt` | | 試験ツールの出力 |
| 6 | `OQ-SYS-01_06_http.txt` | | HTTP の転送 |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
