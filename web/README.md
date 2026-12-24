# web（DaybrAIk の Rails アプリ）

## 目次

- [1. 概要](#1-概要)
- [2. クイックスタート](#2-クイックスタート)
  - [2.1 準備（最初に 1 回。WSL2 の Ubuntu）](#21-準備最初に-1-回wsl2-の-ubuntu)
  - [2.2 起動](#22-起動)
  - [2.3 ログイン](#23-ログイン)
- [3. よく使うコマンド](#3-よく使うコマンド)
  - [3.1 開発](#31-開発)
  - [3.2 テスト・検査](#32-テスト検査)
  - [3.3 DB](#33-db)
  - [3.4 定期ジョブ](#34-定期ジョブ)
  - [3.5 管理タスク](#35-管理タスク)
- [4. 主要な機能とコード](#4-主要な機能とコード)
  - [4.1 基盤と認証](#41-基盤と認証)
  - [4.2 試験の定義（spec）](#42-試験の定義spec)
  - [4.3 施設・症例・データ入力](#43-施設症例データ入力)
  - [4.4 クエリ・割付・署名](#44-クエリ割付署名)
  - [4.5 公開・出力・アーカイブ](#45-公開出力アーカイブ)
  - [4.6 MCP と画面の土台](#46-mcp-と画面の土台)
- [5. 未実装・AWS 構築で差し替える予定のもの](#5-未実装aws-構築で差し替える予定のもの)

## 1. 概要

DaybrAIk（MCP 連携型 EDC）の本体です。サーバは Ruby 4.0・Rails 8.1・PostgreSQL 17、画面は TypeScript・React 19・Mantine 9 で、Inertia でつなぎます。
データ入力、クエリ、割付、電子署名、監査証跡、UAT から本番環境への公開、出力、アーカイブまでの画面と、Claude Code がつなぐ MCP サーバ（`/mcp`）が入っています。
設計の正は [`../design/detailed/`](../design/detailed) の詳細設計書（DS-01〜14）です。この文書の `[DS-01]` などは、その文書へのリンクです。
このアプリの RSpec は `web/spec/` です。リポジトリの直下の `spec/` は、試験スペック（spec YAML）の道具です。

| 知りたいこと | 読む所 |
|---|---|
| 動かしたい | [2. クイックスタート](#2-クイックスタート) |
| コマンドを探したい | [3. よく使うコマンド](#3-よく使うコマンド) |
| 機能のコードと設計を探したい | [4. 主要な機能とコード](#4-主要な機能とコード) |
| まだないもの・AWS で替わるもの | [5. 未実装・AWS 構築で差し替える予定のもの](#5-未実装aws-構築で差し替える予定のもの) |

## 2. クイックスタート

### 2.1 準備（最初に 1 回。WSL2 の Ubuntu）

先に、直下の [README.md](../README.md) の「準備」で WSL2 と道具（Ruby・Node.js・PostgreSQL・R など）を入れます。その後、WSL の中で流します。

```bash
cd <リポジトリの場所>/web    # 例: C:\work\foo に取り出したなら /mnt/c/work/foo/web
bundle install
npm ci                      # 画面の部品（package-lock.json のとおり。Node.js は devenv/setup_ubuntu_user.sh で入る）
npm run build               # 画面を app/assets/builds/ にビルドする（ビルドの結果はリポジトリに入れない）
bin/rails edc:db:setup      # DB ロールを作り（パスワードは ~/.pgpass）、edc_development と edc_test を DDL から作る
bin/rails edc:dev:seed      # 架空の試験 DEMO-001〜006 と利用者を作り、ログイン ID・パスワード・TOTP を表示する
```

> [!IMPORTANT]
> - **`config/master.key` はリポジトリに入れません**（GitHub の控えにもありません）。GitHub から取り出したときは、`config/credentials.yml.enc` を消して `bin/rails credentials:edit` で作り直し、開発の DB も作り直します（前の鍵で暗号化した TOTP の秘密鍵が読めなくなるため）。
> - **DB は Rails のスキーマのダンプ（schema.rb・structure.sql）を使わず、詳細設計の DDL（`../design/detailed/ddl/`）から作ります。** ダンプは GRANT と所有者を落とすためです。

### 2.2 起動

```bash
bin/rails server            # http://localhost:3000（Windows のブラウザからも開ける）
npm run build:watch         # 画面（app/javascript）を直している間、別のターミナルで流す（保存のたびにビルドし直す）
```

サーバを動かすだけなら、Node.js は要りません（ビルドとテストのときだけ使います）。

### 2.3 ログイン

サーバが動いていれば、次の 2 ページに必要なものがそろっています。どちらも開発のときに、この PC から開いたときだけ出ます（`../devenv/dev_pages.rb`）。

- http://localhost:3000/dev/login … 架空の利用者全員のパスワードと、今の確認コード
- http://localhost:3000/dev/mails … 送ったことにしたメール（招待・パスワードの再設定のリンク）

| ログイン ID | 役割 | 試せること |
|---|---|---|
| `demo.dm` | DM | spec の取り込みと編集、施設、利用者の招待、出力、フリーズとロック、公開の申請、MCP |
| `demo.lead` | LEAD_DM（データマネジメント責任者） | 申請の承認（ロックの解除・キーオープン・終了・公開）、AI の変更のレビュー、利用者の招待。CRF ライブラリの管理（LIBRARY_MGR）とアーカイブの承認（ARCHIVE_APPROVER）も持つ |
| `demo.crc` | CRC（施設） | 症例の登録、データ入力、クエリへの回答 |
| `demo.pi` | 責任医師（施設） | 割付、緊急キーオープン、電子署名、自分の施設の利用者の管理 |
| `demo.mon` | モニター | SDV |
| `demo.rand` | 割付責任者 | 割付（非盲検）の画面 |
| `demo.office` | 研究事務局（STUDY_OFFICE） | 進み具合の閲覧だけ。症例の入力値・監査証跡・承認の画面は開けない |
| `demo.admin` | 全体の管理者 | 試験の作成、利用者の管理、医療機関の辞書、全体の監査証跡とアーカイブ（USER_ADMIN・STUDY_ADMIN・AUDIT_GLOBAL・INSTITUTION_MGR・ARCHIVE_MGR） |

- `edc:dev:seed` は何度流してもよく、流すたびにパスワードと TOTP を作り直します。表示された URI を認証アプリに登録するか、表示の確認コードを使います。
- 確認コードだけ: `bin/rails edc:dev:otp LOGIN=demo.crc`
- パスワードを忘れたとき: `bin/rails edc:dev:password LOGIN=demo.dm`（その人のパスワードだけを作り直し、ロックも解く。認証アプリの登録とほかのデータは変えない。本番環境の DB には `EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production` を前に付ける）
- メールは送らず、`tmp/mails/<日時>_<宛先>.txt` に読める形で書きます（送るとおりの形は `tmp/mails/raw/<宛先>`）。

<details>
<summary>機能ごとの試し方（例の試験と利用者で）</summary>

**利用者と施設**

- `demo.dm` は DEMO-001 の「利用者と招待」から、施設 S01 の CRC などを招待できます。`demo.lead`（DEMO-001・DEMO-003）は、DM を含むどのロールでも招待・付与・取り消しできます。
- 施設単位のロール（PI・SUBI・CRC）と試験全体のロールは、同じ人に併せて付与できません（研究事務局 STUDY_OFFICE は兼ねられる）。
- `demo.pi`（DEMO-003 の施設 11・12 の責任医師）は、施設 11・12 の施設単位のロールの付与だけを見て、その施設のスタッフを招待・取り消せます（[DS-01] 5.6）。
- `demo.admin` は「利用者の管理」で、ロック解除・無効化・多要素認証のリセットなどを試せます。利用者の詳細の「管理者権限」で、理由を入れて付け外しします。一覧の下の欄で招待もできます（管理者権限は選ばなくてもよい。最初の DM・LEAD_DM のため）。試験の作成（`study.create`）と CRF ライブラリの登録（`library.manage`）もできます。
- `demo.dm` は症例の詳細の「施設の移動」で、移動先と理由を入れ、確認の窓で確かめてすぐ移せます（[DS-05] 4.1）。本番の MCP の施設の変更（申請）は、申請の画面で `demo.dm` 自身が「内容を確かめて反映する」を押します（[DS-04] 7 章）。

**テスト用の役（UAT・開発だけ。[DS-01] 5.7）**

- `uat.test` の権限を持つ人（`demo.dm`・`demo.lead`）は、ヘッダーの「テスト用の役」から、UAT 用の施設 T01〜T03 の施設単位のロール（PI・SUBI・CRC）にその場で切り替えられます。切り替えている間は上に帯が出て、その役の権限だけになります。「テスト用の役をやめる」で戻ります。監査証跡には「テスト用の役 T01/PI」の印が付きます。
- T01〜T03 は、UAT・開発で試験を作ると入ります。例の試験 DEMO-001・003〜006 には `edc:dev:seed` が足します（T01 があれば足さない）。T01 は `demo.dm` のテスト用の役の PI を置いて登録中で、spec のある試験には症例 T01-001・002 もあります。T02・T03 は準備中です。
- `demo.admin` で作った試験（DM に `demo.dm`、LEAD_DM に `demo.lead`）でも試せます。T01 の PI に一度切り替えると、確認の印を付けて T01 を登録中にできます（テスト用の責任医師を数える）。

**医療機関の辞書（施設名の補完。[DS-04] 21 章）**

- 施設の追加の画面の補完に使う辞書です。初めは空で、空の間は補完が出ません（施設名は手で入れる）。辞書の CSV は、地方厚生局の「コード内容別医療機関一覧表」（医科）と医療情報ネットの施設票（英語名）から作ります。**データはリポジトリに入れません。**

  ```bash
  python3 ../tools/institutions/make_institutions.py download --out ~/inst_src   # 空のフォルダに。8 局の医科の Excel と医療情報ネットの zip（約 32 MB）
  python3 -I ../tools/institutions/make_institutions.py build --source ~/inst_src --out ~/institutions.csv   # 約 9.7 万行・30 秒ほど
  ```

- `demo.admin` がサイドバーの「医療機関の辞書」で CSV を選んで「取り込む」と、基準日・件数・今の辞書との増減が出ます。「入れ替える」と辞書がまるごと替わり、「取り消す」と捨てます。
- その後、`demo.dm` が「施設の追加」で施設名に 2 文字以上（名称・フリガナ・英語名・医療機関コード・都道府県・所在地。空白で区切るとすべてを含むもの）を入れると候補が出ます。選ぶと施設名・英語名・医療機関コード（10 桁）が入ります。登録した施設は辞書から切り離して、試験の中で管理します。

**試験の定義（spec）**

- `demo.dm` は試験の画面の「spec の取り込み」で `../spec/examples/sample_study.yaml` を取り込めます（`study.oid` を `DEMO-001` に変える）。差分と検査の結果を確かめてから適用します。プロトコル原本の登録もここからです。
- 版の詳細（サイドバーの「CRF・試験設定」から版を選ぶ）のタブで、spec を人が読める形で見られます（概要・フォーム・コードリスト・チェック・変更点）。フォームのタブの「症例情報」（SUBJECTS）と「共通の列（出力で自動）」は出力の列を、コードリストのタブの最後は割付の群 CL.ARM を示します。
- 施設に限った付与の人（`demo.crc`・`demo.pi`）には、今使っている版の概要と CRF 見本だけが出ます（ほかは 403。[DS-03] 決定 18）。
- 編集: `demo.dm` が最新の下書きの改訂を開くと、行に「編集」（鉛筆）が出ます。右のパネルで直して「編集中に入れる」と、上の帯の「変更を確かめる」から差分を見て、変更理由を書いて適用できます（次の改訂ができる。[DS-03] 決定 10）。
- AI の変更のレビュー: 最新の版の「AI の変更とレビュー」タブで、`demo.lead` か `demo.dm` が「レビュー済みにする」か「差し戻す」（理由 5 文字以上）を選びます。DEMO-003 の r2 に、未レビューのチェック EC.VS.004 が入っています。**未レビューの要素が残る改訂は UAT に展開できません**（[DS-03] 決定 14）。ライブラリの承認（登録した人と別の人）は `demo.lead` です。
- プレビュー: 「フォーム」タブの「プレビュー」で、入力画面と同じ形の窓が開きます。「チェックを試す」でエディットチェックの判定も出ます（保存しない。ほかのフォームの値は空として扱う）。
- 出力: 版の詳細の右上の「出力」から、CRF 仕様書（Excel・PDF）、CRF 見本・aCRF（HTML・PDF）、YAML を出せます。
  - CRF 見本の PDF は、サーバのヘッドレス Chromium が描きます（`npm run build` が要る）。開発では Playwright の Chromium（3.2 の準備）を探して使います。ほかの Chromium は `EDC_CHROME_PATH` に場所を、root で動かすときは `EDC_CHROME_NO_SANDBOX=1` を指定します。
  - 「CRF 仕様書（PDF・提出用）」は、サーバの LibreOffice（`soffice`）が Excel から作ります。WSL では `devenv/setup_ubuntu_root.sh` が入れます（なければ `sudo apt install -y --no-install-recommends libreoffice-calc-nogui fonts-noto-cjk`）。PATH にないときは `EDC_SOFFICE_PATH` に場所を指定します。

**入力・症例一覧・割付（用途ごとの例の試験）**

| 試験 | 何のためか | 見どころ |
|---|---|---|
| DEMO-003 | 割付・署名・SDV・公開 | `demo.pi` が組み入れ済みの症例の割付の Visit のカードから割り付け、「緊急キーオープン」を試す（[DS-09]） |
| DEMO-004 | 症例一覧のバッジと Visit の予定（[DS-05] 28 章） | 割付の Visit（RAND）はフォームがない。施設 11 に 12 例（11-001〜004 は今日の登録、TEST-001〜008 は過去の登録日・割付日）。症例の状態・Visit のバッジ・予定の印がそろう。`demo.crc`・`demo.pi`・`demo.mon`・`demo.lead` で入る。`demo.pi` が 11-003 を割り付けると、一覧の RAND が「割付待ち」から「完了」になる |
| DEMO-005 | 群ごとの割付（[DS-09] 決定 22） | 群の項目「パート」（患者背景の DMCOHORT）で、A は割付なし（決まった群 XA）、B は割付 RB、C は割付 RC。施設 11 に 7 例（11-001 割付なし、11-002・004 割付待ち、11-003・005 割付済み、11-006 は割付の後にパートを直した不一致、11-007 は患者背景が一時保存で群が決まらない） |
| DEMO-006 | 同じ症例の再割付（[DS-09] 決定 23） | 1 段目は R1、2 段目は Visit RAND2 の奏効の評価（RESP）で R2（1 段目が A で CR・PR）と R2S（SD・PD。1 段目の群で層別）。施設 11 に 6 例（11-001 1 段目の割付待ち、002 対象待ち、003 入力待ち、004 R2S の割付待ち、005 2 段目まで割付済み、006 CR） |

- DEMO-005・006 は、`demo.pi` が症例の詳細の割付の欄（DEMO-006 は段ごと。緊急キーオープンはすべての段の群）、`demo.dm` が「層別因子の不一致」と出力の `SUBJECTS.csv`（DEMO-006 はキーオープンの後の `RANDDT2`・`ARMCD2`）、`demo.rand` が「割付（非盲検）」の上の割付の選択（RB・RC、R1・R2・R2S）とリプレイ検証を見ます。
- 症例一覧の印にマウスを載せると、予定日と入力期限が出ます。DEMO-004 は `edc:dev:seed` が、なければ作ります（作り直すときは DB を作り直す）。
- 有害事象・併用薬などのログ形式のフォームは、保存済みの行がたたまれて要約が出ます。上の帯で「クエリ」「誤り・警告」「未入力」の行にしぼるか、文字で探します（[DS-05] 決定 8）。
- `demo.rand`（DEMO-003）は「割付（非盲検）」から、割付の一覧・割付表・リプレイ検証・シミュレーション（どちらも R が要る）・割付群の出力を試せます。ヘッダーが濃いオレンジになります。
- 再認証は、そのセッションで最初はログイン ID とパスワードです。緊急キーオープンの通知のメールには、群・症例番号・理由を書きません。

**電子署名・SDV・フリーズとロック（[DS-10]）**

- `demo.pi` は、組み入れ済みの症例の詳細の「責任医師の署名」のカードか、サイドバーの「署名」でまとめて署名します。
- `demo.mon`（DEMO-003 の全施設）は、フォームの画面（IE・AE などの SDV の印のある項目）で SDV を記録し、サイドバーの「SDV」で一覧を見ます。
- `demo.dm` は、フォーム・症例・試験の画面の「フリーズ・ロック」からかけて、ロックの解除を申請します。`demo.lead` が「フリーズとロック」で承認・却下します。申請と決定のメールには、症例番号・理由を書きません。

**キーオープン（[DS-09] 8.1）**

1. DEMO-004 で、`demo.dm` が「フリーズ・ロック」から試験全体をロックし、サイドバーの「キーオープン」で理由を入れて署名して申請する。
2. `demo.lead` が同じ画面でコメントを入れて署名して承認する。**承認は取り消せない**（承認の前なら、却下と申請者の取り下げができる）。
3. 承認の後に `demo.dm` が「出力」でデータの CSV を依頼すると、`SUBJECTS.csv` に群・割付番号・割付因子の水準が入る（画面と MCP は盲検のまま）。

試験のロックは「フリーズとロック」で外せますが、キーオープンは取り消されません。もとに戻すには `bin/rails edc:db:rebuild` と `edc:dev:seed` を流します。

**試験の終了とアーカイブ（[DS-13] 6 章・20.1・20.5）**

1. `demo.dm` が試験全体をロックし、未解決のクエリをなくすと、サイドバーの「終了とアーカイブ」で 9 つの条件がすべて ✓ になり、理由を入れて終了を申請できる。
2. `demo.lead` が署名して承認すると試験は「終了」になり、すべての画面の上に帯が出る（ボタンは隠さない。押すと「試験は終了しています」）。
3. 裏でアーカイブを作る（数十秒〜数分）。欄が「作成待ち」→「作成済み（検証待ち）」→「検証済み」と進む。ファイルは `storage/archive/<試験 OID>/<番号>/`。失敗したら `demo.dm` が「作り直す」。
4. `demo.dm` が再開を申請し `demo.lead` が承認すると実施中に戻り、アーカイブは無効になる。

全体のアーカイブ: `demo.admin`（ARCHIVE_MGR）がサイドバーの「アーカイブ」で一覧と詳細を開き、ファイルを 1 つずつダウンロードします（作成済み・検証済み・確定・削除済みのとき）。確定の後は保存期間の延長を申請し、`demo.lead`（ARCHIVE_APPROVER）が署名して承認します。DB から削除した後で満了日を過ぎると、廃棄を申請できます。

**監査証跡・出力・KRI（[DS-12]）**

- 監査証跡: `demo.dm`・`demo.lead` は試験のサイドバーの「監査証跡」で、監査証跡・アクセスログ・署名の検証・MCP の plan を見ます。`demo.lead` は施設の閲覧の権限がないため、生年月日などの identifiable の値は「伏せています」になります。
- 全体の監査証跡（`audit.read_global`）: `demo.admin` がサイドバーの「監査証跡（全体）」で、試験に属さない記録（ログイン・利用者の管理など）を見ます。同じ画面の「出力」から CSV・PDF を依頼し、「出力」のタブで受け取ります。
- データの出力: `demo.dm` は「出力」でデータの CSV を依頼します（ふつうは数秒で完了）。種類を「ダミーデータ」にすると、版の spec から作ったデータ（症例番号 DUMMY-001 から）が同じ形で出ます。カットオフ日を入れると、基準の日付で切った CSV になります（manifest.json の cutoff に件数）。
- 記録の出力: 種類を「監査証跡」「クエリの履歴」などにして CSV・PDF を選びます。「監査証跡」の画面で絞ってから右上の「出力」を押すと、その絞り込みのまま依頼できます。`demo.crc` などの施設の担当は、自分の施設のクエリの履歴・逸脱の一覧・署名の記録と、版の履歴を出せます。`demo.office` が選べるのは、クエリの履歴・逸脱の一覧・版の履歴・KRI だけです。
- ファイルは `storage/exports/<試験>/<番号>/` に置かれ、依頼した本人だけが完了から 7 日までダウンロードできます。Excel で開くときは「データ」→「テキストまたは CSV から」を使います。
- KRI: `demo.dm`・`demo.lead`・`demo.office` は「KRI」で、施設ごとの指標と試験の中央値を見ます。CSV は「出力」の種類「KRI」です。施設の担当には出ません。

</details>

<details>
<summary>公開の試し方（UAT から本番環境へ。<code>edc_prodsim</code>・ポート 3001）</summary>

本番の側（取り込み・承認・移行。[DS-11]）は、開発の PC の上に作る本番環境で試します。2 つ目の DB `edc_prodsim`（環境 production）と、もう 1 つのサーバ（http://127.0.0.1:3001）です。UAT（http://localhost:3000）と、次の 3 つのフォルダを共有します。

| フォルダ | 中身 |
|---|---|
| `storage/release_inbox` | 本番の受け取り箱（公開のパッケージ） |
| `storage/release_results` | UAT の結果の受け取り箱 |
| `storage/release_keys` | 署名の鍵。UAT の鍵は最初の送付で、本番の鍵は最初の承認・却下で作る |

ログイン ID は UAT と同じです（パスワード・TOTP は本番環境で作り直す）。Cookie の名前は、`EDC_DB_NAME` を指定したサーバでは後ろに `_edc_prodsim` が付くので、UAT を 127.0.0.1:3000 で開いてもログインを消し合いません（Cookie はポートで分かれない。[DS-02] 7.1）。

```bash
EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production bin/rails edc:db:rebuild    # 本番環境の DB（初めに 1 回）
EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production bin/rails edc:dev:prodsim    # 試験 DEMO-003 と demo.dm・demo.lead・demo.admin・demo.crc・demo.pi
EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production EDC_BASE_URL=http://127.0.0.1:3001 \
  bin/rails server -b 127.0.0.1 -p 3001 -P tmp/pids/prodsim.pid                 # 本番環境のサーバ（別のターミナル）
EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production EDC_BASE_URL=http://127.0.0.1:3001 \
  bin/rails edc:jobs:release_inbox                                              # UAT で送付した後に取り込む（メールのリンクを本番環境に向けるため URL も付ける）
EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production bin/rails edc:dev:otp LOGIN=demo.lead
```

1. UAT の `demo.dm` が DEMO-003 の「リリース」で前提条件がすべて ✓ なのを確かめ、説明を書いて「申請して送付する」。✓ は `edc:dev:seed` が満たす。UAT に展開し直した後は `bin/rails edc:dev:release_ready` を流す。
2. `edc:jobs:release_inbox` で取り込む（承認待ちのメールが `tmp/mails/` に書かれる）。
3. 本番環境の `demo.lead` が、ホームの「公開の承認待ち」→ 申請の内容 →「承認（電子署名）」。移行はジョブが流す（完了のメール）。
4. 承認・却下すると、本番環境が結果の知らせを `storage/release_results` に置く。UAT の「リリース」を開くと（開いたままなら 15 秒ごとに）、UAT が知らせを確かめて記録する（`demo.dm` に「本番の結果」のメール）。手で記録する欄（「本番から結果が届かないとき」）は、知らせが届かないときだけ使う。
5. 最初の公開の後に `edc:dev:prodsim` をもう一度流すと、施設 11・`demo.crc`・症例 1 例を作る（次の公開で、既存のフォームの移行と自動計算のやり直しを試せる）。

- **DB を作り直すときは、`storage/release_inbox`・`storage/release_results` も消します**（前のパッケージ・知らせを取り込まないため）。鍵の `storage/release_keys` は残して構いません。
- 本番環境の試験の作成（[DS-11] 決定 13）: 本番環境の `demo.admin` は、本番環境だけの管理者権限「試験の作成（本番環境）」STUDY_CREATOR を持ちます（`edc:dev:prodsim` が付ける）。ホームの「新しい試験」から、試験の枠と最初の DM・LEAD_DM を作ります（UAT 用の施設は作らない）。**UAT の試験と同じ OID・規制の区分・盲検化にします。** 違うとき、試験がないときは公開のパッケージを取り込みません（試験がないときは、本番環境で作ってから UAT で申請し直すよう理由を返す）。

</details>

<details>
<summary>MCP の試し方（Claude Code からつなぐ）</summary>

MCP の URL は `http://localhost:3000/mcp` です。**使えるのは、AI の下書きを作れる権限（`spec.define` か `query.draft`）のある試験だけです**（[DS-08] 決定 12。例の利用者では `demo.dm`）。ほかの利用者は接続できても、ツールの一覧が空になります。サイドバーの「Claude Code を開く」と「MCP の接続」も、この権限のある人にだけ出ます。

- ふだんは起動用プログラムを使います（[`../tools/claude_launcher/README.md`](../tools/claude_launcher/README.md)。PC ごと・環境ごとに 1 回の準備）。「Claude Code を開く」が、選んだ作業フォルダでこの環境の MCP だけをつなぎます。Claude Code を入れて一度起動した PC が要ります。
- 手で登録するときは、`bin/rails server` を起動した後に次を流します（Claude Code 2.1.337 で確認。[DS-08] 17 章）。登録は、流したフォルダだけで使えます（`--scope local`）。環境ごとに作業フォルダを分けると、ほかの環境の MCP が候補に出ません。

  ```bash
  claude mcp add --transport http --scope local --client-id claude-code edc-dev http://localhost:3000/mcp
  claude mcp login edc-dev    # ブラウザで EDC にログインし（パスワード・確認コード）、同意の画面で許可する
  claude mcp list             # edc-dev が接続済みなら、claude を起動して「edc-dev の whoami を呼んで」
  claude mcp remove edc-dev --scope local   # 試し終わったら
  ```

- OAuth クライアント `claude-code`（リダイレクト URI `http://localhost/callback`。`localhost` のポートは問わない）は、`edc:dev:seed` か `bin/rails edc:oauth:register_client` が登録します。
- `claude mcp login` は待ち時間が切れると受け口を閉じます。許可の後のブラウザが `ERR_CONNECTION_REFUSED` になったら、`claude mcp login` からやり直します（EDC のログインは残っているので、すぐ同意の画面になる）。
- 確認コードは `/dev/login` か `edc:dev:otp` で出します。次でも出せます（開発の DB に入っている秘密鍵から計算する。開発用）。

  ```bash
  bin/rails runner 'puts ROTP::TOTP.new(MfaCredential.usable.find_by!(user: User.find_by_login("demo.dm")).secret).now'
  ```

- デスクトップアプリやブラウザの Claude（クラウドのセッション）からは、手元に登録した `edc-dev` は見えません。
- 環境ごとに別の名前で登録し、それぞれで認可します（[DS-08] 決定 13）。開発 `edc-dev`・UAT `edc-uat`・本番 `edc-prod` です。「MCP の接続」の画面に、その環境の名前・URL・登録のコマンドが出ます。本番環境（127.0.0.1:3001）は次のとおりです。OAuth クライアントがなければ、先に `EDC_DB_NAME=edc_prodsim EDC_ENVIRONMENT=production bin/rails edc:oauth:register_client` を流します（`edc:dev:prodsim` も流す）。

  ```bash
  claude mcp add --transport http --scope local --client-id claude-code edc-prod http://127.0.0.1:3001/mcp
  ```

- 本番では、試験の設定（spec）を変えるツールは出ません（施設・利用者は申請、クエリは AI の下書きだけ）。
- 許可されるスコープは、要求のうち、その環境で公開しているツールを利用者の試験ロールで使えるものだけです（[DS-02] 16.2）。ツールの一覧も、環境で公開 ∩ スコープ ∩ ロールの権限で絞られます。
- 本人の「接続中のアプリ」（アカウントの画面から）で、接続を確かめて失効できます。運用ログ（`log/development.log`）の `[mcp]` の行に、要求 ID・ツール・結果のコード・所要時間が出ます（引数・結果の値は出さない）。

</details>

## 3. よく使うコマンド

どれも `web/` で流します（`ci/`・`devenv/` のものは、リポジトリの直下で流す）。管理タスクの全部の一覧は `bin/rails -T edc` で出ます。

### 3.1 開発

| コマンド | すること |
|---|---|
| `bin/rails server` | サーバを動かす（http://localhost:3000） |
| `npm run build` | 画面をビルドする（esbuild。`app/assets/builds/inertia.js`・`.css`） |
| `npm run build:watch` | 画面を直している間、保存のたびにビルドし直す |
| `bin/rails edc:dev:seed` | 画面を試すデータと利用者を作る（何度流してもよい） |
| `bin/rails edc:dev:otp LOGIN=demo.crc` | 今の確認コードを出す（開発専用） |
| `bin/rails edc:dev:password LOGIN=demo.dm` | パスワードを作り直して出し、ロックを解く（開発専用） |
| `bin/rails edc:dev:release_ready` | DEMO-003 を、公開の申請の前提条件を満たす状態にする |
| `bin/rails edc:dev:prodsim` | 本番環境の試験と利用者を作る（2.3 の「公開の試し方」） |
| `EDC_JOB_QUEUE=solid_queue bin/jobs` | ジョブを DB のキューから流すワーカー（本番・UAT の worker）。開発で試すときは、サーバにも同じ変数を付ける（[DS-01] 10.6） |
| `bin/spec_lint ../spec/examples/sample_study.yaml` | spec の検査（`spec_lint.py` と同じ結果） |

### 3.2 テスト・検査

| コマンド | すること |
|---|---|
| `bash ci/local.sh [--oq] [--e2e] [spec のファイル …]` | **push の前に流す**（リポジトリの直下・WSL）。型・部品のテスト・書き方・静的検査・部品の脆弱性をまとめて確かめる。`--oq` は DDL のテスト、`--e2e` は通しのテストも流す |
| `bundle exec rspec spec/…_spec.rb` | RSpec（`edc_test`。本番と同じ `edc_app` の接続で、RLS・権限が効く）。**手元では変更に関わるファイルだけを流す** |
| `bash ci/rspec_full.sh` | RSpec の全件（リポジトリの直下・WSL。Linux 側に写して流す） |
| `npm run typecheck` | 画面の型の検査（tsc） |
| `npm test` | 画面の部品のテスト（vitest と jsdom。`spec/javascript/`） |
| `npm run e2e` | 実ブラウザの通しのテスト（Playwright と Chromium。`spec/e2e/`）。先に `npm run build` |
| `bin/rubocop` | 書き方の検査 |
| `bin/brakeman --no-pager` | セキュリティの静的検査 |
| `python3 ../spec/tests/test_crf_spec_sheet_diff.py` | CRF 仕様書（Excel）が Python 版と同じか（`bin/crf_spec_sheet` を呼ぶ） |
| `bash devenv/opscheck/up.sh` | 本番の設定での運用の通しの確認（リポジトリの直下。[DS-14] 13.1）。**DB `edc_ops_uat`・`edc_ops_prod` を作り直す。** 動いたら、別の端末の `web/` で `npx playwright test -c playwright.ops.config.ts` |
| `bash devenv/opscheck/view.sh` | 上の環境を手で見て回る（別の端末で。案内のページ https://aws.localhost:3202） |

GitHub Actions（`../.github/workflows/ci.yml`）は、リリース候補のタグ（`v0.1.0-rc.1` の形）を送ったときと、画面の「Run workflow」で手で流したときに動きます。push のたびの自動の実行は、今は休んでいます。

<details>
<summary>画面のビルドとテストの準備（実ブラウザのテストを初めて流すとき）</summary>

画面（`app/javascript/`）は、Inertia で Rails のコントローラとつなぎます（`render inertia: "Subjects/Show", props: {…}`）。

```bash
npx playwright install chromium                                   # テスト用の Chromium（~/.cache/ms-playwright）。開発・テストでは PDF の作成（出力）にも使う
RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:db:rebuild       # 通しのテスト専用の DB（RSpec の edc_test とは別）
```

Chromium が使う Linux の部品は root で入れます（Windows の PowerShell から。パスワードは要らない）。

```powershell
wsl -d Ubuntu -u root -- bash -c 'cd <リポジトリの場所>/web && PATH=/home/<Linux の利用者名>/.local/node/bin:$PATH npx playwright install-deps chromium'
```

操作マニュアル（`manual/`）の画像は `spec/manual/` のスクリプトで撮ります。流し方は [manual/README.md](../manual/README.md) にあります。

</details>

<details>
<summary>通しのテスト（<code>npm run e2e</code>）が作るデータと、テスト用のサーバ</summary>

初めに `edc:e2e:prepare`（`lib/tasks/edc_e2e.rake`）が、例の spec の試験を UAT に展開し、施設・利用者（CRC・DM・モニター・データマネジメント責任者）・症例・AI の下書き（MCP の plan → apply と同じ経路）・未レビューの AI の改訂・ログイン済みのセッション・画面からログインする利用者を作ります。パスワードと TOTP の鍵は `tmp/e2e/state.json` に書きます（画面に出さない。`tmp/` はリポジトリに入れない）。準備のたびに新しい試験を作るので、たまったら上の `edc:db:rebuild` で作り直します。

テスト用のサーバはポート 3100 で起動して、終わると止めます。本番と同じく HTTPS（https://localhost:3100）で開きます。Rails は Secure の Cookie（`__Host-`）を HTTPS の応答でだけ送るため、HTTP では画面からのログインが通りません。証明書は初めに `tmp/e2e/localhost.crt`（自己署名）を作ります。サーバのログの `SSL error … certificate unknown` は、Chrome が自己署名の証明書を一度拒んだ記録です（テストは誤りを無視して続く）。

OQ のケースごとの準備:

| ケース（`spec/e2e/`） | 確かめること | 準備で作るもの |
|---|---|---|
| OQ-SYS-09（`oq_sys09.spec.ts`） | 試験の作成から検証済みのアーカイブまでの通し | アカウント（STUDY_ADMIN を持つ人・DM・LEAD_DM・PI・CRC）と、取り込む spec `tmp/e2e/oq_sys09_spec.yaml`（例の spec の試験 OID を書き換えたもの）だけ。試験・施設・付与はテストが画面で作る |
| OQ-SYS-07（`oq_sys07.spec.ts`） | 監査証跡の画面・MCP・システムの 3 つの経路 | 試験 E2A（登録中の施設 61・CRC・スクリーニングを入力完了にした症例 1 例）と、DM の MCP のアクセストークン（同意を経ずに作る。1 時間）。テストはこのトークンで `/mcp` に要求を送る |
| OQ-SYS-03（`oq_sys03.spec.ts`） | タイムゾーンの違う 2 人と言語の切り替え | 試験 E2T（DM・LEAD_DM、理由を付けて追加した施設 95）。テストの中で LEAD_DM の表示の設定を変え、最後に日本語に戻す |
| OQ-EC-03（`oq_ec03.spec.ts`） | チェックの有効・無効の切り替え | 試験 E2C（登録中の施設 71・CRC・スクリーニングを開いた症例 2 例）。展開の後の全例バッチは `edc:e2e:checks` で流す |
| OQ-REG-01（`oq_reg01.spec.ts`） | GCP と GCP 非適用 | `regulatory_category` だけを変えた試験 E2G・E2N。どちらも登録中の施設 81（患者背景を入力完了にした症例 1 例）と、契約の印だけがない準備中の施設 82。DM・LEAD_DM・モニターは両方に付き、CRC は試験ごとに別の人 |
| OQ-SIG-03（`oq_sig03.spec.ts`） | 署名の表示と署名の記録の PDF | 試験 E2V（登録中の施設 91・CRC・スクリーニングを入力完了にした症例 1 例。責任医師のパスワードを `state.json` に書く） |
| OQ-IDN-04（`oq_idn04.spec.ts`） | MCP の利用者の一括と、本人確認待ちの招待 | 試験 E2U（登録中の施設 65）、登録済みの 3 人（付与する人・分担医師に付け替える施設 65 の CRC・MONITOR を取り消す人）、DM の MCP のアクセストークン。新しい人のメールは準備ごとに変える |
| OQ-SB-03（`oq_sb03.spec.ts`） | EX-001 の spec の取り込みと、spec どおりの表示 | spec のない試験 E2X（DM・LEAD_DM）、`studies/EX-001/EX-001_spec.yaml` の試験 OID だけを書き換えた `tmp/e2e/oq_sb03_spec.yaml`、言語 English の MONITOR、DM の MCP のトークン。spec の全要素との突き合わせは RSpec `spec/requests/spec_fidelity_spec.rb` |
| OQ-SB-04（`oq_sb04.spec.ts`） | CRF 見本・aCRF の日本語・英語の HTML・PDF | EX-001 の spec を展開した試験 E2F（DM・LEAD_DM）。PDF の中身と spec の突き合わせは RSpec `spec/requests/crf_pdf_spec.rb` |
| OQ-RND-06（`oq_rnd06.spec.ts`） | 毎晩の割付の再計算の記録と不一致 | 試験 E2M（登録中の施設 55 で最小化法の割付 4 例）と割付責任者（RAND_MGR）。知らせのメールの宛先と本文は RSpec `spec/services/randomization_spec.rb` |
| OQ-RND-07（`oq_rnd07.spec.ts`） | 割付のシミュレーション | 試験 E2M に別の割付責任者（セッションは 1 人 1 つのため、OQ-RND-06 と分ける） |

テストが途中で流すタスク（通しのテストの DB `edc_e2e` だけ。ほかの DB では止まる）:

| タスク | すること |
|---|---|
| `edc:e2e:checks[試験 OID]` | UAT 展開と同じ全例バッチの依頼を作り、その場で流す（テストのサーバはジョブを動かさない） |
| `edc:e2e:rand_verify[試験 OID]` | 毎晩と同じ割付のリプレイ検証を、その試験だけその場で流す |
| `edc:e2e:simulations[試験 OID]` | 実行中の割付のシミュレーションのジョブを、その場で流す |
| `edc:e2e:tamper_allocation[試験 OID,割付順]` | 割付の記録の群を、別の群に書き換える（管理タスクの接続でトリガを止める。OQ-RND-06） |
| `edc:e2e:expire_archive[試験 OID]` | アーカイブの満了日と保持期限を昨日にする（`lifecycle.spec.ts` が満了の後の通知・廃棄を試すため） |

</details>

<details>
<summary>テストの書き方</summary>

- 要求 ID を `urs:` タグで付けます（例: `it "…", urs: "URS-SEC-006"`）。トレーサビリティマトリクスはこのタグから作ります（[DS-01] 11 章）。
- 準備のデータは `spec/support/edc_factory.rb` で、`edc_app` の接続・RLS の下で作ります。各テストは 1 つのトランザクションに入れ、最後に取り消します（`edc_app` には DELETE がないため、Rails のフィクスチャは使わない）。
- RLS・トリガの確認は、実際の PostgreSQL で行います（SQLite などは使わない）。
- 非盲検の接続は DB ロール `edc_unblinded` です（パスワードは `~/.pgpass`）。RSpec は 1 つのトランザクションで動くため、非盲検の処理は `SET LOCAL ROLE edc_unblinded` で同じ接続を使います。このために `edc:db:bootstrap` が、開発の DB に `GRANT edc_unblinded TO edc_app WITH INHERIT FALSE, SET TRUE` を付けます。**本番の DB には付けません。**

</details>

### 3.3 DB

| コマンド | すること |
|---|---|
| `bin/rails edc:db:setup` | DB ロールと、開発・テストの DB を作る（初めに 1 回） |
| `bin/rails edc:db:check` | DB が今の DDL から作られているかを確かめる |
| `bin/rails edc:db:rebuild` | DDL を直した後に DB を作り直す（`RAILS_ENV=test` も） |
| `bin/rails db:migrate` | DDL の後のマイグレーション（環境の行など）。`edc:db:rebuild` は最後にこれも流す |

DDL を直したとき（本番の DB ができるまで）:

1. `../design/detailed/ddl/` を直し、DDL のテスト（`ci/run_oq.ps1` か `design/detailed/ddl/tests/run_tests.ps1`）で確かめる。
2. `bin/rails edc:db:rebuild` と `RAILS_ENV=test bin/rails edc:db:rebuild` で DB を作り直す。DB が古いままだと、`bundle exec rspec` は始めに止まる（DDL の SHA-256 を、データベースのコメントと比べる）。
3. 動いているサーバ（3000・3001）を止めて、起動し直す。

本番の DB ができた後は、基準の DDL を固定し、変更は新しいマイグレーションに書きます。

### 3.4 定期ジョブ

`bin/rails` の後に名前を付けて流します（例: `bin/rails edc:jobs:exports`。中身は `lib/tasks/edc_jobs.rake`）。開発では、試したいときに手で流します。

| 間隔 | 名前 | すること |
|---|---|---|
| 数分ごと | `edc:jobs:resume` | 展開・再起動で止まった、公開の後の移行と全例バッチを続ける（StalledWork） |
| 数分ごと | `edc:jobs:exports` | 処理待ちの出力と、完了の記録の前に止まった出力を処理する |
| 数分ごと | `edc:jobs:archives` | 作成中のアーカイブを進め、保持期限を記録し、満了前の通知を送り、廃棄を承認したものを保持期限の後に消す |
| 数分ごと | `edc:jobs:malware_results` | プロトコルの原本のマルウェアの検査（GuardDuty）の結果を記録する（AWS だけ。[DS-01] 10.7） |
| 5 分ごと | `edc:jobs:queue_check` | ジョブのキューの見張り（本番・UAT）。失敗の一覧と片付けは `edc:jobs:queue_failed`（`RETRY=<番号か all>`・`DISCARD=<番号>`） |
| 置かれたときと数分ごと | `edc:jobs:release_inbox` | 本番の受け取り箱の公開のパッケージを取り込む（本番だけ。`EDC_ENVIRONMENT=production`） |
| 置かれたときと数分ごと | `edc:jobs:release_results` | 本番の結果の知らせを UAT に記録する（UAT・開発だけ。リリースの画面を開いたときにも記録する） |
| 毎時 | `edc:jobs:query_digest` | 施設への未回答のクエリのまとめ（施設の時刻で 8 時台の施設にだけ送る） |
| 毎時 | `edc:jobs:visit_digest` | 期限切れの Visit のまとめ（施設の時刻で月曜の 8 時台の施設にだけ送る。件数とリンクだけ） |
| 毎晩 | `edc:jobs:checks_nightly` | エディットチェックの全例バッチを、試験ごとに依頼する |
| 毎晩 | `edc:jobs:query_drafts_expire` | 根拠の値が変わった AI の下書きを期限切れにする（`checks_nightly` の全例バッチの後） |
| 毎晩 | `edc:jobs:recompute_nightly` | フリーズ・ロックの解除の後の、自動計算のやり直しを拾い直す（`checks_nightly` の前） |
| 毎晩 | `edc:jobs:sig_verify` | 有効な電子署名の内容のハッシュを検証して記録する（不一致は `audit.read` を持つ人にメール） |
| 毎晩 2:00 | `edc:jobs:rand_verify` | 割付のリプレイ検証（R）を流す（`Rscript` と `jsonlite` が要る） |
| 毎日 | `edc:jobs:identity_daily` | 長期未使用の無効化、パスワードの期限の予告 |
| 毎日 | `edc:jobs:mcp_reads_prune` | MCP の読み取り数の作業表の古い行を消す |
| 毎日 | `edc:jobs:audit_verify` | 監査証跡の連鎖を、前回の続きから検証して記録する（30 日ごとに全件。不一致は QA とシステム管理者にメール） |
| 毎日 | `edc:jobs:audit_export` | 監査証跡を、前回の続きから外部保管に書き出す（手元は `storage/audit/`、本番は S3）。`python3 lib/audit/audit_verify.py storage/audit/<試験 OID>` で、DB なしに検証できる |

### 3.5 管理タスク

**`[SHA256=…]` のあるタスクは、付けなければ試すだけです。** 出た値を確かめてから、付けて流し直します。

| コマンド | すること |
|---|---|
| `bin/rails edc:admin:bootstrap EMAIL=… NAME=… VERIFICATION=… REASON=…` | 最初の利用者の管理者を招待する（利用者の管理者がいないときだけ。[DS-01] 10.4） |
| `bin/rails edc:access:global_roles` | 標準の管理者権限を DB に入れる（導入と版の更新のたび。`edc:dev:seed` も呼ぶ） |
| `bin/rails edc:access:revoke_all REASON=…` | 全員のセッション・AI の接続・未使用の再設定のリンクを終わらせる（DB を戻した後・漏えいの疑い。[DS-02] 7.2） |
| `bin/rails edc:oauth:register_client` | Claude Code 用の OAuth クライアントを登録する（`edc:dev:seed` も呼ぶ） |
| `bin/rails edc:archives:purge[DEMO-001]` | 確定したアーカイブと照合して、**試験のデータを DB から削除する**（角かっこの中は試験 OID。接続は `migrator`。前提がそろっていなければ、揃えるジョブの名前を出して止まる。途中で止まったら同じコマンドで続きから。[DS-13] 9 章） |
| `bin/rails edc:rand:restore_file OID=… FILE=…` | 割付の元の記録を書き出す（**群を含む**。DB を戻した後。[DS-09] 5.8） |
| `bin/rails edc:rand:restore OID=… FILE=… PERFORMED_BY=… CONFIRMED_BY=… REASON=… [SHA256=…]` | 失った割付を入れ直す（SHA256 がなければ試すだけ） |
| `bin/rails edc:audit:branch PERFORMED_BY=… CONFIRMED_BY=… REASON=… [SHA256=…]` | 復元で外れた外部保管を探して登録する（DB を戻した後。SHA256 がなければ探すだけ。[DS-01] 7.7） |
| `bin/rails edc:licenses` | 使っている部品のライセンスの一覧（`../THIRD_PARTY_LICENSES.md`）を作り直す（gem・npm の部品を変えたら流す） |

## 4. 主要な機能とコード

くわしい決まりは設計書にあります。コントローラは `app/controllers/`、画面は `app/javascript/pages/` にあります。

直すときの注意:

- **写しは直さず、元を直します。** `lib/edc_spec/` の `ecdsl.rb`・`spec_yaml.rb` は `../spec/ruby/lib` の写し、`config/mcp/` は `../mcp/schema/generated` の写しです（直すのは `../mcp/schema/tools.yaml`）。
- 付属のフォント `vendor/fonts/noto-sans-jp/` は OFL 1.1 です。
- 割付の再計算（`lib/r_verify/r_verify.R`）は、アプリの割付の処理とは独立に書いた R です（[DS-14] 決定 3）。

### 4.1 基盤と認証

| 機能 | 内容 | 主なコード | 設計 |
|---|---|---|---|
| DB の作成 | 詳細設計の DDL 01〜14 を、`edc_migrator` の接続で流して作ります。 | `lib/edc/ddl.rb`、`lib/tasks/edc_db.rake` | [DS-01] 4.1・4.2・10.1・15 章 |
| 環境の印 | dev / uat / production を DB に入れます。環境変数 `EDC_ENVIRONMENT` で決まり、開発・テストは既定で dev です。 | `db/migrate/20261205000001_set_edc_environment.rb` | [DS-05] 2 章 |
| 要求の文脈と要求 ID | だれの・どの要求かを処理の間持ち回り、要求ごとに `req_` で始まる ID（ULID）を付けます。 | `app/lib/request_context.rb` | [DS-01] 2 章 |
| トランザクションと RLS | 接続ごとのセッション変数で、付与のある試験の行だけが見えるようにします。 | `app/lib/db/scope.rb` | [DS-01] 4.3 |
| 権限の判定 | 試験スコープ・権限・職務分離を 1 か所で確かめます。 | `app/lib/access/`、`config/access/` | [DS-01] 5 章 |
| サービスの骨格とロールの付与 | 書き込みの処理は `ApplicationService` の形にそろえます。 | `app/services/application_service.rb` | [DS-01] 3.1・5.6 |
| 監査証跡とアクセスログ | 操作の種類は `actions.yml` に定義し、書き込みは DB の関数だけが行います。 | `app/lib/audit.rb`、`config/audit/actions.yml` | [DS-01] 7・8 章 |
| ログインとセッション | ID とパスワード → TOTP の 2 段です。ロックと自動解除、無操作の時間切れもここです。 | `app/services/identity/`、`config/identity.yml` | [DS-02] 6・7 章 |
| パスワード | 規則（よく使われるパスワードの一覧との照合）・変更・期限切れ・再設定です。 | `app/lib/identity/password_policy.rb`、`config/identity/`（一覧） | [DS-02] 2 章、4 章 |
| 多要素認証 | QR での登録、復旧コード、管理者がリセットした後の再登録です。 | `app/services/identity/mfa.rb` | [DS-02] 5 章 |
| 招待と有効化 | 招待のメールアドレスがログイン ID になります。試験の利用者の画面もここです。 | `app/services/identity/invite.rb`、`study_members_controller.rb` | [DS-02] 9 章 |
| 電子署名の再認証 | 署名の直前に、本人をもう一度確かめます（署名の画面は 4.4）。 | `app/services/identity/reauthenticate.rb` | [DS-02] 8 章 |
| 利用者の管理 | ロック解除・無効化・再有効化・多要素認証のリセット・セッションの終了・再設定のリンクです。 | `app/services/identity/admin.rb` | [DS-02] 3.1 |
| 管理者権限 | 試験に属さない標準の権限の付け外しと、最初の利用者の管理者の導入です。試験の付与の取り消しもここです。 | `app/lib/access/global_roles.rb`、`config/access/standard_global_roles.yml` | [DS-01] 5.2・5.6・10.4・17 章、[DS-02] 9.1・16.4 |
| 通知メールと日次ジョブ | メールは、コミットの後に送ります。 | `app/lib/notify.rb`、`lib/tasks/edc_jobs.rake` | [DS-02] 10・12 章 |
| OAuth 2.1 の認可サーバ | Doorkeeper で、PKCE（S256）・`resource`・`iss`・リフレッシュの回転と再使用の検出に対応します。本人の「接続中のアプリ」もここです。 | `config/initializers/doorkeeper.rb`、`app/controllers/oauth/` | [DS-02] 11 章、16.2 |
| OAuth クライアントの登録 | Claude Code 用のクライアントを登録するタスクです。 | `lib/tasks/edc_oauth.rake` | [DS-02] 11.1 |

### 4.2 試験の定義（spec）

| 機能 | 内容 | 主なコード | 設計 |
|---|---|---|---|
| 試験の一覧 | 付与のある試験だけを出すホームの画面です。 | `app/controllers/home_controller.rb` | [DS-01] 4.3 |
| 試験の作成 | 標準のロールと、最初の DM・LEAD_DM の付与を作ります。本番環境のほかでは、UAT 用の施設 T01〜T03 も作ります。 | `app/services/studies/create.rb` | [DS-01] 5.2、[DS-03] 18 章、[DS-04] 3.1 |
| テスト用の役 | UAT・開発で、`uat.test` を持つ人が T01〜T03 の施設単位のロールに切り替えます。本番環境では使えません。 | `app/lib/access/test_role.rb` | [DS-01] 5.7、[DS-02] 16.7、[DS-04] 4.2 |
| spec の検証エンジン | 安全な読み込み・スキーマ・lint・EC テスト・正規化（JCS）・差分と移行の分類です。 | `lib/edc_spec/`、`config/spec/`、`bin/spec_lint` | [DS-03] 4〜6 章 |
| spec の取り込みと版 | 差分と検査を見て（plan）から適用します。版の一覧（CSV）・詳細・YAML の書き出しもここです。 | `app/services/study_build/`、`app/lib/study_build/plan.rb` | [DS-03] 3〜7・11 章 |
| spec のビューアー | 版の詳細のタブで、概要・フォーム・コードリスト・チェック・変更点を人が読める形で見せます。 | `app/lib/study_build/spec_view.rb`、`app/javascript/components/spec/` | [DS-03] 決定 7・20・21、19 章・30 章・31 章 |
| AI の変更のレビュー | AI が作った・変えた要素を、1 つずつレビュー済みにするか差し戻します。未レビューが残ると UAT に展開できません。 | `app/lib/study_build/review_list.rb` | [DS-03] 決定 1・13・14、8 章 |
| 画面編集 | 下書きの改訂のラベル・許容範囲・選択肢・並び順などを画面で直します。差分と検査を見て、変更理由を書いて適用します。 | `app/lib/study_build/spec_edits.rb` | [DS-03] 決定 3・10・22、11.1・21 章・34 章 |
| フォームのプレビュー | 入力画面と同じ部品で、表示条件・自動計算・エディットチェックを試します。保存はしません。 | `app/lib/data_capture/preview.rb` | [DS-03] 決定 15、22 章 |
| 版の出力 | CRF 仕様書（Excel・PDF）、CRF 見本と aCRF（HTML・PDF）、YAML です。PDF はサーバの Chromium と LibreOffice が作ります。 | `app/lib/study_build/crf_output.rb`、`app/lib/documents/pdf.rb` | [DS-03] 決定 11、23 章、[DS-12] 4.7・11 章 |
| プロトコル原本 | 版と SHA-256 を付けて保管します。開発・テストは手元の `storage/` に置き、マルウェアの検査はスタブです。 | `app/services/protocol_documents/`、`app/lib/file_store.rb` | [DS-03] 9 章 |
| CRF ライブラリ | 試験をまたいで使うフォームの登録と承認です。 | `app/services/library/` | [DS-03] 10 章 |
| UAT 展開 | 版の詳細の画面か、MCP（`target: uat`）から、版を UAT で使えるようにします。 | `app/services/release/deploy_uat.rb` | [DS-11] 4・12 章 |

### 4.3 施設・症例・データ入力

| 機能 | 内容 | 主なコード | 設計 |
|---|---|---|---|
| 試験の施設 | 追加（施設番号は自動の連番）・属性・状態の変更と、CSV・Excel の一括取り込みです。登録開始には、確認の印と責任医師が要ります。 | `app/services/sites/`、`app/lib/sites/` | [DS-04] |
| 症例 | 登録（番号は DB が決める）・状態の変更・施設の移動と、症例 × Visit の表です。治療終了・完了・中止は、spec で指定したフォームの入力完了で DB が変えます。 | `app/services/subjects/`、`app/lib/subjects/grid.rb` | [DS-05] 3・4・7・9 章 |
| Visit の予定 | 起点の日付から、予定日・許容範囲・入力期限を出して、一覧に印を付けます。期限切れは、週 1 回のまとめのメールで知らせます。 | `app/lib/subjects/schedule.rb` | [DS-05] 決定 14・7.2、27 章 |
| フォーム入力 | 値の検証・表示条件・自動計算は、入力の途中もサーバで評価します。入力完了の後の変更には理由が要ります。 | `app/lib/data_capture/`、`app/services/data_capture/` | [DS-05] 5・6・10・13 章 |
| ログ形式の行のしぼり込み | 有害事象などの行をたたんで要約を出し、クエリ・誤り・未入力や文字でしぼり込みます。 | `app/javascript/components/form/LogRows.tsx` | [DS-05] 決定 8、20 章 |
| 行ごとの入力完了 | log の Visit のフォームは、1 事象（行）ごとに一時保存・入力完了・取り消しをします。フォームの入力完了は、DB が行から決めます。 | `app/services/data_capture/save_form.rb` | [DS-05] 決定 12・6.4、25 章 |
| エディットチェック | 保存と同じトランザクションで評価し、入力完了でシステムクエリを作り、直ると自動で閉じます。毎晩・展開の直後・手動の全例バッチもあります。 | `app/lib/checks/`、`app/services/checks/` | [DS-06] 5〜9・16 章、[DS-08] 19 章 |
| UAT のテストデータ | テスト症例 `TEST-…` と値を、MCP から作ります（plan → 適用、入れ直し）。 | `app/services/data_capture/test_data.rb` | [DS-05] 11 章、[DS-08] 18 章 |

### 4.4 クエリ・割付・署名

| 機能 | 内容 | 主なコード | 設計 |
|---|---|---|---|
| クエリ | 発行・回答・再質問・クローズと、一覧（CSV）です。施設には、毎朝まとめのメールを送ります。 | `app/services/queries/`、`app/lib/queries/` | [DS-07] 5・8・9・11・17 章 |
| AI のクエリの下書き | AI は下書きだけを作り、人が承認・直して承認・却下をします。根拠の値が変わった下書きは期限切れになります。 | `app/lib/queries/drafts/`、`app/services/queries/drafts/` | [DS-07] 7・10・12・18 章 |
| 割付 | 症例の詳細の割付の Visit のカードから割り付けます。緊急キーオープン、群ごとの割付、同じ症例の再割付（5 段まで）もここです。 | `app/lib/randomization/`、`app/services/randomization/` | [DS-09] 5・8・9・12・19 章 |
| 割付（非盲検） | 別の DB の接続（`edc_unblinded`）だけが群を読めます。割付の一覧・割付表・リプレイ検証（R）の画面です。 | `app/models/unblinded_record.rb`、`lib/r_verify/r_verify.R` | [DS-09] 7・10・12・19 章、[DS-01] 4.3 |
| 割付のシミュレーション | 想定を入れて依頼すると、R が妥当性レポート（HTML）を作ります。実際の割付は使いません。 | `app/services/randomization/simulate.rb`、`lib/r_verify/r_simulate.R` | [DS-09] 決定 24・11 章・26 章、[DS-13] 20.7 |
| キーオープン | 試験単位のロックの間に DM が申請し、別の人が承認します（電子署名。取り消せない）。承認の後は、データの出力に群が入ります。 | `app/services/randomization/key_open.rb` | [DS-09] 決定 21・8.1・23 章、[DS-12] 決定 29 |
| 電子署名 | 症例かフォームの単位で署名します。1 回の再認証で 100 件までまとめられ、毎晩、内容のハッシュを検証します。 | `app/services/signatures/sign.rb`、`app/lib/signatures/` | [DS-10] 4・14 章、決定 11・12・15 |
| SDV | 項目ごとに、済み・未了・SDV 後に修正を記録します。SDV の画面で、SDV した値と今の値を見比べます。 | `app/lib/sdv/`、`app/services/sdv/` | [DS-10] 5・14 章、決定 13 |
| フリーズとロック | フォーム・症例・試験の単位でかけます。ロックの解除には、申請と承認が要ります。 | `app/lib/locks/`、`app/services/locks/` | [DS-10] 6・14 章、決定 14・16・17、[DS-06] 7 章 |

### 4.5 公開・出力・アーカイブ

| 機能 | 内容 | 主なコード | 設計 |
|---|---|---|---|
| 公開（UAT の側） | 前提条件を確かめ、署名（ECDSA P-256）したパッケージを本番の受け取り箱に送ります。本番の結果の知らせも記録します。 | `app/lib/release/`、`releases_controller.rb` | [DS-11] 5・9・11・12・18 章 |
| 公開（本番の側） | パッケージの署名を確かめて取り込み、承認（電子署名）の後に、既存のフォームの移行と自動計算のやり直しをします。 | `app/services/release/`、`app/jobs/release/` | [DS-11] 6〜8・18 章、[DS-05] 8 章 |
| 監査証跡の画面 | 監査証跡・アクセスログ・署名の検証・MCP の plan を、絞り込んで見ます。検索の条件もアクセスログに残ります。 | `app/lib/audit/search.rb`、`app/javascript/pages/Audit/` | [DS-12] 8 章 |
| 出力 | データの CSV（SAS の読込プログラム付き）・ダミーデータ・記録の CSV と PDF を、裏で作って zip にします。依頼した本人だけが、7 日までダウンロードできます。 | `app/services/exports/request.rb`、`app/lib/exports/` | [DS-12] 4〜7 章・20.2〜20.6・20.8・20.11 |
| 割付群の出力 | 割付（非盲検）の画面から、群を含む CSV と SAS の読込プログラムを出します。盲検の出力の一覧には出ません。 | `app/services/exports/request_assignments.rb`、`app/lib/exports/assignments.rb` | [DS-12] 7.5・20.13 |
| KRI | 施設ごとの 11 の指標と、試験の中央値を並べます。基準日は今日、猶予日数は 7 日で固定です。 | `app/lib/kri/stats.rb` | [DS-12] 10 章・20.12 |
| 試験の終了とアーカイブ | 9 つの条件を確かめて、申請・承認で試験を終えます。アーカイブを作って独立に検証し、確定の後に DB から削除できます。 | `app/services/study_lifecycle/requests.rb`、`app/lib/archives/` | [DS-13] 決定 25〜31・20.1・20.2 |
| 全体のアーカイブ | 終わった試験のアーカイブのダウンロード、保存期間の延長、廃棄です。延長と廃棄には、申請と承認（電子署名）が要ります。 | `app/services/archives/requests.rb`、`app/lib/archives/global_view.rb` | [DS-13] 決定 37〜40・20.5 |

### 4.6 MCP と画面の土台

| 機能 | 内容 | 主なコード | 設計 |
|---|---|---|---|
| MCP サーバ | `/mcp` で、公式 SDK `mcp` のステートレスのサーバを動かします。ツールは UAT・開発で 34 個、本番で 23 個です（下の一覧）。 | `app/lib/mcp/`、`config/mcp.yml`、`config/mcp/` | [DS-08] 3〜6・9・17・18 章、[DS-04] 9・14 章 |
| AI ビュー | AI に渡す値を変換します（相対日・識別情報の秘匿・伏せ字）。読み取りを記録し、1 日の目安を超えると警告のメールを送ります。 | `app/lib/ai_view/`、`app/lib/mcp/read_log.rb` | [DS-08] 7・8・18 章 |
| Claude Code を開くボタン | PC の起動用プログラム `edc-claude://open` で、この環境の MCP だけをつなぎます。準備のない PC では `claude-cli://open` を使います。 | `app/javascript/components/ClaudeCodeLauncher.tsx` | [DS-03] 決定 6・19 章、[DS-08] 決定 11・12 |
| 画面の土台 | 画面はすべて React で、esbuild で 1 つにまとめます。文言は `config/locales/frontend.*.yml` にあります。 | `app/javascript/`、`app/controllers/concerns/inertia_pages.rb` | [DS-05] 10・13 章、[DS-02] 7 章 |
| ロゴとアプリ名 | DaybrAIk のロゴとアイコンです。作り方は [`../logo/README.md`](../logo/README.md) にあります。 | `app/javascript/components/Brand.tsx`、`public/brand` | [DS-05] 19 章 |

<details>
<summary>MCP のツールの一覧</summary>

- UAT・開発と本番の両方（23 個）: `whoami`・`study_list`・`study_get`・`spec_get`・`protocol_get`・`release_status`・`site_list`・`site_plan`・`site_apply`・`role_list`・`user_list`・`user_plan`・`user_apply`・`subject_list`・`form_data_get`・`data_listing`・`deviation_list`・`query_list`・`query_stats`・`query_draft_plan`・`query_draft_apply`・`query_draft_list`・`kri_get`
- UAT・開発だけ（11 個）: `spec_validate`・`spec_plan`・`spec_apply`・`spec_review_list`・`library_list`・`library_get`・`uat_testdata_plan`・`uat_testdata_apply`・`uat_check_run`・`release_plan`・`release_apply`

</details>

<details>
<summary>機能ごとのファイルの一覧（すべて）</summary>

コントローラの名前だけのものは `app/controllers/`、`pages/`・`components/`・`lib/*.ts` だけのものは `app/javascript/` の下です。

**4.1 基盤と認証**

- DB の作成: `db/migrate/20261204000001_baseline_ddl.rb`、`lib/edc/ddl.rb`、`lib/tasks/edc_db.rake`
- 環境の印: `db/migrate/20261205000001_set_edc_environment.rb`（環境変数 `EDC_ENVIRONMENT`。開発・テストは既定で dev）
- 要求の文脈と要求 ID: `app/lib/request_context.rb`、`app/models/current.rb`、`lib/edc/request_id_middleware.rb`
- トランザクションと RLS: `app/lib/db/scope.rb`
- 権限の判定: `app/lib/access/`、`config/access/`
- サービスの骨格とロールの付与: `app/services/application_service.rb`、`app/services/access/grant.rb`
- 監査証跡とアクセスログ: `app/lib/audit.rb`、`config/audit/actions.yml`、`app/models/access_log.rb`
- ログインとセッション: `app/services/identity/`、`app/lib/identity/`、`app/controllers/sessions_controller.rb`、`config/identity.yml`
- パスワード: `app/lib/identity/password_policy.rb`、`app/services/identity/password_*.rb`、`change_password.rb`、`passwords_controller.rb`、`password_resets_controller.rb`
- 多要素認証: `app/services/identity/mfa.rb`、`recovery_codes.rb`、`enroll_step.rb`、`accounts_controller.rb`
- 招待と有効化: `app/services/identity/invite.rb`、`invitation.rb`、`study_members_controller.rb`、`invitations_controller.rb`
- 電子署名の再認証: `app/services/identity/reauthenticate.rb`
- 利用者の管理: `app/services/identity/admin.rb`、`app/controllers/admin/users_controller.rb`
- 管理者権限: `config/access/standard_global_roles.yml`、`app/lib/access/global_roles.rb`、`app/services/access/global_grant.rb`・`global_revoke.rb`・`revoke.rb`、`app/services/identity/bootstrap_admin.rb`、`lib/tasks/edc_admin.rake`
- 通知メールと日次ジョブ: `app/mailers/identity_mailer.rb`、`app/lib/notify.rb`、`app/services/identity/daily_job.rb`、`lib/tasks/edc_jobs.rake`
- OAuth 2.1 の認可サーバ: `config/initializers/doorkeeper.rb`、`app/controllers/oauth/`、`well_known_controller.rb`、`connections_controller.rb`、`app/services/identity/oauth_grants.rb`、`config/mcp.yml` の `oauth`
- OAuth クライアントの登録: `bin/rails edc:oauth:register_client`（`lib/tasks/edc_oauth.rake`。`edc:dev:seed` も呼ぶ）

**4.2 試験の定義（spec）**

- 試験の一覧: `app/controllers/home_controller.rb`
- 試験の作成: `app/services/studies/create.rb`、`studies_controller.rb`、`config/access/standard_roles.yml`
- テスト用の役: `app/lib/access/test_role.rb`、`app/services/access/test_role_start.rb`・`test_role_stop.rb`、`test_roles_controller.rb`、`app/javascript/components/TestRoleSwitcher.tsx`
- spec の検証エンジン: `lib/edc_spec/`、`config/spec/`、`bin/spec_lint`（`ecdsl.rb`・`spec_yaml.rb` は `../spec/ruby/lib` の写し。直すのは元のほう）
- spec の取り込みと版: `app/services/study_build/`、`app/lib/study_build/plan.rb`・`plan_spec.rb`、`spec_imports_controller.rb`、`study_versions_controller.rb`、`app/lib/csv_text.rb`
- spec のビューアー: `app/lib/study_build/spec_view.rb`、`lib/edc_spec/arm_codelist.rb`、`app/javascript/components/spec/`、`pages/StudyVersions/Show.tsx`
- AI の変更のレビュー: `app/services/study_build/record_review.rb`・`reject_element.rb`、`app/lib/study_build/review_list.rb`・`revert_spec.rb`、`spec_reviews_controller.rb`、`app/javascript/components/spec/SpecAiChanges.tsx`・`ReviewPanel.tsx`
- 画面編集: `app/lib/study_build/spec_edits.rb`、`app/services/study_build/edit_spec.rb`、`spec_edits_controller.rb`、`app/javascript/lib/specEdits.ts`、`components/spec/SpecEditPanel.tsx`・`SpecEditConfirm.tsx`・`EditButton.tsx`
- フォームのプレビュー: `app/lib/data_capture/preview.rb`、`form_previews_controller.rb`、`components/spec/FormPreview.tsx`
- 版の出力: `app/lib/study_build/crf_output.rb`・`crf_sample.rb`、`pages/StudyVersions/CrfSample.tsx`、`app/lib/documents/pdf.rb`（Ferrum とヘッドレス Chromium）、`app/lib/documents/office_pdf.rb`（LibreOffice）、`app/lib/study_build/revision_history.rb`、`study_versions_controller.rb`（`crf_spec`・`crf_sample`）、`components/spec/CrfSampleModal.tsx`、`lib/edc_spec/crf_spec_sheet.rb`、`vendor/fonts/noto-sans-jp/`（OFL 1.1）、`bin/crf_spec_sheet`（Python 版との一致の確かめ用）
- プロトコル原本: `app/services/protocol_documents/`、`app/lib/file_store.rb`、`protocol_documents_controller.rb`
- CRF ライブラリ: `app/services/library/`、`app/lib/study_build/library_content.rb`、`library_forms_controller.rb`
- UAT 展開: `app/services/release/deploy_uat.rb`・`plan_uat.rb`、`study_versions_controller.rb`

**4.3 施設・症例・データ入力**

- 試験の施設: `app/services/sites/`、`app/lib/sites/`（`notice.rb` がメール）、`app/mailers/sites_mailer.rb`、`app/services/change_requests/`、`study_sites_controller.rb`、`site_imports_controller.rb`、`site_list_edits_controller.rb`、`change_requests_controller.rb`（gem `roo`・`caxlsx`）
- 症例: `app/services/subjects/`、`app/lib/subjects/grid.rb`、`subjects_controller.rb`、`app/javascript/pages/Subjects/`
- Visit の予定: `app/lib/subjects/schedule.rb`・`schedule_digest.rb`、`app/mailers/subjects_mailer.rb`、`lib/schedule.ts`、`components/StatusBadge.tsx`（`ScheduleBadge`）、`pages/Subjects/`、`lib/tasks/edc_jobs.rake`（`edc:jobs:visit_digest`）
- フォーム入力: `app/lib/data_capture/`、`app/services/data_capture/`、`form_entries_controller.rb`、`app/javascript/pages/Forms/`、`app/javascript/components/form/`
- ログ形式の行のしぼり込み: `app/javascript/components/form/LogRows.tsx`、`pages/Forms/Entry.tsx`
- 行ごとの入力完了: `app/services/data_capture/save_form.rb`・`reopen_form.rb` の `row:`、`app/lib/data_capture/form_state.rb`、`app/lib/checks/subject_data.rb`、`pages/Forms/Entry.tsx`、`lib/formModel.ts`、DDL `05_subjects.sql`（`edc_form_rows_sync`）
- エディットチェック: `app/lib/checks/`、`app/services/checks/`、`app/jobs/checks/`、`app/mailers/checks_mailer.rb`、`check_runs_controller.rb`、`app/lib/mcp/tools/uat_check_run.rb`
- UAT のテストデータ: `app/services/data_capture/test_data.rb`、`app/lib/mcp/tools/uat_testdata_*.rb`

**4.4 クエリ・割付・署名**

- クエリ: `app/services/queries/`、`app/lib/queries/`、`queries_controller.rb`、`app/mailers/queries_mailer.rb`、`app/javascript/pages/Queries/`、`app/javascript/components/queries/`
- AI のクエリの下書き: `app/lib/queries/drafts/`、`app/services/queries/drafts/`、`app/lib/queries/stats.rb`・`points.rb`・`draft_view.rb`、`query_drafts_controller.rb`、`app/javascript/pages/QueryDrafts/`、`app/lib/mcp/tools/query_*.rb`・`deviation_list.rb`
- 割付: `lib/edc_spec/randomizations.rb`、`app/lib/randomization/`、`app/services/randomization/allocate.rb`・`unblind.rb`、`subjects_controller.rb`、`randomization_mismatches_controller.rb`、`app/mailers/randomization_mailer.rb`、`app/javascript/components/randomization/`
- 割付（非盲検）: `app/models/unblinded_record.rb`、`app/lib/db/scope.rb`、`app/lib/tabular_file.rb`、`app/services/randomization/lists.rb`、`app/lib/randomization/verify.rb`・`unblinded_view.rb`、`app/jobs/randomization/`、`randomization_unblinded_controller.rb`、`app/javascript/pages/Randomization/`
- 割付のシミュレーション: `app/services/randomization/simulate.rb`、`app/jobs/randomization/simulate_job.rb`、`lib/r_verify/r_simulate.R`、`app/javascript/pages/Randomization/Simulations.tsx`
- キーオープン: `app/services/randomization/key_open.rb`、`app/lib/locks/view.rb`・`notice.rb`、`app/lib/randomization/key_open_view.rb`、`key_opens_controller.rb`、`app/javascript/pages/KeyOpen/Index.tsx`、`app/lib/exports/package.rb`・`data_files.rb`・`dummy.rb`
- 電子署名: `app/lib/signatures/`、`app/services/signatures/sign.rb`、`signatures_controller.rb`、`app/jobs/signatures/`、`app/mailers/signatures_mailer.rb`、`app/javascript/components/review/SignDialog.tsx`・`SignatureCard.tsx`、`app/javascript/pages/Signatures/`
- SDV: `app/lib/sdv/`、`app/services/sdv/`、`sdv_controller.rb`、`app/javascript/components/review/Sdv.tsx`、`app/javascript/pages/Sdv/`
- フリーズとロック: `app/lib/locks/`、`app/services/locks/`、`locks_controller.rb`、`app/mailers/locks_mailer.rb`、`app/javascript/components/review/LockControls.tsx`、`app/javascript/pages/Locks/`、`app/lib/checks/reconcile.rb`

**4.5 公開・出力・アーカイブ**

- 公開（UAT の側）: `app/lib/release/`、`app/lib/release/plan_production.rb`・`build_package.rb`・`send_package.rb`・`record_result.rb`・`receive_results.rb`・`send_result.rb`、`releases_controller.rb`、`app/javascript/pages/Releases/`、`app/lib/mcp/tools/release_*.rb`
- 公開（本番の側）: `app/services/release/import_package.rb`・`approve.rb`・`reject.rb`・`migrate.rb`、`app/lib/release/recompute.rb`、`app/jobs/release/`、`app/mailers/release_mailer.rb`、`change_requests_controller.rb`、`app/javascript/components/release/PublishRequest.tsx`
- 監査証跡の画面: `app/lib/audit/search.rb`、`app/controllers/audit_trails_controller.rb`・`admin/audit_trails_controller.rb`・`concerns/audit_pages.rb`、`app/javascript/pages/Audit/`、`config/audit/actions.yml`（`db_actions`）
- 出力: `app/services/exports/request.rb`、`app/lib/exports/`（ダミーデータは `dummy.rb`、カットオフは `cutoff.rb`、SAS は `sas_program.rb`、出力の記録は `record_pdf.rb`、記録は `records.rb`・`table_pdf.rb`）、`app/jobs/exports/build_job.rb`、`app/controllers/exports_controller.rb`・`concerns/export_job_pages.rb`、`app/javascript/pages/Exports/`・`components/ExportJobsTable.tsx`・`components/audit/AuditExportButton.tsx`・`pages/Audit/Exports.tsx`、`lib/tasks/edc_jobs.rake`（`edc:jobs:exports`）
- 割付群の出力: `app/services/exports/request_assignments.rb`、`app/lib/exports/assignments.rb`、`app/lib/exports/build.rb`（非盲検の接続）、`app/controllers/randomization_unblinded_controller.rb`、`app/javascript/pages/Randomization/Exports.tsx`
- KRI: `app/lib/kri/stats.rb`、`app/controllers/kri_controller.rb`、`app/javascript/pages/Kri/Index.tsx`、`app/lib/exports/records.rb`（CSV）、`app/lib/mcp/tools/kri_get.rb`
- 試験の終了とアーカイブ: `app/lib/archives/purge.rb`・`purge_readiness.rb`・`object_lock.rb`、`lib/tasks/edc_archives.rake`、`app/services/study_lifecycle/requests.rb`、`app/lib/study_lifecycle/view.rb`・`notice.rb`、`app/mailers/study_lifecycle_mailer.rb`、`study_lifecycles_controller.rb`、`app/javascript/pages/Lifecycle/Index.tsx`、`app/javascript/layout/AppLayout.tsx`（帯）、`app/lib/db/errors.rb`、`app/lib/archives/`（ワーカー `build.rb`・盲検の部分 `package.rb`・`data_package.rb`・`crf_pdfs.rb`・`casebooks.rb`・非盲検の部分 `unblinded.rb`・検証 `verify.rb`）、`lib/archive/verify_archive.py`、`app/jobs/archives/build_job.rb`、`lib/tasks/edc_jobs.rake`（`edc:jobs:archives`）
- 全体のアーカイブ: `app/controllers/admin/archives_controller.rb`、`app/services/archives/requests.rb`、`app/lib/archives/global_view.rb`・`dispose.rb`・`notices.rb`・`notice.rb`、`app/jobs/archives/dispose_job.rb`、`app/mailers/archive_mailer.rb`、`app/javascript/pages/Admin/Archives/`、`app/lib/db/scope.rb`（`archives: true`）、`config/access/standard_global_roles.yml`

**4.6 MCP と画面の土台**

- MCP サーバ: `app/lib/mcp/`、`config/mcp.yml`、`config/mcp/`（`../mcp/schema/generated` の写し。直すのは `../mcp/schema/tools.yaml`）
- AI ビュー: `app/lib/ai_view/`、`app/lib/mcp/read_log.rb`、`app/mailers/mcp/`
- Claude Code を開くボタン: `app/javascript/components/ClaudeCodeLauncher.tsx`、`app/lib/mcp/policy.rb`（`AI_DRAFT_PERMISSIONS`）
- 画面の土台: `app/javascript/`、`app/controllers/concerns/inertia_pages.rb`、`app/javascript/layout/AuthLayout.tsx`、`app/views/layouts/inertia.html.erb`、`esbuild.config.mjs`、`package.json`
- ロゴとアプリ名: `app/javascript/components/Brand.tsx`、`public/brand`・`public/icon.png` など（作り方は `../logo/README.md`）

</details>

## 5. 未実装・AWS 構築で差し替える予定のもの

実際の AWS では、まだ動かしていません。S3 と KMS は AWS のエミュレータで確かめたところまでです（[DS-01] 10.7。`devenv/aws_emulator/rspec.sh`）。

**未実装**

- AWS の構成のコード（IAM・ネットワーク・WAF・メールの配信・復元など）。
- 読み取り専用レプリカ。データの一覧と MCP の読み取りも、今は主 DB を読みます（[DS-01] 4 章）。
- 本番環境につなぐ PC の制限（クライアント証明書）。

**環境変数を入れると AWS に切り替わるもの**（コードはあり、なければ手元の代わりを使う。`RAILS_ENV=production` で、どちらもなければ止まる）

- ファイルの置き場所: `storage/` の下 → S3。`EDC_DOCUMENTS_BUCKET`（プロトコルの原本）、`EDC_UNBLINDED_BUCKET`（割付の検証とシミュレーションの報告）、`EDC_EXPORT_BUCKET`（出力）、`EDC_ARCHIVE_BUCKET`（アーカイブ）、`EDC_AUDIT_BUCKET`（監査証跡の外部保管）。ダウンロードは 5 分の署名付き URL になります。
- 公開の受け渡し: `storage/release_inbox`・`storage/release_results` → S3（`EDC_RELEASE_INBOX_BUCKET`・`EDC_RELEASE_RESULTS_BUCKET`）。署名の鍵: `storage/release_keys` → KMS（`EDC_RELEASE_SIGN_KEY`。相手の公開鍵は `EDC_RELEASE_TRUSTED_KEYS`）。
- メール: `tmp/mails/` → Amazon SES（`EDC_SMTP_HOST`・`EDC_SMTP_PORT`・`EDC_SMTP_USER`・`EDC_SMTP_PASSWORD`、送信元 `EDC_MAIL_FROM`、リンクの宛先 `EDC_APP_HOST`）。
- DB の列の暗号化の鍵: `credentials` → Secrets Manager（`EDC_ENCRYPTION_PRIMARY_KEY`・`EDC_ENCRYPTION_DETERMINISTIC_KEY`・`EDC_ENCRYPTION_KEY_DERIVATION_SALT`）。**失うと、暗号化した列（多要素認証の秘密鍵など）を読めなくなります。**

**AWS の構築で決めるもの**

- R の実行: 今はワーカーの中の子のプロセスです。ワーカーのイメージに R を入れるか、別のイメージ（`r-verify`）にするかを決めます。
- マルウェアの検査: 開発・テストはスタブです。AWS では GuardDuty が付けた結果を `edc:jobs:malware_results` が読みます。
- 定期ジョブ（3.4）を決まった時刻に流す仕組み。

<details>
<summary>変更・実装の経緯</summary>

本文は今の状態だけを書いています。くわしい経緯は、各設計書の末尾の改訂履歴と「実装の記録」の章にあります。

**作った順（段階）**

| 段階 | 作ったもの |
|---|---|
| 1〜4 | 共通基盤、Identity（ログイン・利用者）、試験定義の構築、OAuth と MCP |
| 5〜8 | 施設、症例とデータ入力の画面、MCP の症例・データの読み取りと UAT のテストデータ、エディットチェック |
| 9 | 画面の React への移し替え（2026-12-08 に、ERB の画面をすべて移した） |
| 10〜13 | クエリ、割付、電子署名・SDV・フリーズとロック、公開 |
| 14 | spec のビューアーと「Claude Code を開く」ボタン、AI の変更のレビュー、画面編集、プレビュー、版の出力 |
| 15 | 監査証跡の画面、データの CSV の出力、ダミーデータ、カットオフ、記録の出力、KRI、割付群の出力 |
| 16 | 試験の終了と再開、アーカイブ、DB からの削除、全体のアーカイブの画面（2026-12-18） |
| 17 | OQ の自動のケースの仕上げと CI |
| 18 | 本番環境の試験の作成（2026-12-19） |
| 22 | 割付のシミュレーション（2026-12-21） |

**動きが変わった決定**

- 2026-12-14: 研究事務局（STUDY_OFFICE）は判断をせず、試験を観察する立場にした。
- 2026-12-16: LEAD_DM も利用者の招待・付与・取り消しをできるようにした。テスト用の役と、記録の出力を足した。
- 2026-12-17: 群ごとの割付、同じ症例の再割付、KRI、割付群の出力を足した。
- 2026-12-18: 医療機関の辞書と、画面編集での Visit のフォームの並べ替えを足した。
- 2026-12-20: 例の試験 DEMO-001・003〜006 に、UAT 用の施設 T01〜T03 を足すようにした。
- 2026-12-23: GitHub Actions の自動の実行を休んだ（無料の分を使い切ったため）。それまでは、GitHub に送るたびに、変えたフォルダ（web・design・spec・mcp・tools・ci）に応じて、RSpec・tsc・vitest・RuboCop・Brakeman・Zeitwerk・トレーサビリティの確かめ・DDL のテストと差分テスト（`../ci/run_oq.ps1` を `../ci/Dockerfile` のイメージの中で）を同時に流していた。今も、リリース候補のタグと手動では、これに Playwright の通しのテストも加えて流し、DDL のテストの記録（`edc-oq-run/1`）と各ジョブの出力を成果物に 90 日残す（[DS-14] 5.2・8.3）。

</details>

[DS-01]: ../design/detailed/DS-01_共通基盤.md
[DS-02]: ../design/detailed/DS-02_Identity.md
[DS-03]: ../design/detailed/DS-03_StudyBuild.md
[DS-04]: ../design/detailed/DS-04_Sites.md
[DS-05]: ../design/detailed/DS-05_Subjects_DataCapture.md
[DS-06]: ../design/detailed/DS-06_EditChecks.md
[DS-07]: ../design/detailed/DS-07_Queries.md
[DS-08]: ../design/detailed/DS-08_Mcp_AiView.md
[DS-09]: ../design/detailed/DS-09_Randomization.md
[DS-10]: ../design/detailed/DS-10_Signatures.md
[DS-11]: ../design/detailed/DS-11_Release.md
[DS-12]: ../design/detailed/DS-12_Exports.md
[DS-13]: ../design/detailed/DS-13_Archive.md
[DS-14]: ../design/detailed/DS-14_OQ.md
