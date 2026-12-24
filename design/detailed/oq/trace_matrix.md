# URS のトレーサビリティ（自動生成）

`design/detailed/oq/trace_urs.py` 0.2 が make_urs.js（URS）と basic_design.md・DS-01〜DS-14 から作った。手で直さない（設計書を直してから作り直す）。数え方は DS-14 10 章。

| 区分 | 件数 |
|---|---|
| 要件 | 171 |
| テスト（DS のテストの章）か IQ・OQ ケースがある | 154 |
| 　うち IQ・OQ ケースが保留だけ（テストなし） | 2 |
| レビューで確かめる（テストの対象外） | 17 |
| 設計だけ（テストも IQ・OQ ケースもレビューもない） | 0 |
| どこからも参照がない | 0 |
| （参考）設計の参照がない | 4 |

## 1. 分類ごとの件数

| 分類 | 要件 | テストか IQ・OQ ケースあり | レビュー | 設計だけ | 参照なし |
|---|---|---|---|---|---|
| CRF | 14 | 14 | 0 | 0 | 0 |
| PRT | 7 | 7 | 0 | 0 | 0 |
| REL | 6 | 6 | 0 | 0 | 0 |
| SITE | 5 | 5 | 0 | 0 | 0 |
| USR | 10 | 9 | 1 | 0 | 0 |
| DAT | 9 | 9 | 0 | 0 | 0 |
| EC | 7 | 7 | 0 | 0 | 0 |
| QRY | 8 | 8 | 0 | 0 | 0 |
| RND | 16 | 15 | 1 | 0 | 0 |
| LCK | 4 | 4 | 0 | 0 | 0 |
| EXP | 9 | 9 | 0 | 0 | 0 |
| MCP | 9 | 9 | 0 | 0 | 0 |
| AI | 7 | 5 | 2 | 0 | 0 |
| REG | 5 | 5 | 0 | 0 | 0 |
| EXT | 4 | 0 | 4 | 0 | 0 |
| AUD | 7 | 7 | 0 | 0 | 0 |
| ESG | 6 | 5 | 1 | 0 | 0 |
| REC | 6 | 6 | 0 | 0 | 0 |
| SEC | 8 | 7 | 1 | 0 | 0 |
| PRF | 4 | 4 | 0 | 0 | 0 |
| AVL | 5 | 4 | 1 | 0 | 0 |
| ENV | 4 | 4 | 0 | 0 | 0 |
| I18N | 2 | 2 | 0 | 0 | 0 |
| QMS | 9 | 3 | 6 | 0 | 0 |

## 2. テストも IQ・OQ ケースもレビューもない要件

| 要件 ID | 優先度 | リスク | 要件 | 設計 |
|---|---|---|---|---|
| — | | | （なし） | |

## 3. 設計の参照がない要件（参考）

設計書に要件 ID の参照がないもの。手順書・レビューで満たす要件（QMS など）は設計がなくてもよい。

| 要件 ID | 優先度 | リスク | 要件 | テスト・IQ/OQ ケース・レビュー |
|---|---|---|---|---|
| URS-ESG-006 | O | M | FDA に申請する場合は、電子署名が手書き署名と同等であることの証明書を組織として FDA へ提出すること（運用要件）。 | RV-12 |
| URS-QMS-001 | M | H | ソフトウェア開発ライフサイクル（SDLC）SOP を定め、要件定義、設計、実装、テスト、リリース、保守の各段階の成果物を規定すること。 | RV-01 |
| URS-QMS-007 | M | M | 年 1 回以上、システムの定期レビュー（バリデーション状態、インシデント、権限、性能）を行うこと。 | RV-06 |
| URS-QMS-008 | M | H | 試験ごとの構築内容（CRF、エディットチェック、割付設定）について、試験単位の UAT と承認を行うこと。 | OQ-REL-03、RV-07 |

## 4. 全要件

