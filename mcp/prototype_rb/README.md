# MCP サーバの Ruby 試作（公式 Ruby SDK の評価・DS-08）

本番の EDC（Rails 8）で MCP サーバを公式 Ruby SDK（mcp gem）の上に作れるかを確かめるための試作です。
Python 試作（`mcp/prototype/`）の 4 ツールと同じ動きを、同じ架空データ（`mcp/prototype/fixtures.yaml`）で再現しています。

| ファイル | 内容 |
|---|---|
| `lib/ai_view.rb` | AI ビュー変換（相対日・伏せ字・マスク・選択肢）。Python の `mcp/tools/ai_view.py` の移植 |
| `lib/yaml_data.rb` | YAML の読み込み（日付を文字列のまま扱う） |
| `lib/edc_mcp.rb` | サーバ本体（SDK の組み立て、トークンの確認、ツールの振り分け、ログ） |
| `server.rb` | 起動（127.0.0.1 のみ） |
| `test_ai_view.rb` | AI ビュー変換のテスト（`mcp/tests/ai_view_cases.yaml`。Python と共通のテストベクトル） |
| `test_server.rb` | サーバの自動テスト（HTTP でクライアントの動きを再現） |

## 動かし方

Ruby 4.0 と gem（mcp・json_schemer・rack・rackup・webrick）が必要です。評価に使った Ruby と gem は評価後に削除しました。

```sh
ruby mcp/prototype_rb/test_ai_view.rb
ruby mcp/prototype_rb/test_server.rb
ruby mcp/prototype_rb/server.rb --port 8766 --daily-warn 500
```

認可サーバ（ログイン・PKCE・トークン発行）は作っていません。本番では Doorkeeper が受け持つためです（DS-02）。
起動時に利用者ごとのテスト用トークンを作り、`.local/tokens.json` にだけ書きます（15 分で失効）。

## 評価の結果（2026-12-03）

評価環境: Ruby 4.0.10（x64-mingw-ucrt）、mcp 1.12.0、json_schemer 2.5.0、rack 3.2.9、webrick 1.9.2。

| テスト | 結果 |
|---|---|
| `test_ai_view.rb`（Python と共通のテストベクトル） | 49 件すべて合格。Python 版と同じ結果 |
| `test_server.rb` | 44 項目すべて合格 |

`test_server.rb` で確かめたこと:

- 保護リソースのメタデータ（RFC 9728）、トークンなし・無効なトークンの 401 と `WWW-Authenticate`（`resource_metadata`、`invalid_token`）、Host の確認（403）
- initialize（プロトコル版の取り決め）、通知に 202、ステートレス（`Mcp-Session-Id` を出さない）
- tools/list を利用者のスコープと権限で絞る（DM 27 ツール、モニターには臨床データと構築系のツールが出ない）。見えないツールを呼ぶと JSON-RPC エラー（-32602）
- 4 ツールの結果が Python 試作と同じ（AI ビュー、ページング、cursor の取り違え、未解決クエリ）。出力は SDK が outputSchema で検証済み
- エラーの形（MCP 設計書 5.1）: INVALID_INPUT（箇所付き）、FILTER_REQUIRED、NOT_FOUND、NOT_IMPLEMENTED に `request_id` を付けて返す
- アクセスログ、1 日に読んだ症例数の警告（目安を超えたら 1 回だけ記録し、止めない）、ログにトークンや臨床データが残らない

### SDK に任せられたもの

| 機能 | SDK の部品 | 評価 |
|---|---|---|
| Streamable HTTP・JSON-RPC | `StreamableHTTPTransport`（Rack アプリ） | Rails の routes に mount できる。`stateless: true` でセッションを持たない（ALB の後ろで複数台にしやすい） |
| プロトコル版 | `Server` | 2024-11-05〜2026-07-28 を取り決める（2026-07-28 のステートレスな流れにも対応） |
| Bearer トークン・401 | `token_verifier:`、`TokenVerifier#verify` | Doorkeeper の表を引く実装に差し替えるだけでよい。期限切れも `InvalidTokenError` で返せる |
| 保護リソースのメタデータ | `ProtectedResourceMetadata`、`ProtectedResourceMetadataMiddleware` | RFC 9728 の形で出す。http は localhost だけ許す（本番は https） |
| Host・Origin の確認 | `allowed_hosts:`、`dns_rebinding_protection` | 既定で有効 |
| 利用者ごとのツール一覧 | `tools_list_handler`（`server_context.auth_info`） | tools/list と tools/call の両方がこの一覧で決まるため、見えないツールは呼べない |
| 出力スキーマの検証 | `validate_tool_call_results: true` | 定義と実装のずれを見逃さない |
| 呼び出しの記録 | `instrumentation_callback` | メソッド・ツール名・所要時間。引数は入らない |

### EDC 側で持つもの（SDK に頼らない）

| 機能 | 理由 |
|---|---|
| 入力の検査 | SDK の既定の検査は「Missing required arguments」などの文面だけを返し、MCP 設計書 5.1 の形（`error.code`・`request_id`・箇所）にならない。`MCP::Tool::InputSchema` の子クラスで SDK の検査を止め、json_schemer で検査して INVALID_INPUT を返す（tools/list に出るスキーマは変わらない） |
| ツールごとのスコープ・権限、試験の範囲 | EDC の権限（DS-02）と RLS（DS-01）に合わせるため |
| AI ビュー・ページング・アクセスログ・流量制限・1 日の読み取り数 | EDC の業務ルール |
| 認可サーバ | Doorkeeper（DS-02） |

### 気づいた点（本実装で対応する）

1. **存在しないツールの呼び出しが `exception_reporter` に ERROR で届く**（`RequestHandlerError: Tool not found`）。利用者の誤りでありサーバの障害ではないため、本実装では `RequestHandlerError` を WARN に落として障害の通知（CloudWatch アラーム）に入れない。
2. **SDK の版を固定する。** mcp gem は 1.x で更新が速い。`Gemfile.lock` で固定し、上げるときは `test_server.rb` に当たるテスト（RSpec）と `ai_view_cases.yaml` を通してから上げる。`InputSchema` の子クラスは SDK の内部メソッドを上書きしているため、上げるたびに確かめる。
3. **引数は記号のキーで渡る。** 検査とツール本体の前に文字列のキーに戻す（JSON と同じ形で扱う）。
4. **メタデータの応答に charset がない**（`application/json`）。JSON は UTF-8 と決まっているため問題ないが、Windows PowerShell 5.1 の `Invoke-WebRequest` では日本語が化けて見える。
5. **1 日の読み取り数の数え方。** この試作は `subject_list` の症例も数えている。設計（DS-08 決定 8）では値を返すツール（`form_data_get`・`data_listing`）だけを数え、記録と警告は DB の関数 `mcp_record_read` が行う。試作は評価用のため直していない。

## 判定

**本番の MCP サーバは公式 Ruby SDK（mcp gem）の上に作る。** 通信・認証・メタデータ・ツール一覧の絞り込みは SDK の部品で足り、
EDC 固有の部分（入力の検査とエラーの形、権限、AI ビュー、ログ）は SDK の外に置けることを確かめた。Python 試作と同じテストが通り、
AI ビュー変換も共通のテストベクトルで同じ結果になった。

実際のクライアント（Claude Code）からの接続はこの Ruby 試作では確かめていない。本実装の UAT 環境で、Doorkeeper の認可と合わせて確かめる。
