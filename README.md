<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logo/daybraik-readme-dark.png">
    <img src="logo/daybraik-readme-light.png" alt="DaybrAIk のロゴ" width="320">
  </picture>
</p>

# DaybrAIk

MCP 連携型 EDC（臨床試験のデータ収集システム）です。Ruby on Rails と React で作り、AWS で動かす設計です。

- 試験の立ち上げ（CRF・施設・利用者・エディットチェック）は、Claude Code から MCP で行います。
- 日常の運用と、画面からの細かな修正は、EDC の画面で行います。
- データ入力、クエリ、割付（盲検・非盲検）、電子署名、監査証跡、UAT から本番環境への公開、出力（CSV・SAS）、試験のアーカイブまでを含みます。

| 症例の一覧（Visit ごとの進み具合） | データの入力（範囲を外れた値の警告） |
|---|---|
| ![症例の一覧の画面。症例ごとに、Visit の完了・入力中・期限切れなどが並ぶ](manual/images/site_staff/08_subjects.png) | ![バイタルサインの入力の画面。範囲を外れた収縮期血圧の下に警告が出ている](manual/images/site_staff/13_form_warning.png) |

画面の試験・施設・人・データは、すべて架空です。ほかの画面は[操作マニュアル](manual/README.md)にあります。

## 使う前に読んでください

**開発中のソフトウェアです。実際の臨床試験で使われた実績はありません。**

- **実際の AWS では確かめていません。** 確かめたのは、1 台の PC の中で本番の設定で動かし、S3 と KMS を AWS Emulator に置き換えたところまでです。AWS の構成（IAM・ネットワーク・WAF・メールの配信・復元など）のコードは含みません。
- **バリデーション（CSV）は済んでいません。** 21 CFR Part 11 に対応できる形を目指して設計していますが、適合を保証するものではありません。臨床試験で使うには、使う組織が自分の責任でバリデーションとリスク評価をしてください。
- **実在の患者のデータを入れないでください。** 付属の試験・患者・施設・薬剤は、すべて架空です。
- 無保証です（AGPLv3 の 15・16 条）。
- 設計とコードの多くは、Claude Code（生成 AI）を使って書いています。

## 開発環境

- WSL2 + Ubuntu
- Ruby 4.0 系、Rails 8
- Node.js 24 LTS（画面（React・Mantine）のビルドとテストだけ。サーバを動かすときは使わない）
- PostgreSQL 17
- Docker Engine（Docker Desktop は使いません）
- Python 3（参照実装と検査ツール）
- R（割付の独立した再計算）

Rails のアプリは `web/` にあります（準備・コマンドは [web/README.md](web/README.md)）。リポジトリの直下の `spec/` は試験スペック（spec YAML）の道具で、Rails の RSpec は `web/spec/` です。

### 準備（WSL2 + Ubuntu 26.04）

