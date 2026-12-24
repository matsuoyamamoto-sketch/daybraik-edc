// 通しのテストの準備: 例の spec の試験を UAT に展開し、症例とログイン済みのセッションを作る（tmp/e2e/state.json）
import { execFileSync } from "node:child_process"

export default function globalSetup() {
  execFileSync("bin/rails", ["edc:e2e:prepare"], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e" },
    stdio: ["ignore", "inherit", "inherit"],
    timeout: 300_000,
  })
}
