// 同意撤回の通しのテスト（OQ-DC-03。DS-05 4.2・7 章、URS-DAT-007・URS-REG-005。2026-12-18 のユーザーの選択「Playwright の自動テストにする」）:
// 施設の担当者が観察終了のフォームで同意撤回を記録すると、症例は中止になり撤回日が入る。撤回の後は追跡調査（follow_up）を開けず、
// 開いている Visit のフォームは入力できる。撤回前のデータは試験の設定（例の spec は withdrawal_data: retain = 使う）どおり、データの出力に
// 除外の印を付けずに入り、撤回日と扱いが症例の表に出る
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"
import { downloadZip, zipEntry } from "./zip"

type Cookie = { name: string; value: string }
type State = {
  cookie: Cookie
  dm_cookie: Cookie
  exports_path: string
  withdraw_subject: string
  withdraw_subject_path: string
  withdraw_vs_path: string
}

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test("同意撤回: 観察終了のフォームで記録すると中止になり、追跡調査を開けない。開いている Visit は入力でき、撤回前のデータは設定どおり出力に入る（OQ-DC-03）", async ({ page, context, baseURL }) => {
  test.setTimeout(180_000)
  const s = state()
  const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Asia/Tokyo" }) // 施設の時刻帯の今日（YYYY-MM-DD）
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.cookie) // 施設の担当者（CRC）

  // 撤回の前は追跡調査を開ける
  await page.goto(s.withdraw_subject_path)
  await expect(page.getByTestId("subject-status")).toHaveText("組み入れ")
  await expect(page.getByTestId("subject-consent-withdrawn-on")).toContainText("-")
  await expect(page.getByTestId("event-FU").getByRole("button", { name: "Visit を開く" })).toBeVisible()

  // 観察終了のフォームで同意撤回を記録する（撤回日は終了理由が「同意撤回」か未入力（表示条件が不明）のときだけ出る。DS-05 6 章）
  const eos = page.getByTestId("event-EOS")
  await eos.getByRole("button", { name: "Visit を開く" }).click()
  await expect(page.getByText("Visit を開きました。")).toBeVisible()
  await eos.getByRole("link", { name: "観察終了" }).click()
  await page.getByTestId("DSEOS_MAIN.1.DSSTDAT").fill(today)
  await page.getByTestId("DSEOS_MAIN.1.DSSTDAT").press("Tab")
  await page.getByRole("radio", { name: "死亡" }).check()
  await expect(page.getByTestId("DSEOS_MAIN.1.DSWDDAT")).toHaveCount(0)
  await page.getByRole("radio", { name: "同意撤回" }).check()
  await page.getByTestId("DSEOS_MAIN.1.DSWDDAT").fill(today)
  await page.getByTestId("DSEOS_MAIN.1.DSWDDAT").press("Tab")
  await page.getByTestId("form-complete").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()

  // 中止になり、観察終了日と撤回日が入る。追跡調査は開けない（DS-05 7 章の表）
  await page.goto(s.withdraw_subject_path)
  await expect(page.getByTestId("subject-status")).toHaveText("中止")
  await expect(page.getByTestId("subject-ended-on")).toContainText(today)
  await expect(page.getByTestId("subject-consent-withdrawn-on")).toContainText(today)
  await expect(page.getByTestId("event-FU")).toBeVisible()
  await expect(page.getByTestId("event-FU").getByRole("button", { name: /Visit を開く|次の回を開く/ })).toHaveCount(0)

  // 開いている Visit（スクリーニング）の未作成のフォームは、撤回の後も入力できる
  await page.goto(s.withdraw_vs_path)
  await page.getByTestId("VS_MAIN.1.VSDAT").fill(today)
  await page.getByTestId("VS_MAIN.1.VSDAT").press("Tab")
  await page.getByTestId("form-save").click()
  await expect(page.getByText("フォームを保存しました。")).toBeVisible()

  // 撤回前のデータの扱い: 例の spec は「使う」（retain）。DM のデータの出力の症例の表に、撤回日と扱いが入り、除外の印は付かない
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.exports_path)
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  execFileSync("bin/rails", ["edc:jobs:exports"], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    stdio: ["ignore", "inherit", "inherit"],
    timeout: 90_000,
  })
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  const csv = zipEntry(await downloadZip(row), "csv/wide/SUBJECTS.csv").toString("utf8").replace(/^﻿/, "")
  const [head, ...lines] = csv.trim().split(/\r?\n/).map((l) => l.split(","))
  const subject = lines.map((cells) => Object.fromEntries(head.map((h, i) => [h, cells[i] ?? ""]))).find((r) => r.SUBJID === s.withdraw_subject)
  expect(subject).toMatchObject({ STATUS: "discontinued", ENDDT: today, WDDT: today, WDUSE: "retain", EXCLFL: "" })
  expect(errors).toEqual([])
})