1. 管理者のターミナルで `wsl --install` を実行し、再起動して Ubuntu の利用者を作る。
2. Windows の PowerShell で、リポジトリを取り出す（[Git for Windows](https://gitforwindows.org/) を使う。最後の `C:\work\daybraik-edc` は取り出す場所の例）。

   ```powershell
   git clone https://github.com/matsuoyamamoto-sketch/daybraik-edc.git C:\work\daybraik-edc
   ```

3. 続けて次を流す。何度流してもよい。`<リポジトリの場所>` は、取り出したフォルダを WSL から見た場所（上の例なら `/mnt/c/work/daybraik-edc`）。

```powershell
wsl -d Ubuntu -u root -- bash <リポジトリの場所>/devenv/setup_ubuntu_root.sh <Linux の利用者名>
wsl -d Ubuntu -u <Linux の利用者名> -- bash <リポジトリの場所>/devenv/setup_ubuntu_user.sh
```

- `setup_ubuntu_root.sh` が入れるもの: PostgreSQL 17（開発用のクラスタ、localhost:5432）、Docker Engine、PowerShell 7、R、Ruby を作るための道具。WSL の DNS が時々名前を引けない問題への対処もする（`/etc/resolv.conf`）。
- `setup_ubuntu_user.sh` が入れるもの: rbenv と Ruby 4.0 系、Python の venv（`~/.venvs/edc`）、Node.js 24 LTS（`~/.local/node`）。
- Docker の権限（docker グループ）は次のログインから効く。効かなければ、Windows で `wsl --shutdown` を実行する。

## 中身

| フォルダ | 中身 |
|---|---|
| `web/` | EDC の本体（Rails・React）とテスト。動かし方は [web/README.md](web/README.md) |
| `manual/` | 操作マニュアル（[目次](manual/README.md)）。[施設の担当者](manual/site_staff.md)・[モニター](manual/monitor.md)・[DM](manual/dm.md)・[割付責任者](manual/randomization.md)・[管理者](manual/admin.md) |
| `design/` | 基本設計書、詳細設計書（DS-01〜14）、データベースの定義（DDL）とテスト、OQ のケース。**どれから読むかは [design/README.md](design/README.md)**。[基本設計書](design/basic_design.md)・[OQ](design/detailed/DS-14_OQ.md) |
| `spec/`・`studies/` | 試験の定義（spec YAML）の道具・解説・架空の例。[試験スペック解説書](spec/docs/study_spec_guide.md)・[例の spec](spec/examples/sample_study.yaml) |
| `mcp/` | MCP のツールの定義と設計。[MCP ツール設計書](mcp/docs/mcp_tool_design.md) |
| `tools/` | 「Claude Code を開く」の[起動用プログラム](tools/claude_launcher/README.md)、医療機関の辞書を作る道具 |
| `devenv/` | 開発環境の準備と、本番の設定での通しの確認。[案内](devenv/README.md) |
| `ci/` | 検査をまとめて流すスクリプト（手元と CI）。[案内](ci/README.md) |

文書とコードの説明は日本語です。画面は日本語と英語です。

設計書やコードの説明に出る次のものは、**このリポジトリには含めていません**（番号は、変更の経緯のために残しています）: 課題管理表（`design/open_items.md`。`OI-` で始まる番号）、運用設計書と手順書（`design/operations/`。`OP-` で始まる番号）、リスクアセスメント、OQ の試行の記録（`design/detailed/oq/trial/`）。`URS-` で始まる番号は要求仕様書の要件で、文書を作るプログラム [make_urs.js](make_urs.js) に全文があります。設計書の「ユーザー」は、このソフトの作者です。

## 不具合の報告と要望

[CONTRIBUTING.md](CONTRIBUTING.md) を読んでください。今は、コードの提供（プルリクエスト）は受け付けていません。

## ライセンス

Copyright (C) 2026 Matsuo Yamamoto

- コードと文書は [GNU Affero General Public License v3](LICENSE)（AGPLv3）です。改変したものをネットワーク越しに使わせるときも、その利用者にソースを渡す必要があります（13 条。`EDC_SOURCE_URL` に入手先を設定すると、画面に出ます）。
- **「DaybrAIk」の名前とロゴ（`logo/` と、`web/public/` のロゴとアイコン）は、AGPLv3 の対象ではありません。** 改変したものを配るときや提供するときは、別の名前とロゴに替えてください。このソフトを指すために名前を書くことは自由です。ロゴは生成 AI で作りました。
- 使っている部品とライセンス: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)（`cd web && bin/rails edc:licenses` で作り直す。gem・npm の部品を変えたら流す）

## English summary

DaybrAIk is an electronic data capture (EDC) system for clinical trials, built with Ruby on Rails and React. Trials are set up from Claude Code through MCP.

- **Under development. It has not been validated or used in a real clinical trial. Do not enter real patient data.**
- The documentation is in Japanese. The user interface is available in Japanese and English.
- Licensed under the [GNU AGPL v3](LICENSE). The DaybrAIk name and logo are not covered by this license.
