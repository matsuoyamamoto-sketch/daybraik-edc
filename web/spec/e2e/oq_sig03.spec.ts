// OQ-SIG-03（DS-14 4.4。段階 20 の 20-5。2026-12-19 のユーザーの決定）: 署名の表示と印刷・PDF に、署名者の氏名・日時・意味が出ることを、
// 別の試験 E2V（準備 edc:e2e:prepare）で確かめる（§11.50。URS-ESG-001）。
//   1. 責任医師が症例の画面の署名の欄から署名する。署名のダイアログに意味（DB の文言）が出て、署名の後の欄に氏名・日時（施設の
//      タイムゾーン）・意味が出る
//   2. DM が出力の画面で種類「署名の記録」を CSV と PDF で依頼し、定期処理（edc:jobs:exports）が作った zip を受け取る。CSV に氏名・日時・
//      意味のコードがあり、表の PDF（pdf/signatures_ja.pdf）ができる
// PDF の中の文字（氏名・日時・意味の文言が同じ行に並ぶこと）は、PDF にする前の HTML を RSpec で確かめる（spec/requests/export_records_spec.rb。
// 症例 PDF は spec/requests/archive_build_spec.rb）。開発の PC と CI に PDF から文字を取り出す道具がないため（2026-12-19 のユーザーの選択）。
// 印刷は、この PDF を印刷する形とする
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"
import { downloadZip, zipEntry } from "./zip"

type Cookie = { name: string; value: string }
type Sig03 = {
  study: string
  subject: string
  subject_path: string
  exports_path: string
  pi_cookie: Cookie
  dm_cookie: Cookie
  pi: { login: string; password: string; name: string }
}

const state = (): Sig03 => (JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as { oq_sig03: Sig03 }).oq_sig03

const MEANING = "責任: 記録の内容を確認し、責任を持ちます"

function runExportJobs() {
  execFileSync("bin/rails", ["edc:jobs:exports"], {
    env: { ...process.env, RAILS_ENV: "test", EDC_DB_NAME: "edc_e2e", RAILS_LOG_LEVEL: "warn" },
    stdio: ["ignore", "inherit", "inherit"],
    timeout: 90_000,
  })
}

async function signIn(context: BrowserContext, baseURL: string, cookie: Cookie) {
  await context.clearCookies()
  const domain = new URL(baseURL).hostname
  await context.addCookies([{ name: cookie.name, value: cookie.value, domain, path: "/", secure: true, httpOnly: true, sameSite: "Lax" }])
}

test.use({ actionTimeout: 30_000 })

test("OQ-SIG-03: 署名の表示と署名の記録（CSV・PDF）に、署名者の氏名・日時・意味が出る（URS-ESG-001）", async ({ page, context, baseURL }) => {
  test.setTimeout(180_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))

  // 1. 責任医師: 症例の署名の欄 → ダイアログ（意味）→ 再認証 → 署名の後の欄に氏名・日時・意味
  await signIn(context, baseURL!, s.pi_cookie)
  await page.goto(s.subject_path)
  const card = page.getByTestId("signature-card")
  await expect(card.getByTestId("signature-status")).toHaveText("署名待ち")
  await card.getByTestId("signature-sign").click()
  const dialog = page.getByTestId("sign-dialog")
  await expect(dialog).toContainText(s.pi.name) // 署名する人
  await expect(dialog.getByTestId("sign-meaning")).toHaveText(MEANING)
  const login = dialog.getByTestId("sign-login")
  if (await login.isVisible()) await login.fill(s.pi.login)
  await dialog.getByTestId("sign-password").fill(s.pi.password)
  await dialog.getByTestId("sign-submit").click()
  await expect(page.getByText("1 件に署名しました。")).toBeVisible()
  await expect(card.getByTestId("signature-status")).toHaveText("署名済み")
  const current = card.getByTestId("signature-current")
  await expect(current).toContainText(s.pi.name)
  await expect(current).toHaveText(/\d{4}-\d{2}-\d{2} \d{2}:\d{2}（Asia\/Tokyo）/) // 施設のタイムゾーン
  const shown = (await current.textContent())!.match(/(\d{4}-\d{2}-\d{2} \d{2}:\d{2})/)![1]
  await expect(card).toContainText(MEANING)

  // 2. DM: 出力の画面で「署名の記録」を CSV と PDF で依頼 → 定期処理 → zip
  await signIn(context, baseURL!, s.dm_cookie)
  await page.goto(s.exports_path)
  await page.getByTestId("export-kind").click()
  await page.getByRole("option", { name: "署名の記録", exact: true }).click()
  await expect(page.getByTestId("export-kind-help")).toContainText("氏名・日時・意味")
  await page.getByTestId("export-format-pdf").check()
  await expect(page.getByTestId("export-format-csv")).toBeChecked()
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row).toContainText("署名の記録")
  runExportJobs()
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  const zip = await downloadZip(row)

  // CSV: 1 行。氏名・日時（画面と同じ分まで）・意味のコード
  const lines = zipEntry(zip, "csv/records/SIGNATURES.csv").toString("utf8").replace(/^\uFEFF/, "").split("\r\n").filter((l) => l !== "")
  const head = lines[0].split(",")
  expect(lines).toHaveLength(2)
  const cells = Object.fromEntries(head.map((h, i) => [h, lines[1].split(",")[i]]))
  expect(cells).toMatchObject({ SUBJID: s.subject, TARGET_TYPE: "subject", MEANING: "responsibility", SIGNER_LOGIN: s.pi.login, SIGNER_NAME: s.pi.name })
  expect(cells.SIGNED_LOCAL.slice(0, 16)).toBe(shown)
  expect(cells.SIGNED_UTC).toMatch(/Z$/)
  // 表の PDF（中の文字は RSpec で HTML を確かめる）
  expect(zipEntry(zip, "pdf/signatures_ja.pdf").subarray(0, 5).toString("latin1")).toBe("%PDF-")

  expect(errors).toEqual([])
})
