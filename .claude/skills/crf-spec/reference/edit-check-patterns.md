# エディットチェックの標準パターン（EC-DSL v0.1）

プロトコルに必要なものを選んで使います。式の文法は `spec/docs/study_spec_guide.md` の 8 章を参照してください。
**すべてのチェックに pass と fail のテストケースを付けます。** 部分日付が関わるものには skip の例も付けます。

| No | パターン | category | 例 |
|---|---|---|---|
| P01 | 条件付き必須 | required | 重篤 = はい なら重篤の判定基準のどれかが「はい」 |
| P02 | ソフトレンジ（想定範囲） | range | 収縮期血圧 80〜200 |
| P03 | 同じフォーム内の日付の順序 | consistency | 転帰日 ≧ 発現日 |
| P04 | 同意日以降 | cross_form | 発現日 ≧ 同意取得日 |
| P05 | 値の大小関係 | consistency | 拡張期 < 収縮期 |
| P06 | Visit 間の変化 | cross_visit | 体重がスクリーニングから 10% を超えて変化 |
| P07 | プロトコル基準 | protocol | 年齢 18 歳以上 |
| P08 | 繰り返しの件数 | consistency | 不適格なら基準を 1 つ以上選択 |
| P09 | フォーム間の整合 | cross_form | 生存状況 = 死亡 なら死亡日あり |
| P10 | Grade と重篤性の整合 | consistency | Grade 5 なら「死亡」が「はい」 |
| P11 | Visit ウィンドウ | visit_window | 4 週目の測定日が Day 29±3（外れたらクエリ＋逸脱一覧） |
| P12 | 行をまたぐ集計 | protocol / consistency | 標的病変は 5 個まで、1 臓器 2 個まで、病変 ID の重複なし |
| P13 | 別の記録との照合 | cross_visit / cross_form | 測定した病変 ID がベースラインにある、減量の前に Grade 3 以上の AE がある |
| P14 | 同じグループの行どうしの比較 | consistency | 同じ AE 名で期間が重なる、サイクル番号の重複、投与期間の重なり |

## 書き方の例

```yaml
# P01 条件付き必須
- oid: EC.AE.010
  category: required
  target: AE.AESER
  condition: "AE.AESER == 'Y'"
  assert: "AE.AESDTH == 'Y' or AE.AESLIFE == 'Y' or AE.AESHOSP == 'Y' or AE.AESDISAB == 'Y' or AE.AESCONG == 'Y' or AE.AESMIE == 'Y'"
  message: {ja: 重篤な有害事象の判定基準が選択されていません。ご確認ください。, en: No seriousness criterion is selected.}
  tests:
    - {data: {AE.AESER: "Y", AE.AESHOSP: "Y"}, expect: pass}
    - {data: {AE.AESER: "Y", AE.AESDTH: "N", AE.AESLIFE: "N", AE.AESHOSP: "N", AE.AESDISAB: "N", AE.AESCONG: "N", AE.AESMIE: "N"}, expect: fail}
    - {data: {AE.AESER: "N"}, expect: skip}

# P09 フォーム間の整合
- oid: EC.SURV.001
  category: cross_form
  target: SURV.SURVSTAT
  condition: "SURV.SURVSTAT == 'DEAD'"
  assert: "is_present(DD.DTHDAT)"
  message: {ja: 生存状況が「死亡」ですが、死亡日が入力されていません。, en: Survival status is Dead but date of death is missing.}
  tests:
    - {data: {SURV.SURVSTAT: "DEAD", DD.DTHDAT: "2027-03-01"}, expect: pass}
    - {data: {SURV.SURVSTAT: "DEAD"}, expect: fail}
    - {data: {SURV.SURVSTAT: "ALIVE"}, expect: skip}

# P10 Grade と重篤性
- oid: EC.AE.011
  category: consistency
  target: AE.AETOXGR
  condition: "AE.AETOXGR == 5"
  assert: "AE.AESDTH == 'Y'"
  message: {ja: Grade 5 ですが、重篤の判定基準「死亡」が選択されていません。, en: Grade 5 but 'Results in death' is not selected.}
  tests:
    - {data: {AE.AETOXGR: 5, AE.AESDTH: "Y"}, expect: pass}
    - {data: {AE.AETOXGR: 5, AE.AESDTH: "N"}, expect: fail}

# P11 Visit ウィンドウ（フォームの評価日ごとに 1 本。ウィンドウの値は events[].window から取る）
- oid: EC.VW.002
  category: visit_window
  target: VS.VSDAT
  assert: "in_window(VS.VSDAT)"
  message: {ja: 測定日が Visit ウィンドウ外です。日付をご確認ください。正しい場合はそのままクエリを閉じてください（逸脱として記録します）。, en: "Date is outside the visit window. Please verify. If correct, close the query as is (recorded as a deviation)."}
  deviation: true
  tests:
    - {event: W4, data: {SYS.RANDDT: "2027-01-10", VS.VSDAT: "2027-02-07"}, expect: pass}   # Day 29
    - {event: W4, data: {SYS.RANDDT: "2027-01-10", VS.VSDAT: "2027-02-14"}, expect: fail}   # Day 36
    - {event: SCR, data: {VS.VSDAT: "2026-12-20"}, expect: skip}                            # 割付前
```

