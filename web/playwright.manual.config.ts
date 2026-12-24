// 操作マニュアル（../manual）の画面の画像を撮る。通しのテスト（playwright.config.ts）とは別の DB とポートを使う:
//   UAT の側（ほとんどの画像）… DB edc_manual・ポート 3101 / 本番環境の側（公開の承認の画像）… DB edc_manual_prod・ポート 3102
// 撮り方: ../manual/README.md（npm run build の後に npx playwright test -c playwright.manual.config.ts）
import { defineConfig, devices } from "@playwright/test"
import { PRODUCTION, UAT } from "./spec/manual/servers"

const server = (port: number, name: string, env: Record<string, string>) => {
  const cert = `tmp/manual/${name}`
  const serve = [
    `mkdir -p tmp/manual && rm -f tmp/pids/manual_${name}.pid`, // 前の回の撮影が途中で止まると残る
    `[ -f ${cert}.crt ] || openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj /CN=localhost -addext subjectAltName=DNS:localhost -keyout ${cert}.key -out ${cert}.crt 2>/dev/null`,
    `exec bin/rails server -b 'ssl://localhost:${port}?key=${cert}.key&cert=${cert}.crt' -P tmp/pids/manual_${name}.pid`,
  ].join(" && ")
  return {
    command: `bash -c "${serve}"`,
    url: `https://localhost:${port}/up`,
    ignoreHTTPSErrors: true,
    env: { ...process.env, ...env } as Record<string, string>,
    reuseExistingServer: false,
    timeout: 240_000,
    stdout: "ignore" as const,
    stderr: "pipe" as const,
  }
}

export default defineConfig({
  testDir: "spec/manual",
  outputDir: "tmp/manual/results",
  timeout: 90_000,
  expect: { timeout: 15_000 },
  fullyParallel: false,
  workers: 1,
  reporter: [["list"]],
  globalSetup: "./spec/manual/global-setup.ts",
  use: {
    ...devices["Desktop Chrome"],
    baseURL: `https://localhost:${UAT.port}`,
    ignoreHTTPSErrors: true, // 自己署名の証明書
    locale: "ja-JP",
    timezoneId: "Asia/Tokyo",
    viewport: { width: 1280, height: 800 },
    actionTimeout: 15_000,
  },
  webServer: [server(UAT.port, "localhost", UAT.env), server(PRODUCTION.port, "production", PRODUCTION.env)],
})
