// 出力の画面の通しのテスト（DS-12 7 章。段階 15 の 15-2。URS-EXP-001・002・005）: DM がサイドバーから出力を開き、Shift_JIS のデータの
// CSV を依頼する。作成中は動く帯と経過時間が出て、定期処理（edc:jobs:exports。テストのサーバはジョブを動かさないため）が作った後、
// 画面の読み直しで完了になり、zip をダウンロードする（一覧は zip だけ。manifest.json・出力の記録（PDF。4.8）は zip の中から読む。決定 26）。15-3 のダミーデータ（決定 23）は症例数・シード値を入れて依頼し、
// manifest に条件が残る。15-4 のカットオフ（決定 24）はカットオフ日を入れて依頼し、manifest に条件と件数が残る。
// 15-6 の記録の出力（決定 18・30）は、監査証跡の画面で症例を絞って「出力」から依頼し、出力の画面で CSV と表の PDF の zip を受け取る
// 15-7 の KRI（決定 31）は、サイドバーの「KRI」の画面で表と試験の中央値を見て、CSV を出力の画面の種類「KRI」で受け取る
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { expect, test, type BrowserContext } from "@playwright/test"
import { downloadZip, zipEntry } from "./zip"

type Cookie = { name: string; value: string }
type State = { dm_cookie: Cookie; study: string; exports_path: string; audit_path: string; audit_subject: string }

const state = (): State => JSON.parse(readFileSync("tmp/e2e/state.json", "utf8")) as State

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

test("DM がデータの CSV を依頼し、作成中の表示の後に完了して zip をダウンロードし、中の manifest と出力の記録を確かめる（URS-EXP-001・002・005）", async ({ page, context, baseURL }) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.exports_path)
  await expect(page.getByRole("heading", { name: "出力", exact: true })).toBeVisible()
  await expect(page.getByRole("link", { name: "出力" })).toBeVisible() // サイドバー
  await page.getByTestId("export-encoding").getByText("Shift_JIS（cp932）").click()
  await expect(page.getByText(/Shift_JIS にない文字は/)).toBeVisible()
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()

  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row.getByTestId("export-status")).toHaveText("処理待ち")
  await expect(row.getByTestId("export-progress")).toContainText(/依頼から \d+ 秒/)
  await expect(page.getByTestId("export-polling")).toBeVisible()
  await expect(row).toContainText("Shift_JIS（cp932）")

  runExportJobs()

  // 画面は 5 秒ごとに読み直す
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  await expect(page.getByTestId("export-polling")).toBeHidden()
  await expect(row.getByTestId("export-progress")).toHaveCount(0)
  const zipLink = row.getByTestId("export-file").filter({ hasText: /\.zip$/ })
  await expect(zipLink).toHaveText(new RegExp(`^${s.study}_data_\\d{8}T\\d{6}Z\\.zip$`))

  const zipBytes = await downloadZip(row)
  await expect(row).toContainText("表示したことは記録に残ります")
  expect(zipBytes.password).not.toBeNull()
  expect(zipBytes.bytes.subarray(0, 2).toString()).toBe("PK")

  await expect(row.getByTestId("export-file")).toHaveCount(1) // 一覧は zip だけ（決定 26）
  const m = JSON.parse(zipEntry(zipBytes, "manifest.json").toString("utf8")) as { kind: string; options: { encoding: string }; files: { path: string }[] }
  expect(m.kind).toBe("data")
  expect(m.options.encoding).toBe("cp932")
  expect(m.files.map((f) => f.path)).toContain("csv/wide/SUBJECTS.csv")
  expect(m.files.map((f) => f.path)).not.toContain("csv/long/ITEMS.csv")

  // 出力の記録（DS-12 4.8）: zip の中にある
  expect(zipEntry(zipBytes, "EXPORT_RECORD_ja.pdf").subarray(0, 5).toString("latin1")).toBe("%PDF-")
  expect(errors).toEqual([])
})

test("DM がダミーデータを症例数・シード値を入れて依頼し、条件が一覧と manifest に残る（決定 23）", async ({ page, context, baseURL }) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.exports_path)
  await page.getByTestId("export-kind").click() // 種類は選択の欄（記録の種類が増えたため。15-6）
  await page.getByRole("option", { name: "ダミーデータ", exact: true }).click()
  await expect(page.getByTestId("export-sites")).toHaveCount(0)
  await expect(page.getByTestId("export-identifiable")).toHaveCount(0)
  await page.getByTestId("export-dummy-subjects").fill("8")
  await page.getByTestId("export-dummy-seed").fill("2026")
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row).toContainText("症例 8・施設 2・欠測 5%・シード値 2026")

  runExportJobs()
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  await expect(row.getByTestId("export-file").filter({ hasText: /\.zip$/ })).toHaveText(new RegExp(`^${s.study}_dummy_\\d{8}T\\d{6}Z\\.zip$`))
  const m = JSON.parse(zipEntry(await downloadZip(row), "manifest.json").toString("utf8")) as { kind: string; options: Record<string, unknown>; files: { path: string; rows: number }[] }
  expect(m.kind).toBe("dummy")
  expect(m.options).toMatchObject({ subjects: 8, site_count: 2, missing_rate: 5, seed: 2026 })
  expect(m.files.find((f) => f.path === "csv/wide/SUBJECTS.csv")?.rows).toBe(8)
  expect(errors).toEqual([])
})