| 要件 ID | 優先度 | リスク | 設計 | テスト | IQ・OQ ケース | レビュー |
|---|---|---|---|---|---|---|
| URS-CRF-001 | M | H | DS-03、DS-03 15 | — | OQ-SB-03 | — |
| URS-CRF-002 | M | H | DS-03、DS-03 15、DS-05 | DS-05 17 | OQ-DC-02 | — |
| URS-CRF-003 | M | M | DS-03、DS-03 15、DS-05、DS-05 16 | DS-05 17 | OQ-DC-02 | — |
| URS-CRF-004 | M | H | DS-03、DS-03 15、DS-05、DS-05 16 | — | OQ-SB-03 | — |
| URS-CRF-005 | M | M | DS-03、DS-03 15、DS-05、DS-05 16 | — | OQ-SB-03 | — |
| URS-CRF-006 | M | M | DS-03、DS-03 15 | DS-03 16 | OQ-SB-03 | — |
| URS-CRF-007 | M | H | DS-03、DS-03 15、DS-12、DS-12 17 | — | OQ-MCP-04、OQ-SB-03 | — |
| URS-CRF-008 | M | M | DS-03、DS-03 11、DS-03 15 | DS-03 16 | OQ-SB-02 | — |
| URS-CRF-009 | R | L | DS-01 9、DS-03、DS-03 15 | — | OQ-SB-03 | — |
| URS-CRF-010 | R | L | DS-03、DS-03 1、DS-03 15、基本設計 2.2 | DS-03 16 | OQ-SB-01 | — |
| URS-CRF-011 | M | M | DS-12、DS-12 11、DS-12 17 | — | OQ-SB-04 | — |
| URS-CRF-012 | M | L | DS-12、DS-12 11、DS-12 17 | — | OQ-SB-04 | — |
| URS-CRF-013 | R | L | DS-03、DS-03 23、DS-12、DS-12 11、DS-12 17 | — | OQ-SB-04 | — |
| URS-CRF-014 | R | L | DS-03、DS-03 15 | DS-03 16 | OQ-SB-02 | — |
| URS-PRT-001 | M | M | DS-03、DS-03 1、DS-03 15、基本設計 2.2 | DS-03 16 | OQ-SB-01 | — |
| URS-PRT-002 | M | M | DS-03、DS-03 9 | — | OQ-PRT-01 | — |
| URS-PRT-003 | M | M | DS-03、DS-03 15 | — | OQ-PRT-01 | — |
| URS-PRT-004 | M | M | 基本設計 2.5、基本設計 11 | DS-03 16 | OQ-PRT-01 | — |
| URS-PRT-005 | M | H | DS-01 5.1、DS-03、DS-03 15、基本設計 2.2、基本設計 11 | DS-03 16 | OQ-PRT-01、OQ-QRY-03、OQ-SB-01 | — |
| URS-PRT-006 | R | M | 基本設計 2.5、基本設計 11 | — | OQ-PRT-02 | — |
| URS-PRT-007 | M | M | DS-03、DS-03 15 | DS-03 16 | OQ-MCP-01 | — |
| URS-REL-001 | M | H | DS-03、DS-03 3.1、DS-03 15、DS-11、DS-11 17、基本設計 11 | DS-03 16、DS-11 16 | OQ-REL-01、OQ-SB-01 | — |
| URS-REL-002 | M | H | DS-03、DS-03 15、DS-11、DS-11 17、基本設計 11 | DS-03 16、DS-11 16 | OQ-REL-01、OQ-REL-04、OQ-SB-01、OQ-SB-02 | — |
| URS-REL-003 | M | H | DS-01、DS-01 12、DS-01 19、DS-03、DS-03 11、DS-03 15、DS-11、DS-11 17、基本設計 11 | DS-01 11、DS-11 16 | OQ-COM-04、OQ-REL-01、OQ-REL-03、OQ-REL-04、OQ-SYS-09 | — |
| URS-REL-004 | M | H | DS-01 5.5、DS-11、DS-11 17、基本設計 7.2、基本設計 11 | DS-11 16 | OQ-REL-01、OQ-REL-02、OQ-REL-03、OQ-REL-04 | — |
| URS-REL-005 | M | H | DS-03、DS-03 15、DS-11、DS-11 17、基本設計 11 | DS-03 16、DS-11 16 | OQ-REL-01、OQ-REL-02、OQ-REL-04、OQ-SB-02 | — |
| URS-REL-006 | M | M | DS-03、DS-03 11、DS-03 15、DS-11、DS-11 17、基本設計 11 | DS-11 16 | OQ-REL-01、OQ-REL-04 | — |
| URS-SITE-001 | M | M | DS-04、DS-04 11、DS-04 16、基本設計 2.2 | DS-04 12 | OQ-SITE-01、OQ-SITE-02 | — |
| URS-SITE-002 | M | H | DS-04、DS-04 11 | DS-04 12 | OQ-SITE-01、OQ-SITE-02 | — |
| URS-SITE-003 | M | L | DS-04、DS-04 11 | DS-04 12 | OQ-SITE-01、OQ-SITE-02 | — |
| URS-SITE-004 | R | L | DS-04、DS-04 11、DS-04 15 | DS-04 12 | OQ-SITE-01、OQ-SITE-02 | — |
| URS-SITE-005 | R | L | DS-04、DS-04 11、DS-04 21 | DS-04 12 | OQ-SITE-01、OQ-SITE-02 | — |
| URS-USR-001 | M | H | DS-01、DS-01 12、DS-02、DS-02 3.1、DS-02 15.2、基本設計 2.2 | DS-01 11、DS-02 16 | IQ-08、OQ-IDN-01 | — |
| URS-USR-002 | M | H | DS-01、DS-01 12、DS-01 21、DS-02 9.1、DS-04、DS-04 11、DS-11、DS-11 17、基本設計 2.2 | DS-01 11、DS-02 16、DS-04 12、DS-11 16 | OQ-COM-04、OQ-REL-01 | — |
| URS-USR-003 | M | H | DS-01、DS-01 5.1、DS-01 12、DS-01 20、DS-01 21、DS-11、DS-11 17 | DS-01 11、DS-11 16 | OQ-COM-04、OQ-REL-01 | — |
| URS-USR-004 | M | M | DS-01 18、DS-02、DS-02 15.2、DS-04 | — | OQ-IDN-04 | — |
| URS-USR-005 | R | M | DS-01、DS-01 5.2、DS-01 12、DS-02、DS-02 9.1、DS-02 15.2、基本設計 3.1 | — | — | RV-14 |
| URS-USR-006 | M | M | DS-02、DS-02 2、DS-02 15.2、基本設計 3.1 | DS-02 16 | OQ-IDN-02 | — |
| URS-USR-007 | M | H | DS-01、DS-01 5.6、DS-01 7.3、DS-01 12、DS-02、DS-02 15.2、DS-13、DS-13 17 | DS-01 11、DS-02 16 | IQ-08、OQ-COM-04、OQ-IDN-04 | — |
| URS-USR-008 | M | M | DS-01、DS-01 5.2、DS-01 12 | DS-01 11 | OQ-COM-04 | — |
| URS-USR-009 | M | H | DS-01、DS-01 12、DS-02、DS-02 15.2、DS-04、DS-04 11、DS-04 21.3 | DS-01 11、DS-04 12、DS-13 16 | IQ-08、OQ-ARC-08、OQ-COM-04 | — |
| URS-USR-010 | M | M | DS-01、DS-01 12、DS-01 18 | DS-01 11 | OQ-COM-04 | — |
| URS-DAT-001 | M | H | DS-05、DS-05 3.1、DS-05 16、基本設計 2.2、基本設計 11 | DS-05 17 | OQ-DC-01 | — |
| URS-DAT-002 | M | H | DS-05、DS-05 16、基本設計 11 | DS-05 17 | OQ-DC-01、OQ-DC-02 | — |
| URS-DAT-003 | M | H | DS-01、DS-01 3.1、DS-01 12、DS-05、DS-05 1、DS-05 6、DS-05 16、基本設計、基本設計 5.1、基本設計 11 | DS-05 17 | OQ-DC-01、OQ-DC-02 | — |
| URS-DAT-004 | M | M | DS-05、DS-05 16、DS-10、DS-10 2、DS-10 11、基本設計 11 | DS-05 17、DS-10 10 | OQ-DC-01、OQ-DC-02、OQ-DC-03、OQ-SIG-04 | — |
| URS-DAT-005 | R | M | DS-05、DS-05 16、基本設計 11 | DS-05 17 | OQ-DC-01、OQ-DC-03 | — |
| URS-DAT-006 | M | H | DS-05、DS-05 2、DS-05 16、基本設計 11 | DS-05 17 | OQ-DC-01 | — |
| URS-DAT-007 | M | H | DS-05、DS-05 16、基本設計 11 | DS-05 17 | OQ-DC-01、OQ-DC-03 | — |
| URS-DAT-008 | M | H | DS-05、DS-05 16、基本設計 11 | DS-05 17 | OQ-DC-01 | — |
| URS-DAT-009 | R | M | DS-05、DS-05 16 | DS-05 17 | OQ-DC-01、OQ-SIG-01 | — |
| URS-EC-001 | M | H | DS-06、DS-06 2、DS-06 13、基本設計 11 | DS-06 14 | OQ-EC-02 | — |
| URS-EC-002 | M | H | DS-06、DS-06 2、DS-06 13、基本設計 11 | DS-06 14 | OQ-EC-02 | — |
| URS-EC-003 | M | H | DS-06、DS-06 13、基本設計 5.2、基本設計 11 | DS-06 14 | OQ-EC-01 | — |
| URS-EC-004 | M | H | DS-06、DS-06 1、DS-06 13、DS-07、DS-07 14、基本設計 5.1、基本設計 11 | DS-06 14、DS-07 15 | OQ-EC-01、OQ-EC-02、OQ-QRY-01 | — |
| URS-EC-005 | M | H | DS-06、DS-06 8、DS-06 13、基本設計 11 | DS-03 16、DS-06 14 | OQ-EC-01、OQ-SB-02 | RV-07 |
| URS-EC-006 | M | M | DS-06、DS-06 2、DS-06 13、基本設計 11 | — | OQ-EC-03 | — |
| URS-EC-007 | R | M | DS-06、DS-06 7、DS-06 13、基本設計 5.2、基本設計 11 | DS-06 14 | OQ-PRF-01（保留） | — |
| URS-QRY-001 | M | H | DS-07、DS-07 1、DS-07 2、DS-07 14、基本設計 2.2、基本設計 11 | DS-07 15、DS-12 16 | OQ-EXP-02、OQ-QRY-01 | — |
| URS-QRY-002 | M | H | DS-07、DS-07 14、基本設計 2.2、基本設計 6.1、基本設計 11 | DS-07 15 | OQ-QRY-01 | — |
| URS-QRY-003 | M | H | DS-07、DS-07 14、基本設計 2.2、基本設計 11 | DS-07 15 | OQ-QRY-01、OQ-QRY-03 | — |
| URS-QRY-004 | M | H | DS-07、DS-07 14、基本設計 2.2、基本設計 11 | DS-07 15 | OQ-QRY-01、OQ-QRY-03 | — |
| URS-QRY-005 | R | M | DS-07、DS-07 14、基本設計 2.2、基本設計 6.1、基本設計 11 | DS-07 15 | OQ-QRY-01 | — |
| URS-QRY-006 | M | M | DS-07、DS-07 14、基本設計 11 | DS-07 15 | OQ-QRY-02 | — |
| URS-QRY-007 | R | H | DS-07、DS-07 8、DS-07 14、基本設計 6.1、基本設計 11 | DS-07 15 | OQ-QRY-02 | — |
| URS-QRY-008 | M | M | DS-07、DS-07 14、基本設計 11 | DS-07 15 | OQ-QRY-02 | — |
| URS-RND-001 | M | H | DS-09、DS-09 16、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-08 | — |
| URS-RND-002 | M | H | DS-09、DS-09 4.1、DS-09 16、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-08 | — |
| URS-RND-003 | M | H | DS-09、DS-09 1、DS-09 16、基本設計 2.2、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-08 | — |
| URS-RND-004 | M | H | DS-09、DS-09 16、基本設計 6.2、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-08 | — |
| URS-RND-005 | M | H | DS-09、DS-09 5.1、DS-09 16、基本設計 6.2、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-04、OQ-RND-08 | — |
| URS-RND-006 | M | H | DS-09、DS-09 16、基本設計 2.2、基本設計 6.2、基本設計 11 | DS-09 15 | OQ-RND-01 | — |
| URS-RND-007 | M | H | DS-09、DS-09 16、基本設計 1.1、基本設計 6.2、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-02、OQ-RND-03、OQ-RND-04、OQ-RND-06、OQ-RND-08、OQ-RND-10 | — |
| URS-RND-008 | M | H | DS-01、DS-01 5.5、DS-01 12、DS-09、DS-09 16、DS-12、DS-12 1、DS-12 19、基本設計 3.4、基本設計 11 | DS-01 11、DS-09 15、DS-12 16 | IQ-07、OQ-COM-01、OQ-EXP-01、OQ-RND-01、OQ-RND-08 | — |
| URS-RND-009 | M | H | DS-09、DS-09 16、DS-10、DS-10 11、基本設計 6.2、基本設計 11 | DS-09 15 | OQ-RND-01、OQ-RND-05、OQ-RND-08、OQ-RND-09 | — |
| URS-RND-010 | M | H | DS-09、DS-09 1、DS-09 16、基本設計 11 | DS-09 15 | OQ-RND-01 | — |
| URS-RND-011 | M | M | DS-09、DS-09 1、DS-09 2、DS-09 16、基本設計 6.2、基本設計 11 | DS-09 15 | OQ-RND-07 | — |
| URS-RND-012 | R | M | DS-09、DS-09 2、DS-09 16、DS-09 18、基本設計 2.6、基本設計 11 | — | — | RV-13 |
| URS-RND-013 | M | H | DS-09、DS-09 16、DS-09 23、DS-12、DS-12 1、DS-12 17、DS-12 19、DS-12 20.10、基本設計 3.4 | DS-09 15、DS-12 16 | OQ-EXP-01、OQ-EXP-02、OQ-RND-08、OQ-SIG-01 | — |
| URS-RND-014 | M | H | DS-09、DS-09 16 | DS-09 15 | OQ-RND-01 | — |
| URS-RND-015 | M | H | DS-09、DS-09 16 | DS-09 15 | OQ-RND-01 | — |
| URS-RND-016 | M | H | DS-09、DS-09 16 | DS-09 15 | OQ-RND-01 | — |
| URS-LCK-001 | M | M | DS-10、DS-10 2、DS-10 11、基本設計 2.2、基本設計 11 | DS-10 10 | OQ-SIG-01、OQ-SIG-04 | — |
| URS-LCK-002 | M | H | DS-10、DS-10 11、基本設計 2.2、基本設計 3.2、基本設計 11 | DS-10 10 | OQ-SIG-01、OQ-SIG-02、OQ-SIG-04 | — |
| URS-LCK-003 | M | H | DS-10、DS-10 2、DS-10 11、基本設計 2.2、基本設計 6.3、基本設計 11 | DS-10 10、DS-11 16 | OQ-REL-04、OQ-SIG-01、OQ-SIG-04 | — |
| URS-LCK-004 | M | H | DS-10、DS-10 1、DS-10 2、DS-10 11、基本設計 2.2、基本設計 6.3、基本設計 11 | DS-10 10 | OQ-SIG-01、OQ-SIG-04 | — |
| URS-EXP-001 | M | H | DS-12、DS-12 1、DS-12 17、DS-12 20.11 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-EXP-002 | R | M | DS-12、DS-12 1、DS-12 17 | DS-12 16 | OQ-EXP-01、OQ-EXP-02、OQ-EXP-03 | — |
| URS-EXP-003 | M | H | DS-10、DS-12、DS-12 17 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-EXP-004 | M | L | DS-12、DS-12 1、DS-12 17 | DS-12 16 | OQ-EXP-01、OQ-EXP-02、OQ-EXP-04 | — |
| URS-EXP-005 | M | M | DS-12、DS-12 1、DS-12 17 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-EXP-006 | M | H | DS-09、DS-09 6、DS-09 16、DS-09 23、DS-12、DS-12 1、DS-12 17、DS-12 19、DS-12 20.10、DS-12 20.13、DS-13、DS-13 1、DS-13 17、基本設計 3.4 | DS-09 15、DS-12 16、DS-13 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-EXP-007 | M | H | DS-12 1、DS-13、DS-13 17、基本設計 9 | DS-13 16 | OQ-ARC-01、OQ-ARC-03、OQ-ARC-07、OQ-SYS-09 | — |
| URS-EXP-008 | R | L | DS-12、DS-12 17 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-EXP-009 | R | M | DS-12、DS-12 17 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-MCP-001 | M | H | DS-02、DS-02 15.2、DS-08、DS-08 13、基本設計 11 | DS-02 16、DS-08 12 | OQ-IDN-02、OQ-IDN-03、OQ-MCP-02 | — |
| URS-MCP-002 | M | H | DS-01、DS-01 3.1、DS-01 12、DS-08、DS-08 3、DS-08 13、DS-08 17、基本設計 1.1、基本設計 11 | DS-01 11 | OQ-COM-04 | — |
| URS-MCP-003 | M | H | DS-01、DS-01 2、DS-01 7.1、DS-01 12、DS-08、DS-08 13、基本設計 1.3、基本設計 11 | DS-01 11、DS-08 12 | OQ-COM-01、OQ-MCP-01、OQ-MCP-02 | — |
| URS-MCP-004 | M | H | DS-04、DS-04 1、DS-04 11、DS-08、DS-08 2、DS-08 13、基本設計 11 | DS-04 12、DS-08 12 | OQ-MCP-01、OQ-MCP-02、OQ-SITE-01、OQ-SITE-02 | — |
| URS-MCP-005 | M | H | DS-03、DS-03 15、DS-08、DS-08 13、基本設計 11 | DS-03 16、DS-08 12、DS-11 16、基本設計 10 | OQ-MCP-01、OQ-MCP-02、OQ-REL-04 | — |
| URS-MCP-006 | M | M | DS-08、DS-08 13、基本設計 11 | DS-08 12 | OQ-MCP-02 | — |
| URS-MCP-007 | M | H | DS-08、DS-08 13、基本設計 11 | DS-08 12 | OQ-MCP-02、OQ-MCP-04 | — |
| URS-MCP-008 | M | H | DS-01、DS-01 4.4、DS-01 8、DS-01 12、DS-08、DS-08 13、基本設計 2.2、基本設計 4.3、基本設計 11 | DS-08 12 | OQ-MCP-01 | — |
| URS-MCP-009 | R | M | DS-04、DS-04 11、DS-08、DS-08 13、基本設計 11 | DS-04 12、DS-08 12 | OQ-MCP-01、OQ-SITE-02 | — |
| URS-AI-001 | M | H | DS-08 | — | OQ-MCP-03 | — |
| URS-AI-002 | M | H | DS-08、DS-08 13 | DS-08 12 | OQ-MCP-02、OQ-MCP-04 | — |
| URS-AI-003 | M | H | DS-07、DS-07 2、DS-07 14、DS-08 | — | OQ-QRY-03 | — |
| URS-AI-004 | M | H | DS-07、DS-07 7.3、DS-08 | — | — | RV-09 |
| URS-AI-005 | M | H | DS-01、DS-01 12、DS-08、DS-08 13、DS-09、DS-09 16、基本設計 3.4 | DS-01 11 | OQ-COM-01 | — |
| URS-AI-006 | R | M | DS-08、DS-08 13 | — | — | RV-09 |
| URS-AI-007 | O | L | DS-08、DS-12、DS-12 17、DS-12 20.12 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-REG-001 | M | M | DS-10、基本設計 11 | — | OQ-REG-01 | — |
| URS-REG-002 | M | H | 基本設計 3.6、基本設計 11 | — | OQ-REG-01、OQ-SYS-04 | — |
| URS-REG-003 | M | M | DS-05、DS-05 16 | — | OQ-SB-03 | — |
| URS-REG-004 | M | M | 基本設計 9、基本設計 11 | — | OQ-PRF-01（保留） | — |
| URS-REG-005 | M | H | DS-05、DS-05 16 | — | OQ-DC-03 | — |
| URS-EXT-001 | O | M | DS-05、DS-05 18、基本設計 2.6、基本設計 11 | — | — | RV-13 |
| URS-EXT-002 | O | M | 基本設計 2.6、基本設計 11 | — | — | RV-13 |
| URS-EXT-003 | O | M | 基本設計 2.6、基本設計 11 | — | — | RV-13 |
| URS-EXT-004 | R | M | DS-05、DS-05 18、基本設計 2.6、基本設計 11 | — | — | RV-13 |
| URS-AUD-001 | M | H | DS-01、DS-01 7.1、DS-01 12、DS-07 14、DS-13、DS-13 17、基本設計 11 | DS-01 11、DS-04 12、DS-13 16 | OQ-ARC-01、OQ-COM-01、OQ-COM-03 | — |
| URS-AUD-002 | M | H | DS-01、DS-01 7.1、DS-01 7.2、DS-01 12、DS-07 14、基本設計 1.3、基本設計 4.1、基本設計 11 | DS-01 11、DS-04 12 | OQ-COM-04、OQ-SITE-02、OQ-SYS-07 | — |
| URS-AUD-003 | M | H | DS-01、DS-01 7.1、DS-01 12、DS-07 14、DS-13、DS-13 17、基本設計 11 | DS-01 11、DS-13 16 | OQ-ARC-01、OQ-COM-01、OQ-COM-05、OQ-RND-08、OQ-SYS-04 | — |
| URS-AUD-004 | M | H | DS-01、DS-01 7.1、DS-01 12、基本設計 2.2、基本設計 11 | — | OQ-SYS-07 | — |
| URS-AUD-005 | M | H | DS-01、DS-01 7.1、DS-01 12、DS-12、DS-12 17、DS-12 20.11、基本設計 4.2、基本設計 11 | DS-12 16 | OQ-COM-02、OQ-EXP-01、OQ-EXP-02 | — |
| URS-AUD-006 | M | M | DS-01、DS-01 7.1、DS-01 7.2、DS-01 12、DS-12、DS-12 8.1、DS-12 17、DS-12 20.11、基本設計 4.2、基本設計 11 | DS-12 16 | OQ-EXP-01、OQ-EXP-02 | — |
| URS-AUD-007 | M | H | DS-01、DS-01 5.6、DS-01 8、DS-01 12、DS-01 22、DS-02、DS-02 15.2、DS-08、DS-08 13、DS-08 17、DS-12、DS-12 17、DS-12 20.11、基本設計 2.2、基本設計 4.3、基本設計 11 | DS-08 12、DS-12 16 | OQ-EXP-01、OQ-EXP-02、OQ-MCP-01 | — |
| URS-ESG-001 | M | H | DS-10、DS-10 4.1、DS-10 11、DS-11、DS-11 17、DS-12、DS-12 4.7、DS-12 17、DS-13、DS-13 17、基本設計 2.2、基本設計 11 | DS-09 15、DS-10 10、DS-11 16、DS-13 16 | OQ-ARC-07、OQ-REL-04、OQ-SIG-01、OQ-SIG-03、OQ-SIG-04 | — |
| URS-ESG-002 | M | H | DS-10、DS-10 11、DS-11、DS-11 17、DS-13、DS-13 17、基本設計 2.2、基本設計 11 | DS-10 10、DS-11 16、DS-13 16 | OQ-SIG-01、OQ-SIG-04 | — |
| URS-ESG-003 | M | H | DS-02、DS-02 8、DS-02 15.2、DS-10、DS-10 11、DS-11、DS-11 17、DS-13、DS-13 17、基本設計 2.2、基本設計 11 | DS-02 16、DS-10 10、DS-11 16、DS-13 16 | OQ-ARC-07、OQ-IDN-02、OQ-REL-04、OQ-SIG-01、OQ-SIG-04 | — |
| URS-ESG-004 | M | H | DS-02、DS-02 1、DS-02 3.1、DS-02 15.2、DS-10、DS-10 4.1、DS-10 11、DS-11、DS-11 17、DS-13、DS-13 17、基本設計 2.2、基本設計 11 | DS-02 16、DS-10 10、DS-11 16、DS-13 16 | OQ-IDN-02、OQ-SIG-01、OQ-SIG-04 | — |
| URS-ESG-005 | M | H | DS-10、DS-10 11、基本設計 2.2、基本設計 3.2、基本設計 11 | DS-10 10 | OQ-SIG-01、OQ-SIG-02、OQ-SIG-04 | — |
| URS-ESG-006 | O | M | — | — | — | RV-12 |
| URS-REC-001 | M | H | DS-13、DS-13 1、DS-13 17、基本設計 9、基本設計 11 | DS-13 16 | OQ-ARC-01、OQ-ARC-02、OQ-ARC-05 | — |
| URS-REC-002 | M | H | DS-01 7.7、DS-13、DS-13 1、DS-13 6.4、DS-13 17、基本設計 9、基本設計 11 | DS-13 16 | OQ-ARC-01、OQ-ARC-03、OQ-ARC-07、OQ-ARC-08 | — |
| URS-REC-003 | M | M | DS-13、DS-13 1、DS-13 11.2、DS-13 17、基本設計 9、基本設計 11 | DS-13 16 | OQ-ARC-01、OQ-ARC-06、OQ-ARC-08 | — |
| URS-REC-004 | M | H | DS-13、DS-13 1、DS-13 17、基本設計 9、基本設計 11 | DS-13 16 | OQ-ARC-01 | — |
| URS-REC-005 | M | H | DS-01、DS-01 7.7、DS-01 12、DS-13、DS-13 17、基本設計 4.2、基本設計 9、基本設計 11 | DS-01 11、DS-13 16 | IQ-03、OQ-ARC-01、OQ-ARC-04、OQ-ARC-08、OQ-COM-02、OQ-COM-05 | — |
| URS-REC-006 | M | H | DS-12、DS-12 17、DS-13、DS-13 1、DS-13 7.4、DS-13 17、基本設計 4.2、基本設計 9、基本設計 11 | DS-13 16 | OQ-ARC-01、OQ-ARC-02、OQ-ARC-03 | — |
| URS-SEC-001 | M | H | 基本設計 3.5、基本設計 11 | — | OQ-SYS-01 | — |
| URS-SEC-002 | M | H | 基本設計 3.5、基本設計 11 | — | IQ-03 | — |
| URS-SEC-003 | M | H | DS-02、DS-02 15.2、基本設計 11 | DS-02 16 | OQ-IDN-01、OQ-IDN-02 | — |
| URS-SEC-004 | M | H | DS-02、DS-02 2、DS-02 12、DS-02 15.2、DS-02 17、基本設計 11 | DS-02 16 | OQ-IDN-01、OQ-IDN-02 | — |
| URS-SEC-005 | M | M | DS-02、DS-02 2、DS-02 15.2、基本設計 11 | DS-02 16 | OQ-IDN-01、OQ-IDN-02 | — |
| URS-SEC-006 | M | H | DS-01、DS-01 12、基本設計 2.1、基本設計 3.4、基本設計 11 | DS-01 11 | IQ-07、OQ-COM-01、OQ-SYS-04 | — |
| URS-SEC-007 | M | M | 基本設計 3.5 | — | OQ-SYS-02 | — |
| URS-SEC-008 | M | H | DS-02、DS-02 15.2、基本設計 9 | — | — | RV-10 |
| URS-PRF-001 | R | L | DS-06、DS-06 5、DS-06 13、基本設計 9、基本設計 11 | DS-01 11、DS-05 17、DS-06 14 | OQ-PRF-01（保留） | — |
| URS-PRF-002 | M | M | 基本設計 9、基本設計 11 | — | OQ-PRF-01（保留）、OQ-PRF-02（保留） | — |
| URS-PRF-003 | R | L | DS-01、DS-01 12、基本設計 2.1、基本設計 11 | DS-01 11 | OQ-ARC-05、OQ-COM-01 | — |
| URS-PRF-004 | R | L | DS-01 4.2、DS-12、DS-12 1、DS-12 19、基本設計、基本設計 1.2、基本設計 11 | — | OQ-SYS-05 | — |
| URS-AVL-001 | R | M | 基本設計 9、基本設計 11 | — | — | RV-11 |
| URS-AVL-002 | M | H | 基本設計 9、基本設計 11 | — | IQ-03、OQ-AVL-01 | — |
| URS-AVL-003 | M | H | 基本設計 9、基本設計 11 | DS-09 15 | OQ-AVL-01 | — |
| URS-AVL-004 | M | H | 基本設計 9、基本設計 11 | — | OQ-AVL-01 | — |
| URS-AVL-005 | R | M | 基本設計 1.2、基本設計 9、基本設計 11 | — | IQ-03、OQ-AVL-01 | — |
| URS-ENV-001 | M | H | 基本設計 11 | — | IQ-01 | — |
| URS-ENV-002 | M | M | 基本設計 1.2、基本設計 11 | — | IQ-02 | — |
| URS-ENV-003 | M | H | DS-02 2、基本設計 11 | — | IQ-05、IQ-08、OQ-SYS-06 | — |
| URS-ENV-004 | M | H | DS-02 15.1 | — | IQ-04 | — |
| URS-I18N-001 | R | L | DS-01 9、DS-01 21 | DS-01 11 | OQ-SYS-03 | — |
| URS-I18N-002 | M | M | DS-01 9、DS-05、DS-05 5.1、DS-05 16 | — | OQ-SYS-03 | — |
| URS-QMS-001 | M | H | — | — | — | RV-01 |
| URS-QMS-002 | M | H | 基本設計 7.3、基本設計 11 | — | — | RV-02 |
| URS-QMS-003 | M | M | DS-01、DS-01 12、基本設計 11 | DS-01 11、基本設計 10 | OQ-SYS-08 | — |
| URS-QMS-004 | M | H | 基本設計 7.3、基本設計 11 | — | — | RV-03 |
| URS-QMS-005 | M | M | 基本設計 11 | — | — | RV-04 |
| URS-QMS-006 | M | M | 基本設計 1.1 | — | IQ-06、OQ-RND-03 | RV-05 |
| URS-QMS-007 | M | M | — | — | — | RV-06 |
| URS-QMS-008 | M | H | — | — | OQ-REL-03 | RV-07 |
| URS-QMS-009 | M | M | 基本設計 2.5 | — | — | RV-08 |

## 5. URS にない参照・分類だけの参照

| 参照 | 場所 |
|---|---|
| — | （なし） |
