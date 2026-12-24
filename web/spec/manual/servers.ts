// 操作マニュアルの画像を撮る 2 つのサーバ（playwright.manual.config.ts）と、その環境で流す処理（support.ts の rails）の設定。
// 公開の受け渡しのフォルダは、通しのテスト・RSpec と分け、2 つの環境で同じものを使う
const RELEASE = "tmp/manual/release"
const common = {
  RAILS_ENV: "test",
  RAILS_LOG_LEVEL: "warn",
  EDC_RELEASE_INBOX: `${RELEASE}/inbox`,
  EDC_RELEASE_KEYS: `${RELEASE}/keys`,
  EDC_RELEASE_RESULTS: `${RELEASE}/results`,
  EDC_ARCHIVE_ROOT: "tmp/manual/archive",
}

export const UAT = { port: 3101, env: { ...common, EDC_DB_NAME: "edc_manual" } as Record<string, string> }
export const PRODUCTION = {
  port: 3102,
  env: { ...common, EDC_DB_NAME: "edc_manual_prod", EDC_ENVIRONMENT: "production", EDC_BASE_URL: "https://localhost:3102" } as Record<string, string>,
}
