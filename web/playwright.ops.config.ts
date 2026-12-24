// 運用の確認（DS-14）: 本番の設定で動かした UAT と本番環境を、ブラウザの画面だけで通しで操作する。
//   1 つ目の端末: bash devenv/opscheck/up.sh（動くまで待つ）
//   2 つ目の端末: cd web && npx playwright test -c playwright.ops.config.ts
import { defineConfig, devices } from "@playwright/test"

export default defineConfig({
  testDir: "spec/ops",
  timeout: 600_000,
  expect: { timeout: 20_000 },
  fullyParallel: false,
  workers: 1,
  reporter: [["list"]],
  use: { ...devices["Desktop Chrome"], ignoreHTTPSErrors: true, locale: "ja-JP", timezoneId: "Asia/Tokyo", trace: "retain-on-failure", actionTimeout: 30_000 },
  outputDir: "tmp/ops",
})
