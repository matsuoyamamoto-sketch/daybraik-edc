# OQ-ARC-04 Object Lock の保持期限の延長と、廃棄での全バージョンの削除（手動の記録書）

| 欄 | 内容 |
|---|---|
| ケース ID・名前 | OQ-ARC-04 UAT の AWS で、Object Lock（コンプライアンスモード）の保持期限を延ばし、期限の前は消せず、廃棄で全バージョンを消す |
| 内容（DS-14 4.4） | UAT の AWS で、Object Lock（コンプライアンスモード）の保持期限を延ばす。期限の前は消せず、廃棄で全バージョンを消す（DS-13 7.5・11.2） |
| 合格基準 | 手順 1〜14 の期待結果をすべて満たす |
| 要求 | URS-REC-005 |
| 対象の版 | リリース候補のタグ〈 〉、イメージのダイジェスト〈 〉、環境 UAT、アーカイブのバケット〈 〉と監査証跡の外部保管のバケット〈 〉 |
| 実施者・日時 | 氏名〈 〉（システム管理者）、開始〈 〉、終了〈 〉（手順 12 の後は、満了日を待って続ける） |

## 前提

- IQ-03 が合格した（アーカイブのバケットと `audit-archive` のバケットが Object Lock とバージョニングを持つ）。
- UAT の架空の試験〈試験 OID〉を終了し、アーカイブ〈アーカイブの番号〉が検証済み（`verified`）になった。確定の申請はまだしていない。**この試験は手順 3 で満了日を書き換え、最後に廃棄するため、ほかのケースに使わない。**
- 作成のときの Object Lock の保持の日数は〈運用設計書の日数。UAT の日数〉日（DS-13 19 章 No.5。案: 90 日）。満了日をどの時刻の保持期限にするか〈AWS の構成で決めた時刻〉。
- 利用者: 確定を申請する DM〈氏名〉（試験の「終了・確定・再開の申請」）と承認する LEAD_DM〈氏名〉、全体のアーカイブの管理（ARCHIVE_MGR）〈氏名〉と承認（ARCHIVE_APPROVER）〈氏名〉（申請した人と別の人）。
- 実施者が、UAT の管理者のロール〈 〉（バケットの削除の権限を持つ）で AWS CLI を使え、管理タスクを〈ECS の 1 回のタスク・ECS Exec など〉で流せる。`edc:oq:retain_until` は UAT・開発でだけ動き、本番環境では断る OQ 用のタスク（`web/lib/tasks/edc_oq.rake`。2026-12-22）。
- 下の `check_lock.sh` を置いた（あるプレフィックスの全バージョンの保持のモードと期限を並べる）。

## 手順

| No | 手順 | 期待結果 | 実際の結果 | 合否 | 証跡 |
|---|---|---|---|---|---|
| 1 | 「終了とアーカイブ」の画面でアーカイブの置き場所〈`archive/〈試験 OID〉/〈番号〉/`〉とファイルの数を書き、`sh check_lock.sh 〈アーカイブのバケット〉 archive/〈試験 OID〉/〈番号〉/` を流す | すべてのバージョンのモードが `COMPLIANCE`、保持期限が作成の日時＋〈前提の日数〉日。バージョンの数がファイルの数と同じ | | | |
| 2 | 手順 1 の 1 つのバージョンで `aws s3api delete-object --bucket 〈 〉 --key 〈 〉 --version-id 〈 〉` と、`aws s3api put-object-retention --bucket 〈 〉 --key 〈 〉 --version-id 〈 〉 --retention Mode=COMPLIANCE,RetainUntilDate=〈今の保持期限の前の日〉` を流す | どちらも `AccessDenied`（保持期限の前は消せず、短くもできない） | | | |
| 3 | `bin/rails "edc:oq:retain_until[〈試験 OID〉,〈D1〉]"` を流す。D1 は手順 1 の保持期限の日の 3 日後 | 「試験 〈試験 OID〉 の保存期間の満了日を 〈元の満了日〉 から 〈D1〉 にしました（アーカイブ 〈番号〉（verified）の満了日 〈元の満了日〉 も。Object Lock の保持期限の記録 なし は変えません）。UAT・開発の OQ 用。監査証跡には残りません」。終了コード 0 | | | |
| 4 | DM で確定を申請し（理由「OQ-ARC-04 の確かめ（架空の試験）」）、LEAD_DM が「アーカイブの確定の承認（電子署名）」で承認する | 試験がアーカイブ済み、アーカイブが確定になる | | | |
| 5 | `bin/rails edc:jobs:archives` を流す（承認の後に自動で積まれたジョブが先に済んでいれば、記録は 0 件） | 「保持期限の記録 〈1 か 0〉 件」。画面の保持期限（Object Lock）が D1 | | | |
| 6 | `sh check_lock.sh 〈アーカイブのバケット〉 archive/〈試験 OID〉/〈番号〉/` と `sh check_lock.sh 〈監査証跡のバケット〉 audit/〈試験 OID〉/` を流す | アーカイブの全バージョンと、その試験の監査証跡の外部保管の全バージョンの保持期限が D1 以後（D1 の〈前提の時刻〉）、モードが `COMPLIANCE` | | | |
| 7 | OQ-ARC-05 の手順 5 のとおり、`bin/rails "edc:archives:purge[〈試験 OID〉]"` で DB から削除する（廃棄の申請は削除の後だけ） | 6 行が出て終了コード 0。アーカイブが DB から削除済み | | | |
| 8 | ARCHIVE_MGR で全体の「アーカイブ」の画面を開き、そのアーカイブで「保存期間の延長を申請する」を押し、新しい満了日 〈D2 = D1 の翌日〉 と理由を入れて「延長を申請する」を押す。ARCHIVE_APPROVER が「保存期間の延長の承認（電子署名）」で承認する | 「申請しました。…」の後、承認で「保存期間を延長しました。アーカイブと監査証跡の外部保管の保持期限を延ばし直します。」。満了日が D2 になる | | | |
| 9 | `bin/rails edc:jobs:archives` を流し、手順 6 の 2 つのコマンドを流す | 画面の保持期限（Object Lock）が D2。全バージョンの保持期限が D2 以後 | | | |
| 10 | D2 の前に、ARCHIVE_MGR で「廃棄を申請する」を押し、理由を入れて「廃棄を申請する」を押す | 「保存期間の満了日の前は廃棄できません。」で申請できない | | | |
| 11 | D2 の前に、手順 2 の `delete-object` をもう一度流す | `AccessDenied` | | | |
| 12 | D2 の〈前提の時刻〉を過ぎた後に、ARCHIVE_MGR で廃棄を申請し、ARCHIVE_APPROVER が「廃棄の承認（電子署名）」で承認する | 「廃棄を承認しました。保持期限が過ぎると、ワーカーがアーカイブと監査証跡の外部保管を消して記録します。」。アーカイブが廃棄中になる | | | |
| 13 | `bin/rails edc:jobs:archives` を流す（承認の後に自動で積まれたジョブが先に済んでいれば、廃棄は 0 件） | 「廃棄 〈1 か 0〉 件（保持期限の前 0 件）」。画面でアーカイブと試験が廃棄済み、消したオブジェクトの数と外部保管の数が出る | | | |
| 14 | `aws s3api list-object-versions --bucket 〈アーカイブのバケット〉 --prefix archive/〈試験 OID〉/〈番号〉/` と、`audit/〈試験 OID〉/` で同じコマンドを流す | `Versions` と `DeleteMarkers` がどちらも空（全バージョンが消えている）。手順 13 の数が手順 1・6 のバージョンの数と同じ | | | |