test("DM がカットオフ日を入れてデータの CSV を依頼し、条件が一覧と manifest に残る（決定 24）", async ({ page, context, baseURL }) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.exports_path)
  await expect(page.getByText(/臨床の日付（spec の基準の日付）がこの日以前/)).toBeVisible()
  await page.getByTestId("export-cutoff").fill("2020-01-31")
  await page.getByTestId("export-cutoff").press("Tab")
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row).toContainText("すべての施設・カットオフ 2020-01-31")

  runExportJobs()
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  const m = JSON.parse(zipEntry(await downloadZip(row), "manifest.json").toString("utf8")) as {
    options: Record<string, unknown>
    cutoff: { date: string; subjects_excluded: number }
    files: { path: string; rows: number }[]
  }
  expect(m.options).toMatchObject({ cutoff: "2020-01-31" })
  expect(m.cutoff.date).toBe("2020-01-31")
  expect(m.cutoff.subjects_excluded).toBeGreaterThan(0) // 登録日がカットオフより後の症例は出さない
  expect(m.files.find((f) => f.path === "csv/wide/SUBJECTS.csv")?.rows).toBe(0)
  expect(errors).toEqual([])
})

test("DM が監査証跡の画面で症例を絞って「出力」から依頼し、出力の画面で CSV と表の PDF の zip を受け取る（決定 18・30）", async ({ page, context, baseURL }) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.audit_path)
  await page.getByTestId("audit-filter-subject").fill(s.audit_subject)
  await page.getByTestId("audit-search").click()
  await expect(page).toHaveURL(new RegExp(`subject=${s.audit_subject}`))
  await page.getByTestId("audit-export").click()
  await expect(page.getByTestId("audit-export-filters")).toHaveText(`症例 ${s.audit_subject}`)
  await page.getByTestId("audit-export-format-pdf").click()
  await page.getByTestId("audit-export-submit").click()

  await expect(page).toHaveURL(new RegExp(`${s.exports_path}$`))
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  await expect(row).toContainText("監査証跡（CSV・PDF）")
  await expect(row).toContainText(`症例 ${s.audit_subject}`)

  runExportJobs()
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  await expect(row.getByTestId("export-file")).toHaveText(new RegExp(`^${s.study}_audit_trail_\\d{8}T\\d{6}Z\\.zip$`))
  const zip = await downloadZip(row)
  const audit = zipEntry(zip, "csv/records/AUDIT.csv").toString("utf8").replace(/^\uFEFF/, "")
  expect(audit.split("\r\n")[0].split(",").slice(0, 3)).toEqual(["SEQ", "OCCURRED_UTC", "OCCURRED_LOCAL"])
  expect(audit).toContain(`,${s.audit_subject},`)
  expect(zipEntry(zip, "pdf/audit_trail_ja.pdf").subarray(0, 5).toString("latin1")).toBe("%PDF-")
  const m = JSON.parse(zipEntry(zip, "manifest.json").toString("utf8")) as { kind: string; options: Record<string, unknown> }
  expect(m.kind).toBe("audit_trail")
  expect(m.options).toEqual({ label_lang: "ja", encoding: "utf8", subject: s.audit_subject })
  expect(errors).toEqual([])
})

test("DM がサイドバーの「KRI」で施設ごとの指標と試験の中央値を見て並べ替え、CSV は出力の画面の種類「KRI」で受け取る（15-7。決定 31）", async ({ page, context, baseURL }) => {
  test.setTimeout(120_000)
  const s = state()
  const errors: string[] = []
  page.on("pageerror", (e) => errors.push(e.message))
  await signIn(context, baseURL!, s.dm_cookie)

  await page.goto(s.exports_path)
  await page.getByRole("link", { name: "KRI", exact: true }).click() // サイドバー
  await expect(page.getByRole("heading", { name: "KRI", exact: true })).toBeVisible()
  await expect(page.getByTestId("kri-basis")).toContainText("猶予日数 7 日")
  const table = page.getByTestId("kri-table")
  await expect(table.locator("tbody tr").first()).toBeVisible()
  await expect(page.getByTestId("kri-median")).toContainText("試験の中央値")
  await page.getByTestId("kri-sort-subjects").click()
  await expect(page.getByTestId("kri-sort-subjects").locator("xpath=ancestor::th")).toHaveAttribute("aria-sort", "descending")
  await expect(page.getByTestId("kri-definitions")).toContainText("期限超過の Visit")

  await page.getByTestId("kri-csv").getByRole("link").click()
  await expect(page).toHaveURL(new RegExp(`${s.exports_path}$`))
  await page.getByTestId("export-kind").click()
  await page.getByRole("option", { name: "KRI", exact: true }).click()
  await page.getByTestId("export-submit").click()
  await expect(page.getByText(/出力を依頼しました（exp_/)).toBeVisible()
  const row = page.getByTestId("export-jobs").locator("tbody tr").first()
  runExportJobs()
  await expect(row.getByTestId("export-status")).toHaveText("完了", { timeout: 15_000 })
  await expect(row.getByTestId("export-file")).toHaveText(new RegExp(`^${s.study}_kri_\\d{8}T\\d{6}Z\\.zip$`))
  const zip = await downloadZip(row)
  const kri = zipEntry(zip, "csv/kri/KRI.csv").toString("utf8").replace(/^﻿/, "")
  expect(kri.split("\r\n")[0].split(",").slice(0, 5)).toEqual(["SITEID", "SITE_NAME", "REF_DATE", "GRACE_DAYS", "SUBJECTS"])
  expect(zipEntry(zip, "csv/kri/KRI_STUDY_MEDIAN.csv").toString("utf8")).toContain("MISSING_FORM_RATE")
  const m = JSON.parse(zipEntry(zip, "manifest.json").toString("utf8")) as { kind: string; kri: { grace_days: number } }
  expect(m.kind).toBe("kri")
  expect(m.kri.grace_days).toBe(7)
  expect(errors).toEqual([])
})
