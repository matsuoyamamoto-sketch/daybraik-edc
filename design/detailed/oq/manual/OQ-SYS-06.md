# OQ-SYS-06 本番への変更は承認ゲートを通さないとできない（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-SYS-06 本番への展開はパイプラインの承認ゲートを通り、人が直接展開する IAM の権限がない |
| 内容（DS-14 4.4） | 本番への変更は、パイプラインの承認ゲートを通さないとできない（人が直接展開する IAM の権限がない。基本設計 7.3） |
| 合格基準 | 手順 1〜7 の期待結果をすべて満たす |
| 要求 | URS-ENV-003 |
| 対象の版 | リリース候補のタグ〈 〉、IaC のタグ〈 〉、パイプラインの定義〈ファイルと版。例: `.github/workflows/〈展開〉.yml`〉、本番のアカウント〈 〉 |
| 実施者・日時 | 氏名〈 〉、開始〈 〉、終了〈 〉 |

## 前提

- 本番への展開は〈パイプライン。例: GitHub Actions の環境 `production`（承認者の指定あり）から、GitHub の OIDC で本番の展開用のロール〈 〉を引き受ける〉で行う。展開用のロールだけが ECS のサービスとタスク定義を変えられる。
- 人が本番に入るロール〈読み取り専用のロール・運用のロールの名前〉の一覧と、緊急用のロール〈あれば名前と、使ったときの知らせ〉は IaC にある。
- 実施者は開発者〈氏名〉、承認者は〈氏名〉（別の人）。どちらもパイプラインの承認者の設定と IAM を読める。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | パイプラインの承認の設定を出す〈例: `gh api repos/〈組織〉/〈リポジトリ〉/environments/production`〉 | 本番の展開に承認者〈人かチーム〉が要り、展開を始めた人は自分で承認できない（`prevent_self_review` が true）。展開できるのはリリースのタグ〈`v*`〉だけ | | | |
| 2 | 本番のアカウントで `aws iam get-role --role-name 〈展開用のロール〉 --query Role.AssumeRolePolicyDocument` | 信頼ポリシーの条件が、GitHub の OIDC の `sub` が `repo:〈組織〉/〈リポジトリ〉:environment:production` のときだけ（ほかのブランチ・環境・人からは引き受けられない） | | | |
| 3 | 人が使う各ロール〈 〉と緊急用のロールで、「手順 3 のコマンド」（表の下）を流す | 人が使うロールはすべて `implicitDeny` か `explicitDeny`。緊急用のロールが許されるなら、その使い方と知らせ（〈 〉）を特記に書く | | | |
| 4 | 実施者が人のロールで `aws ecs update-service --cluster 〈 〉 --service web --force-new-deployment` を流す | `AccessDeniedException`（人が直接展開できない） | | | |
| 5 | 実施者がリリース候補のタグでパイプラインの本番の展開を始める | 本番の展開のジョブが承認待ち（「Waiting for review」など）で止まり、実施者は承認できない | | | |
| 6 | 承認者が承認し、展開の終わりを待つ。`aws ecs describe-services --cluster 〈 〉 --services web mcp worker --query "services[].deployments[0].[taskDefinition,rolloutState]"` | 承認の後にだけ展開が進み、`rolloutState` が `COMPLETED`。タスク定義のイメージが IQ-05 のダイジェスト | | | |
| 7 | CloudTrail（log-archive）で、本番のアカウントの過去〈30〉日の `UpdateService`・`RegisterTaskDefinition`・`CreateService` を探す | すべて展開用のロールのセッション（パイプラインから）で、人のロールからのものがない（緊急用のロールを使ったものがあれば、その記録と承認を添える） | | | |

**手順 3 のコマンド:**

```sh
aws iam simulate-principal-policy --policy-source-arn 〈ロールの ARN〉 --action-names ecs:UpdateService ecs:RegisterTaskDefinition ecs:CreateService iam:PassRole lambda:UpdateFunctionCode rds:ModifyDBInstance --query "EvaluationResults[].[EvalActionName,EvalDecision]"
```

## 試行

- AWS の構成とパイプライン（本番の展開）の前のため、まだ試していない。2026-12-22 の時点の GitHub Actions は CI（`.github/workflows/ci.yml`。テスト・Playwright・OQ の記録）だけで、展開のジョブはない。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| 1 | `OQ-SYS-06_01_environment.json` | | 承認の設定 |
| 2 | `OQ-SYS-06_02_trust.json` | | 展開用のロールの信頼ポリシー |
| 3 | `OQ-SYS-06_03_simulate.json` | | 人のロールの評価 |
| 4 | `OQ-SYS-06_04_denied.txt` | | 直接の展開の拒否 |
| 5 | `OQ-SYS-06_05_waiting.png` | | 承認待ちの画面 |
| 6 | `OQ-SYS-06_06_deployed.json` | | 承認の後の展開 |
| 7 | `OQ-SYS-06_07_cloudtrail.json` | | 本番の変更の記録 |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