```yaml
# P12 行をまたぐ集計（グループ全体のチェックは、target を繰り返しでない評価日にする）
- oid: EC.TU.002
  category: protocol
  target: TU.TUDAT
  assert: "max_freq(TU.TULOC where TU.TUCLASS == 'TARGET' and TU.TULOC != 'OTHER') <= 2"
  message: {ja: 同じ臓器に標的病変が 3 個以上登録されています（RECIST v1.1 では 1 臓器 2 個まで）。ご確認ください。}
  tests:   # 同じグループの項目は同じ長さのリストで与える（i 番目どうしが同じ行）
    - {data: {TU.TULNKID: ["T01", "T02", "T03"], TU.TUCLASS: ["TARGET", "TARGET", "TARGET"], TU.TULOC: ["LUNG", "LUNG", "LIVER"]}, expect: pass}
    - {data: {TU.TULNKID: ["T01", "T02", "T03"], TU.TUCLASS: ["TARGET", "TARGET", "TARGET"], TU.TULOC: ["LUNG", "LUNG", "LUNG"]}, expect: fail}

# P13 別の記録との照合（行ごとのチェック。where の条件の中で、評価中の行の値も使える）
- oid: EC.EX.003
  category: cross_form
  target: EX.EXDOSE
  condition: "EX.EXDOSE == 100"
  assert: "count(AE.AETERM where AE.AETOXGR >= 3 and AE.AESTDAT <= EX.EXSTDAT) >= 1"
  run_on: [batch]
  tests:
    - {data: {EX.EXDOSE: 100, EX.EXSTDAT: "2027-03-01", AE.AETERM: ["好中球減少"], AE.AETOXGR: [3], AE.AESTDAT: ["2027-02-10"]}, expect: pass}
    - {data: {EX.EXDOSE: 100, EX.EXSTDAT: "2027-03-01", AE.AETERM: ["好中球減少"], AE.AETOXGR: [3], AE.AESTDAT: ["2027-03-10"]}, expect: fail}
    - {data: {EX.EXDOSE: 100, EX.EXSTDAT: "2027-03-01", AE.AETERM: ["好中球減少"], AE.AETOXGR: [3], AE.AESTDAT: ["2027-03"]}, expect: skip}   # 部分日付
```

```yaml
# P14 同じグループの行どうしの比較（this() = 評価中の行。this() を使う where は評価中の行自身を除く）
- oid: EC.EX.005
  category: consistency
  target: EX.EXSTDAT
  assert: "count(EX.EXCYCLE where EX.EXSTDAT <= this(EX.EXENDAT) and EX.EXENDAT >= this(EX.EXSTDAT)) == 0"
  message: {ja: 他のサイクルと投与期間が重なっています。開始日・終了日をご確認ください。}
  tests:   # row = 評価する行（1 始まり）。データは全行のリストで与える
    - {row: 2, data: {EX.EXCYCLE: [1, 2], EX.EXSTDAT: ["2027-01-10", "2027-02-07"], EX.EXENDAT: ["2027-02-06", "2027-03-06"]}, expect: pass}
    - {row: 2, data: {EX.EXCYCLE: [1, 2], EX.EXSTDAT: ["2027-01-10", "2027-02-01"], EX.EXENDAT: ["2027-02-06", "2027-02-28"]}, expect: fail}
```

P12・P13 の注意:
- `where` は関数の引数か括弧の中だけ。左側は繰り返し項目。条件の中で左側と同じグループの項目は「その行の値」になる（イベント指定も引き継ぐ）。
- どれかの行で条件が判定不能なら結果は不明（クエリなし）。部分日付が入りうる項目には skip のテストを入れる。
- 他の Visit・他のフォームを集計するチェックは `run_on: [batch]` にする。

P11 の注意:
- Day 1 = その Visit の起点（`events[].window.anchor`。割付日 `SYS.RANDDT`・登録日 `SYS.ENRLDT`・date 型の項目）。**Day 0 はない**（起点の前日は Day -1）。起点が項目の Visit（治療終了日を起点にした追跡調査など）のテストには、`data` に起点の項目の値を書く（例: `{event: FU, data: {DSEOT.DSSTDAT: "2027-06-01", SURV.SSDAT: "2027-08-24"}, expect: pass}`）。
- 対象は、ウィンドウのある Visit で使う、評価日を持つフォーム（バイタル、検査、PS、腫瘍評価など）。同意日・背景（DM）・既往歴など、Visit の評価ではない日付には作らない。
- 繰り返しイベント（8 週ごと等）は `events[].window.interval_days` を必ず書き、テストに `repeat: 2` 以降の例を入れる。
- 判定日が画像の撮影日と異なりうる項目（効果判定日など）は、誤クエリを避けるため対象から外すか【確認】に上げる。

## 設計上の注意

- **必須入力（単一項目）は `required: true` で済ませる。** エディットチェックにしない。
- **ハードレンジ（保存不可）とソフトレンジ（クエリ）を分ける。** 生理的にありえない値はハードレンジ、臨床的に珍しい値はソフトレンジ。
- **部分日付**は、共通する精度で判定できれば判定し、できなければクエリを出さない（skip）。部分日付を許す項目の順序チェックには、skip のテストを必ず入れる。
- **クエリ文**は、何が問題かと、確認してほしいことを書く。施設を責める表現は使わない。盲検情報（群、投与量の推測につながる値）を含めない。
- **未来日付のチェック**は、`today()` を使わずにシステム側の共通チェック（全日付項目に自動適用）で行う。spec には書かない。

## v0.1 で書けないもの（今後の課題）

- **収集していない時点の情報が必要なチェック**（例: 「Grade 1 以下に回復してから再開」）: AE は最悪 Grade と転帰日しか持たないため、回復した日を判定できません。必要なら収集項目の追加を【確認】に上げます。

これらが必要な場合は、抽出メモの【確認】に「v0.1 では書けないチェック」として記録します。
