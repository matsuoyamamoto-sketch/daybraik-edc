# MCP サーバの試作

EDC の MCP サーバについて、Rails（Doorkeeper と mcp gem）で実装する前にプロトコルの挙動を確かめるための試作です。**本番用ではありません。** 架空データだけを使います。

## 確かめること

1. Claude Code が、事前登録の公開クライアントと PKCE（S256）で EDC の OAuth にログインできるか。
2. 保護リソースのメタデータ（RFC 9728）と認可サーバのメタデータ（RFC 8414）から、認可サーバを見つけられるか。
3. `mcp/schema/generated/tools.uat.json` をそのまま `tools/list` で返して、Claude Code が受け付けるか。
4. 読み取りの 4 ツール（`whoami`・`study_list`・`subject_list`・`form_data_get`）が `outputSchema` どおりに返り、臨床データが AI ビュー変換（`mcp/tools/ai_view.py`）を通って実日付を含まないか。

**結果（2026-12-02、Claude Code 2.1.334）:** 1〜4 すべて確認できました。詳細は基本設計書 12 章の決定事項 9 と、MCP 設計書 10 章にあります。

## 試作で省いたもの

- 多要素認証、データベース、監査証跡は実装していません。
- トークンはメモリ上に置くので、再起動すると失効します。
- サーバは 127.0.0.1 だけで待ち受けます。
- 実装したツールは読み取りの 4 つだけです。他のツールは `tools/list` には出ますが、呼ぶと `NOT_IMPLEMENTED` を返します。

## ファイル

| ファイル | 内容 |
|---|---|
| `server.py` | 試作サーバ。OAuth（認可コードと PKCE、リフレッシュトークンの回転）、MCP（Streamable HTTP の JSON 応答）、読み取りの 4 ツール |
| `fixtures.yaml` | 架空のクライアント、ユーザー、試験（EX-001）、症例データ。**テスト用のログイン ID とパスワードはこのファイルにあります** |
| `test_prototype.py` | 自動テスト（約 50 項目）。空いているポートでサーバを起動し、HTTP で確かめます |
| `.local/` | 実行ログ（`oauth.jsonl`・`rpc.jsonl`・`access.jsonl`）。Git には入れません。トークン、認可コード、パスワードの値は記録しません |

必要なもの: Python 3（3.14 で確認）、`pyyaml`、`jsonschema`。

## 自動テスト

```powershell
python mcp\prototype\test_prototype.py
```

最後に「結果: すべて合格」と出れば成功です。

## Claude Code から接続する

**1. サーバを起動します（リポジトリの直下で実行）。**

```powershell
python mcp\prototype\server.py --port 8765
```

**2. 作業用のフォルダで、Claude Code にサーバを登録します。**

```powershell
claude mcp add --transport http --scope local --client-id edc-claude-code-uat --callback-port 53682 edc-proto http://127.0.0.1:8765/mcp
```

クライアント ID とリダイレクト先（`http://localhost:53682/callback`）は、`fixtures.yaml` に登録したものと一致させます。

**3. ログインします。** 対話できる端末で実行してください。バックグラウンドでは失敗します。

```powershell
claude mcp login edc-proto
```

ブラウザでログイン画面が開いたら、`fixtures.yaml` のテスト用ユーザー（DM 役の `dm.test`、モニター役の `monitor.test`）でログインします。ブラウザが開かないときは `--no-browser` を付け、表示された URL を開きます。

**4. 確認します。**

```powershell
claude mcp get edc-proto
```

`Status: Connected` と表示されれば接続できています。その後、Claude Code に「edc-proto の whoami を呼んで」などと頼みます。

**5. PKCE の結果を見ます。** `.local\oauth.jsonl` のトークン発行の行が `"pkce": "S256 ok"` になっていることを確かめます。

**6. 片付けます。**

```powershell
claude mcp remove edc-proto -s local
```

その後、サーバを Ctrl+C で止めます。

## 試作で分かった注意点（Rails の実装に反映する）

- **ログイン画面の CSP:** `form-action` に、登録済みのリダイレクト先のオリジン（`http://localhost:53682`）を入れます。`'self'` だけだと、ログイン後に Claude Code へ戻るリダイレクトをブラウザが止めます。
- **固定ポート:** 53682 に決めました。rclone の認可も同じポートを使うため、両方を同時に実行したときだけ競合します。
- **ツールの応答:** `content` には要約文と JSON 文字列を入れ、`structuredContent` も返します。Claude Code はどちらも受け取りました。
