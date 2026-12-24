# OQ-IDN-03 最低版の Claude Code での OAuth（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-IDN-03 最低版の Claude Code での、ログイン・ツールの呼び出し・リフレッシュ・失効の後の再ログイン |
| 内容（DS-14 4.4） | 最低版（2.1.231）の Claude Code で、ログイン、ツールの呼び出し、リフレッシュ、失効の後の再ログインを行う（DS-02・DS-08 の実機の確認） |
| 合格基準 | すべてできる（手順 1〜11 の期待結果をすべて満たす） |
| 要求 | URS-MCP-001 |
| 対象の版 | リリース候補のタグ〈 〉、環境 UAT、Claude Code の版 2.1.231、PC の OS〈 〉、ブラウザ〈 〉 |
| 実施者・日時 | 氏名〈 〉、開始〈 〉、終了〈 〉 |

## 前提

- PC に Claude Code 2.1.231（最低版。2.1.229 はリダイレクト URI が `127.0.0.1` になる不具合がある。MCP 設計書 10 章）を入れた。ほかの版で `edc-uat` を登録していない。
- UAT の画面の URL〈`https://〈UAT のホスト名〉`〉、MCP の URL〈`https://〈UAT のホスト名〉/mcp`〉。UAT に Claude Code 用の OAuth クライアント `claude-code`（リダイレクト URI `http://localhost/callback`。ポートは問わない）が登録済み。
- 実施者は UAT の有効なアカウント（多要素認証を登録済み）を持ち、架空の試験〈試験 OID〉で MCP を使えるロール（DM。`spec.define` を持つ）を持つ。
- 手順 6 で 15 分（アクセストークンの有効期間。DS-02 2 章）以上待つ。手順 1〜9 は 1 日のうちに行う（リフレッシュトークンは最後の発行から 24 時間で切れる）。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | ターミナルで `claude --version` を実行する | `2.1.231` | | | |
| 2 | UAT の画面の「Claude Code を開く」の窓（又は「MCP の接続」）で登録のコマンドを見て、UAT 用の作業フォルダをターミナルで開き、同じコマンド `claude mcp add --transport http --scope local --client-id claude-code edc-uat 〈MCP の URL〉` を実行する | 名前 `edc-uat` で、そのフォルダだけに登録される。画面のコマンドと同じ | | | |
| 3 | `claude mcp login edc-uat` を実行し、開いたブラウザでログイン ID・パスワード・確認コードを入れる | ログインの後に同意の画面が出て、クライアント名「Claude Code」・範囲（スコープ）・環境名（UAT）が出る | | | |
| 4 | 同意の画面で許可する。続けて `claude mcp list` を実行する | ブラウザが Claude Code に戻り、ターミナルにログインできた旨が出る。`edc-uat` が接続済み | | | |
| 5 | 手順 2 のフォルダで Claude Code を起動し、「edc-uat の whoami を呼んで」「edc-uat の study_list を呼んで」と頼む | `whoami` が実施者のログイン ID を返す。`study_list` に〈試験 OID〉がある | | | |
| 6 | UAT の画面で、利用者のメニューの「MCP の接続」を開く | 「接続中のアプリ」に「Claude Code」の行が 1 つあり、許可した日時〈 〉と、失効の予定（許可から 7 日後）と範囲が出る | | | |
| 7 | 手順 5 から 15 分以上待ち、Claude Code で「edc-uat の whoami をもう一度呼んで」と頼む。続けて「接続中のアプリ」を開き直す | ログインし直さずに `whoami` が答える（リフレッシュトークンで新しいアクセストークンを得た）。「接続中のアプリ」の行は 1 つのまま、許可した日時は手順 6 と同じ | | | |
| 8 | 「接続中のアプリ」で「Claude Code」の行の「失効させる」を押す | 「接続を失効させました。」と出て、行がなくなる（「接続中のアプリはありません。」） | | | |
| 9 | Claude Code で「edc-uat の whoami を呼んで」と頼む | ツールが使えない（認証の誤り。Claude Code が `edc-uat` のログインを求める） | | | |
| 10 | `claude mcp login edc-uat` を実行し、ログインして同意する。続けて Claude Code で `whoami` を呼ぶ | 同意の画面がもう一度出る（同意を覚えていない）。許可の後、`whoami` が答える。「接続中のアプリ」に新しい許可した日時の行が 1 つ | | | |
| 11 | 全体の監査証跡の閲覧（AUDIT_GLOBAL）を持つ人が、「監査証跡（全体）」のアクセスログで、実施者の今日の記録を見る（試験に属さない記録のため、試験の監査証跡には出ない） | `oauth_authorized`（同意）が 2 回、本人の失効の `token_revoked`（理由 `user_revoked`）が 1 回ある | | | |

## 試行（開発の PC。OQ の記録ではない）

- 2026-12-05 に開発の PC の Claude Code 2.1.337（Windows。WSL のターミナル）で、開発のサーバ（`http://localhost:3000/mcp`）に登録・ログイン・同意し、`whoami`・`study_list`・`spec_get`・`spec_validate`・`spec_plan`・`spec_apply` を呼べた（DS-08 17 章）。分かったこと: `claude mcp login` の受け口（ポート 53682）は待ち時間が切れると閉じ、許可の後のブラウザが `ERR_CONNECTION_REFUSED` になる。そのときは `claude mcp login` からやり直す（手順 3〜4 で時間をかけない）。
- 最低版 2.1.231 での確かめと、リフレッシュ・失効の後の再ログインは、まだ実機で行っていない（このケースで行う）。サーバ側のリフレッシュ（回転）・失効・401 は RSpec（`spec/requests/oauth_spec.rb`・`mcp_spec.rb`）で確かめている。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| 1 | `OQ-IDN-03_01_version.txt` | | `claude --version` の出力 |
| 3 | `OQ-IDN-03_03_consent.png` | | 同意の画面 |
| 4 | `OQ-IDN-03_04_list.txt` | | `claude mcp list` の出力 |
| 5 | `OQ-IDN-03_05_tools.txt` | | `whoami`・`study_list` の答え |
| 6 | `OQ-IDN-03_06_connections.png` | | 接続中のアプリ |
| 7 | `OQ-IDN-03_07_refresh.txt` | | 15 分後の `whoami` の答えと時刻 |
| 8 | `OQ-IDN-03_08_revoked.png` | | 失効の後の接続中のアプリ |
| 9 | `OQ-IDN-03_09_error.txt` | | 失効の後の呼び出しの誤り |
| 10 | `OQ-IDN-03_10_relogin.txt` | | 再ログインの後の `whoami` の答え |
| 11 | `OQ-IDN-03_11_access_log.png` | | アクセスログ |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
