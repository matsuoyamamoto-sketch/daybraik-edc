# OQ-MCP-03 EDC のサーバは AI を呼ばない（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-MCP-03 EDC のサーバから AI の API への呼び出しがない |
| 内容（DS-14 4.4） | EDC のサーバは AI を呼ばない（Claude は EDC の外で、利用者ごとのアカウントの Claude Code から MCP で使う。URS v0.5 の URS-AI-001、DS-08 決定 11）。VPC のフローログ・CloudTrail の記録で、EDC のサーバから AI の API への呼び出しがないことを確かめる |
| 合格基準 | 手順 1〜5 の期待結果をすべて満たす（AI の API への呼び出しが 0） |
| 要求 | URS-AI-001 |
| 対象の版 | リリース候補のタグ〈 〉、イメージのダイジェスト〈 〉、環境 UAT、見る期間〈開始〉〜〈終了〉（OQ の画面・MCP のケースを流した期間を含む 7 日以上） |
| 実施者・日時 | 氏名〈 〉、開始〈 〉、終了〈 〉 |

## 前提

- 見る期間に、UAT で画面と MCP の操作（OQ-MCP-01・02・04、OQ-QRY など、Claude Code から MCP を使うケース）を行った。
- アプリからインターネットへの出口は、メールの送信（Amazon SES）と、ビルドのときの OS・gem の取得だけ（基本設計 1.2）。VPC のフローログ〈ロググループかバケット〉と、組織の CloudTrail（log-archive〈 〉）が有効。
- AI の API の宛先は次のとおりとする（見る期間の前に、名前解決した IP の範囲を記録する）: `api.anthropic.com`、`*.claude.ai`、Amazon Bedrock（`bedrock-runtime.*.amazonaws.com`・`bedrock.*.amazonaws.com`）、そのほか〈組織で決めた AI のサービス〉。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | アプリのタスクのセキュリティグループ〈 〉の外向きの規則と、NAT・VPC エンドポイントの一覧を `aws ec2 describe-security-groups`・`aws ec2 describe-vpc-endpoints` で出す | 外向きは設計どおり（SES と、AWS のサービスの VPC エンドポイント〈一覧〉）。Bedrock の VPC エンドポイントがない | | | |
| 2 | VPC のフローログを CloudWatch Logs Insights〈か Athena〉で見る: 見る期間に、アプリのタスクのサブネット〈 〉から外へ出た通信の宛先 IP と宛先ポートを集計する | 宛先が SES・AWS のサービスの範囲〈 〉と、ビルドのときの取得の宛先だけ。前提の AI の API の IP の範囲への通信が 0 件 | | | |
| 3 | CloudTrail（log-archive）で、見る期間・UAT のアカウントについて `eventSource` が `bedrock.amazonaws.com` のイベントを探す | 0 件 | | | |
| 4 | UAT のアカウントで、アプリのタスクのロール〈 〉の IAM ポリシーを出す（`aws iam list-attached-role-policies`・`get-role-policy`） | `bedrock:*` の許可がない | | | |
| 5 | リリース候補のタグで、`web/Gemfile.lock`・`web/package-lock.json`・`mcp` の依存に AI の API のクライアント（`anthropic`・`openai`・`aws-sdk-bedrock*` など）がないことを `git grep -i -E "anthropic\|openai\|bedrock" -- web/Gemfile.lock web/package-lock.json` で確かめる | 0 件 | | | |

## 試行（開発の PC。OQ の記録ではない）

- 2026-12-22 に、リポジトリ（`web/app`・`web/lib`・`web/config`・`web/Gemfile`・`web/package.json`・`mcp`）を AI の API の名前（anthropic・bedrock・openai・api.claude・generativelanguage）で探した。当たったのは、パスワードの禁止リスト（`web/config/identity/common_passwords_ncsc_100k.txt`）の単語「bedrock」だけで、AI の API を呼ぶコードと依存はなかった。`Gemfile.lock`・`package-lock.json` にも当たらなかった。フローログと CloudTrail は AWS の構成の後に見る。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| | `OQ-MCP-03_00_ai_ip_ranges.txt` | | 前提の AI の API の宛先と IP の範囲 |
| 1 | `OQ-MCP-03_01_egress.json` | | 外向きの規則と VPC エンドポイント |
| 2 | `OQ-MCP-03_02_flowlogs.csv` | | 宛先の集計 |
| 3 | `OQ-MCP-03_03_cloudtrail.json` | | Bedrock のイベントの検索結果 |
| 4 | `OQ-MCP-03_04_iam.json` | | タスクのロールのポリシー |
| 5 | `OQ-MCP-03_05_dependencies.txt` | | 依存の検索結果 |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
