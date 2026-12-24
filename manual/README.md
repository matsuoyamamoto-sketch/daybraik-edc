# 操作マニュアル

役割ごとに 1 冊に分けています。

| 読む人 | マニュアル |
|---|---|
| 施設の担当者（CRC・責任医師・分担医師） | [site_staff.md](site_staff.md) |
| モニター | [monitor.md](monitor.md) |
| DM（データマネージャー・データマネジメント責任者）。研究事務局・統計担当者も | [dm.md](dm.md) |
| 割付責任者（非盲検） | [randomization.md](randomization.md) |
| 管理者（利用者の管理・試験の作成・医療機関の辞書・アーカイブなど） | [admin.md](admin.md) |

## 画像の撮り直し（開発者向け）

画面の画像は、`web/spec/manual/` のスクリプトが架空の試験を操作しながら撮ります。マニュアルに書いたボタンの名前や動きが画面と違うと、撮影が止まります。画面を変えたら、マニュアルの文を直して撮り直してください。

準備は [web/README.md](../web/README.md) の通しのテスト（Playwright）と同じです。`web/` で流します。

```bash
# 画像専用の 2 つの DB（UAT の側と本番環境の側）。毎回作り直す
RAILS_ENV=test EDC_DB_NAME=edc_manual bin/rails edc:db:rebuild
RAILS_ENV=test EDC_DB_NAME=edc_manual_prod EDC_ENVIRONMENT=production bin/rails edc:db:rebuild
npm run build
npx playwright test -c playwright.manual.config.ts
```

画像は `manual/images/` に上書きされます。日時や ID だけが変わった画像は、差し替えなくてかまいません。

本番環境の側は、公開の承認の画面を撮るためのものです。どちらもこの PC の中だけで動き、実際の環境にはつながりません。
