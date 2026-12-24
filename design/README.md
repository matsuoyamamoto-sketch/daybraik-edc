# 設計文書の索引

DaybrAIk の設計書の入口です。全体は基本設計書、機能ごとの決まりは詳細設計書（DS-01〜14）にあります。
どれもドラフトで、日本語だけです。動かし方は [web/README.md](../web/README.md)、画面の使い方は [manual/README.md](../manual/README.md) を見てください。

## どこから読むか

| 立場・目的 | はじめに | つぎに |
|---|---|---|
| 全体の構成を知りたい | [基本設計書](basic_design.md) の 1・2 章 | [DS-01](detailed/DS-01_共通基盤.md) |
| 動かしたい、コードを直したい（開発者） | [web/README.md](../web/README.md) | [DS-01](detailed/DS-01_共通基盤.md)、直す機能の DS（web/README.md の 4 章に、機能とコードと DS の対応表） |
| CRF や試験の定義を作りたい（DM・試験の構築の担当） | [試験スペック解説書](../spec/docs/study_spec_guide.md) | [DS-03](detailed/DS-03_StudyBuild.md)、[DS-06](detailed/DS-06_EditChecks.md) |
| データの収集と確認の決まりを知りたい（DM・モニター） | [DS-05](detailed/DS-05_Subjects_DataCapture.md)、[DS-07](detailed/DS-07_Queries.md) | [DS-10](detailed/DS-10_Signatures.md)、[DS-12](detailed/DS-12_Exports.md)、[DS-13](detailed/DS-13_Archive.md) |
| 割付と盲検の守り方を確かめたい（統計担当・割付責任者） | [DS-09](detailed/DS-09_Randomization.md) | [DS-12](detailed/DS-12_Exports.md)（割付群の出力） |
| Claude Code からの操作と、AI に渡すデータの範囲を知りたい | [MCP ツール設計書](../mcp/docs/mcp_tool_design.md) | [DS-08](detailed/DS-08_Mcp_AiView.md)、[DS-02](detailed/DS-02_Identity.md)（OAuth） |
| セキュリティ・監査証跡・電子署名を確かめたい（QA・規制の担当） | [基本設計書](basic_design.md) の 3・4 章 | [DS-01](detailed/DS-01_共通基盤.md)、[DS-02](detailed/DS-02_Identity.md)、[DS-10](detailed/DS-10_Signatures.md) |
| バリデーションの材料がほしい（QA・CSV の担当） | [DS-14](detailed/DS-14_OQ.md) | [手動の OQ の記録書](detailed/oq/manual/README.md)、[要件とテストの対応表](detailed/oq/trace_matrix.md) |
| AWS に載せたい（インフラの担当） | [基本設計書](basic_design.md) の 1・7・9 章 | [DS-01](detailed/DS-01_共通基盤.md) の 10 章（置き場所・署名の鍵・ジョブの切り替え） |

## 文書の一覧

### 基本設計

| 文書 | 内容 |
|---|---|
| [基本設計書](basic_design.md) | 全体の構成、データモデル、セキュリティ、環境、テストの方針 |

### 詳細設計

| 文書 | 内容 |
|---|---|
| [DS-01 共通基盤](detailed/DS-01_共通基盤.md) | すべての機能が使う仕組み。権限、試験ごとの分離（RLS）、監査証跡、ジョブ、AWS の置き場所 |
| [DS-02 Identity](detailed/DS-02_Identity.md) | ログイン、多要素認証、招待、セッション、OAuth |
| [DS-03 試験定義の構築](detailed/DS-03_StudyBuild.md) | spec の取り込み・検査・版の管理、AI の変更のレビュー、画面編集、CRF 仕様書と CRF 見本 |
| [DS-04 施設](detailed/DS-04_Sites.md) | 施設の登録と状態、登録開始の手続き、一括取り込み、変更の申請 |
| [DS-05 症例・データ入力](detailed/DS-05_Subjects_DataCapture.md) | 症例、Visit とその予定、フォームの入力から入力完了まで |
| [DS-06 エディットチェック](detailed/DS-06_EditChecks.md) | チェックの評価、画面の警告、システムクエリ、全例バッチ |
| [DS-07 クエリ](detailed/DS-07_Queries.md) | クエリの発行からクローズまで、AI の下書きと人の承認 |
| [DS-08 MCP サーバと AI ビュー](detailed/DS-08_Mcp_AiView.md) | `/mcp` の処理、AI に渡す値の変換（仮名化・相対日・伏せ字）、読み取りの記録 |
| [DS-09 割付](detailed/DS-09_Randomization.md) | 割付の方法、盲検の分離、緊急キーオープンとキーオープン、R での独立した再計算 |
| [DS-10 電子署名・SDV・フリーズとロック](detailed/DS-10_Signatures.md) | 電子署名、SDV の記録、データの変更の止め方と解除 |
| [DS-11 UAT 展開・公開・移行](detailed/DS-11_Release.md) | 試験の定義を UAT から本番環境へ公開し、入力済みのフォームを移すまで |
| [DS-12 監査証跡の画面・出力](detailed/DS-12_Exports.md) | 監査証跡の閲覧、データと記録の出力（CSV・SAS・PDF）、ダミーデータ、KRI |
| [DS-13 試験の終了・アーカイブ・廃棄](detailed/DS-13_Archive.md) | 終了の条件、アーカイブの作成と検証、DB からの削除、保存期間と廃棄 |
| [DS-14 運用適格性確認（OQ）](detailed/DS-14_OQ.md) | OQ の進め方、自動・手動・レビューのケース、要件との対応 |

### 付属の資料

| 資料 | 内容 |
|---|---|
| [手動の OQ の記録書](detailed/oq/manual/README.md) | 手で行う IQ・OQ のケースの、手順と記録書のひな形（1 ケース 1 ファイル） |
| [要件とテストの対応表](detailed/oq/trace_matrix.md) | 要件 ID ごとの、設計書とテストの一覧（[trace_urs.py](detailed/oq/trace_urs.py) が作る） |
| [データベースの定義（DDL）](detailed/ddl) | 表・権限・トリガの定義とテスト。DB はここから作る |
| [MCP ツール設計書](../mcp/docs/mcp_tool_design.md) | Claude Code から使うツールの一覧・入出力・認可と、AI に返すデータの決まり |
| [試験スペック解説書](../spec/docs/study_spec_guide.md) | 試験の定義（spec YAML）の書き方 |

## 番号の意味と、このリポジトリに含めていない文書

設計書には、次の番号が出ます。含めていない文書の番号は、変更の経緯のために残しています。

| 番号 | 意味 | 全文 |
|---|---|---|
| `URS-` | 要求仕様書の要件 | 文書を作るプログラム [make_urs.js](../make_urs.js) にあります |
| `DS-` | 詳細設計書 | このフォルダにあります |
| `IQ-`・`OQ-`・`RV-` | 据付・運用の確認のケースと、レビューで確かめるケース | [DS-14](detailed/DS-14_OQ.md) にあります |
| `OI-` | 課題管理表（`design/open_items.md`）の課題 | **含めていません** |
| `OP-` | 運用設計書と手順書（`design/operations/`）の手順 | **含めていません** |

ほかに、リスクアセスメント（`design/operations/`）と、OQ の試行の記録（`design/detailed/oq/trial/`）も含めていません。

- 「決定 12」のような番号は、その文書の決定の表の番号です。
- 設計書の「ユーザー」は、このソフトの作者です。
- 版ごとの変更は、各文書の末尾の「改訂履歴」にあります。
