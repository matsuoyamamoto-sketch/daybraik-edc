// 実ブラウザの通しのテスト（Playwright・Chromium。DS-05 17 章のシステムテスト: 未保存の警告・時間切れの警告・症例 × Visit の表）。
// 通しのテスト専用の DB（edc_e2e）を使う。初めに 1 回:
//   RAILS_ENV=test EDC_DB_NAME=edc_e2e bin/rails edc:db:rebuild
// 実行: npm run build && npm run e2e（準備 edc:e2e:prepare とテスト用のサーバ（ポート 3100）は、ここから起動する）
// サーバは本番と同じく HTTPS（localhost の自己署名の証明書を tmp/e2e に作る）。Rails は Secure の Cookie（__Host-）を HTTPS の
// 応答でだけ送るため、画面からのログイン（パスワード → 確認コード）は HTTP では通らない。Chrome が自己署名の証明書を一度拒む記録
// （SSL error … certificate unknown）がサーバのログに出るが、ignoreHTTPSErrors で続く
import { defineConfig, devices } from "@playwright/test"

const PORT = 3100
const CERT = "tmp/e2e/localhost"
const serve = [
  "mkdir -p tmp/e2e",
  `[ -f ${CERT}.crt ] || openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj /CN=localhost -addext subjectAltName=DNS:localhost -keyout ${CERT}.key -out ${CERT}.crt 2>/dev/null`,
  `exec bin/rails server -b 'ssl://localhost:${PORT}?key=${CERT}.key&cert=${CERT}.crt' -P tmp/pids/e2e.pid`,
].join(" && ")
// アーカイブの置き場所は、通しのテストが流す定期処理（spec/e2e/lifecycle.spec.ts の EDC_ARCHIVE_ROOT）と同じ（全体のアーカイブの
// 画面のダウンロード。DS-13 10 章。16-5）
const env = { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn", EDC_ARCHIVE_ROOT: "tmp/e2e/archive" } as Record<string, string>

export default defineConfig({
  testDir: "spec/e2e",
  timeout: 60_000,
  expect: { timeout: 10_000 },
  fullyParallel: false,
  workers: 1,
  reporter: [["list"]],
  globalSetup: "./spec/e2e/global-setup.ts",
  use: {
    baseURL: `https://localhost:${PORT}`,
    ignoreHTTPSErrors: true, // 自己署名の証明書
    locale: "ja-JP",
    timezoneId: "Asia/Tokyo",
    trace: "retain-on-failure",
  },
  projects: [{ name: "chromium", use: { ...devices["Desktop Chrome"] } }],
  webServer: {
    command: `bash -c "${serve}"`,
    url: `https://localhost:${PORT}/up`,
    ignoreHTTPSErrors: true,
    env,
    reuseExistingServer: false,
    timeout: 240_000,
    stdout: "ignore",
    stderr: "pipe",
  },
})