## スクリプト（`check_lock.sh`）

```sh
#!/bin/sh
# OQ-ARC-04: あるプレフィックスの全バージョンの Object Lock の保持（モードと期限）を並べる。読み取りだけ
# sh check_lock.sh 〈バケット〉 〈プレフィックス〉
set -eu
bucket="$1"; prefix="$2"
aws s3api list-object-versions --bucket "$bucket" --prefix "$prefix" \
  --query 'Versions[].[Key,VersionId]' --output text |
while read -r key version; do
  [ -n "$key" ] || continue
  printf '%s\t%s\t' "$key" "$version"
  aws s3api get-object-retention --bucket "$bucket" --key "$key" --version-id "$version" \
    --query '[Retention.Mode,Retention.RetainUntilDate]' --output text
done
```

## 試行（開発の PC。OQ の記録ではない）

- 2026-12-22 に、通しのテストの DB（`edc_e2e`）で `RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails "edc:oq:retain_until[E2O-062158,2027-01-31]"` を流し、試験とアーカイブの満了日が 2041-12-21 から 2027-01-31 に変わった（Object Lock の保持期限の記録は変えない）。終了していない試験（E2M-064634）は「終了していません（active）」で断られた。手元の置き場所はフォルダで、Object Lock の延長は記録だけのため、S3 の保持と削除は AWS の構成の後に確かめる。

## ケース全体

| 合否 | 判定の理由・特記 |
|---|---|
| 〈合／否〉 | |

## 証跡

| No | ファイル名 | SHA-256 | 内容 |
|---|---|---|---|
| 1 | `OQ-ARC-04_01_lock_initial.txt` | | 作成のときの保持 |
| 2 | `OQ-ARC-04_02_denied.txt` | | 消せない・短くできない |
| 3 | `OQ-ARC-04_03_retain_until.txt` | | 満了日の書き換え |
| 5 | `OQ-ARC-04_05_job.txt`・`OQ-ARC-04_05_screen.png` | | ジョブの出力と画面 |
| 6 | `OQ-ARC-04_06_lock_d1.txt` | | 確定の後の保持 |
| 7 | `OQ-ARC-04_07_purge.txt` | | DB からの削除 |
| 8 | `OQ-ARC-04_08_extend.png` | | 延長の承認 |
| 9 | `OQ-ARC-04_09_lock_d2.txt` | | 延長の後の保持 |
| 10 | `OQ-ARC-04_10_not_reached.png` | | 満了日の前の廃棄の申請 |
| 11 | `OQ-ARC-04_11_denied.txt` | | 満了日の前の削除 |
| 12 | `OQ-ARC-04_12_dispose.png` | | 廃棄の承認 |
| 13 | `OQ-ARC-04_13_job.txt`・`OQ-ARC-04_13_screen.png` | | 廃棄のジョブと画面 |
| 14 | `OQ-ARC-04_14_versions.json` | | 廃棄の後のバージョンの一覧 |

## 逸脱

| 逸脱の番号 | 手順 | 内容 |
|---|---|---|
| | | |

## 署名

| 役 | 氏名 | 日付 | 署名 |
|---|---|---|---|
| 実施者 | | | |
| 確認者（実施者と別の人） | | | |
